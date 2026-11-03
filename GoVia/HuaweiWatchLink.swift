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

    /// Names of the settings that are still empty.
    var missing: [String] {
        var names: [String] = []
        if clientId.isEmpty { names.append("Client ID") }
        if clientSecret.isEmpty { names.append("Client Secret") }
        if schemeSecret.isEmpty { names.append("Scheme Secret") }
        if watchFingerprint.isEmpty { names.append("fingerprint app đồng hồ") }
        return names
    }
}

enum WatchLinkError: LocalizedError {
    case notReady(String)
    case sendFailed(Int)

    var errorDescription: String? {
        switch self {
        case .notReady(let reason): return reason
        case .sendFailed(let code): return "Gửi thất bại (\(WatchStatus.describe(code)))."
        }
    }
}

enum WatchStatus {
    static func describe(_ code: Int) -> String {
        switch code {
        case -1: return "app chưa có Wear Engine SDK"
        case 0, 207: return "thành công"
        case 3: return "Huawei Health chưa đăng nhập"
        case 4, 211: return "chưa ghép đồng hồ với Huawei Health"
        case 7, 8, 9, 217, 219: return "chưa cấp quyền trong Huawei Health"
        case 13: return "phần mềm đồng hồ quá cũ"
        case 14: return "Huawei Health quá cũ"
        case 16: return "đồng hồ đang mất kết nối"
        case 21: return "Bluetooth đang tắt"
        case 22: return "chưa cho phép Bluetooth"
        case 200: return "chưa cài GoVia trên đồng hồ"
        case 201: return "GoVia trên đồng hồ chưa mở"
        case 202: return "GoVia trên đồng hồ đang chạy"
        case 212: return "chưa cài Huawei Health"
        case 216: return "thông tin Wear Engine không khớp"
        case 218: return "lỗi mạng"
        case 220: return "cần mở Huawei Health"
        default: return "mã \(code)"
        }
    }
}

/// Sends route messages to the GoVia watch app through Huawei Health (Wear Engine P2P).
@MainActor
final class HuaweiWatchLink: ObservableObject, WatchLink {
    @Published private(set) var statusText = "Chưa kết nối đồng hồ"
    @Published private(set) var watchName: String?
    @Published private(set) var isAuthorized = false
    @Published private(set) var isBusy = false
    /// True once the GoVia watch app answered a ping or sent us a message.
    @Published private(set) var appReachable = false

    /// Called with each text message received from the watch (for example a reroute request).
    var onMessage: ((String) -> Void)?

    let config = WearEngineConfig.fromBundle()
    private var receiverRegistered = false

    nonisolated var isRealDevice: Bool { true }

    var canUse: Bool { GoViaWearBridge.isSDKAvailable() && config.missing.isEmpty }

    var setupProblem: String? {
        if !GoViaWearBridge.isSDKAvailable() {
            return "Bản build này chưa có Wear Engine SDK."
        }
        if !config.missing.isEmpty {
            return "Chưa có thông tin Huawei: " + config.missing.joined(separator: ", ")
                + ". Có sau khi Huawei duyệt dịch vụ Wear Engine."
        }
        return nil
    }

    func handleOpenURL(_ url: URL) {
        _ = GoViaWearBridge.handleOpenURL(url)
    }

    /// Authorizes with Huawei Health (first time), finds the watch and checks the watch app.
    func connect() async {
        if let problem = setupProblem {
            statusText = problem
            return
        }
        isBusy = true
        defer { isBusy = false }

        if !isAuthorized {
            statusText = "Đang mở Huawei Health để cấp quyền..."
            let (ok, code) = await auth()
            isAuthorized = ok
            if !ok {
                statusText = "Chưa cấp quyền: \(WatchStatus.describe(code))"
                return
            }
        }

        statusText = "Đang tìm đồng hồ..."
        let (name, findCode) = await findWatch()
        guard let name else {
            statusText = "Không thấy đồng hồ: \(WatchStatus.describe(findCode))"
            return
        }
        watchName = name

        let ping = await pingApp()
        appReachable = ping == 0 || ping == 202 || ping == 207
        statusText = "\(name): \(WatchStatus.describe(ping))"
        if !receiverRegistered {
            receiverRegistered = await registerReceiver() == 0
        }
    }

    func send(_ messages: [String]) async throws {
        if watchName == nil {
            await connect()
        }
        guard watchName != nil else {
            throw WatchLinkError.notReady(statusText)
        }
        for (index, message) in messages.enumerated() {
            statusText = "Đang gửi \(index + 1)/\(messages.count)..."
            let code = await sendOne(message)
            if code != 0 && code != 207 {
                statusText = "Gửi lỗi ở gói \(index + 1): \(WatchStatus.describe(code))"
                throw WatchLinkError.sendFailed(code)
            }
        }
        statusText = "Đã gửi lộ trình sang \(watchName ?? "đồng hồ")"
    }

    // MARK: Bridge calls as async functions

    private func auth() async -> (Bool, Int) {
        await withCheckedContinuation { continuation in
            GoViaWearBridge.auth(clientId: config.clientId,
                                  clientSecret: config.clientSecret,
                                  scheme: config.callbackScheme,
                                  schemeSecret: config.schemeSecret,
                                  srcPkg: WearEngineConfig.phonePackage,
                                  destPkg: WearEngineConfig.watchPackage,
                                  completion: { ok, code in
                continuation.resume(returning: (ok, code))
            })
        }
    }

    private func findWatch() async -> (String?, Int) {
        await withCheckedContinuation { continuation in
            GoViaWearBridge.findWatch(completion: { name, code in
                continuation.resume(returning: (name, code))
            })
        }
    }

    private func pingApp() async -> Int {
        await withCheckedContinuation { continuation in
            GoViaWearBridge.pingWatchApp(srcPkg: WearEngineConfig.phonePackage,
                                          destPkg: WearEngineConfig.watchPackage,
                                          completion: { code in
                continuation.resume(returning: code)
            })
        }
    }

    private func sendOne(_ text: String) async -> Int {
        await withCheckedContinuation { continuation in
            GoViaWearBridge.send(text: text,
                                  srcPkg: WearEngineConfig.phonePackage,
                                  srcFp: WearEngineConfig.phoneFingerprint,
                                  destPkg: WearEngineConfig.watchPackage,
                                  destFp: config.watchFingerprint,
                                  completion: { code in
                continuation.resume(returning: code)
            })
        }
    }

    private func registerReceiver() async -> Int {
        await withCheckedContinuation { continuation in
            // Messages travel from the watch (source) to the phone (destination).
            GoViaWearBridge.registerReceiver(srcPkg: WearEngineConfig.watchPackage,
                                                    srcFp: config.watchFingerprint,
                                                    destPkg: WearEngineConfig.phonePackage,
                                                    destFp: WearEngineConfig.phoneFingerprint,
                                                    onMessage: { [weak self] text in
                                                        self?.appReachable = true
                                                        self?.onMessage?(text)
                                                    },
                                                    completion: { code in
                                                        continuation.resume(returning: code)
                                                    })
        }
    }
}
