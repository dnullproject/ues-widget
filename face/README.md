# Aurora watch face

Connect IQ watch face for the Garmin Fenix 8 AMOLED 47/51 mm (`fenix847mm`, 454x454, 128 KiB watch face memory limit).

## Alpha 1 shows (on-device data only)

- Time (HH:MM, fixed-width digit cells), week strip (Monday first, today = date in a pill), battery.
- Weather: current temperature, today's high/low, sun/cloud icon, 12 h temperature chart (thick blue segments where
  rain is likely), 12-hour bezel ring with hour dots, a "now" triangle and precipitation dots (snow/rain colour).
- Body Battery, heart rate, steps. `--` when a value is not available.
- Seconds dot on the bezel while the watch is awake; night palette between sunset and sunrise (17:00-07:00 when no weather
  location is known); minimal always-on mode (dim time only, shifted every minute).

Not in alpha 1: everything fed by UES (events ring, event cards, counters, host uptime arcs, outage, week load, habits).
`source/UesData.mc` is the stub seam; `AuroraView.drawUes` draws nothing yet.

## Build

```
export PATH=$HOME/.Garmin/ConnectIQ/Sdks/<version>/bin:$PATH
just face-prg                  # face/bin/aurora.prg (throwaway key unless $CIQ_DEVELOPER_KEY_B64 is set)
just face-shot face/bin/shot.png 20   # headless simulator screenshot
```

Sideload: copy `face/bin/aurora.prg` to `GARMIN/APPS/` on the watch, then pick "Aurora" as the watch face.
Fonts: vector face `RobotoCondensedBold` (falls back to `RobotoRegular`, then a built-in font).
