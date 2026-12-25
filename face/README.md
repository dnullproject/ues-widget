# Aurora watch face

Connect IQ watch face for the Garmin Fenix 8 AMOLED 47/51 mm (`fenix847mm`, 454x454, 128 KiB watch face memory limit).

## On-device data

- Time (HH:MM, fixed-width digit cells), week strip (Monday first, today = date in a pill), battery.
- Weather: current temperature, today's high/low, sun/cloud icon, 12 h temperature chart (thick blue segments where
  rain is likely), 12-hour bezel ring with hour dots, a "now" triangle and precipitation dots (snow/rain colour).
- Body Battery, heart rate, steps. `--` when a value is not available.
- Seconds dot on the bezel while the watch is awake; night palette between sunset and sunrise (17:00-07:00 when no weather
  location is known); always-on mode (0.4.0: outlined time, down-member arcs, habit dots, current/next task from cached data only, shifted every minute).

## Alpha 2: UES data

A background service (every 5 min) GETs `<baseUrl>/api/watch/face?tz=Europe/Kyiv` with the `X-API-Key` header and stores the JSON in
`Application.Storage` (`wf`, `wfAt`, `wfCode`); `UesData` turns that into a state (ok / stale-ues / phone / none). Drawn from it:
event ring with start-time labels, outages (every one in the next 12 h; the active one is solid bright amber and never dimmed, 0.7.4), host-group arcs (0.5.0: `groups`, one segment per member: up quiet, down red with a tiny radial label naming what is down, unknown barely visible, off-on-purpose dark; old `hosts` uptime arcs when the key is absent), alerts/inbox/owner counters, focus + event cards, habit dots,
week-load underline. 0.3.0 adds today's plan: a `plan` [done, total] counter in the metrics row and, when there is no focus,
a `next` task card (drawn arrow, grey-violet bar); both keys are optional. Without data (never fetched) none of it is drawn.

Sideloaded apps get no settings from the phone: `just face-prg-personal` bakes `$UES_API_KEY` (fnox) into the build.

## Build

```
export PATH=$HOME/.Garmin/ConnectIQ/Sdks/<version>/bin:$PATH
just face-prg                  # face/bin/aurora.prg (throwaway key unless $CIQ_DEVELOPER_KEY_B64 is set)
just face-shot face/bin/shot.png 20   # headless simulator screenshot
```

Sideload: copy `face/bin/aurora.prg` to `GARMIN/APPS/` on the watch, then pick "Aurora" as the watch face.
Fonts: vector face `RobotoCondensedBold` (falls back to `RobotoRegular`, then a built-in font).

## Connect IQ Store beta (no key in the build)

`just face-iq` packages `face/bin/aurora.iq`, signed with the persistent developer key (`CIQ_DEVELOPER_KEY_B64`
GitHub secret, or `~/.Garmin/keys/aurora_developer_key.der` on the agent VM). Every Store version must use that same key
and a higher `version=` in `manifest.xml`. Upload it as a beta app in the Connect IQ developer dashboard; then the UES API
key and URL are set per watch in Garmin Connect (watch face settings), so the `.iq` and GitHub releases never contain it.
