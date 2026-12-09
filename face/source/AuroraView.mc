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
    private var _cell as Number = 0; // widest digit of the big font, so digits never jump
    private var _big as Graphics.FontType = Graphics.FONT_NUMBER_THAI_HOT;
    private var _mid as Graphics.FontType = Graphics.FONT_LARGE;
    private var _small as Graphics.FontType = Graphics.FONT_XTINY;
    private var _small2 as Graphics.FontType = Graphics.FONT_XTINY;
    private var _sleepFont as Graphics.FontType = Graphics.FONT_LARGE;

    function initialize() {
        WatchFace.initialize();
    }

    function onLayout(dc as Dc) as Void {
        _big = font(164);
        _mid = font(42);
        _small = font(22);
        _small2 = font(20);
        _sleepFont = font(100);
        for (var i = 0; i < 10; i++) {
            _cell = Math.max(_cell, dc.getTextWidthInPixels(i.toString(), _big));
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
        }
        var cx = dc.getWidth() / 2;
        drawBezel(dc, t);
        drawChart(dc);
        drawWeather(dc, cx);
        drawMetrics(dc, cx);
        drawTime(dc, cx, t);
        drawWeek(dc, cx);
        drawBattery(dc, cx);
        drawUes(dc, _ues.snapshot());
        // seconds dot: onUpdate runs every second only in high-power mode
        var p = pos(cx, BEZEL_R, t.sec * 6);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(p[0], p[1], 10);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(p[0], p[1], 7);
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

    // UES-fed elements (events ring, cards, counters, uptime arcs, habits) land here in a later alpha.
    private function drawUes(dc as Dc, d as Dictionary?) as Void {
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
        // "now" triangle on the 12-hour ring, tip pointing inward
        var deg = ((t.hour % 12) + t.min / 60.0) * 30;
        var tip = pos(cx, BEZEL_R - 10, deg);
        var l = pos(cx, BEZEL_R + 8, deg - 4.5);
        var r = pos(cx, BEZEL_R + 8, deg + 4.5);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon([tip, l, r] as Array<[Numeric, Numeric]>);
        // precipitation dots on the outer edge, one per forecast hour, at the half-hour angle
        var hf = _hf;
        if (hf == null) { return; }
        for (var i = 0; i < hf.size() && i < 12; i++) {
            var p = hf[i].precipitationChance;
            var ft = hf[i].forecastTime;
            if (p == null || ft == null || p < 10) { continue; }
            var h = Gregorian.info(ft, Time.FORMAT_SHORT).hour;
            var temp = hf[i].temperature;
            dc.setColor(temp != null && temp <= 0 ? 0xe6f2ff : 0x7fd6ff, Graphics.COLOR_TRANSPARENT);
            var d = pos(cx, 222, ((h % 12) + 0.5) * 30);
            dc.fillCircle(d[0], d[1], 1.5 + p * 0.045);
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
            dc.setColor(v[i] + v[i + 1] > 0 ? 0x2a2218 : 0x11202c, Graphics.COLOR_TRANSPARENT);
            dc.fillPolygon([[xs[i], ys[i]], [xs[i + 1], ys[i + 1]], [xs[i + 1], bot], [xs[i], bot]] as Array<[Numeric, Numeric]>);
            dc.setColor(wet ? 0x1f5a80 : 0x806c50, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(wet ? 6 : 3);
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

    private function drawMetrics(dc as Dc, cx as Number) as Void {
        var bb = bodyBattery();
        var hr = heartRate();
        var vals = [bb != null ? bb.toString() : "--", hr != null ? hr.toString() : "--", steps()];
        var w = new [3] as Array<Number>;
        var total = 2 * 22;
        for (var i = 0; i < 3; i++) {
            w[i] = 20 + dc.getTextWidthInPixels(vals[i], _small);
            total += w[i];
        }
        var x = cx - total / 2;
        for (var i = 0; i < 3; i++) {
            dc.setColor(GREY, Graphics.COLOR_TRANSPARENT);
            drawMetricIcon(dc, i, x + 7, 157);
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            txt(dc, x + 20, 165, _small, vals[i], Graphics.TEXT_JUSTIFY_LEFT);
            x += w[i] + 22;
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
        var gap = 17; // half the colon column
        for (var i = 0; i < 4; i++) {
            var x = cx + (i < 2 ? -gap - _cell * (1.5 - i) : gap + _cell * (i - 2 + 0.5));
            dc.setColor(pal[i < 2 ? 0 : 1], Graphics.COLOR_TRANSPARENT);
            txt(dc, x.toNumber(), 277, _big, s.substring(i, i + 1), Graphics.TEXT_JUSTIFY_CENTER);
        }
        dc.setColor(pal[2], Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(cx, 277 - 36, 6);
        dc.fillCircle(cx, 277 - 72, 6);
    }

    private function drawWeek(dc as Dc, cx as Number) as Void {
        var pal = _night ? NIGHT_PAL : DAY_PAL;
        var info = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        var today = (info.day_of_week + 5) % 7; // Monday first
        for (var i = 0; i < 7; i++) {
            var x = cx + (i - 3) * 30;
            if (i == today) {
                dc.setColor(pal[3], Graphics.COLOR_TRANSPARENT);
                dc.fillRoundedRectangle(x - 14, 340, 28, 26, 7);
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                txt(dc, x, 361, _small, info.day.toString(), Graphics.TEXT_JUSTIFY_CENTER);
            } else {
                dc.setColor(i < today ? 0x4a5058 : 0xb8c2cc, Graphics.COLOR_TRANSPARENT);
                txt(dc, x, 361, _small2, DAYS[i], Graphics.TEXT_JUSTIFY_CENTER);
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

    // Always-on: time only, dim, shifted a little every minute against burn-in.
    private function drawSleep(dc as Dc, t as System.ClockTime) as Void {
        var cx = dc.getWidth() / 2;
        var dx = ((t.min % 5) - 2) * 3;
        var dy = ((t.min % 3) - 1) * 3;
        dc.setColor(0x6b7a86, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx + dx, cx + dy, _sleepFont, hour12(t.hour).format("%02d") + ":" + t.min.format("%02d"), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // Hour in the user's 12/24 h setting.
    private function hour12(h as Number) as Number {
        return System.getDeviceSettings().is24Hour ? h : (h % 12 == 0 ? 12 : h % 12);
    }
}
