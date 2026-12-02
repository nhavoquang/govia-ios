# GoVia Watch Streaming & LiteOS Constraints (Quick Reference)

See full details in `FitNav/docs/liteos-streaming-architecture.md` when working across both repos.

## Key Invariants for `govia-ios`
1. **Live Phone -> Watch Streaming (`NavModel` + `WatchKeepAlive` + `HuaweiWatchLink.sendLive`)**:
   - Huawei Lite Wearable (`LiteOS-M`) has only **64 KB JerryScript heap**, **4 hardware timers**, and a retained-mode `UICanvas` (`drawCmdList_`) with no `clearRect`.
   - When a route is active on the watch (`watchNavigating` or right after `sendToWatch()`), `WatchKeepAlive` runs at navigation accuracy (`kCLLocationAccuracyBestForNavigation`, `distanceFilter = 4 m`) and calls `onLocation(CLLocation)`.
   - `NavModel` streams:
     - **`pos` (~1 Hz, ~100 B)**: `{"t":"pos","id":N,"ll":[lat,lon],"v":kmh,"h":deg,"a":acc}` via `watchLink.sendLive(...)` (fire-and-forget single packet, skipped if `isSending` or a previous `sendLive` is still in flight). Eliminates watch `GPS lost` indoors/urban canyons and offloads watch GNSS.
     - **`vp` (every >= 180 m moved, <= 850 B)**: `{"t":"vp","id":N,"r":"<roads-z>","w":"<water-z>"}` clipped to ~320 m around the rider (ahead-biased), replacing `nav.roads` / `nav.water` in-place on the watch so watch RAM stays tiny regardless of trip length.
2. **Initial Route Payload (`WatchPacker`)**:
   - Initial `sendToWatch()` still sends full `route` + `turns` (so the watch can navigate 100% offline if BLE drops), plus a compact initial road/water set around the start & overview (`maxRoadPoints = 600` for preview, watch `slimRoute` caps `nav` startup to `240` pts) followed by `{"t":"done","id":N}`.
3. **WearEngine BLE Channel Discipline (`HuaweiWatchLink`)**:
   - Never run `ping`, `registerReceiver`, and `send` concurrently on `serviceId=52`.
   - `sendLive(_:)` never pings or blocks route transfers; if `isBusy` or `liveBusy` is true, it drops the transient `pos` packet cleanly.
