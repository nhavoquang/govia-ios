# GoVia Watch Streaming & LiteOS Constraints (Quick Reference)

See full details in `FitNav/docs/liteos-streaming-architecture.md` when working across both repos.

## Key Invariants for `govia-ios`
1. **WearEngine Watch -> Phone Nil-Fingerprint Quirk (`GoViaWearBridge.m`)**:
   - Real Watch Fit 4 firmware sends `ack`/`started`/`reroute` with `srcFingerPrint = nil` in `WESP2PData`, which `WESReceiverCallbackModel` silently drops when registered with a non-nil fingerprint. `GoViaWearBridge.m` hooks `WESP2PMessageCoreManager -handSendWithDeviceIdentify:p2pData:` for `com.nhavo.govia` so watch confirmations and reroute requests always arrive.
2. **Live Phone -> Watch Streaming (`NavModel` + `startLiveBeacon` + `WatchKeepAlive` + `HuaweiWatchLink.sendLive`)**:
   - Huawei Lite Wearable (`LiteOS-M`) has only **64 KB JerryScript heap**, **4 hardware timers**, and a retained-mode `UICanvas` (`drawCmdList_`) with no `clearRect`.
   - As soon as `sendToWatch()` delivers the route, `startLiveBeacon()` + `WatchKeepAlive` (`kCLLocationAccuracyBestForNavigation`, `distanceFilter = 4 m`) stream:
     - **`pos` (~0.8–1.2 s, ~95 B)**: `{"t":"pos","id":N,"ll":[lat,lon],"v":kmh,"h":deg,"a":acc}` via `watchLink.sendLive(...)` (even while standing still indoors, immediately clearing watch `Searching for GPS...`).
     - **`vp` (every >= 120 m moved, <= 850 B)**: `{"t":"vp","id":N,"r":"<roads-z>","w":"<water-z>"}` clipped to ~320 m around the rider, replacing `nav.roads` / `nav.water` in-place on the watch.
3. **Ultra-Compact Initial Payload (`WatchPacker.slimMessages`)**:
   - Caps simplified `route` to `<= 180` vertices on long 10–100 km trips and sends only ~220 road points + ~80 water points near the start (~5–8 packets total, `< 1.5 s`), preventing JerryScript `JSON.stringify` OOM on long routes.
4. **WearEngine BLE Channel Discipline (`HuaweiWatchLink`)**:
   - Never run `ping`, `registerReceiver`, and `send` concurrently on `serviceId=52`.
   - `sendLive(_:)` never pings or blocks route transfers; if `isBusy` or `liveBusy` is true, it drops the transient `pos` packet cleanly.
