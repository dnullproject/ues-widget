import Toybox.Application;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Test;
import Toybox.Time;

// Queue tests, only in `monkeyc --unit-test` builds: `just watch-test`. The phone is replaced by FakeSender.

(:test)
module T {
    class Idle {
        var n as Number = 0;
        function initialize() {
        }
        function hit() as Void {
            n++;
        }
    }

    class FakeSender extends NoteSender {
        var sent as Array = []; // [url, params] per request
        private var _cb as Method? = null;

        function initialize(onIdle as Method() as Void) {
            NoteSender.initialize(onIdle);
        }

        function send(url as String, params as Dictionary, options as Dictionary, callback as Method) as Void {
            sent.add([url, params]);
            _cb = callback;
        }

        function reply(code as Number, data as Dictionary or Null) as Void {
            (_cb as Method).invoke(code, data);
        }

        function last() as Dictionary {
            return (sent[sent.size() - 1] as Array)[1] as Dictionary;
        }

        function asking() as Boolean {
            var url = (sent[sent.size() - 1] as Array)[0] as String;
            return url.find("/api/voice-notes/status") != null;
        }
    }

    function tReset() as Void {
        Application.Storage.clearValues();
    }

    function tSender() as FakeSender {
        return new FakeSender((new Idle()).method(:hit));
    }

    // a note with k chunks of 8 raw bytes, recorded `age` seconds ago
    function tNote(id as String, k as Number, done as Boolean, age as Number) as Void {
        var s = tSender();
        Test.assert(s.create(id, "ogg_opus", Time.now().value() - age));
        for (var i = 0; i < k; i++) {
            Test.assert(s.addChunk(id, "QUJDREVGR0g=", 8));
        }
        if (done) {
            Test.assert(s.finish(id, 1));
        }
    }

    function tHas(id as String) as Boolean {
        return tSender().ids().indexOf(id) >= 0;
    }

    function tAudio(id as String) as Boolean {
        return Application.Storage.getValue("c" + id + ".0") != null;
    }

    function tAnswer(id as String, state as String) as Dictionary {
        return {"notes" => [{"id" => id, "state" => state, "title" => "Купити молоко"}]};
    }

    // fills the simulator's object store until StorageFullException
    function tFill() as Void {
        var big = "0123456789abcdef";
        while (big.length() < 8192) {
            big += big;
        }
        var i = 0;
        var size = 8192;
        while (size >= 16) {
            if (uesPut("f" + i, big.substring(0, size))) {
                i++;
            } else {
                size /= 2;
            }
        }
    }
}

(:test)
function killedAfterKChunks(logger as Test.Logger) as Boolean {
    T.tReset();
    T.tNote("a", 5, true, 600);
    var s = T.tSender();
    s.background();
    s.reply(202, null);
    s.reply(202, null);
    s = T.tSender(); // the 30 s limit killed the run with seq 2 in flight
    s.background();
    Test.assertEqual(s.last()["seq"], 2);
    s.reply(202, null);
    s.reply(202, null);
    s.reply(202, null);
    Test.assertEqual(s.last()["seq"], 4);
    Test.assertEqual(s.last()["last"], true);
    s.reply(201, null);
    Test.assertMessage(T.tHas("a") && T.tAudio("a"), "201 must keep the audio");
    Test.assertEqual(s.sent.size(), 3); // nothing more to send, and the run does not spin on the waiting note
    s = T.tSender();
    s.background();
    Test.assert(s.asking());
    Test.assertEqual(s.last()["ids"], "a");
    s.reply(200, T.tAnswer("a", "filed"));
    Test.assert(!T.tHas("a") && !T.tAudio("a") && s.meta("a") == null);
    s = T.tSender();
    s.background();
    Test.assertEqual(s.sent.size(), 0); // nothing waiting: no status request
    return true;
}

(:test)
function appOpenedDuringBackgroundRun(logger as Test.Logger) as Boolean {
    T.tReset();
    T.tNote("w", 1, true, 900);
    var s = T.tSender();
    s.pump();
    s.reply(201, null); // "w" now waits
    T.tNote("a", 3, true, 600);
    var idle = new T.Idle();
    s = new T.FakeSender(idle.method(:hit));
    s.background();
    Test.assert(s.asking());
    Application.Storage.setValue("fgAt", Time.now().value()); // the app opens
    s.reply(200, T.tAnswer("w", "filed"));
    Test.assertMessage(T.tAudio("w") && s.sent.size() == 1 && idle.n == 1, "status reply ignored once the app is open");
    Application.Storage.deleteValue("fgAt");
    s = new T.FakeSender(idle.method(:hit));
    s.background();
    s.reply(404, null); // status fails, sending goes on
    Test.assert(!s.asking());
    Application.Storage.setValue("fgAt", Time.now().value());
    s.reply(202, null);
    Test.assertEqual((s.meta("a") as Dictionary)["n"], 0); // no write
    Test.assertEqual(s.sent.size(), 2);
    s = T.tSender();
    s.background(); // app already open: nothing at all
    Test.assertEqual(s.sent.size(), 0);
    return true;
}

(:test)
function unfinishedNoteIsSealedByBackground(logger as Test.Logger) as Boolean {
    T.tReset();
    // the incident: 3 chunks stored and acked, finish() never ran
    T.tNote("b", 3, false, 600);
    var s = T.tSender();
    var m = s.meta("b") as Dictionary;
    m["n"] = 3;
    Application.Storage.setValue("mb", m);
    s.pump();
    Test.assertEqual(s.sent.size(), 0); // the old behaviour: idle for ever
    s.background();
    Test.assertEqual(s.last()["seq"], 2);
    Test.assertEqual(s.last()["last"], true);
    Test.assertEqual(s.last()["chunks"], 3);
    return true;
}

(:test)
function noteBeingRecordedIsNotSealed(logger as Test.Logger) as Boolean {
    T.tReset();
    T.tNote("r", 2, false, 100);
    T.tNote("z", 0, false, 1); // just started, no chunk yet
    var s = T.tSender();
    s.background();
    Test.assertEqual(s.last()["last"], false);
    Test.assertEqual((s.meta("r") as Dictionary)["done"], false);
    Test.assert(T.tHas("z"));
    return true;
}

(:test)
function idMissingFromPendComesBack(logger as Test.Logger) as Boolean {
    T.tReset();
    T.tNote("a", 2, true, 600);
    T.tNote("b", 2, true, 500);
    Application.Storage.setValue("pend", ["a"]); // lost update
    var s = T.tSender();
    s.background();
    Test.assert(T.tHas("a") && T.tHas("b"));
    Application.Storage.setValue("pend", []);
    T.tSender().reconcile(true); // app start
    Test.assert(T.tHas("a") && T.tHas("b"));
    Test.assert(s.park("a", "test")); // a held note is not put back into pend
    T.tSender().reconcile(true);
    Test.assert(!T.tHas("a") && s.held().indexOf("a") >= 0);
    return true;
}

(:test)
function oldQueueSurvivesTheUpdate(logger as Test.Logger) as Boolean {
    T.tReset();
    // as written by 0.6.0: no "made", no "w"
    Application.Storage.setValue("mo", {"c" => 1, "b" => 8, "n" => 0, "done" => true, "fmt" => "ogg_opus", "rec" => 1, "dur" => 1, "x" => 0});
    Application.Storage.setValue("co.0", "QUJDREVGR0g=");
    Application.Storage.setValue("pend", ["o"]);
    Application.Storage.setValue("held", ["h"]);
    var s = T.tSender();
    s.reconcile(true);
    var made = Application.Storage.getValue("made") as Array;
    Test.assert(made.indexOf("o") >= 0 && made.indexOf("h") >= 0);
    s.background();
    Test.assertEqual(s.last()["seq"], 0);
    Test.assertEqual(s.last()["total_bytes"], 8);
    return true;
}

(:test)
function onlyFiledOrJunkErases(logger as Test.Logger) as Boolean {
    T.tReset();
    T.tNote("a", 2, true, 600);
    var s = T.tSender();
    s.pump();
    s.reply(202, null);
    s.reply(201, null);
    var keep = [
        [404, null], [-104, null], [200, null], [200, {"notes" => "x"}], [200, T.tAnswer("a", "processing")],
        [200, T.tAnswer("other", "filed")], [500, T.tAnswer("a", "filed")], [200, {"notes" => [{"id" => "a"}]}]
    ];
    for (var i = 0; i < keep.size(); i++) {
        s.sync();
        Test.assert(s.asking());
        s.reply((keep[i] as Array)[0] as Number, (keep[i] as Array)[1] as Dictionary?);
        Test.assertMessage(T.tAudio("a") && T.tHas("a"), "kept, case " + i);
    }
    s.sync();
    s.reply(200, T.tAnswer("a", "missing")); // resend from the start
    Test.assertEqual(s.last()["seq"], 0);
    s.reply(200, null);
    s.reply(201, null);
    s.sync();
    s.reply(200, T.tAnswer("a", "junk"));
    Test.assert(!T.tAudio("a") && !T.tHas("a"));
    return true;
}

(:test)
function asksAtMostTwentyIds(logger as Test.Logger) as Boolean {
    T.tReset();
    for (var i = 0; i < 22; i++) {
        T.tNote("n" + i, 1, true, 600);
        var m = T.tSender().meta("n" + i) as Dictionary;
        m["w"] = true;
        Application.Storage.setValue("mn" + i, m);
    }
    var s = T.tSender();
    s.sync();
    var csv = s.last()["ids"] as String;
    Test.assert(csv.find("n19") != null && csv.find("n20") == null);
    return true;
}

(:test)
function halfDoneWritesAreRepaired(logger as Test.Logger) as Boolean {
    T.tReset();
    var s = T.tSender();
    // killed inside create(): "made" and meta, no "pend"
    Application.Storage.setValue("made", ["z"]);
    Application.Storage.setValue("mz", {"c" => 0, "b" => 0, "n" => 0, "done" => false, "fmt" => "ogg_opus", "rec" => 1, "dur" => 0, "x" => 0});
    s.reconcile(true);
    Test.assert(s.meta("z") == null && (Application.Storage.getValue("made") as Array).size() == 0);
    // killed inside addChunk(): the chunk is there, the meta does not count it
    T.tNote("a", 2, false, 600);
    Application.Storage.setValue("ca.2", "QUJDREVGR0g=");
    s.background();
    var m = s.meta("a") as Dictionary;
    Test.assertEqual(m["c"], 3);
    Test.assertEqual(m["b"], -1);
    // killed inside erase(): chunk 0 gone, still listed; the next erase finishes the job
    Application.Storage.deleteValue("ca.0");
    s.erase("a");
    Test.assert(Application.Storage.getValue("ca.2") == null && !T.tHas("a"));
    return true;
}

(:test)
function storageFullNeverThrows(logger as Test.Logger) as Boolean {
    T.tReset();
    T.tNote("a", 2, false, 600);
    T.tFill();
    var s = T.tSender();
    var big = "0123456789abcdef";
    while (big.length() < 8000) {
        big += big;
    }
    Test.assertMessage(!s.addChunk("a", big, 6000), "addChunk reports a full Storage");
    Test.assert(!s.create("new", "ogg_opus", 1));
    s.removeEmpty("new");
    logger.debug("finish when full: " + s.finish("a", 1));
    s.background(); // what was recorded is still sent
    Test.assertEqual(s.last()["seq"], 0);
    s.reply(202, null);
    s.reply(201, null);
    logger.debug("waiting after 201 when full: " + s.waiting().size());
    Test.assert(T.tAudio("a") && T.tHas("a"));
    T.tReset();
    return true;
}

(:test)
function checkMarkOnlyForFiled(logger as Test.Logger) as Boolean {
    T.tReset();
    T.tNote("a", 1, true, 600);
    var session = new NoteSession();
    var s = new T.FakeSender(session.method(:onIdle));
    session.sender = s;
    s.watch = "a";
    session.state = ST_SENDING;
    s.pump();
    s.reply(-104, null);
    Test.assertEqual(session.state, ST_FAIL);
    session.state = ST_SENDING;
    s.pump();
    s.reply(201, null);
    Test.assertEqual(session.state, ST_WAIT);
    s.sync();
    s.reply(200, T.tAnswer("a", "processing"));
    Test.assertEqual(session.state, ST_WAIT);
    s.sync();
    s.reply(200, T.tAnswer("a", "filed"));
    Test.assertEqual(session.state, ST_DONE);
    Test.assertEqual(s.title, "Купити молоко");
    // an empty queue alone is not a check mark
    session.state = ST_SENDING;
    session.retry();
    Test.assertEqual(session.state, ST_IDLE);
    T.tNote("j", 1, true, 600);
    s.watch = "j";
    session.state = ST_SENDING;
    s.pump();
    s.reply(201, null);
    s.sync();
    s.reply(200, T.tAnswer("j", "junk"));
    Test.assertEqual(session.state, ST_JUNK);
    return true;
}

// the background yields to an open app, so the idle app itself must seal, send and confirm
(:test)
function openAppKeepsTheQueueMoving(logger as Test.Logger) as Boolean {
    T.tReset();
    var session = new NoteSession();
    var s = new T.FakeSender(session.method(:onIdle));
    session.sender = s;
    T.tNote("a", 1, false, 600); // unfinished: used to block "b" while the app stayed open
    T.tNote("b", 1, true, 300);
    session.onTick();
    Test.assertEqual(s.last()["note_id"], "a");
    s.reply(201, null);
    Test.assertEqual(s.last()["note_id"], "b");
    s.reply(201, null);
    Test.assertEqual(s.waiting().size(), 2);
    session.deleteOne("b"); // the one picked in the menu, not whatever is first now
    Test.assert(!T.tAudio("b") && T.tAudio("a"));
    return true;
}

(:test)
function everyScreenDraws(logger as Test.Logger) as Boolean {
    T.tReset();
    T.tNote("a", 1, true, 600);
    var session = new NoteSession();
    var view = new UesView(session);
    var dc = (Graphics.createBufferedBitmap({:width => 454, :height => 454}).get() as BufferedBitmap).getDc();
    var states = [ST_IDLE, ST_REC, ST_SENDING, ST_WAIT, ST_DONE, ST_JUNK, ST_FAIL, ST_ERR];
    session.full = true;
    for (var page = 0; page < PG_COUNT; page++) {
        session.page = page;
        for (var i = 0; i < states.size(); i++) {
            session.state = states[i] as NoteState;
            session.sender.title = (i % 2 == 0) ? "" : "Дуже довга назва задачі, яка не влазить в один рядок екрана годинника взагалі";
            view.onUpdate(dc);
        }
    }
    return true;
}
