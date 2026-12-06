import Foundation

/// Manages downloading, storing, updating and deleting the offline Vietnam Valhalla tile archive
/// (`vietnam-valhalla.tar`) in Application Support (excluded from iCloud backup).
@MainActor
final class OfflineMapManager: NSObject, ObservableObject {
    static let shared = OfflineMapManager()

    /// Permanent rolling release manifest hosted on GitHub Releases (or override via UserDefaults for Cloudflare R2).
    static let defaultManifestURL = URL(
        string: "https://github.com/nhavoquang/govia-ios/releases/download/offline-tiles-latest/manifest.json"
    )!

    struct Manifest: Codable, Equatable {
        let id: String
        let name: String
        let version: String
        let updatedAt: String
        let sizeBytes: Int64
        let sha256: String
        let url: String
    }

    enum State: Equatable {
        case notInstalled
        case checking
        case downloading(progress: Double, written: Int64, total: Int64)
        case installed(version: String, sizeBytes: Int64)
        case failed(String)
    }

    @Published private(set) var state: State = .notInstalled
    @Published private(set) var availableManifest: Manifest?
    @Published var preferOffline: Bool {
        didSet { UserDefaults.standard.set(preferOffline, forKey: Self.preferOfflineKey) }
    }

    private static let versionKey = "offline.valhalla.vietnam.version"
    private static let preferOfflineKey = "offline.valhalla.preferOffline"

    private var downloadTask: URLSessionDownloadTask?
    private lazy var downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    /// Directory holding offline Valhalla tile extracts (excluded from iCloud backup).
    nonisolated static var directoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Valhalla", isDirectory: true)
    }

    /// Path to the local Vietnam Valhalla `.tar` extract (mmapped directly without unpacking).
    nonisolated static var tarURL: URL {
        directoryURL.appendingPathComponent("vietnam-valhalla.tar")
    }

    nonisolated static var isInstalledOnDisk: Bool {
        let path = tarURL.path
        guard FileManager.default.fileExists(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64 else {
            return false
        }
        return size > 1_000_000
    }

    nonisolated static var isOfflinePreferred: Bool {
        if UserDefaults.standard.object(forKey: preferOfflineKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: preferOfflineKey)
    }

    override init() {
        let savedPref = UserDefaults.standard.object(forKey: Self.preferOfflineKey) as? Bool ?? true
        self.preferOffline = savedPref
        super.init()
        refreshInstalledState()
    }

    var isInstalled: Bool {
        if case .installed = state { return true }
        return false
    }

    var hasUpdate: Bool {
        guard case .installed(let current, _) = state,
              let remote = availableManifest else { return false }
        return !remote.version.isEmpty && remote.version != current
    }

    func refreshInstalledState() {
        let path = Self.tarURL.path
        if Self.isInstalledOnDisk,
           let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = attrs[.size] as? Int64 {
            let ver = UserDefaults.standard.string(forKey: Self.versionKey) ?? L("Đã tải", "Installed")
            state = .installed(version: ver, sizeBytes: size)
        } else {
            state = .notInstalled
        }
    }

    func checkForUpdates() async {
        let prev = state
        if !isInstalled { state = .checking }
        do {
            var req = URLRequest(url: Self.defaultManifestURL)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw NSError(domain: "OfflineMap", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: L("Chưa có gói bản đồ offline trên máy chủ (HTTP \(http.statusCode)). Hãy chạy workflow Build Vietnam Offline Valhalla Tiles trên GitHub trước.",
                                                                      "Offline map package not published yet (HTTP \(http.statusCode)). Run the Build Vietnam Offline Valhalla Tiles GitHub workflow first.")])
            }
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            availableManifest = manifest
            if isInstalled {
                refreshInstalledState()
            } else {
                state = .notInstalled
            }
        } catch {
            if case .installed = prev {
                state = prev
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func startDownload() {
        guard downloadTask == nil else { return }
        Task {
            if availableManifest == nil {
                await checkForUpdates()
            }
            guard let manifest = availableManifest, let url = URL(string: manifest.url) else {
                if case .failed = state { return }
                state = .failed(L("Không lấy được liên kết tải bản đồ offline.", "Could not get offline map download link."))
                return
            }
            state = .downloading(progress: 0, written: 0, total: manifest.sizeBytes)
            let task = downloadSession.downloadTask(with: url)
            downloadTask = task
            task.resume()
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        refreshInstalledState()
    }

    func deleteOfflineMap() {
        cancelDownload()
        ValhallaRouter.shared.close()
        try? FileManager.default.removeItem(at: Self.tarURL)
        UserDefaults.standard.removeObject(forKey: Self.versionKey)
        state = .notInstalled
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }

    private func finishDownload(tempURL: URL) {
        downloadTask = nil
        do {
            let fm = FileManager.default
            var dirURL = Self.directoryURL
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            var dirValues = URLResourceValues()
            dirValues.isExcludedFromBackup = true
            try? dirURL.setResourceValues(dirValues)

            ValhallaRouter.shared.close()
            var destURL = Self.tarURL
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.moveItem(at: tempURL, to: destURL)
            var fileValues = URLResourceValues()
            fileValues.isExcludedFromBackup = true
            try? destURL.setResourceValues(fileValues)

            let version = availableManifest?.version ?? Self.todayVersion()
            UserDefaults.standard.set(version, forKey: Self.versionKey)
            ValhallaRouter.shared.reload()
            refreshInstalledState()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private static func todayVersion() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd"
        return f.string(from: Date())
    }
}

extension OfflineMapManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        Task { @MainActor in
            let expected = totalBytesExpectedToWrite > 0
                ? totalBytesExpectedToWrite
                : (self.availableManifest?.sizeBytes ?? 0)
            let progress = expected > 0 ? min(1, max(0, Double(totalBytesWritten) / Double(expected))) : 0
            self.state = .downloading(progress: progress, written: totalBytesWritten, total: expected)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // Move to a safe temporary location before URLSession deletes `location` upon return.
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("vietnam-valhalla-\(UUID().uuidString).tar")
        do {
            try FileManager.default.moveItem(at: location, to: staging)
            Task { @MainActor in
                self.finishDownload(tempURL: staging)
            }
        } catch {
            Task { @MainActor in
                self.downloadTask = nil
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let ns = error as NSError
        Task { @MainActor in
            self.downloadTask = nil
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                self.refreshInstalledState()
            } else {
                self.state = .failed(error.localizedDescription)
            }
        }
    }
}
