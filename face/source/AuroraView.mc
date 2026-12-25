import Toybox.ActivityMonitor;
import Toybox.Activity;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.SensorHistory;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;
import Toybox.WatchUi;
import Toybox.Weather;

const FACE = "RobotoCondensedBold";
const WARM = 0xffd9a0;
const COLD = 0xcfe8ff;
const LAB = 0xc6cfd7;
const SUB = 0xa2afba;
const PAST = 0x69717b;
const OFF = 0x3a4250;
const EV = 0xab90ff;
const TASK = 0xd6c9ff;
const EVC = [0xab90ff, 0xd6c9ff, 0x8c70ff, 0xc4b2ff, 0x9e85ff]; // event colours by index
const AMBER = 0xffb44a;
const RED = 0xff5a6a;
const DAYS = ["П", "В", "С", "Ч", "П", "С", "Н"];

// Colours that change at night: hours, minutes/now, aod-digits, today pill.
const DAY_PAL = [0xffffff, 0x5cffd6, 0x62a8d6, 0x3a3a9a];
const NIGHT_PAL = [0xffebd6, 0xffae88, 0x805d4a, 0x5c3629];

class AuroraView extends WatchUi.WatchFace {
    private var _sleep as Boolean = false;
    private var _min as Number = -1;
    private var _night as Boolean = false;
    private var _cc as Weather.CurrentConditions? = null;
    private var _hf as Array<Weather.HourlyForecast>? = null;
    private var _df as Array<Weather.DailyForecast>? = null;
    private var _ues as UesData = new UesData();
    private var _dim as Boolean = false; // UES drawings dimmed: phone away or data hours old
    private var _outSpan as Array<Float> = []; // [a0, a1, a0, a1, ...] clock degrees of outage bands, kept clear of precip dots
    private var _cell as Number = 0; // widest digit of the awake font, so digits never jump
    private var _scell as Number = 0; // same for the always-on font
    private var _big as Graphics.FontType = Graphics.FONT_NUMBER_THAI_HOT;
    private var _mid as Graphics.FontType = Graphics.FONT_LARGE;
    private var _card as Graphics.FontType = Graphics.FONT_SMALL;
    private var _small as Graphics.FontType = Graphics.FONT_XTINY;
    private var _small2 as Graphics.FontType = Graphics.FONT_XTINY;
    private var _tiny as Graphics.FontType = Graphics.FONT_XTINY;
    private var _sleepFont as Graphics.FontType = Graphics.FONT_LARGE;
    private var _sleepTask as Graphics.FontType = Graphics.FONT_SMALL;

    function initialize() {
        WatchFace.initialize();
    }

    function onLayout(dc as Dc) as Void {
        _big = WatchUi.loadResource(Rez.Fonts.TimeAwake) as Graphics.FontType;
        _sleepFont = WatchUi.loadResource(Rez.Fonts.TimeAod) as Graphics.FontType;
        _mid = font(30);
        _card = font(24);
        _small = font(22);
        _small2 = font(21);
        _tiny = font(19);
        _sleepTask = font(25);
        for (var i = 0; i < 10; i++) {
            _cell = Math.max(_cell, dc.getTextWidthInPixels(i.toString(), _big));
            _scell = Math.max(_scell, dc.getTextWidthInPixels(i.toString(), _sleepFont));
        }
    }

    // getVectorFont returns null for an unknown face: fall back to a built-in font.
    private function font(size as Number) as Graphics.FontType {
        var f = Graphics.getVectorFont({:face => [FACE, "RobotoRegular"], :size => size});
        return f != null ? f : Graphics.FONT_MEDIUM;
    }

    function onEnterSleep() as Void {
        _sleep = true;
        WatchUi.requestUpdate();
    }

    function onExitSleep() as Void {
        _sleep = false;
        WatchUi.requestUpdate();
    }

    function onUpdate(dc as Dc) as Void {
        var t = System.getClockTime();
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        if (_sleep) {
            drawSleep(dc, t);
            return;
        }
        if (t.min != _min) { // weather and night state change slowly: once a minute is enough
            _min = t.min;
            _cc = Weather.getCurrentConditions();
            _hf = Weather.getHourlyForecast();
            _df = Weather.getDailyForecast();
            _night = isNight(t);
            _ues.refresh(); // the background writes every 5 min, so a minute is fresh enough
        }
        var cx = dc.getWidth() / 2;
        if (dc has :setAntiAlias) {
            dc.setAntiAlias(true);
        }
        _outSpan = [];
        try { // a malformed reply must never take the whole face down
            drawUes(dc, cx, t);
        } catch (e) {
        }
        drawPrecip(dc, cx);
        drawNowMarker(dc, cx, t);
        drawWeather(dc, cx);
        drawMetrics(dc, cx);
        drawTime(dc, cx, t);
        drawHabits(dc, cx);
        drawWeek(dc, cx);
        drawBattery(dc, cx);
        // seconds dot: onUpdate runs every second only in high-power mode; sits on the very edge (r = screen radius - dot size)
        var pal = _night ? NIGHT_PAL : DAY_PAL;
        var sp = pos(cx, cx - 4, t.sec * 6);
        dc.setColor(pal[1], Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(sp[0], sp[1], 3.2);
    }

    // Point on a circle around the screen centre, angle in degrees clockwise from 12 o'clock.
    private function pos(c as Number, r as Numeric, deg as Float or Number) as Array<Number> {
        var a = Math.toRadians(deg);
        return [c + Math.round(r * Math.sin(a)).toNumber(), c - Math.round(r * Math.cos(a)).toNumber()];
    }

    // Text with its baseline (not its top) at y.
    private function txt(dc as Dc, x as Number, base as Number, f as Graphics.FontType, s as String, just as Number) as Void {
        dc.drawText(x, base - Graphics.getFontAscent(f), f, s, just);
    }

    // Scale a 24-bit RGB colour by num/den.
    private function scaleCol(c as Number, num as Number, den as Number) as Number {
        return ((((c >> 16) & 0xff) * num / den) << 16) | ((((c >> 8) & 0xff) * num / den) << 8) | ((c & 0xff) * num / den);
    }

    // Colour darkened to 40 % when the UES drawings are dimmed.
    private function dimmed(c as Number) as Number {
        return _dim ? scaleCol(c, 2, 5) : c;
    }

    private function num(v as Object?) as Number {
        return v instanceof Number ? v : 0;
    }

    // Arc on the screen centre, clock degrees clockwise from 12; nothing when it rounds to under a degree.
    private function arc(dc as Dc, cx as Number, r as Numeric, a0 as Float or Number, a1 as Float or Number) as Void {
        arcAt(dc, cx, cx, r, a0, a1);
    }

    private function arcAt(dc as Dc, x as Number, y as Number, r as Numeric, a0 as Float or Number, a1 as Float or Number) as Void {
        var s = Math.round(90 - a0 - 360 * Math.floor((90 - a0) / 360)).toNumber() % 360;
        var e = Math.round(90 - a1 - 360 * Math.floor((90 - a1) / 360)).toNumber() % 360;
        if (s != e) { // equal start and end would draw a full circle
            dc.drawArc(x, y, r, Graphics.ARC_CLOCKWISE, s, e);
        }
    }

    private function inOutage(a as Float or Number) as Boolean {
        for (var i = 0; i + 1 < _outSpan.size(); i += 2) {
            var x = a - _outSpan[i];
            x -= 360 * Math.floor(x / 360);
            if (x <= _outSpan[i + 1] - _outSpan[i] + 2 || x >= 358) { return true; }
        }
        return false;
    }

    private function hm(ts as Number) as String {
        var i = Gregorian.info(new Time.Moment(ts), Time.FORMAT_SHORT);
        return i.hour.format("%02d") + ":" + i.min.format("%02d");
    }

    private function fit(dc as Dc, s as String, f as Graphics.FontType, w as Number) as String {
        var n = s.length();
        if (dc.getTextWidthInPixels(s, f) <= w) { return s; }
        while (n > 1 && dc.getTextWidthInPixels(s.substring(0, n) + "…", f) > w) { n--; }
        return s.substring(0, n) + "…";
    }

    // Usable horizontal chord width at y inside a circle of radius r centred at cx.
    private function chord(y as Number, cx as Number, r as Number) as Number {
        var dy = y - cx;
        if (dy * dy >= r * r) { return 0; }
        return (2 * Math.sqrt(r * r - dy * dy)).toNumber();
    }

    // Word-wrap s into at most 2 lines fitting w1 and w2; ellipsize the 2nd line only if needed.
    private function wrapTwo(dc as Dc, s as String, f as Graphics.FontType, w1 as Number, w2 as Number) as Array<String> {
        if (dc.getTextWidthInPixels(s, f) <= w1) { return [s]; }
        var n = s.length();
        var brk = -1;
        for (var i = 1; i <= n; i++) {
            if (i < n && !s.substring(i, i + 1).equals(" ")) { continue; }
            if (dc.getTextWidthInPixels(s.substring(0, i), f) <= w1) {
                brk = i;
            } else {
                break;
            }
        }
        var l1 = "";
        var rest = "";
        if (brk > 0) {
            l1 = s.substring(0, brk);
            var start = brk;
            while (start < n && s.substring(start, start + 1).equals(" ")) { start++; }
            rest = start < n ? s.substring(start, n) : "";
        } else {
            var k = n;
            while (k > 1 && dc.getTextWidthInPixels(s.substring(0, k), f) > w1) { k--; }
            l1 = s.substring(0, k);
            rest = s.substring(k, n);
        }
        if (rest.length() == 0) { return [l1]; }
        return [l1, fit(dc, rest, f, w2)];
    }

    // Everything fed by UES: host arcs, outage, event/task ring, top row, cards.
    private function drawUes(dc as Dc, cx as Number, t as System.ClockTime) as Void {
        var d = _ues.data;
        if (d == null) { return; } // never fetched: draw no UES part at all
        _dim = _ues.state == UES_PHONE || _ues.age > 60;
        var now = Time.now().value();
        var dn = ((t.hour % 12) + t.min / 60.0) * 30;
        drawOutage(dc, cx, d, now, dn);
        drawRing(dc, cx, d, now, dn);
        drawHosts(dc, cx, d);
        drawTop(dc, cx, d);
        drawCards(dc, cx, d, now);
    }

    // Outage bands along r=214 with "HH:MM–HH:MM" radial text inside, solid bright while the outage is on; "outage" is flat [s1, e1, s2, e2, ...].
    private function drawOutage(dc as Dc, cx as Number, d as Dictionary, now as Number, dn as Float) as Void {
        var o = d["outage"];
        for (var i = 0; o instanceof Array && i + 1 < o.size() && i < 8; i += 2) {
            drawOutageBand(dc, cx, o[i] as Number, o[i + 1] as Number, now, dn);
        }
    }

    private function drawOutageBand(dc as Dc, cx as Number, os as Number, oe as Number, now as Number, dn as Float) as Void {
        var end = now + 42840; // 11.9 h
        if (oe <= now || os >= end) { return; }
        var cs = os < now ? now : os;
        var ce = oe > end ? end : oe;
        var a0 = dn + (cs - now) / 120.0;
        var a1 = dn + (ce - now) / 120.0;
        _outSpan.addAll([a0, a1]);
        dc.setPenWidth(18);
        var active = os <= now; // the servers are down with the grid, so data is stale exactly then: never dim this one
        dc.setColor(active ? 0xff9500 : dimmed(0x3d2a0c), Graphics.COLOR_TRANSPARENT);
        arc(dc, cx, 214, a0, a1);
        dc.setPenWidth(1);
        var lab = hm(os) + "–" + hm(oe);
        var need = (dc.getTextWidthInPixels(lab, _tiny) + 8) / 214.0 * 57.3;
        if (a1 - a0 >= need && (_tiny instanceof Graphics.VectorFont)) {
            var mid = (a0 + a1) / 2.0;
            var m = mid - 360 * Math.floor(mid / 360);
            dc.setColor(active ? 0x1a0e00 : dimmed(AMBER), Graphics.COLOR_TRANSPARENT);
            dc.drawRadialText(cx, cx, _tiny, lab, Graphics.TEXT_JUSTIFY_CENTER, 90 - mid, 214,
                m > 90 && m < 270 ? Graphics.RADIAL_TEXT_DIRECTION_COUNTER_CLOCKWISE : Graphics.RADIAL_TEXT_DIRECTION_CLOCKWISE);
        }
    }

    // Calendar events and timed tasks at r=197 (pen 9); untimed tasks queued at r=184 after now.
    private function drawRing(dc as Dc, cx as Number, d as Dictionary, now as Number, dn as Float) as Void {
        var end = now + 42840; // 11.9 h
        var ev = d["events"];
        for (var i = 0; ev instanceof Array && i < ev.size() && i < 24; i++) {
            var e = ev[i] as Array;
            var es = e[0] as Number;
            var ee = e[1] as Number;
            if (ee > now - 1800 && es < end) {
                var cs = es < now - 1800 ? now - 1800 : es;
                var ce = ee > end ? end : ee;
                var a0 = dn + (cs - now) / 120.0;
                var a1 = dn + (ce - now) / 120.0;
                var col = ee < now ? scaleCol(EVC[i % 5], 1, 3) : EVC[i % 5];
                dc.setPenWidth(9);
                dc.setColor(dimmed(col), Graphics.COLOR_TRANSPARENT);
                arc(dc, cx, 197, a0, a1);
            }
        }
        var tasks = d["tasks"];
        var untIdx = 0;
        for (var i = 0; tasks instanceof Array && i < tasks.size() && i < 32; i++) {
            var tk = tasks[i];
            if (!(tk instanceof Array) || tk.size() < 3) { continue; }
            var ts = tk[0];
            var te = tk[1];
            var done = (tk[2] instanceof Number) && (tk[2] as Number) != 0;
            if (ts instanceof Number) {
                var s0 = ts as Number;
                var e0 = te instanceof Number ? (te as Number) : s0 + 720; // default 12 min
                if (e0 > now - 1800 && s0 < end) {
                    var cs = s0 < now - 1800 ? now - 1800 : s0;
                    var ce = e0 > end ? end : e0;
                    var a0 = dn + (cs - now) / 120.0;
                    var a1 = dn + (ce - now) / 120.0;
                    var col = e0 < now ? scaleCol(TASK, 1, 3) : TASK;
                    dc.setPenWidth(9);
                    dc.setColor(dimmed(col), Graphics.COLOR_TRANSPARENT);
                    arc(dc, cx, 197, a0, a1);
                    if (done) {
                        dc.setPenWidth(5);
                        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
                        arc(dc, cx, 197, a0, a1);
                    }
                }
            } else {
                var ua = dn + (0.30 + untIdx * 0.22) * 30.0;
                var up = pos(cx, 184, ua);
                if (done) {
                    dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
                    dc.fillCircle(up[0], up[1], 3.6);
                    dc.setPenWidth(2);
                    dc.setColor(dimmed(TASK), Graphics.COLOR_TRANSPARENT);
                    dc.drawCircle(up[0], up[1], 3.6);
                } else {
                    dc.setColor(dimmed(TASK), Graphics.COLOR_TRANSPARENT);
                    dc.fillCircle(up[0], up[1], 4);
                }
                untIdx++;
            }
        }
        dc.setPenWidth(1);
    }

    // Mint radial tick across the ring at current time.
    private function drawNowMarker(dc as Dc, cx as Number, t as System.ClockTime) as Void {
        var pal = _night ? NIGHT_PAL : DAY_PAL;
        var deg = ((t.hour % 12) + t.min / 60.0) * 30;
        var p1 = pos(cx, 186, deg);
        var p2 = pos(cx, 209, deg);
        dc.setPenWidth(4);
        dc.setColor(pal[1], Graphics.COLOR_TRANSPARENT);
        dc.drawLine(p1[0], p1[1], p2[0], p2[1]);
        dc.setPenWidth(1);
    }

    // 12 slots at k*30 degrees on the outer edge (r=225): dark slot background, one segment per group member.
    private function drawHosts(dc as Dc, cx as Number, d as Dictionary) as Void {
        var gs = d["groups"];
        var hs = d["hosts"];
        for (var k = 0; k < 12; k++) {
            dc.setPenWidth(5);
            dc.setColor(dimmed(0x1e262e), Graphics.COLOR_TRANSPARENT);
            var a0 = k * 30 - 11;
            if (gs instanceof Array) {
                if (k >= gs.size()) { break; }
                arc(dc, cx, 225, a0, a0 + 22);
                drawGroup(dc, cx, cx, k, gs[k], false);
            } else {
                if (!(hs instanceof Array) || k >= hs.size()) { break; }
                var h = hs[k] as Array;
                var st = h[1] as String;
                arc(dc, cx, 225, a0, a0 + 22);
                var up = st.equals("up");
                if (up || st.equals("down")) {
                    dc.setPenWidth(up ? 5 : 7);
                    dc.setColor(dimmed(up ? 0x56626e : RED), Graphics.COLOR_TRANSPARENT);
                    arc(dc, cx, 225, a0, a0 + 22 * (h[2] as Numeric) / 100.0);
                }
            }
        }
        dc.setPenWidth(1);
    }

    // One slot ["name", [member states], optional "down"] as equal segments; states 1 up, 0 down, 2 off on purpose (left dark), 3 unknown.
    private function drawGroup(dc as Dc, x as Number, y as Number, k as Number, g as Object, aod as Boolean) as Void {
        if (!(g instanceof Array) || g.size() < 2) { return; }
        var ms = g[1];
        if (!(ms instanceof Array) || ms.size() == 0) { return; }
        var n = ms.size();
        var gap = Math.min(1.2, 5.0 / n);
        var seg = (22 - gap * (n - 1)) / n;
        var down = false;
        for (var i = 0; i < n; i++) {
            var st = ms[i];
            if (st == 0) { down = true; }
            if (aod ? st != 0 : (st != 0 && st != 1 && st != 3)) { continue; }
            var a0 = k * 30 - 11 + i * (seg + gap);
            dc.setPenWidth(st == 0 && !aod ? 7 : 5);
            dc.setColor(aod ? 0xa03844 : dimmed(st == 0 ? RED : (st == 1 ? 0x56626e : 0x2c333b)), Graphics.COLOR_TRANSPARENT);
            arcAt(dc, x, y, 225, a0, a0 + seg);
        }
        if (down && (_tiny instanceof Graphics.VectorFont)) {
            var lab = g.size() > 2 && g[2] instanceof String ? (g[2] as String) : (g[0] instanceof String ? (g[0] as String) : "");
            if (lab.length() > 0) {
                var mid = k * 30;
                var ccw = mid > 90 && mid < 270;
                var shift = !aod && inOutage(mid);
                var r = (shift ? 199 : 215) - (ccw ? 0 : 13);
                if (!aod) {
                    var br = shift ? 193 : 209;
                    var half = (dc.getTextWidthInPixels(lab, _tiny) + 6) / br.toFloat() * 28.65;
                    if (!shift) {
                        _outSpan.addAll([mid - half, mid + half]);
                    } else {
                        dc.setPenWidth(14);
                        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
                        arcAt(dc, x, y, br, mid - half, mid + half);
                        dc.setPenWidth(1);
                    }
                }
                dc.setColor(aod ? 0xa03844 : dimmed(RED), Graphics.COLOR_TRANSPARENT);
                dc.drawRadialText(x, y, _tiny, lab, Graphics.TEXT_JUSTIFY_CENTER, 90 - mid, r,
                    ccw ? Graphics.RADIAL_TEXT_DIRECTION_COUNTER_CLOCKWISE : Graphics.RADIAL_TEXT_DIRECTION_CLOCKWISE);
            }
        }
    }

    // Top row: counters (alerts, inbox, owner), or a red pill when UES is down, or a crossed phone.
    private function drawTop(dc as Dc, cx as Number, d as Dictionary) as Void {
        var ty = 66;
        var age = Math.min(_ues.age, 999) + "хв";
        if (_ues.state == UES_STALE) {
            var uw = dc.getTextWidthInPixels("UES", _small2);
            var aw = dc.getTextWidthInPixels(age, _small2);
            var w = 9 + uw + 6 + 10 + 6 + aw + 9;
            var x = cx - w / 2;
            dc.setColor(RED, Graphics.COLOR_TRANSPARENT);
            dc.fillRoundedRectangle(x, ty - 21, w, 28, 13);
            dc.setColor(0x1a0004, Graphics.COLOR_TRANSPARENT);
            txt(dc, x + 9, ty - 1, _small2, "UES", Graphics.TEXT_JUSTIFY_LEFT);
            var xx = x + 9 + uw + 6;
            dc.setPenWidth(3);
            dc.drawLine(xx, ty - 12, xx + 9, ty - 3);
            dc.drawLine(xx, ty - 3, xx + 9, ty - 12);
            dc.setPenWidth(1);
            txt(dc, xx + 16, ty - 1, _small2, age, Graphics.TEXT_JUSTIFY_LEFT);
            return;
        }
        if (_ues.state == UES_PHONE) {
            var x = cx - (24 + dc.getTextWidthInPixels(age, _small2)) / 2 + 5;
            dc.setColor(LAB, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(2);
            dc.drawRoundedRectangle(x - 5, ty - 16, 10, 17, 2);
            dc.setColor(RED, Graphics.COLOR_TRANSPARENT);
            dc.drawLine(x - 8, ty + 2, x + 8, ty - 16);
            dc.setPenWidth(1);
            dc.setColor(LAB, Graphics.COLOR_TRANSPARENT);
            txt(dc, x + 14, ty - 1, _small2, age, Graphics.TEXT_JUSTIFY_LEFT);
            return;
        }
        var v = [num(d["alerts"]), num(d["inbox"]), num(d["owner"])];
        var col = [AMBER, v[1] >= 10 ? 0xbfe9ff : LAB, LAB];
        var w = [0, 0, 0];
        var total = -16;
        for (var i = 0; i < 3; i++) {
            w[i] = i == 2 && v[2] == 0 ? 0 : (i == 0 && v[0] == 0 ? 18 : 22 + dc.getTextWidthInPixels(v[i].toString(), _small));
            total += w[i] > 0 ? w[i] + 16 : 0;
        }
        var x = cx - total / 2;
        for (var i = 0; i < 3; i++) {
            if (w[i] == 0) { continue; }
            var ix = x + 9;
            var iy = ty - 7;
            dc.setColor(col[i], Graphics.COLOR_TRANSPARENT);
            if (i == 0 && v[0] == 0) { // all clear
                dc.setPenWidth(3);
                dc.setColor(0x5cffd6, Graphics.COLOR_TRANSPARENT);
                dc.drawLine(ix - 7, iy, ix - 2, iy + 5);
                dc.drawLine(ix - 2, iy + 5, ix + 8, iy - 6);
                dc.setPenWidth(1);
            } else if (i == 0) {
                dc.fillPolygon([[ix, iy - 8], [ix + 8, iy + 7], [ix - 8, iy + 7]] as Array<[Numeric, Numeric]>);
                dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(ix - 1, iy - 3, 2, 5);
                dc.fillRectangle(ix - 1, iy + 3, 2, 2);
            } else if (i == 1) { // inbox tray
                dc.setPenWidth(2);
                var pts = [[-8, -7], [8, -7], [10, 2], [10, 8], [-10, 8], [-10, 2], [-3, 2], [-2, 5], [2, 5], [3, 2], [10, 2]];
                for (var k = 0; k < pts.size() - 1; k++) {
                    dc.drawLine(ix + pts[k][0], iy + pts[k][1], ix + pts[k + 1][0], iy + pts[k + 1][1]);
                }
                dc.setPenWidth(1);
            } else { // person
                dc.fillCircle(ix, iy - 4, 4);
                dc.fillPolygon([[ix - 8, iy + 8], [ix - 6, iy + 3], [ix - 2, iy + 1], [ix + 2, iy + 1], [ix + 6, iy + 3], [ix + 8, iy + 8]] as Array<[Numeric, Numeric]>);
            }
            if (!(i == 0 && v[0] == 0)) {
                dc.setColor(col[i], Graphics.COLOR_TRANSPARENT);
                txt(dc, x + 22, ty, _small, v[i].toString(), Graphics.TEXT_JUSTIFY_LEFT);
            }
            x += w[i] + 16;
        }
    }

    // Two stacked lines: card 1 baseline 289, card 2 baseline 317; bar at x=83, text at x=95.
    private function drawCards(dc as Dc, cx as Number, d as Dictionary, now as Number) as Void {
        var ev = (d["events"] instanceof Array ? d["events"] : []) as Array<Array>;
        var a = -1;
        var b = -1;
        for (var i = 0; i < ev.size(); i++) {
            if (ev[i][1] > now) {
                if (a < 0) { a = i; } else if (b < 0) { b = i; }
            }
        }
        var f = d["focus"];
        var nx = d["next"];
        var second = b;
        var maxW = 276; // x=95..371
        if (f instanceof Dictionary && f["t"] instanceof String) {
            cardLine(dc, 289, EV, f["t"] as String, 0xffffff, maxW);
            if (a >= 0 && ev[a][0] > now) { second = a; }
        } else if (nx instanceof Dictionary && nx["t"] instanceof String) {
            cardLine(dc, 289, 0x7c5cff, nx["t"] as String, 0xffffff, maxW);
            if (a >= 0 && ev[a][0] > now) { second = a; }
        } else if (a >= 0) {
            cardLine(dc, 289, EVC[a % 5], ev[a][2] as String, 0xffffff, maxW);
        }
        if (second >= 0) {
            cardLine(dc, 317, EVC[second % 5], ev[second][2] as String, LAB, maxW);
        }
    }

    private function cardLine(dc as Dc, base as Number, barCol as Number, name as String, txtCol as Number, maxW as Number) as Void {
        dc.setColor(dimmed(barCol), Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(83, base - 19, 4, 22, 2);
        dc.setColor(dimmed(txtCol), Graphics.COLOR_TRANSPARENT);
        txt(dc, 95, base, _card, fit(dc, name, _card, maxW), Graphics.TEXT_JUSTIFY_LEFT);
    }

    private function isNight(t as System.ClockTime) as Boolean {
        var loc = _cc != null ? (_cc as Weather.CurrentConditions).observationLocationPosition : null;
        if (loc != null) {
            var now = Time.now();
            var set = Weather.getSunset(loc, now);
            var rise = Weather.getSunrise(loc, now);
            if (set != null && rise != null) {
                return now.greaterThan(set) || now.lessThan(rise);
            }
        }
        return t.hour >= 17 || t.hour < 7; // no location yet
    }

    // Precipitation dots along r=214 (only when chance >= 50 %, skipped inside outage span).
    private function drawPrecip(dc as Dc, cx as Number) as Void {
        var hf = _hf;
        if (hf == null) { return; }
        for (var i = 0; i < hf.size() && i < 12; i++) {
            var p = hf[i].precipitationChance;
            var ft = hf[i].forecastTime;
            if (p == null || ft == null || p < 50) { continue; }
            var h = Gregorian.info(ft, Time.FORMAT_SHORT).hour;
            var a = ((h % 12) + 0.5) * 30;
            if (inOutage(a)) { continue; }
            var temp = hf[i].temperature;
            dc.setColor(temp != null && temp <= 0 ? 0xeef6ff : 0x58b8ff, Graphics.COLOR_TRANSPARENT);
            var d = pos(cx, 214, a);
            dc.fillCircle(d[0], d[1], 2.4 + p * 0.03);
        }
    }

    // Precipitation chance (0..100) of forecast slot i (0 = now).
    private function precip(i as Number) as Number {
        var cc = _cc;
        var p = i == 0 ? (cc != null ? cc.precipitationChance : null) : (_hf as Array<Weather.HourlyForecast>)[i - 1].precipitationChance;
        return p != null ? p : 0;
    }

    // Weather line (baseline 104): icon, temp now, "min / max", optional precip hint ("15:00" + icon).
    private function drawWeather(dc as Dc, cx as Number) as Void {
        var cc = _cc;
        if (cc == null || cc.temperature == null) { return; }
        var temp = cc.temperature as Numeric;
        var ts = deg(temp);
        var tw = dc.getTextWidthInPixels(ts, _mid);
        var rng = degNoSym(cc.lowTemperature) + " / " + deg(cc.highTemperature);
        var rw = dc.getTextWidthInPixels(rng, _small2);

        // First hour in next 12h with precipitationChance >= 50
        var hintTime = null as String?;
        var hintSnow = false;
        var hf = _hf;
        if (hf != null) {
            for (var i = 0; i < hf.size() && i < 12; i++) {
                var p = hf[i].precipitationChance;
                var ft = hf[i].forecastTime;
                if (p != null && ft != null && p >= 50) {
                    var hi = Gregorian.info(ft, Time.FORMAT_SHORT);
                    hintTime = hi.hour.format("%02d") + ":00";
                    var ht = hf[i].temperature;
                    hintSnow = ht != null && ht <= 0;
                    break;
                }
            }
        }
        var hw = hintTime != null ? 14 + dc.getTextWidthInPixels(hintTime, _tiny) : 0;
        var total = 26 + 8 + tw + 10 + rw + (hw > 0 ? 10 + hw : 0);
        var x = cx - total / 2;

        drawIcon(dc, x + 13, 95, temp);
        x += 34;
        dc.setColor(0xffffff, Graphics.COLOR_TRANSPARENT);
        txt(dc, x, 104, _mid, ts, Graphics.TEXT_JUSTIFY_LEFT);
        x += tw + 10;
        dc.setColor(LAB, Graphics.COLOR_TRANSPARENT);
        txt(dc, x, 102, _small2, rng, Graphics.TEXT_JUSTIFY_LEFT);
        if (hintTime != null) {
            x += rw + 10;
            dc.setColor(hintSnow ? 0xeef6ff : 0x58b8ff, Graphics.COLOR_TRANSPARENT);
            if (hintSnow) {
                // tiny 6-ray snowflake centred at (x+5, 95)
                dc.setPenWidth(1);
                dc.drawLine(x + 5, 90, x + 5, 100);
                dc.drawLine(x + 1, 92, x + 9, 98);
                dc.drawLine(x + 1, 98, x + 9, 92);
            } else {
                // tiny raindrop at (x+5, 95)
                dc.fillCircle(x + 5, 97, 3);
                dc.fillPolygon([[x + 5, 90], [x + 2, 96], [x + 8, 96]] as Array<[Numeric, Numeric]>);
            }
            txt(dc, x + 14, 102, _tiny, hintTime, Graphics.TEXT_JUSTIFY_LEFT);
        }
    }

    // Whole degrees, "--" when unknown (weather values may arrive as floats).
    private function deg(v as Numeric?) as String {
        return v != null ? Math.round(v).toNumber() + "°" : "--";
    }

    private function degNoSym(v as Numeric?) as String {
        return v != null ? Math.round(v).toNumber().toString() : "--";
    }

    // Sun when it stays dry (< 20 %) and above freezing for the next 12 h, else a cloud.
    private function drawIcon(dc as Dc, x as Number, y as Number, temp as Numeric) as Void {
        var dry = temp > 0 && _hf != null;
        for (var i = 1; dry && i < 13 && i <= (_hf as Array<Weather.HourlyForecast>).size(); i++) {
            dry = precip(i) < 20;
        }
        if (dry) {
            dc.setColor(0xffc940, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(x, y, 8);
            dc.setPenWidth(2);
            for (var a = 0; a < 360; a += 45) {
                var p = pos(0, 10, a);
                var q = pos(0, 14, a);
                dc.drawLine(x + p[0], y + p[1], x + q[0], y + q[1]);
            }
            dc.setPenWidth(1);
        } else {
            dc.setColor(0xc8d2dc, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(x - 6, y + 3, 6);
            dc.fillCircle(x + 2, y - 3, 8);
            dc.fillCircle(x + 9, y + 3, 6);
            dc.fillRectangle(x - 6, y + 3, 15, 6);
        }
    }

    private function bodyBattery() as Number? {
        if (!(SensorHistory has :getBodyBatteryHistory)) { return null; }
        var s = SensorHistory.getBodyBatteryHistory({:period => 1, :order => SensorHistory.ORDER_NEWEST_FIRST}).next();
        return s != null && s.data != null ? (s.data as Float).toNumber() : null;
    }

    private function heartRate() as Number? {
        var hr = Activity.getActivityInfo().currentHeartRate;
        if (hr == null && SensorHistory has :getHeartRateHistory) {
            var s = SensorHistory.getHeartRateHistory({:period => 1, :order => SensorHistory.ORDER_NEWEST_FIRST}).next();
            hr = s != null ? s.data as Number? : null;
        }
        return hr;
    }

    // 4212 -> "4 212"
    private function steps() as String {
        var s = ActivityMonitor.getInfo().steps;
        if (s == null) { return "--"; }
        return s >= 1000 ? (s / 1000) + " " + (s % 1000 + 1000).toString().substring(1, 4) : s.toString();
    }

    // Habit dots filled (0..5), -1 when there is nothing to show.
    private function habits() as Number {
        var d = _ues.data;
        var h = d != null ? d["habits"] : null;
        if (!(h instanceof Array) || h.size() < 2 || !(h[1] instanceof Number) || h[1] <= 0) { return -1; }
        return Math.round(5.0 * (h[0] as Number) / (h[1] as Number)).toNumber();
    }

    // Metrics row (baseline 136): body battery, heart rate, steps.
    private function drawMetrics(dc as Dc, cx as Number) as Void {
        var bb = bodyBattery();
        var hr = heartRate();
        var vals = [bb != null ? bb.toString() : "--", hr != null ? hr.toString() : "--", steps()];
        var gap = 22;
        var w = new [3] as Array<Number>;
        var total = 2 * gap;
        for (var i = 0; i < 3; i++) {
            w[i] = 20 + dc.getTextWidthInPixels(vals[i], _small);
            total += w[i];
        }
        var x = cx - total / 2;
        for (var i = 0; i < 3; i++) {
            dc.setColor(LAB, Graphics.COLOR_TRANSPARENT);
            drawMetricIcon(dc, i, x + 7, 128);
            dc.setColor(LAB, Graphics.COLOR_TRANSPARENT);
            txt(dc, x + 20, 136, _small, vals[i], Graphics.TEXT_JUSTIFY_LEFT);
            x += w[i] + gap;
        }
    }

    // Small 14 px icons centred at (x, y): bolt, heart, footprint.
    private function drawMetricIcon(dc as Dc, kind as Number, x as Number, y as Number) as Void {
        if (kind == 0) {
            dc.fillPolygon([[x + 2, y - 8], [x - 6, y + 2], [x - 1, y + 2], [x - 3, y + 8], [x + 6, y - 3], [x + 1, y - 3]] as Array<[Numeric, Numeric]>);
        } else if (kind == 1) {
            dc.fillCircle(x - 3, y - 3, 4);
            dc.fillCircle(x + 3, y - 3, 4);
            dc.fillPolygon([[x - 7, y - 1], [x + 7, y - 1], [x, y + 7]] as Array<[Numeric, Numeric]>);
        } else {
            dc.fillEllipse(x - 3, y - 2, 3, 5);
            dc.fillEllipse(x + 3, y + 3, 3, 5);
        }
    }

    // Awake time: Martian Mono bitmap digits, 4 cells + 30 px gap, centred at y=203.
    private function drawTime(dc as Dc, cx as Number, t as System.ClockTime) as Void {
        var pal = _night ? NIGHT_PAL : DAY_PAL;
        var h = hour12(t.hour);
        var s = h.format("%02d") + t.min.format("%02d");
        var gap = 15;
        for (var i = 0; i < 4; i++) {
            var x = cx + (i < 2 ? -gap - _cell * (1.5 - i) : gap + _cell * (i - 2 + 0.5));
            dc.setColor(pal[i < 2 ? 0 : 1], Graphics.COLOR_TRANSPARENT);
            dc.drawText(x.toNumber(), 203, _big, s.substring(i, i + 1), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }
    }

    // 5 habit dots in the gap between hours and minutes (replaces colon).
    private function drawHabits(dc as Dc, cx as Number) as Void {
        var hab = habits();
        if (hab < 0) { return; }
        for (var i = 0; i < 5; i++) {
            dc.setColor(i < hab ? dimmed(EV) : dimmed(OFF), Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(cx, 203 - 34 + i * 17, 4);
        }
    }

    // Week strip (variant A): 7 days Mon-first, load underline, daily high temp, precip dot.
    private function drawWeek(dc as Dc, cx as Number) as Void {
        var pal = _night ? NIGHT_PAL : DAY_PAL;
        var info = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        var today = (info.day_of_week + 5) % 7; // Monday first
        var wk = _ues.data != null ? (_ues.data as Dictionary)["week"] : null;
        var df = _df;
        for (var i = 0; i < 7; i++) {
            var x = cx + (i - 3) * 36;
            if (i == today) {
                dc.setColor(pal[3], Graphics.COLOR_TRANSPARENT);
                dc.fillRoundedRectangle(x - 16, 326, 32, 27, 7);
                dc.setColor(0xffffff, Graphics.COLOR_TRANSPARENT);
                txt(dc, x, 347, _small, info.day.toString(), Graphics.TEXT_JUSTIFY_CENTER);
            } else {
                dc.setColor(i < today ? PAST : LAB, Graphics.COLOR_TRANSPARENT);
                txt(dc, x, 347, _small2, DAYS[i], Graphics.TEXT_JUSTIFY_CENTER);
            }
            if (wk instanceof Array && i < wk.size() && (wk[i] instanceof Number || wk[i] instanceof Float)) {
                var wd = (24 * Math.min((wk[i] as Numeric) / 6.0, 1.0)).toNumber();
                if (wd > 0) {
                    dc.setColor(dimmed(i < today ? 0x564880 : EV), Graphics.COLOR_TRANSPARENT);
                    dc.fillRoundedRectangle(x - wd / 2, 356, wd, 3, 1);
                }
            }
            if (df != null && i >= today) {
                var di = i - today;
                if (di < df.size()) {
                    var hi = df[di].highTemperature;
                    if (hi != null) {
                        dc.setColor(hi <= 0 ? COLD : WARM, Graphics.COLOR_TRANSPARENT);
                        txt(dc, x, 380, _tiny, deg(hi), Graphics.TEXT_JUSTIFY_CENTER);
                    }
                    var pc = df[di].precipitationChance;
                    if (pc != null && pc >= 30) {
                        dc.setColor(hi != null && hi <= 0 ? 0xeef6ff : 0x58b8ff, Graphics.COLOR_TRANSPARENT);
                        dc.fillCircle(x + 15, 330, 2.0 + pc * 0.03);
                    }
                }
            }
        }
    }

    private function drawBattery(dc as Dc, cx as Number) as Void {
        var pct = System.getSystemStats().battery;
        dc.setColor(pct < 20 ? RED : LAB, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(cx - 14, 398, 26, 13, 3);
        dc.fillRectangle(cx + 13, 402, 2, 5);
        dc.fillRectangle(cx - 12, 400, ((pct / 100.0) * 22).toNumber(), 9);
    }

    // Always-on: hollow Martian Mono digits, habits column, down-host arcs, two 2-line tasks, low battery dot.
    private function drawSleep(dc as Dc, t as System.ClockTime) as Void {
        var cx = dc.getWidth() / 2;
        var dx = ((t.min % 5) - 2) * 3;
        var dy = ((t.min % 3) - 1) * 3;
        _ues.refresh(); // storage read only, once a minute in sleep
        var d = _ues.data;
        if (dc has :setAntiAlias) {
            dc.setAntiAlias(true);
        }
        if (d != null) {
            var gs = d["groups"];
            var hs = d["hosts"];
            dc.setPenWidth(5);
            dc.setColor(0xa03844, Graphics.COLOR_TRANSPARENT);
            for (var k = 0; k < 12; k++) {
                if (gs instanceof Array) {
                    if (k < gs.size()) { drawGroup(dc, cx + dx, cx + dy, k, gs[k], true); }
                } else if (hs instanceof Array && k < hs.size() && (hs[k] as Array)[1].equals("down")) {
                    arcAt(dc, cx + dx, cx + dy, 225, k * 30 - 11, k * 30 + 11);
                }
            }
            dc.setPenWidth(1);
        }
        // Hollow outline Martian Mono digits centred at y=228+dy, 34 px gap
        var s = hour12(t.hour).format("%02d") + t.min.format("%02d");
        var gap = 17;
        dc.setColor(0x62a8d6, Graphics.COLOR_TRANSPARENT);
        for (var i = 0; i < 4; i++) {
            var x = cx + dx + (i < 2 ? -gap - _scell * (1.5 - i) : gap + _scell * (i - 2 + 0.5));
            dc.drawText(x.toNumber(), 228 + dy, _sleepFont, s.substring(i, i + 1), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }
        // Low battery dot
        if (System.getSystemStats().battery < 20) {
            dc.setColor(0xff4d5e, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(cx + dx, 408 + dy, 4.5);
        }
        if (d == null) { return; }
        // Habits column between hours and minutes
        var hab = habits();
        for (var k = 0; hab >= 0 && k < 5; k++) {
            dc.setColor(k < hab ? 0x7d68d8 : OFF, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(cx + dx, 196 + dy + k * 16, 3.6);
        }
        // Two tasks: above time (baselines 88, 117) and below time (baselines 332, 361)
        var f = d["focus"];
        var nx = d["next"];
        var nx2 = d["next2"];
        var hasFocus = f instanceof Dictionary && f["t"] instanceof String;
        var topTask = hasFocus ? (f as Dictionary)["t"] : (nx instanceof Dictionary ? nx["t"] : null);
        var botTask = hasFocus ? (nx instanceof Dictionary ? nx["t"] : null) : (nx2 instanceof Dictionary ? nx2["t"] : null);
        var pad = 2 * (dx < 0 ? -dx : dx);
        dc.setColor(0xaab7c3, Graphics.COLOR_TRANSPARENT);
        if (topTask instanceof String) {
            var y1 = 88 + dy;
            var y2 = 117 + dy;
            var lines = wrapTwo(dc, topTask, _sleepTask, chord(y1, cx, 206) - pad, chord(y2, cx, 206) - pad);
            txt(dc, cx + dx, y1, _sleepTask, lines[0], Graphics.TEXT_JUSTIFY_CENTER);
            if (lines.size() > 1) {
                txt(dc, cx + dx, y2, _sleepTask, lines[1], Graphics.TEXT_JUSTIFY_CENTER);
            }
        }
        if (botTask instanceof String) {
            var y1 = 332 + dy;
            var y2 = 361 + dy;
            var lines = wrapTwo(dc, botTask, _sleepTask, chord(y1, cx, 206) - pad, chord(y2, cx, 206) - pad);
            txt(dc, cx + dx, y1, _sleepTask, lines[0], Graphics.TEXT_JUSTIFY_CENTER);
            if (lines.size() > 1) {
                txt(dc, cx + dx, y2, _sleepTask, lines[1], Graphics.TEXT_JUSTIFY_CENTER);
            }
        }
    }

    // Hour in the user's 12/24 h setting.
    private function hour12(h as Number) as Number {
        return System.getDeviceSettings().is24Hour ? h : (h % 12 == 0 ? 12 : h % 12);
    }
}
