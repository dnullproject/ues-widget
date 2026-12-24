import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;

// Every Storage write that can hit a full Storage goes through here: false instead of an uncaught StorageFullException.
(:background)
function uesPut(key as String, value as Application.PropertyValueType) as Boolean {
    try {
        Application.Storage.setValue(key, value);
        return true;
    } catch (e) {
        return false;
    }
}

// The app is open (it writes "fgAt" every 10 s), so the background leaves the queue to it
(:background)
function uesFgFresh() as Boolean {
    var fg = Application.Storage.getValue("fgAt");
    return fg instanceof Number && Time.now().value() - (fg as Number) < 30;
}

// baseUrl without a trailing slash, so "<base>/" does not become "//api"
(:background)
function uesBaseUrl() as String {
    var url = Application.Properties.getValue("baseUrl") as String;
    if (url.length() > 0 && url.substring(url.length() - 1, url.length()).equals("/")) {
        url = url.substring(0, url.length() - 1);
    }
    return url;
}

// Persistent upload queue shared by the foreground recorder and the background retry.
// Storage layout: "pend" = [note_id...] (oldest first), "m<id>" = meta dict, "c<id>.<seq>" = base64 chunk string.
// "held" = [note_id...]: notes the server rejected or that lost their meta/chunk. They keep all their audio and are
// not sent until the owner retries (Queue page START); they never block "pend".
// "made" = [note_id...]: second record of every created id, written before its first chunk and rewritten only by the
// open app. reconcile() puts back into "pend" any of them that has audio but is in neither "pend" nor "held".
// Meta: c = chunks stored, b = raw audio bytes stored (-1 = unknown after chunk recovery), n = next seq to send,
// done = recording finished, fmt, rec, dur, x = 409 resends, w = got 201, waiting until the server confirms the task
// (stays in "pend", is skipped by pump(), so every state change is a single write).
// Audio is deleted ONLY by erase(): when the server says filed/junk, by the owner's delete menu, or for a note with
// zero chunks.
(:background)
class NoteSender {
    var lastCode as Number = 0; // HTTP status (or negative Connect IQ error) of the last reply, shown on failure
    var failed as Boolean = false; // last request failed (retry later); cleared by pump()
    var bg as Boolean = false; // background instance: stops writing as soon as the app is open
    var watch as String = ""; // the note just recorded; the server's answer about it lands in verdict/title
    var verdict as String? = null; // "filed" or "junk"
    var title as String = "";
    private var _busy as Boolean = false;
    private var _sentLast as Boolean = false; // "last" flag of the request in flight, fixed when it was sent
    private var _id as String = "";
    private var _asked as Array<String> = [] as Array<String>;
    private var _onIdle as Method() as Void;

    // _onIdle runs whenever pump() ends without a request in flight (queue empty, waiting for chunks, or failure)
    function initialize(onIdle as Method() as Void) {
        _onIdle = onIdle;
    }

    private function list(key as String) as Array<String> {
        var a = Application.Storage.getValue(key);
        return (a == null) ? [] as Array<String> : a as Array<String>;
    }

    function ids() as Array<String> {
        return list("pend");
    }

    function held() as Array<String> {
        return list("held");
    }

    function meta(id as String) as Dictionary? {
        return Application.Storage.getValue("m" + id) as Dictionary?;
    }

    // oldest note that still has to be sent
    function next() as String? {
        var p = ids();
        for (var i = 0; i < p.size(); i++) {
            var m = meta(p[i]);
            if (m == null || m["w"] != true) {
                return p[i];
            }
        }
        return null;
    }

    // notes the server has received but not yet confirmed as a task, oldest first
    function waiting() as Array<String> {
        var p = ids();
        var out = [] as Array<String>;
        for (var i = 0; i < p.size(); i++) {
            var m = meta(p[i]);
            if (m != null && m["w"] == true) {
                out.add(p[i]);
            }
        }
        return out;
    }

    // [sent, total] chunks of the first note to send
    function progress() as Array<Number> {
        var id = next();
        var m = (id == null) ? null : meta(id);
        return (m == null) ? [0, 0] : [m["n"] as Number, m["c"] as Number];
    }

    // false when Storage is full; "made" first, so a crash or lost write never orphans audio
    function create(id as String, fmt as String, rec as Number) as Boolean {
        var made = list("made");
        made.add(id);
        var p = ids();
        p.add(id);
        return uesPut("made", made)
            && uesPut("m" + id, {"c" => 0, "b" => 0, "n" => 0, "done" => false, "fmt" => fmt, "rec" => rec, "dur" => 0, "x" => 0})
            && uesPut("pend", p);
    }

    // false when Storage is full (or the note is gone): the caller stops recording
    function addChunk(id as String, b64 as String, rawBytes as Number) as Boolean {
        var m = meta(id);
        if (m == null) {
            return false;
        }
        var c = m["c"] as Number;
        var wrote = false;
        try {
            Application.Storage.setValue("c" + id + "." + c, b64);
            wrote = true;
            m["c"] = c + 1;
            m["b"] = ((m["b"] as Number) < 0) ? -1 : (m["b"] as Number) + rawBytes;
            Application.Storage.setValue("m" + id, m);
        } catch (e) {
            // a chunk that did reach Storage stays: recover() counts it later; only a failed partial write is cleared
            if (!wrote) {
                Application.Storage.deleteValue("c" + id + "." + c);
            }
            return false;
        }
        return true;
    }

    // false when it could not be saved (Storage full): the background seals the note later
    function finish(id as String, dur as Number) as Boolean {
        var m = meta(id);
        if (m == null) {
            return false;
        }
        recover(id, m);
        m["done"] = true;
        m["dur"] = dur;
        return uesPut("m" + id, m);
    }

    // The only place audio is deleted; callers: filed/junk, the owner's delete menu, removeEmpty (zero chunks).
    // Chunks, then meta, then lists: a crash in between leaves the id listed, so the next erase finishes the job.
    function erase(id as String) as Void {
        var m = meta(id);
        var c = (m == null) ? 0 : m["c"] as Number;
        var i = 0;
        while (i < c || Application.Storage.getValue("c" + id + "." + i) != null) { // also uncounted chunks
            Application.Storage.deleteValue("c" + id + "." + i);
            i++;
        }
        Application.Storage.deleteValue("m" + id);
        var p = ids();
        p.remove(id);
        uesPut("pend", p);
        var h = held();
        h.remove(id);
        uesPut("held", h);
    }

    // Take a note out of the send queue without touching its audio; shown on the Queue page ("lastDrop").
    // false when it could not be saved.
    function park(id as String, why as String) as Boolean {
        var h = held();
        if (h.indexOf(id) < 0) {
            h.add(id);
        }
        if (!uesPut("held", h)) { // first: a crash leaves the id in both lists, never in none
            return false;
        }
        var p = ids();
        p.remove(id);
        uesPut("lastDrop", "held: " + why + " " + id.substring(id.length() - 5, id.length()));
        return uesPut("pend", p);
    }

    // Queue page START: held notes go to the end of the queue and restart from seq 0 (a 409 size mismatch makes
    // the server discard its chunks, so everything is resent).
    function unhold() as Void {
        var h = held();
        var p = ids();
        for (var i = 0; i < h.size(); i++) {
            var m = meta(h[i]);
            if (m != null) {
                m["x"] = 0;
                m["n"] = 0;
                uesPut("m" + h[i], m);
            }
            if (p.indexOf(h[i]) < 0) {
                p.add(h[i]);
            }
        }
        if (uesPut("pend", p)) { // first: a crash leaves the id in both lists, never in none
            uesPut("held", [] as Array<String>);
        }
    }

    // addChunk writes the chunk and then the meta; a crash between them leaves the chunk uncounted.
    // Counts such chunks into m (their size is unknown: b = -1), without saving. Returns the stored chunk count.
    function recover(id as String, m as Dictionary?) as Number {
        var c = (m == null) ? 0 : m["c"] as Number;
        while (Application.Storage.getValue("c" + id + "." + c) != null) {
            c++;
            if (m != null) {
                m["c"] = c;
                m["b"] = -1;
            }
        }
        return c;
    }

    // Remove a note that holds no audio. false (and nothing removed) when it has any chunk.
    function removeEmpty(id as String) as Boolean {
        if (recover(id, meta(id)) > 0) {
            return false;
        }
        erase(id); // zero chunks: nothing to lose
        return true;
    }

    // Puts back every created note that has audio but fell out of both lists (lost update between the app and the
    // background, or a kill between writes). prune (open app only, the single writer of "made"): forget ids that are
    // in no list and have no audio, and take over the queue of an older version.
    function reconcile(prune as Boolean) as Void {
        var made = list("made");
        var p = ids();
        var h = held();
        var keep = [] as Array<String>;
        var back = false;
        for (var i = 0; i < made.size(); i++) {
            var id = made[i];
            if (p.indexOf(id) >= 0 || h.indexOf(id) >= 0) {
                keep.add(id);
            } else if (Application.Storage.getValue("c" + id + ".0") != null) {
                p.add(id);
                keep.add(id);
                back = true;
            } else if (prune) {
                Application.Storage.deleteValue("m" + id);
            }
        }
        if (back) {
            uesPut("pend", p);
        }
        if (prune) {
            var all = [] as Array<String>;
            all.addAll(p);
            all.addAll(h);
            for (var i = 0; i < all.size(); i++) {
                if (keep.indexOf(all[i]) < 0) {
                    keep.add(all[i]);
                }
            }
            uesPut("made", keep);
        }
    }

    // Recording interrupted before finish() (crash, Storage full, app left while stopping): send the audio already
    // stored; only a note without any chunk is removed. minAge (s) protects a note that may still be recording.
    function seal(minAge as Number) as Void {
        var p = ids();
        for (var i = 0; i < p.size(); i++) {
            var m = meta(p[i]);
            if (m != null && (m["done"] as Boolean || (minAge > 0 && Time.now().value() - (m["rec"] as Number) < minAge))) {
                continue;
            }
            if (removeEmpty(p[i])) {
                continue;
            }
            if (m == null) {
                park(p[i], "no meta");
            } else {
                recover(p[i], m);
                m["done"] = true;
                uesPut("m" + p[i], m);
            }
        }
    }

    // One background run: repair the queue, seal what no recording can still own, ask about waiting notes, send.
    function background() as Void {
        bg = true;
        if (yielded()) {
            _onIdle.invoke();
            return;
        }
        reconcile(false);
        seal(NOTE_MAX_S + 30);
        sync();
    }

    private function yielded() as Boolean {
        return bg && uesFgFresh(); // two writers would lose updates
    }

    // separate so the tests can stand in for the phone
    function send(url as String, params as Dictionary, options as Dictionary, callback as Method) as Void {
        Communications.makeWebRequest(url, params, options, callback);
    }

    // Ask the server about the waiting notes (if any), then send the queue.
    function sync() as Void {
        if (_busy) {
            return;
        }
        var w = waiting();
        if (w.size() == 0 || yielded()) {
            pump();
            return;
        }
        _asked = (w.size() > 20) ? w.slice(0, 20) as Array<String> : w; // the server takes 20 ids at most
        var csv = _asked[0];
        for (var i = 1; i < _asked.size(); i++) {
            csv += "," + _asked[i];
        }
        _busy = true;
        send(
            uesBaseUrl() + "/api/voice-notes/status",
            {"ids" => csv},
            {
                :method => Communications.HTTP_REQUEST_METHOD_GET,
                :headers => {"X-API-Key" => Application.Properties.getValue("apiKey") as String},
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            method(:onStatus)
        );
    }

    // Only an explicit "filed" or "junk" for an id we asked about erases audio; anything else keeps it.
    function onStatus(code as Number, data as Dictionary or String or Null) as Void {
        _busy = false;
        if (yielded()) {
            _onIdle.invoke();
            return;
        }
        var notes = (code == 200 && data instanceof Dictionary) ? (data as Dictionary)["notes"] : null;
        if (notes instanceof Array) {
            for (var i = 0; i < (notes as Array).size(); i++) {
                var d = (notes as Array)[i];
                if (!(d instanceof Dictionary)) {
                    continue;
                }
                var id = (d as Dictionary)["id"];
                var state = (d as Dictionary)["state"];
                if (!(id instanceof String) || _asked.indexOf(id as String) < 0 || !(state instanceof String)) {
                    continue;
                }
                var m = meta(id as String);
                if (m == null) {
                    continue;
                }
                if ((state as String).equals("filed") || (state as String).equals("junk")) {
                    if ((id as String).equals(watch)) {
                        verdict = state as String;
                        var t = (d as Dictionary)["title"];
                        title = (t instanceof String) ? t as String : "";
                    }
                    erase(id as String);
                } else if ((state as String).equals("missing")) { // send it again from the start
                    m.remove("w");
                    m["n"] = 0;
                    m["x"] = 0;
                    uesPut("m" + id, m);
                }
            }
        }
        pump();
    }

    // Send the next chunk of the oldest note; continues on its own after each answer until idle or failed.
    function pump() as Void {
        if (_busy) {
            return;
        }
        failed = false;
        var id = yielded() ? null : next();
        if (id == null) {
            _onIdle.invoke();
            return;
        }
        var m = meta(id);
        if (m == null) {
            parkAndGo(id, "no meta");
            return;
        }
        var n = m["n"] as Number;
        var c = m["c"] as Number;
        var done = m["done"] as Boolean;
        if (n >= c) {
            if (done) {
                m["n"] = c - 1; // all acked but no 201 yet: resend the last chunk to get the verdict
                uesPut("m" + id, m);
                n = c - 1;
            } else {
                _onIdle.invoke(); // still recording: wait for the next chunk
                return;
            }
        }
        var data = Application.Storage.getValue("c" + id + "." + n) as String?;
        if (data == null) {
            parkAndGo(id, "chunk lost"); // the note cannot complete, but its other chunks are kept
            return;
        }
        var last = done && n == c - 1;
        var body = {"note_id" => id, "seq" => n, "last" => last, "data" => data} as Dictionary;
        if (n == 0) {
            body["format"] = m["fmt"];
            body["recorded_at"] = m["rec"];
        }
        if (last) {
            body["duration_s"] = m["dur"];
            if ((m["b"] as Number) >= 0) {
                body["total_bytes"] = m["b"]; // the server answers 201 only if the assembled audio has this length
            }
            body["chunks"] = c;
        }
        _busy = true;
        _id = id;
        _sentLast = last;
        send(
            uesBaseUrl() + "/api/voice-notes/chunk",
            body,
            {
                :method => Communications.HTTP_REQUEST_METHOD_POST,
                :headers => {
                    "Content-Type" => Communications.REQUEST_CONTENT_TYPE_JSON,
                    "X-API-Key" => Application.Properties.getValue("apiKey") as String
                },
                // must match the server's application/json reply, or Connect IQ reports -400 instead of the status
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            method(:onReceive)
        );
    }

    function onReceive(code as Number, data as Dictionary or String or Null) as Void {
        _busy = false;
        lastCode = code;
        if (yielded()) {
            _onIdle.invoke(); // the app resends this chunk; the server takes repeats
            return;
        }
        mark(code);
        var m = meta(_id);
        if (m == null) {
            pump();
            return;
        }
        var n = m["n"] as Number;
        // judge the reply by what was sent: recording may have stopped while a mid-note chunk was in flight
        var last = _sentLast;
        if (code == 201) {
            m["w"] = true; // received; the audio stays until the server confirms the task
        } else if (code >= 200 && code < 300 && !last) {
            m["n"] = n + 1;
        } else if (code == 409 && (m["x"] as Number) < 5) {
            m["x"] = (m["x"] as Number) + 1;
            m["n"] = firstMissing(data, n);
        } else if (code == 400 || code == 409) {
            parkAndGo(_id, "rejected " + code); // keep the audio; the owner's retry resends it
            return;
        } else {
            stall(); // 401, 5xx, no phone / connection (negative codes): keep and retry later
            return;
        }
        if (uesPut("m" + _id, m)) {
            pump();
        } else {
            stall(); // Storage full: going on would resend the same chunk for ever
        }
    }

    private function parkAndGo(id as String, why as String) as Void {
        if (park(id, why)) {
            pump();
        } else {
            stall();
        }
    }

    private function stall() as Void {
        failed = true;
        _onIdle.invoke();
    }

    // Status page data, written from foreground and background: last reply code, time of the last complete note (201)
    private function mark(code as Number) as Void {
        uesPut("noteCode", code);
        if (code == 201) {
            uesPut("noteAt", Time.now().value());
        }
    }

    // first seq in {"missing":[2,5]}; falls back to `dflt` when the body cannot be read
    private function firstMissing(data as Dictionary or String or Null, dflt as Number) as Number {
        if (data instanceof Dictionary) {
            var a = (data as Dictionary)["missing"];
            return (a instanceof Array && (a as Array).size() > 0) ? (a as Array)[0] as Number : dflt;
        }
        if (data instanceof String) {
            var s = data as String;
            var i = s.find("[");
            var j = s.find("]");
            if (i != null && j != null && j > i + 1) {
                var sub = s.substring(i + 1, j);
                var k = sub.find(",");
                var n = ((k == null) ? sub : sub.substring(0, k)).toNumber();
                return (n == null) ? dflt : n;
            }
        }
        return dflt;
    }
}
