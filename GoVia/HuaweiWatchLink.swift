import Foundation

/// Identities and credentials for Huawei Wear Engine.
/// Credentials come from build settings (GitHub Actions secrets) through Info.plist,
/// so nothing secret is stored in the repository.
struct WearEngineConfig {
    static let phonePackage = "com.nhavo.govia.ios"
    /// iOS apps have no signing fingerprint; Huawei accepts any string as long as the watch's
    /// config.json supportLists uses the same one.
    static let phoneFingerprint = "GOVIA_IOS_PEER_V1"
    static let watchPackage = "com.nhavo.govia"

    var clientId: String
    var clientSecret: String
    var schemeSecret: String
    var callbackScheme: String
    var watchFingerprint: String

    static func fromBundle(_ bundle: Bundle = .main) -> WearEngineConfig {
        func value(_ key: String) -> String {
            let raw = (bundle.object(forInfoDictionaryKey: key) as? String) ?? ""
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // An unset build setting can leave the literal "$(NAME)" behind.
            return trimmed.hasPrefix("$(") ? "" : trimmed
        }
        let scheme = value("WECallbackScheme")
        return WearEngineConfig(clientId: value("WEClientId"),
                                clientSecret: value("WEClientSecret"),
                                schemeSecret: value("WESchemeSecret"),
                                callbackScheme: scheme.isEmpty ? "govia-wearengine" : scheme,
                                watchFingerprint: value("WEWatchFingerprint"))
    }

    /// Ways of writing the watch fingerprint. Huawei does not say whether it wants upper- or
    /// lower-case hex or colons, so the app tries each and remembers the one that works.
    var fingerprintVariants: [String] {
        let hex = watchFingerprint.filter { $0.isHexDigit }
        // 130 hex digits = the signing key's raw EC point (04 + X + Y). Huawei's lite-wearable fingerprint
        // is "<package>_<Base64 of that point>" (Wear Engine docs, "Obtaining a Signing Certificate
        // Fingerprint on the Wearable Device"), so the app builds it from the hex (no '/' or '=' in secrets).
        if hex.count == 130 {
            var bytes: [UInt8] = []
            var i = hex.startIndex
            while i < hex.endIndex {
                let j = hex.index(i, offsetBy: 2)
                if let b = UInt8(hex[i..<j], radix: 16) { bytes.append(b) }
                i = j
            }
            let b64 = Data(bytes).base64EncodedString()
            // The same key as a full SubjectPublicKeyInfo (what HuaSideload uses), as a second guess.
            let spki: [UInt8] = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01,
                                 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]
            let b64spki = Data(spki + bytes).base64EncodedString()
            let pkg = WearEngineConfig.watchPackage
            return [pkg + "_" + b64, pkg + "_" + b64spki, b64, b64spki]
        }
        guard hex.count == 64 else { return [watchFingerprint] }
        let upper = hex.uppercased()
        var pairs: [String] = []
        var i = upper.startIndex
        while i < upper.endIndex {
            let j = upper.index(i, offsetBy: 2)
            pairs.append(String(upper[i..<j]))
            i = j
        }
        var result: [String] = []
        for v in [upper, hex.lowercased(), pairs.joined(separator: ":")] where !result.contains(v) {
            result.append(v)
        }
        return result
    }

    /// Ways of giving the callback scheme to the Huawei sign-in: try the full "scheme://callback"
    /// first (required by current Huawei Health on the very first tap), falling back to the bare scheme.
    var schemeVariants: [String] {
        callbackScheme.contains("://") ? [callbackScheme] : [callbackScheme + "://callback", callbackScheme]
    }

    /// Names of the settings that are still empty.
    var missing: [String] {
        var names: [String] = []
        if clientId.isEmpty { names.append("Client ID") }
        if clientSecret.isEmpty { names.append("Client Secret") }
        if schemeSecret.isEmpty { names.append("Scheme Secret") }
        if watchFingerprint.isEmpty { names.append(L("fingerprint app đồng hồ", "watch app fingerprint")) }
        return names
    }
}

enum WatchLinkError: LocalizedError {
    case notReady(String)
    case sendFailed(Int)

    var errorDescription: String? {
        switch self {
        case .notReady(let reason): return reason
        case .sendFailed(let code): return L("Gửi thất bại (\(WatchStatus.describe(code))).", "Sending failed (\(WatchStatus.describe(code))).")
        }
    }
}

enum WatchStatus {
    /// Our own code: a Huawei callback did not answer in time.
    static let timeout = 9999

    /// Huawei Health no longer accepts our authorization; ask again next time.
    static func isPermissionError(_ code: Int) -> Bool {
        [7, 8, 9, 217, 219].contains(code)
    }

    static func describe(_ code: Int) -> String {
        switch code {
        case timeout: return L("đồng hồ không phản hồi (hết thời gian chờ)", "the watch did not respond (timeout)")
        case -1: return L("app chưa có Wear Engine SDK", "the app has no Wear Engine SDK")
        case 0, 207: return L("thành công", "success")
        case 3: return L("Huawei Health chưa đăng nhập", "not signed in to Huawei Health")
        case 4, 211: return L("chưa ghép đồng hồ với Huawei Health", "watch not paired in Huawei Health")
        case 7, 8, 9, 217, 219: return L("chưa cấp quyền trong Huawei Health", "permission not granted in Huawei Health")
        case 13: return L("phần mềm đồng hồ quá cũ", "watch software is too old")
        case 14: return L("Huawei Health quá cũ", "Huawei Health is too old")
        case 16: return L("đồng hồ đang mất kết nối", "the watch is disconnected")
        case 17: return L("cần tìm lại đồng hồ", "the watch needs to be found again")
        case 21: return L("Bluetooth đang tắt", "Bluetooth is off")
        case 22: return L("chưa cho phép Bluetooth", "Bluetooth not allowed")
        case 200: return L("chưa cài GoVia trên đồng hồ", "GoVia is not installed on the watch")
        case 201: return L("GoVia trên đồng hồ chưa mở", "GoVia is not open on the watch")
        case 202: return L("GoVia trên đồng hồ đang chạy", "GoVia is running on the watch")
        case 206: return L("GoVia trên đồng hồ chưa ở màn hình chính", "GoVia on the watch is not on its home screen")
        case 212: return L("chưa cài Huawei Health", "Huawei Health is not installed")
        case 216: return L("thông tin Wear Engine không khớp", "Wear Engine details do not match")
        case 218: return L("lỗi mạng", "network error")
        case 220: return L("cần mở Huawei Health", "open Huawei Health")
        default: return L("mã \(code)", "code \(code)")
        }
    }
}

/// What actually reached the watch.
struct WatchSendReport {
    /// Messages sent; the route itself is the part up to and including "end".
    var sent: Int
    var total: Int
    /// The route (start, turns, route, end) arrived; the watch can navigate.
    var routeDelivered: Bool
    /// Map-detail messages (roads, names, water) that failed after the route arrived.
    var extrasFailed: Int
}

/// Calls a bridge function once and gives up after `timeout` seconds,
/// so a Huawei callback that never fires cannot freeze the app.
@MainActor
private func bridgeCall<T>(timeout: Double, fallback: T, _ start: (@escaping (T) -> Void) -> Void) async -> T {
    await withCheckedContinuation { continuation in
        var finished = false
        let finish: (T) -> Void = { value in
            guard !finished else { return }
            finished = true
            continuation.resume(returning: value)
        }
        // Everything runs on the main queue (the bridge calls back on main), so `finished` needs no lock.
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(fallback) }
        start { value in
            if Thread.isMainThread {
                finish(value)
            } else {
                DispatchQueue.main.async { finish(value) }
            }
        }
    }
}

/// Sends route messages to the GoVia watch app through Huawei Health (Wear Engine P2P).
@MainActor
final class HuaweiWatchLink: ObservableObject, WatchLink {
    @Published private(set) var statusText = L("Chưa kết nối đồng hồ", "Watch not connected")
    @Published private(set) var watchName: String?
    @Published private(set) var availableWatches: [String] = []
    @Published private(set) var isAuthorized: Bool
    @Published private(set) var isBusy = false
    /// True once the GoVia watch app answered a ping or sent us a message.
    @Published private(set) var appReachable = false

    /// Called with each text message received from the watch (for example a reroute request).
    var onMessage: ((String) -> Void)?

    let config = WearEngineConfig.fromBundle()
    private var receiverRegistered = false
    private var receiverPending = false
    private var liveBusy = false
    private var queuedCfg: String?
    private var queuedPos: String?
    private var queuedVp: String?
    private var queuedImgChunks: [String] = []
    /// Per-frame send statistics, reported to the watch status line (temporary diagnostics).
    private var imgSentCount = 0
    private var imgTotalCount = 0
    private var imgStartedAt = Date()
    /// Pause between image messages, and a tag shown with the stats on the watch (set by the test mode).
    var imgPacingNs: UInt64 = 25_000_000
    var imgModeTag = "M0"
    /// How many image messages may be in flight at once (1 = wait for each acknowledgement).
    var imgWindow = 1
    /// Set when a group of image messages was refused but sending them one by one worked: no more groups after that.
    private var imgOneAtATime = false
    /// true when the last image frame was dropped because a message failed.
    var imgFrameFailed = false
    /// Position packets sent while an image frame was in progress (shown in the TX stat), and when the last one left.
    private var posDuringImg = 0
    private var lastPosTxAt = Date.distantPast
    private func dbgMessage(_ text: String) -> String { "{\"t\":\"dbg\",\"m\":\"\(text)\"}" }
    var hasPendingImageChunks: Bool { !queuedImgChunks.isEmpty }
    func clearPendingImageChunks() { queuedImgChunks.removeAll() }
    private static let authKey = "wearEngine.authorized.v1"
    private static let fingerprintKey = "wearEngine.fingerprintVariant.v1"
    private static let authVariantKey = "wearEngine.authVariant.v3"
    /// Which spelling of the watch fingerprint / callback scheme is in use (see WearEngineConfig).
    private var fingerprintVariant = UserDefaults.standard.integer(forKey: fingerprintKey) {
        didSet { UserDefaults.standard.set(fingerprintVariant, forKey: Self.fingerprintKey) }
    }
    /// Which way of asking Huawei Health for permission is in use: 0 = Global ulink + bare scheme,
    /// 1 = Global ulink + "scheme://callback". The old scheme jump (no ulink) never shows the
    /// permission page on current Huawei Health, so it is not used.
    private var authVariant = UserDefaults.standard.integer(forKey: authVariantKey) {
        didSet { UserDefaults.standard.set(authVariant, forKey: Self.authVariantKey) }
    }
    private var authVariantCount: Int { config.schemeVariants.count }
    /// Last lines the Wear Engine SDK logged (URL it opened, "app version low", ...), newest last.
    @Published private(set) var sdkLog: [String] = []
    private var logStarted = false
    private func startSDKLog() {
        guard !logStarted else { return }
        logStarted = true
        GoViaWearBridge.startLog { [weak self] line in
            guard let self else { return }
            let low = line.lowercased()
            // Drop noisy/sensitive BLE hex dumps, crypto tags, and auth URLs on production.
            let blocked = [
                "bledevicewritecharacteristic", "bledevicereadcharacteristic",
                "tag_hw_ble_device_mgr", "wlsv2_0protocol",
                "undecrypted", "authenticationtag", "tlvs=", "data=", "iv=",
                "secret", "token", "authcode", "://"
            ]
            if blocked.contains(where: { low.contains($0) }) { return }
            // Keep only high-signal connection / P2P / error status lines for production debugging.
            let useful = ["error", "fail", "timeout", "sendcallback", "connect", "disconnect", "ping", "version"]
            guard useful.contains(where: { low.contains($0) }) else { return }
            let short = String(line.prefix(120))
            self.sdkLog.append(short)
            if self.sdkLog.count > 14 { self.sdkLog.removeFirst(self.sdkLog.count - 14) }
        }
    }
    /// TEMPORARY diagnostics shown on the Watch screen while debugging the link.
    func diag(_ text: String) {
        sdkLog.append("[GV] " + text)
        if sdkLog.count > 14 { sdkLog.removeFirst(sdkLog.count - 14) }
    }
    private var watchFingerprint: String {
        let variants = config.fingerprintVariants
        return variants[fingerprintVariant % variants.count]
    }
    private var callbackScheme: String {
        let variants = config.schemeVariants
        return variants[authVariant % variants.count]
    }
    private var ulinkType: Int { 1 /* Global */ }
    /// Codes that can mean the watch app's fingerprint was written in a form Huawei does not match.
    private static let fingerprintCodes: Set<Int> = [206, 216]

    nonisolated var isRealDevice: Bool { true }

    init() {
        isAuthorized = UserDefaults.standard.bool(forKey: Self.authKey)
        if let saved = UserDefaults.standard.string(forKey: "govia.preferredWatchName"), !saved.isEmpty {
            GoViaWearBridge.setPreferredWatchName(saved)
        }
    }

    var canUse: Bool { GoViaWearBridge.isSDKAvailable() && config.missing.isEmpty }

    var setupProblem: String? {
        if !GoViaWearBridge.isSDKAvailable() {
            return L("Bản build này chưa có Wear Engine SDK.", "This build has no Wear Engine SDK.")
        }
        if !config.missing.isEmpty {
            return L("Chưa có thông tin Huawei: ", "Huawei details missing: ") + config.missing.joined(separator: ", ")
                + L(". Có sau khi Huawei duyệt dịch vụ Wear Engine.", ". Available after Huawei approves Wear Engine.")
        }
        return nil
    }

    func handleOpenURL(_ url: URL) {
        _ = GoViaWearBridge.handleOpenURL(url)
    }

    private func setAuthorized(_ value: Bool) {
        isAuthorized = value
        UserDefaults.standard.set(value, forKey: Self.authKey)
    }

    /// Authorizes with Huawei Health (first time only), finds the watch and checks the watch app.
    /// Returns true when the GoVia watch app is running and ready to receive.
    @discardableResult
    func connect() async -> Bool {
        if let problem = setupProblem {
            statusText = problem
            return false
        }
        isBusy = true
        defer { isBusy = false }
        startSDKLog()

        if !isAuthorized {
            // The permission may already be granted (for example the user took longer than our wait in
            // Huawei Health): if the SDK can already list the watch, there is nothing to ask.
            statusText = L("Đang kiểm tra quyền...", "Checking permission...")
            let (known, _) = await findWatch()
            if known != nil { setAuthorized(true) }
        }
        if !isAuthorized {
            statusText = L("Đang mở Huawei Health để cấp quyền...", "Opening Huawei Health for permission...")
            let (ok, code) = await auth()
            setAuthorized(ok)
            if !ok {
                var hint = ""
                // A wrong way of asking can make Health open and stay silent, which ends in a timeout:
                // use the next way (ulink / scheme form) on the next tap.
                authVariant = (authVariant + 1) % authVariantCount
                hint = L(" Bấm kết nối lại để thử cách khác.", " Tap connect again to try another way.")
                statusText = L("Chưa cấp quyền: \(WatchStatus.describe(code)).", "Permission not granted: \(WatchStatus.describe(code)).") + hint
                return false
            }
        }

        statusText = L("Đang tìm đồng hồ...", "Looking for the watch...")
        let (name, findCode) = await findWatch()
        if WatchStatus.isPermissionError(findCode) { setAuthorized(false) }
        guard let name else {
            statusText = findCode == 0
                ? L("Không thấy đồng hồ nào trong Huawei Health", "No watch found in Huawei Health")
                : L("Không thấy đồng hồ: \(WatchStatus.describe(findCode))", "Watch not found: \(WatchStatus.describe(findCode))")
            watchName = nil
            appReachable = false
            return false
        }
        watchName = name
        await connectWatchLink()
        // The first ping right after connecting often says 201 and the next says 202: keep asking
        // for a few seconds so one tap is enough. The receiver is registered after the pings, so
        // the two never write to the watch at the same time.
        let reachable = await waitForWatchApp(name: name, seconds: 8)
        await ensureReceiverRegistered()
        return reachable
    }

    /// Pings the watch app; with `seconds` > 0 keeps asking while it is installed but not open.
    private func waitForWatchApp(name: String, seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        var code = await pingApp()
        diag("ping \(WearEngineConfig.watchPackage) -> \(code)")
        if code == 16 || code == 17 || code == 4 {
            // The watch reconnected or changed: look it up again once.
            let (again, _) = await findWatch()
            if let again { watchName = again }
            if code == 16 { await connectWatchLink() }
            code = await pingApp()
            diag("ping again -> \(code)")
        }
        while code == 201 && Date() < deadline {
            statusText = L("Hãy mở GoVia trên đồng hồ (màn hình chính)...", "Open GoVia on the watch (home screen)...")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            code = await pingApp()
            diag("ping #\(Int(Date().timeIntervalSinceNow)) -> \(code)")
        }
        if WatchStatus.isPermissionError(code) { setAuthorized(false) }
        appReachable = code == 0 || code == 202 || code == 207
        statusText = "\(watchName ?? name): \(WatchStatus.describe(code))"
        return appReachable
    }

    /// Listens for ack / started / reroute / arrived from the watch, sequentially after connect/ping
    /// so BLE writes on serviceId=52 never collide.
    private func ensureReceiverRegistered() async {
        guard !receiverRegistered, !receiverPending else { return }
        receiverPending = true
        let code = await registerReceiver()
        receiverPending = false
        receiverRegistered = code == 0 || code == 207
        diag("receiver -> \(code)")
    }

    /// Sends the route first (start … end), then map detail. Each message is retried once.
    /// Throws only when the route itself did not arrive.
    @discardableResult
    func send(_ messages: [String]) async throws -> WatchSendReport {
        if watchName == nil || !isAuthorized {
            _ = await connect()
        }
        guard let name = watchName else {
            throw WatchLinkError.notReady(statusText)
        }
        isBusy = true
        defer { isBusy = false }
        let reachable = await waitForWatchApp(name: name, seconds: 12)
        // Ping only says whether Wear Engine sees a registered receiver (a ping carries no fingerprints,
        // so it can say 201 even though a send with fingerprints would arrive): try the real send and
        // let its own code decide.
        if !reachable { diag("ping not 202: sending anyway") }
        await ensureReceiverRegistered()

        let coreCount = Self.routeMessageCount(messages)
        var report = WatchSendReport(sent: 0, total: messages.count, routeDelivered: false, extrasFailed: 0)
        for (index, message) in messages.enumerated() {
            statusText = L("Đang gửi \(index + 1)/\(messages.count)...", "Sending \(index + 1)/\(messages.count)...")
            let code = await sendWithRetry(message)
            if index == 0 { diag("send #1 -> \(code) fp=\(watchFingerprint.prefix(8))… len=\(watchFingerprint.count)") }
            if code == 0 || code == 207 {
                report.sent += 1
            } else if index < coreCount {
                if WatchStatus.isPermissionError(code) { setAuthorized(false) }
                if code == 201 || code == 206 { appReachable = false }
                statusText = L("Gửi lỗi ở gói \(index + 1): \(WatchStatus.describe(code))", "Sending failed at packet \(index + 1): \(WatchStatus.describe(code))")
                throw WatchLinkError.sendFailed(code)
            } else {
                report.extrasFailed += 1
                // The watch went away: no point trying the rest of the map detail.
                if code == 16 || code == 201 || code == 206 {
                    report.extrasFailed += messages.count - index - 1
                    break
                }
            }
            if index == coreCount - 1 { report.routeDelivered = true }
            // Brief 40 ms pacing so LiteOS-M's single-threaded JerryScript loop can parse & GC each BLE packet cleanly.
            if index + 1 < messages.count {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
        if coreCount == 0 || coreCount > messages.count { report.routeDelivered = report.sent == messages.count }
        statusText = report.extrasFailed == 0
            ? L("Đã gửi lộ trình sang \(watchName ?? "đồng hồ")", "Route sent to \(watchName ?? "the watch")")
            : L("Đã gửi lộ trình, thiếu \(report.extrasFailed) gói chi tiết bản đồ", "Route sent, \(report.extrasFailed) map detail packets missing")
        return report
    }

    /// Sends lightweight live navigation packets (`cfg`, `pos`, `vp`) without pinging or blocking route transfers.
    /// `cfg` has highest priority (never overwritten by `pos`), followed by `pos`, `vp`, then HD image chunks.
    @discardableResult
    func sendLive(_ messages: [String]) async -> Bool {
        for msg in messages {
            if msg.hasPrefix("{\"t\":\"cfg\"") {
                queuedCfg = msg
            } else if msg.hasPrefix("{\"t\":\"vp\"") {
                queuedVp = msg
            } else {
                queuedPos = msg
            }
        }
        return await drainLiveQueue()
    }

    /// Replaces any older unsent HD map image frame with `chunks` and drains them at lowest priority
    /// so `cfg` and `pos` packets always preempt image chunks immediately.
    func sendImageFrame(_ chunks: [String]) async {
        imgSentCount = 0
        imgFrameFailed = false
        imgTotalCount = chunks.count
        posDuringImg = 0
        imgStartedAt = Date()
        queuedImgChunks = chunks
        _ = await drainLiveQueue()
    }

    private func drainLiveQueue() async -> Bool {
        guard canUse, isAuthorized, watchName != nil, !isBusy else { return false }
        if liveBusy { return true } // Active drain loop will pick up newly queued packets next.
        liveBusy = true
        defer { liveBusy = false }
        var ok = true
        while !isBusy {
            if let cfg = queuedCfg {
                queuedCfg = nil
                let code = await sendOne(cfg)
                if code != 0 && code != 207 { ok = false; break }
            } else if let pos = queuedPos, queuedImgChunks.isEmpty || Date().timeIntervalSince(lastPosTxAt) >= 1.6 {
                // While image pieces are waiting, send a position packet at most every 1.6 s: each packet costs one
                // full acknowledgement round trip that the picture would otherwise use.
                queuedPos = nil
                lastPosTxAt = Date()
                if !queuedImgChunks.isEmpty { posDuringImg += 1 }
                let code = await sendOne(pos)
                if code != 0 && code != 207 { ok = false; break }
            } else if let vp = queuedVp {
                queuedVp = nil
                let code = await sendOne(vp)
                if code != 0 && code != 207 { ok = false; break }
            } else if !queuedImgChunks.isEmpty {
                let chunk = queuedImgChunks.removeFirst()
                // Notes travel in the same queue as the tile pieces but are not part of a tile.
                let isPic = chunk.hasPrefix("{\"t\":\"pic\"")
                let isDbg = isPic || chunk.hasPrefix("{\"t\":\"dbg\"")
                var code: Int
                if imgWindow > 1 && !imgOneAtATime && !isDbg {
                    // Send up to `imgWindow` pieces at once; the watch places each by its offset, so order does not matter.
                    var batch = [chunk]
                    while batch.count < imgWindow, let nx = queuedImgChunks.first, !nx.hasPrefix("{\"t\":\"dbg\"") {
                        batch.append(queuedImgChunks.removeFirst())
                    }
                    code = 0
                    let refused = await withTaskGroup(of: (String, Int).self) { group -> [String] in
                        for m in batch { group.addTask { @MainActor in (m, await self.sendOne(m)) } }
                        var r: [String] = []
                        for await (m, c) in group where c != 0 && c != 207 { r.append(m) }
                        return r
                    }
                    // Give each refused piece one more try on its own before dropping the whole picture.
                    for m in refused {
                        code = await sendOne(m)
                        if code != 0 && code != 207 { break }
                        imgOneAtATime = true
                    }
                    if code == 0 || code == 207 { imgSentCount += batch.count - 1 }
                } else {
                    code = await sendOne(chunk)
                }
                if code != 0 && code != 207 {
                    queuedImgChunks.removeAll()
                    // Without this note the watch would never show the picture it already has: keep it for the next drain.
                    if isPic { queuedImgChunks = [chunk] }
                    // Try to tell the watch where the frame stopped (kept for the next drain).
                    if !isDbg { queuedImgChunks = [dbgMessage("\(imgModeTag) TXFAIL c\(code) \(imgSentCount)/\(imgTotalCount)")] }
                    imgFrameFailed = true
                    diag("img send failed code \(code) after \(imgSentCount)/\(imgTotalCount)")
                    ok = false
                    break
                }
                if !isDbg { imgSentCount += 1 }
                if queuedImgChunks.isEmpty && !isDbg {
                    let ms = Int(Date().timeIntervalSince(imgStartedAt) * 1000)
                    queuedImgChunks = [dbgMessage("\(imgModeTag) TX\(imgSentCount) \(ms)ms p\(posDuringImg)")]
                }
                // Brief 25 ms pacing between BLE image chunks so LiteOS-M parses & GCs cleanly.
                if !queuedImgChunks.isEmpty {
                    if imgPacingNs > 0 { try? await Task.sleep(nanoseconds: imgPacingNs) }
                }
            } else {
                break
            }
        }
        return ok
    }

    // MARK: Big pictures (sent as files)

    /// True while a file is on its way: one file at a time.
    private(set) var fileBusy = false

    /// Sends a file to the watch app's own folder. Returns 207 when the watch confirmed it.
    func sendFile(_ data: Data, name: String) async -> Int {
        guard canUse, isAuthorized, watchName != nil, !fileBusy else { return -3 }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        // Must stay readable while the phone is locked.
        guard (try? data.write(to: url, options: [.atomic, .noFileProtection])) != nil else { return -4 }
        fileBusy = true
        defer { fileBusy = false }
        let code = await bridgeCall(timeout: 40, fallback: WatchStatus.timeout) { done in
            GoViaWearBridge.sendFile(path: url.path, name: name,
                                     srcPkg: WearEngineConfig.phonePackage,
                                     srcFp: WearEngineConfig.phoneFingerprint,
                                     destPkg: WearEngineConfig.watchPackage,
                                     destFp: watchFingerprint,
                                     onProgress: { _ in },
                                     completion: { code in done(code) })
        }
        if code == WatchStatus.timeout {
            GoViaWearBridge.cancelFile(path: url.path, name: name,
                                       srcPkg: WearEngineConfig.phonePackage,
                                       srcFp: WearEngineConfig.phoneFingerprint,
                                       destPkg: WearEngineConfig.watchPackage,
                                       destFp: watchFingerprint)
        }
        return code
    }

    /// Queues a short message that newer position packets must not replace. Keeps the order.
    func sendNote(_ message: String) async {
        queuedImgChunks.append(message)
        _ = await drainLiveQueue()
    }

    static var openHint: String { L(". Giữ GoVia mở ở màn hình chính trên đồng hồ rồi gửi lại.", ". Keep GoVia open on its home screen on the watch and send again.") }

    /// Number of messages up to and including {"t":"end"}.
    nonisolated static func routeMessageCount(_ messages: [String]) -> Int {
        for (index, message) in messages.enumerated() where message.hasPrefix("{\"t\":\"end\"") {
            return index + 1
        }
        return messages.count
    }

    private func sendWithRetry(_ message: String) async -> Int {
        var code = await sendOne(message)
        if Self.fingerprintCodes.contains(code), let fixed = await tryOtherFingerprints(message) { return fixed }
        if code == 0 || code == 207 || WatchStatus.isPermissionError(code) || code == 200 { return code }
        if code == 16 || code == 17 || code == 4 {
            let (again, _) = await findWatch()
            if let again { watchName = again }
        }
        try? await Task.sleep(nanoseconds: 800_000_000)
        code = await sendOne(message)
        return code
    }

    /// Sends `message` with the other spellings of the watch fingerprint. Keeps the first one that
    /// works (and listens again with it); returns nil, leaving the setting as it was, if none does.
    private func tryOtherFingerprints(_ message: String) async -> Int? {
        let count = config.fingerprintVariants.count
        guard count > 1 else { return nil }
        let start = fingerprintVariant
        for step in 1..<count {
            fingerprintVariant = (start + step) % count
            let code = await sendOne(message)
            if code == 0 || code == 207 {
                receiverRegistered = false
                await ensureReceiverRegistered()
                return code
            }
        }
        fingerprintVariant = start
        return nil
    }

    // MARK: Bridge calls as async functions (each with a timeout)

    private func auth() async -> (Bool, Int) {
        // The user switches to Huawei Health and back, so allow plenty of time.
        await bridgeCall(timeout: 180, fallback: (false, WatchStatus.timeout)) { done in
            GoViaWearBridge.auth(clientId: config.clientId,
                                  clientSecret: config.clientSecret,
                                  scheme: callbackScheme,
                                  schemeSecret: config.schemeSecret,
                                  srcPkg: WearEngineConfig.phonePackage,
                                  destPkg: WearEngineConfig.watchPackage,
                                  ulink: ulinkType,
                                  completion: { ok, code in done((ok, code)) })
        }
    }

    func selectWatch(_ name: String) {
        UserDefaults.standard.set(name, forKey: "govia.preferredWatchName")
        GoViaWearBridge.setPreferredWatchName(name)
        watchName = name
        appReachable = false
        Task { await connect() }
    }

    private func findWatch() async -> (String?, Int) {
        let res = await bridgeCall(timeout: 10, fallback: (nil, WatchStatus.timeout)) { done in
            GoViaWearBridge.findWatch(completion: { name, code in done((name, code)) })
        }
        availableWatches = GoViaWearBridge.availableWatchNames()
        return res
    }

    private func connectWatchLink() async {
        // Reconnecting gWatch resets the SDK's P2P listener, so re-register afterwards.
        receiverRegistered = false
        let r: (Int, String) = await bridgeCall(timeout: 15, fallback: (WatchStatus.timeout, "timeout")) { done in
            GoViaWearBridge.connectWatch(completion: { code, info in done((code, info)) })
        }
        diag("connect \(r.0): \(r.1)")
    }

    private func pingApp() async -> Int {
        await bridgeCall(timeout: 8, fallback: WatchStatus.timeout) { done in
            GoViaWearBridge.pingWatchApp(srcPkg: WearEngineConfig.phonePackage,
                                          destPkg: WearEngineConfig.watchPackage,
                                          completion: { code in done(code) })
        }
    }

    private func sendOne(_ text: String) async -> Int {
        await bridgeCall(timeout: 15, fallback: WatchStatus.timeout) { done in
            GoViaWearBridge.send(text: text,
                                  srcPkg: WearEngineConfig.phonePackage,
                                  srcFp: WearEngineConfig.phoneFingerprint,
                                  destPkg: WearEngineConfig.watchPackage,
                                  destFp: watchFingerprint,
                                  completion: { code in done(code) })
        }
    }

    private func registerReceiver() async -> Int {
        await bridgeCall(timeout: 10, fallback: WatchStatus.timeout) { done in
            // Same identities as send(): this app is the source, the watch app the destination
            // (as in Huawei's iOS sample). Swapping them means watch messages never arrive.
            GoViaWearBridge.registerReceiver(srcPkg: WearEngineConfig.phonePackage,
                                                    srcFp: WearEngineConfig.phoneFingerprint,
                                                    destPkg: WearEngineConfig.watchPackage,
                                                    destFp: watchFingerprint,
                                                    onMessage: { [weak self] text in
                                                        self?.appReachable = true
                                                        self?.onMessage?(text)
                                                    },
                                                    completion: { code in done(code) })
        }
    }
}
