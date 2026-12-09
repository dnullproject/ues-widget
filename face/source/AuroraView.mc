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
const COLD = 0x9fd8ff;
const GREY = 0xaab4be;
const BEZEL_R = 188; // radii match the mockup; only x/y positions shift by its 23 px margin
const EVC = [0x9a7cff, 0xc9b8ff, 0x7c5cff, 0xb9a4ff, 0x8f74ff]; // event colours by index
const AMBER = 0xffb44a;
const RED = 0xff5a6a;
const OFS = [[-2, 0], [2, 0], [0, -2], [0, 2], [-2, -2], [2, -2], [-2, 2], [2, 2]]; // always-on outline offsets
const DAYS = ["пн", "вт", "ср", "чт", "пт", "сб", "нд"];

// Colours that change at night: hours, minutes, colon, today pill.
const DAY_PAL = [0xeaf6ff, 0x4ff0c8, 0x3b6680, 0x2a2a66];
const NIGHT_PAL = [0xffe6cc, 0xff9a6a, 0x6a4a3a, 0x4a2a20];

class AuroraView extends WatchUi.WatchFace {
    private var _sleep as Boolean = false;
    private var _min as Number = -1;
    private var _night as Boolean = false;
    private var _cc as Weather.CurrentConditions? = null;
    private var _hf as Array<Weather.HourlyForecast>? = null;
    private var _ues as UesData = new UesData();
    private var _dim as Boolean = false; // UES drawings dimmed: phone away or data hours old
    private var _labs as Array<Array<Float> > = []; // ring label spans (clock degrees), kept clear of precipitation dots
    private var _card as Graphics.FontType = Graphics.FONT_SMALL;
    private var _scell as Number = 0; // same for the always-on font
    private var _cell as Number = 0; // widest digit of the big font, so digits never jump
    private var _big as Graphics.FontType = Graphics.FONT_NUMBER_THAI_HOT;
    private var _mid as Graphics.FontType = Graphics.FONT_LARGE;
    private var _small as Graphics.FontType = Graphics.FONT_XTINY;
    private var _small2 as Graphics.FontType = Graphics.FONT_XTINY;
    private var _sleepFont as Graphics.FontType = Graphics.FONT_LARGE;
    private var _sleepTask as Graphics.FontType = Graphics.FONT_SMALL;

    function initialize() {
        WatchFace.initialize();
    }

    function onLayout(dc as Dc) as Void {
        _big = font(164);
        _mid = font(45);
        _card = font(26);
        _small = font(25);
        _small2 = font(23);
        _sleepFont = font(190);
        _sleepTask = font(26);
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
            _night = isNight(t);
            _ues.refresh(); // the background writes every 5 min, so a minute is fresh enough
        }
        var cx = dc.getWidth() / 2;
        if (dc has :setAntiAlias) {
            dc.setAntiAlias(true);
        }
        drawBezel(dc, t);
        drawChart(dc);
        drawWeather(dc, cx);
        drawMetrics(dc, cx);
        drawTime(dc, cx, t);
        drawWeek(dc, cx);
        drawBattery(dc, cx);
        _labs = [];
        try { // a malformed reply must never take the whole face down
            drawUes(dc, cx, t);
        } catch (e) {
        }
        drawPrecip(dc, cx);
        // seconds dot: onUpdate runs every second only in high-power mode
        // not drawn under the top counters (seconds 53..7)
        if (t.sec > 7 && t.sec < 53) {
            var p = pos(cx, BEZEL_R, t.sec * 6);
            dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(p[0], p[1], 7);
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(p[0], p[1], 5);
        }
    }

    // Point on a circle around the screen centre, angle in degrees clockwise from 12 o'clock.
    private function pos(c as Number, r as Number, deg as Float or Number) as Array<Number> {
        var a = Math.toRadians(deg);
        return [c + Math.round(r * Math.sin(a)).toNumber(), c - Math.round(r * Math.cos(a)).toNumber()];
    }

    // Text with its baseline (not its top) at y.
    private function txt(dc as Dc, x as Number, base as Number, f as Graphics.FontType, s as String, just as Number) as Void {
        dc.drawText(x, base - Graphics.getFontAscent(f), f, s, just);
    }

    // Colour darkened to 40 % when the UES drawings are dimmed.
    private function dimmed(c as Number) as Number {
        return _dim ? (((c >> 16) & 0xff) * 2 / 5) << 16 | (((c >> 8) & 0xff) * 2 / 5) << 8 | ((c & 0xff) * 2 / 5) : c;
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

    private function inLabel(a as Float or Number) as Boolean {
        for (var i = 0; i < _labs.size(); i++) {
            var x = a - _labs[i][0];
            x -= 360 * Math.floor(x / 360);
            if (x <= _labs[i][1] - _labs[i][0] + 3 || x >= 357) { return true; }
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

    // Everything fed by UES: event ring, host arcs, top row, cards. Habits and the week underline sit in drawMetrics / drawWeek.
    private function drawUes(dc as Dc, cx as Number, t as System.ClockTime) as Void {
        var d = _ues.data;
        if (d == null) { return; } // never fetched: draw no UES part at all
        _dim = _ues.state == UES_PHONE || _ues.age > 60;
        var now = Time.now().value();
        drawRing(dc, cx, d, now, ((t.hour % 12) + t.min / 60.0) * 30);
        drawHosts(dc, cx, d);
        drawTop(dc, cx, d);
        drawCards(dc, cx, d, now);
    }

    // Events (and the outage) of the next 12 h as arcs on the bezel; overlapping ones share two thin lanes. The server sends them sorted by start.
    private function drawRing(dc as Dc, cx as Number, d as Dictionary, now as Number, dn as Float) as Void {
        var its = [] as Array<Array>; // [start, end, colour, outage, event start/end for the label]
        var ev = d["events"];
        var end = now + 42840; // 11.9 h
        for (var i = 0; ev instanceof Array && i < ev.size() && i < 24; i++) {
            var e = ev[i] as Array;
            if (e[1] > now && e[0] < end) {
                its.add([e[0] < now ? now : e[0], e[1] > end ? end : e[1], EVC[i % 5], false, e]);
            }
        }
        var o = d["outage"];
        if (o instanceof Array && o[1] > now && o[0] < end) {
            var k = 0;
            while (k < its.size() && its[k][0] <= o[0]) { k++; }
            its = its.slice(0, k).add([o[0] < now ? now : o[0], o[1] > end ? end : o[1], AMBER, true, o]).addAll(its.slice(k, null));
        }
        var laneEnd = [-1, -1];
        var last = -1000.0;
        var n = its.size();
        for (var i = 0; i < n; i++) {
            var it = its[i];
            var ov = false;
            for (var j = 0; j < n; j++) {
                ov = ov || (j != i && its[j][0] < it[1] && it[0] < its[j][1]);
            }
            var lane = laneEnd[0] <= it[0] ? 0 : 1;
            laneEnd[lane] = it[1];
            var a0 = dn + (it[0] - now) / 120.0;
            var a1 = dn + (it[1] - now) / 120.0;
            var gap = a1 - a0 > 4 ? 0.8 : 0.0;
            var r = ov ? (lane == 0 ? 191.5 : 184.5) : 188;
            dc.setPenWidth(ov ? 5 : 12);
            dc.setColor(dimmed(it[2] as Number), Graphics.COLOR_TRANSPARENT);
            if (it[3] as Boolean) { // outage: amber dashes alternating with dark gaps
                for (var a = a0 + gap; a < a1 - gap; a += 7) {
                    arc(dc, cx, r, a, Math.min(a + 4, a1 - gap));
                }
            } else {
                arc(dc, cx, r, a0 + gap, a1 - gap);
            }
            // start-time label outside the ring; skipped when it would run into the previous one
            var src = it[4] as Array;
            var lab = hm(src[0] as Number);
            if (it[3] as Boolean) {
                lab += " · " + Math.round(((src[1] as Number) - (src[0] as Number)) / 3600.0).toNumber() + " год";
            }
            var l0 = Math.max(a0, dn + 3); // keep clear of the "now" triangle
            var need = (dc.getTextWidthInPixels(lab, _small2) + 8) / 209.0 * 57.3;
            if (l0 < last || !(_small2 instanceof Graphics.VectorFont)) { continue; }
            last = l0 + need;
            _labs.add([l0, l0 + need]);
            var mid = l0 + need / 2;
            var m = mid - 360 * Math.floor(mid / 360);
            dc.setColor(dimmed(it[3] as Boolean ? AMBER : it[2] as Number), Graphics.COLOR_TRANSPARENT);
            dc.drawRadialText(cx, cx, _small2, lab, Graphics.TEXT_JUSTIFY_CENTER, 90 - mid, 209,
                m > 90 && m < 270 ? Graphics.RADIAL_TEXT_DIRECTION_COUNTER_CLOCKWISE : Graphics.RADIAL_TEXT_DIRECTION_CLOCKWISE);
        }
    }

    // 12 slots at k*30 degrees on the outer edge: dark slot background, one segment per group member
    // (0.5.0 "groups"); old servers send "hosts" (uptime share) instead.
    private function drawHosts(dc as Dc, cx as Number, d as Dictionary) as Void {
        var gs = d["groups"];
        var hs = d["hosts"];
        for (var k = 0; k < 12; k++) {
            dc.setPenWidth(5);
            dc.setColor(dimmed(0x1c2329), Graphics.COLOR_TRANSPARENT);
            var a0 = k * 30 - 11;
            if (gs instanceof Array) {
                if (k >= gs.size()) { break; }
                arc(dc, cx, 223, a0, a0 + 22);
                drawGroup(dc, cx, cx, k, gs[k], false);
            } else {
                if (!(hs instanceof Array) || k >= hs.size()) { break; }
                var h = hs[k] as Array;
                var st = h[1] as String;
                arc(dc, cx, 223, a0, a0 + 22);
                var up = st.equals("up");
                if (up || st.equals("down")) {
                    dc.setPenWidth(up ? 5 : 7);
                    dc.setColor(dimmed(up ? 0x38414a : RED), Graphics.COLOR_TRANSPARENT);
                    arc(dc, cx, 223, a0, a0 + 22 * (h[2] as Numeric) / 100.0);
                }
            }
        }
        dc.setPenWidth(1);
    }

    // One slot ["name", [member states]] as equal segments; states 1 up, 0 down, 2 off on purpose (left dark), 3 unknown.
    // aod: only the down members, dim red, centred on (x, y) so the burn-in shift applies.
    private function drawGroup(dc as Dc, x as Number, y as Number, k as Number, g as Object, aod as Boolean) as Void {
        var ms = g instanceof Array && g.size() > 1 ? g[1] : null;
        if (!(ms instanceof Array) || ms.size() == 0) { return; }
        var n = ms.size();
        var gap = Math.min(1.2, 5.0 / n); // shortcut: arcs round to whole degrees, so 15+ members per slot blur into one
        var seg = (22 - gap * (n - 1)) / n;
        for (var i = 0; i < n; i++) {
            var st = ms[i];
            if (aod ? st != 0 : (st != 0 && st != 1 && st != 3)) { continue; }
            var a0 = k * 30 - 11 + i * (seg + gap);
            dc.setPenWidth(st == 0 && !aod ? 7 : 5);
            dc.setColor(aod ? 0x80303a : dimmed(st == 0 ? RED : (st == 1 ? 0x38414a : 0x22282e)), Graphics.COLOR_TRANSPARENT);
            arcAt(dc, x, y, 223, a0, a0 + seg);
        }
    }

    // Top row: counters (alerts, inbox, owner), or a red pill when UES is down, or a crossed phone.
    private function drawTop(dc as Dc, cx as Number, d as Dictionary) as Void {
        var ty = 69;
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
            dc.setPenWidth(3); // the cross glyph is not in the font
            dc.drawLine(xx, ty - 12, xx + 9, ty - 3);
            dc.drawLine(xx, ty - 3, xx + 9, ty - 12);
            dc.setPenWidth(1);
            txt(dc, xx + 16, ty - 1, _small2, age, Graphics.TEXT_JUSTIFY_LEFT);
            return;
        }
        if (_ues.state == UES_PHONE) {
            var x = cx - (24 + dc.getTextWidthInPixels(age, _small2)) / 2 + 5;
            dc.setColor(0x8d8d93, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(2);
            dc.drawRoundedRectangle(x - 5, ty - 16, 10, 17, 2);
            dc.setColor(RED, Graphics.COLOR_TRANSPARENT);
            dc.drawLine(x - 8, ty + 2, x + 8, ty - 16);
            dc.setPenWidth(1);
            dc.setColor(0x8d8d93, Graphics.COLOR_TRANSPARENT);
            txt(dc, x + 14, ty - 1, _small2, age, Graphics.TEXT_JUSTIFY_LEFT);
            return;
        }
        var v = [num(d["alerts"]), num(d["inbox"]), num(d["owner"])];
        var col = [AMBER, v[1] >= 10 ? 0xbfe9ff : 0x7d8893, 0xaab4be];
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
                dc.setColor(0x4ff0c8, Graphics.COLOR_TRANSPARENT);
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

    // Two cards: focus (name + progress) or the current/next event, then the next event.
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
        if (f instanceof Dictionary) {
            card(dc, cx - 144, 0x9a7cff, f["t"] as String, f["p"] as Numeric, false);
            if (a >= 0 && ev[a][0] > now) { second = a; }
        } else if (nx instanceof Dictionary && nx["t"] instanceof String) { // next task of today's plan
            card(dc, cx - 144, 0x7c5cff, nx["t"] as String, null, true);
            if (a >= 0 && ev[a][0] > now) { second = a; }
        } else if (a >= 0) {
            card(dc, cx - 144, EVC[a % 5], ev[a][2] as String, null, false);
        }
        if (second >= 0) {
            card(dc, cx + 4, EVC[second % 5], ev[second][2] as String, null, false);
        }
    }

    private function card(dc as Dc, x as Number, c as Number, name as String, p as Numeric?, arrow as Boolean) as Void {
        dc.setColor(dimmed(0x11161c), Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(x, 283, 140, 46, 10);
        dc.setColor(dimmed(c), Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(x, 289, 4, 34, 2);
        dc.setColor(dimmed(0xffffff), Graphics.COLOR_TRANSPARENT);
        var tx = x + 10;
        if (arrow) { // drawn "→": the font may lack the glyph
            dc.setPenWidth(2);
            dc.drawLine(x + 10, 306, x + 20, 306);
            dc.setPenWidth(1);
            dc.fillPolygon([[x + 18, 300], [x + 25, 306], [x + 18, 312]] as Array<[Numeric, Numeric]>);
            tx = x + 31;
        }
        txt(dc, tx, 313, _card, fit(dc, name, _card, 134 - (tx - x)), Graphics.TEXT_JUSTIFY_LEFT);
        if (p != null) {
            dc.setColor(dimmed(0x1d2a33), Graphics.COLOR_TRANSPARENT);
            dc.fillRoundedRectangle(x + 10, 319, 120, 5, 2);
            dc.setColor(dimmed(c), Graphics.COLOR_TRANSPARENT);
            dc.fillRoundedRectangle(x + 10, 319, Math.max(5, 120 * Math.min(p, 1.0)), 5, 2);
        }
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

    private function drawBezel(dc as Dc, t as System.ClockTime) as Void {
        var cx = dc.getWidth() / 2;
        dc.setColor(0x3a434c, Graphics.COLOR_TRANSPARENT);
        for (var h = 0; h < 12; h++) {
            var p = pos(cx, BEZEL_R, h * 30);
            dc.fillCircle(p[0], p[1], 2);
        }
        // small "now" triangle just outside the ring, tip pointing inward
        var deg = ((t.hour % 12) + t.min / 60.0) * 30;
        var tip = pos(cx, 198, deg);
        var l = pos(cx, 209, deg - 2.5);
        var r = pos(cx, 209, deg + 2.5);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon([tip, l, r] as Array<[Numeric, Numeric]>);
    }

    // Precipitation dots between the hour positions, one per forecast hour (snow colour at <= 0 degrees).
    private function drawPrecip(dc as Dc, cx as Number) as Void {
        var hf = _hf;
        if (hf == null) { return; }
        for (var i = 0; i < hf.size() && i < 12; i++) {
            var p = hf[i].precipitationChance;
            var ft = hf[i].forecastTime;
            if (p == null || ft == null || p < 10) { continue; }
            var h = Gregorian.info(ft, Time.FORMAT_SHORT).hour;
            var a = ((h % 12) + 0.5) * 30;
            if (inLabel(a)) { continue; }
            var temp = hf[i].temperature;
            dc.setColor(temp != null && temp <= 0 ? 0xe6f2ff : 0x7fd6ff, Graphics.COLOR_TRANSPARENT);
            var d = pos(cx, 214, a);
            dc.fillCircle(d[0], d[1], 2.5 + p * 0.05);
        }
    }

    // Temperatures now .. +12 h (13 values), null if the forecast is missing or incomplete.
    private function temps() as Array<Number>? {
        var cc = _cc;
        var hf = _hf;
        if (cc == null || hf == null || cc.temperature == null || hf.size() < 12) { return null; }
        var v = [cc.temperature] as Array<Number>;
        for (var i = 0; i < 12; i++) {
            var tt = hf[i].temperature;
            v.add(tt != null ? tt : v[i]);
        }
        return v;
    }

    // Precipitation chance (0..100) of forecast slot i (0 = now).
    private function precip(i as Number) as Number {
        var cc = _cc;
        var p = i == 0 ? (cc != null ? cc.precipitationChance : null) : (_hf as Array<Weather.HourlyForecast>)[i - 1].precipitationChance;
        return p != null ? p : 0;
    }

    private function drawChart(dc as Dc) as Void {
        var v = temps();
        if (v == null) { return; }
        var lo = v[0];
        var hi = v[0];
        for (var i = 1; i < 13; i++) {
            lo = Math.min(lo, v[i]);
            hi = Math.max(hi, v[i]);
        }
        var top = 125; // band y 125..149: below the weather text, above the metrics row
        var bot = 149;
        var span = Math.max(hi - lo, 4);
        var xs = new [13] as Array<Number>;
        var ys = new [13] as Array<Number>;
        for (var i = 0; i < 13; i++) {
            xs[i] = 63 + i * 328 / 12;
            ys[i] = bot - (v[i] - lo) * (bot - top) / span;
        }
        for (var i = 0; i < 12; i++) {
            var wet = Math.max(precip(i), precip(i + 1)) >= 40;
            dc.setColor(wet ? 0x1f5a80 : 0x6b5a42, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(wet ? 4 : 2);
            dc.drawLine(xs[i], ys[i], xs[i + 1], ys[i + 1]);
        }
        dc.setPenWidth(1);
    }

    private function drawWeather(dc as Dc, cx as Number) as Void {
        var cc = _cc;
        if (cc == null || cc.temperature == null) { return; }
        var temp = cc.temperature as Numeric;
        var ts = deg(temp);
        var tw = dc.getTextWidthInPixels(ts, _mid);
        var hs = deg(cc.highTemperature);
        var ls = deg(cc.lowTemperature);
        var hw = Math.max(dc.getTextWidthInPixels(hs, _small2), dc.getTextWidthInPixels(ls, _small2));
        var x = cx - (36 + 8 + tw + 10 + 12 + hw) / 2; // centred group: icon, temperature, high/low
        drawIcon(dc, x + 18, 105, temp);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        txt(dc, x + 44, 119, _mid, ts, Graphics.TEXT_JUSTIFY_LEFT);
        var hx = x + 54 + tw;
        dc.setColor(WARM, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon([[hx, 103], [hx + 9, 103], [hx + 4, 94]] as Array<[Numeric, Numeric]>); // the arrow glyphs are not in the font
        txt(dc, hx + 12, 103, _small2, hs, Graphics.TEXT_JUSTIFY_LEFT);
        dc.setColor(COLD, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon([[hx, 117], [hx + 9, 117], [hx + 4, 126]] as Array<[Numeric, Numeric]>);
        txt(dc, hx + 12, 126, _small2, ls, Graphics.TEXT_JUSTIFY_LEFT);
    }

    // Whole degrees, "--" when unknown (weather values may arrive as floats).
    private function deg(v as Numeric?) as String {
        return v != null ? Math.round(v).toNumber() + "°" : "--";
    }

    // Sun when it stays dry (< 20 %) and above freezing for the next 12 h, else a cloud.
    private function drawIcon(dc as Dc, x as Number, y as Number, temp as Numeric) as Void {
        var dry = temp > 0 && _hf != null;
        for (var i = 1; dry && i < 13; i++) {
            dry = precip(i) < 20;
        }
        if (dry) {
            dc.setColor(0xffc940, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(x, y, 9);
            dc.setPenWidth(3);
            for (var a = 0; a < 360; a += 45) {
                var p = pos(0, 12, a);
                var q = pos(0, 17, a);
                dc.drawLine(x + p[0], y + p[1], x + q[0], y + q[1]);
            }
            dc.setPenWidth(1);
        } else {
            dc.setColor(0xc8d2dc, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(x - 8, y + 3, 8);
            dc.fillCircle(x + 2, y - 4, 10);
            dc.fillCircle(x + 11, y + 4, 7);
            dc.fillRectangle(x - 8, y + 3, 19, 8);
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

    // Today's plan [done, total], null when absent or empty.
    private function plan() as Array<Number>? {
        var d = _ues.data;
        var p = d != null ? d["plan"] : null;
        if (!(p instanceof Array) || p.size() < 2 || !(p[0] instanceof Number) || !(p[1] instanceof Number) || p[1] <= 0) { return null; }
        return [p[0], p[1]] as Array<Number>;
    }

    // One row: body battery, heart rate, steps, habit dots, plan counter; 18 px between items.
    private function drawMetrics(dc as Dc, cx as Number) as Void {
        var bb = bodyBattery();
        var hr = heartRate();
        var pl = plan();
        var vals = [bb != null ? bb.toString() : "--", hr != null ? hr.toString() : "--", steps(), pl != null ? pl[0] + "/" + pl[1] : ""];
        var hab = habits();
        var gap = 14;
        var w = new [4] as Array<Number>;
        var total = 2 * gap;
        for (var i = 0; i < 3; i++) {
            w[i] = 20 + dc.getTextWidthInPixels(vals[i], _small);
            total += w[i];
        }
        if (hab >= 0) { total += gap + 44; } // five dots
        if (pl != null) {
            w[3] = 20 + dc.getTextWidthInPixels(vals[3], _small);
            total += gap + w[3];
        }
        var x = cx - total / 2;
        for (var i = 0; i < 3; i++) {
            dc.setColor(GREY, Graphics.COLOR_TRANSPARENT);
            drawMetricIcon(dc, i, x + 7, 157);
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            txt(dc, x + 20, 165, _small, vals[i], Graphics.TEXT_JUSTIFY_LEFT);
            x += w[i] + gap;
        }
        for (var k = 0; hab >= 0 && k < 5; k++) {
            dc.setColor(k < hab ? dimmed(0x9a7cff) : dimmed(0x2a2f38), Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(x + 4 + k * 10, 158, 3.6);
        }
        if (hab >= 0) { x += 44 + gap; }
        if (pl != null) {
            dc.setColor(dimmed(GREY), Graphics.COLOR_TRANSPARENT); // check-box icon
            dc.setPenWidth(2);
            dc.drawRoundedRectangle(x, 150, 14, 14, 3);
            dc.drawLine(x + 3, 157, x + 6, 160);
            dc.drawLine(x + 6, 160, x + 11, 153);
            dc.setPenWidth(1);
            dc.setColor(dimmed(Graphics.COLOR_WHITE), Graphics.COLOR_TRANSPARENT);
            txt(dc, x + 20, 165, _small, vals[3], Graphics.TEXT_JUSTIFY_LEFT);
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

    private function drawTime(dc as Dc, cx as Number, t as System.ClockTime) as Void {
        var pal = _night ? NIGHT_PAL : DAY_PAL;
        var h = hour12(t.hour);
        var s = h.format("%02d") + t.min.format("%02d");
        var gap = 12;
        for (var i = 0; i < 4; i++) {
            var x = cx + (i < 2 ? -gap - _cell * (1.5 - i) : gap + _cell * (i - 2 + 0.5));
            dc.setColor(pal[i < 2 ? 0 : 1], Graphics.COLOR_TRANSPARENT);
            txt(dc, x.toNumber(), 277, _big, s.substring(i, i + 1), Graphics.TEXT_JUSTIFY_CENTER);
        }
    }

    private function drawWeek(dc as Dc, cx as Number) as Void {
        var pal = _night ? NIGHT_PAL : DAY_PAL;
        var info = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        var today = (info.day_of_week + 5) % 7; // Monday first
        for (var i = 0; i < 7; i++) {
            var x = cx + (i - 3) * 32;
            if (i == today) {
                dc.setColor(pal[3], Graphics.COLOR_TRANSPARENT);
                dc.fillRoundedRectangle(x - 15, 339, 30, 28, 7);
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                txt(dc, x, 361, _small, info.day.toString(), Graphics.TEXT_JUSTIFY_CENTER);
            } else {
                dc.setColor(i < today ? 0x4a5058 : 0xb8c2cc, Graphics.COLOR_TRANSPARENT);
                txt(dc, x, 361, _small2, DAYS[i], Graphics.TEXT_JUSTIFY_CENTER);
            }
            var wk = _ues.data != null ? (_ues.data as Dictionary)["week"] : null; // hours of load per day, Monday first
            if (wk instanceof Array && i < wk.size() && (wk[i] instanceof Number || wk[i] instanceof Float)) {
                var wd = (24 * Math.min((wk[i] as Numeric) / 6.0, 1.0)).toNumber();
                dc.setColor(dimmed(i < today ? 0x4d4080 : 0x9a7cff), Graphics.COLOR_TRANSPARENT);
                dc.fillRoundedRectangle(x - wd / 2, 370, wd, 4, 1);
            }
        }
    }

    private function drawBattery(dc as Dc, cx as Number) as Void {
        var pct = System.getSystemStats().battery;
        dc.setColor(pct < 20 ? 0xff5a6a : GREY, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(cx - 14, 383, 26, 13, 3);
        dc.fillRectangle(cx + 13, 387, 2, 5);
        dc.fillRectangle(cx - 12, 385, ((pct / 100.0) * 22).toNumber(), 9);
    }

    // Always-on: outlined time, down-host arcs, habit dots and one task line, all dim and from the cached data only.
    // Shifted a little every minute against burn-in. Few lit pixels: outlines, no fills bigger than the habit dots.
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
            dc.setColor(0x80303a, Graphics.COLOR_TRANSPARENT);
            for (var k = 0; k < 12; k++) {
                if (gs instanceof Array) {
                    if (k < gs.size()) { drawGroup(dc, cx + dx, cx + dy, k, gs[k], true); }
                } else if (hs instanceof Array && k < hs.size() && (hs[k] as Array)[1].equals("down")) {
                    arcAt(dc, cx + dx, cx + dy, 223, k * 30 - 11, k * 30 + 11);
                }
            }
        }
        // time: outline = grey text at 8 offsets, then black text over it
        var base = 276 + dy;
        var s = hour12(t.hour).format("%02d") + t.min.format("%02d");
        var gap = 14;
        for (var pass = 0; pass < 2; pass++) {
            for (var i = 0; i < 4; i++) {
                var x = cx + dx + (i < 2 ? -gap - _scell * (1.5 - i) : gap + _scell * (i - 2 + 0.5));
                var ch = s.substring(i, i + 1);
                if (pass == 0) {
                    dc.setColor(0x6b7a86, Graphics.COLOR_TRANSPARENT);
                    for (var o = 0; o < 8; o++) {
                        txt(dc, x.toNumber() + OFS[o][0], base + OFS[o][1], _sleepFont, ch, Graphics.TEXT_JUSTIFY_CENTER);
                    }
                } else {
                    dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
                    txt(dc, x.toNumber(), base, _sleepFont, ch, Graphics.TEXT_JUSTIFY_CENTER);
                }
            }
        }
        dc.setPenWidth(2);
        dc.setColor(0x6b7a86, Graphics.COLOR_TRANSPARENT);
        dc.drawCircle(cx + dx, base - 42, 5);
        dc.drawCircle(cx + dx, base - 84, 5);
        if (d == null) { return; }
        var hab = habits();
        for (var k = 0; hab >= 0 && k < 5; k++) {
            var hx = cx + dx + (k - 2) * 20;
            if (k < hab) {
                dc.setColor(0x4a3d80, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(hx, 112 + dy, 6);
            } else {
                dc.setColor(0x6b7a86, Graphics.COLOR_TRANSPARENT);
                dc.drawCircle(hx, 112 + dy, 6);
            }
        }
        var f = d["focus"];
        var nx = d["next"];
        var task = f instanceof Dictionary ? f["t"] : (nx instanceof Dictionary ? nx["t"] : null);
        if (task instanceof String) {
            var y1 = 322 + dy;
            var y2 = 352 + dy;
            var pad = 2 * (dx < 0 ? -dx : dx);
            var w1 = chord(y1, cx, 206) - pad;
            var w2 = chord(y2, cx, 206) - pad;
            var lines = wrapTwo(dc, task, _sleepTask, w1, w2);
            dc.setColor(0x6b7a86, Graphics.COLOR_TRANSPARENT);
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
