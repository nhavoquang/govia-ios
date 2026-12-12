import CoreLocation
import Foundation

/// Manages downloading, updating, and deleting Vietnam offline routing regions
/// (North, Central & Highlands, South) stored in Application Support (excluded from iCloud backup).
@MainActor
final class OfflineMapManager: NSObject, ObservableObject {
    static let shared = OfflineMapManager()

    static let defaultManifestURL = URL(
        string: "https://github.com/nhavoquang/govia-tiles/releases/download/offline-tiles-latest/manifest.json"
    )!

    enum RegionID: String, CaseIterable, Identifiable, Codable {
        case north
        case central
        case south

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .north: return L("Miền Bắc", "Northern Vietnam")
            case .central: return L("Miền Trung & Tây Nguyên", "Central & Highlands")
            case .south: return L("Miền Nam", "Southern Vietnam")
            }
        }

        var defaultSubtitle: String {
            switch self {
            case .north: return L("Hà Nội, Hải Phòng, Quảng Ninh, Thanh Hóa…", "Hanoi, Hai Phong, Quang Ninh, Thanh Hoa…")
            case .central: return L("Đà Nẵng, Huế, Nha Trang, Đà Lạt…", "Da Nang, Hue, Nha Trang, Da Lat…")
            case .south: return L("TP.HCM, Bình Dương, Vũng Tàu, Cần Thơ…", "HCMC, Binh Duong, Vung Tau, Can Tho…")
            }
        }

        /// Overlapping latitude/longitude bounds matching the build script so border trips stay covered.
        var bounds: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) {
            switch self {
            case .north: return (19.2, 23.6, 102.0, 109.6)
            case .central: return (11.5, 20.0, 102.0, 109.6)
            case .south: return (8.3, 12.6, 102.0, 109.6)
            }
        }

        func contains(_ c: CLLocationCoordinate2D) -> Bool {
            let b = bounds
            return c.latitude >= b.minLat && c.latitude <= b.maxLat &&
                c.longitude >= b.minLon && c.longitude <= b.maxLon
        }
    }

    struct Manifest: Codable, Equatable {
        let version: String
        let updatedAt: String?
        /// Overture release the place files were built from; a newer one is downloaded for installed regions.
        let placesRelease: String?
        let placesAttribution: String?
        let regions: [RegionInfo]
    }

    struct RegionInfo: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        let subtitle: String?
        let minLat: Double
        let maxLat: Double
        let minLon: Double
        let maxLon: Double
        let sizeBytes: Int64
        let url: String
        /// The region's place-search file (OfflinePlaces); missing in manifests made before it existed.
        let placesUrl: String?
        let placesSizeBytes: Int64?
    }

    enum RegionState: Equatable {
        case notInstalled
        case checking
        case downloading(progress: Double, written: Int64, total: Int64)
        case installed(version: String, sizeBytes: Int64)
        case failed(String)
    }

    @Published private(set) var states: [RegionID: RegionState] = [:]
    @Published private(set) var remoteManifest: Manifest?
    @Published private(set) var isCheckingCatalog = false
    @Published private(set) var catalogError: String?
    @Published var preferOffline: Bool {
        didSet { UserDefaults.standard.set(preferOffline, forKey: Self.preferOfflineKey) }
    }

    private static let preferOfflineKey = "offline.valhalla.preferOffline"
    private static func versionKey(for region: RegionID) -> String { "offline.valhalla.\(region.rawValue).version" }
    private static func placesKey(for region: RegionID) -> String { "offline.places.\(region.rawValue).release" }
    private var placesDownloading: Set<RegionID> = []

    private var activeTasks: [RegionID: URLSessionDownloadTask] = [:]
    private var taskToRegion: [Int: RegionID] = [:]

    private lazy var downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    nonisolated static var directoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Valhalla", isDirectory: true)
    }

    nonisolated static func tarURL(for region: RegionID) -> URL {
        directoryURL.appendingPathComponent("vietnam-\(region.rawValue).tar")
    }

    /// Legacy whole-country filename (kept for seamless compatibility if already downloaded).
    nonisolated static var legacyTarURL: URL {
        directoryURL.appendingPathComponent("vietnam-valhalla.tar")
    }

    nonisolated static func isInstalledOnDisk(_ region: RegionID) -> Bool {
        let path = tarURL(for: region).path
        guard FileManager.default.fileExists(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64 else { return false }
        return size > 1_000_000
    }

    nonisolated static var hasAnyInstalledRegion: Bool {
        if RegionID.allCases.contains(where: { isInstalledOnDisk($0) }) { return true }
        let legacy = legacyTarURL.path
        if FileManager.default.fileExists(atPath: legacy),
           let attrs = try? FileManager.default.attributesOfItem(atPath: legacy),
           let size = attrs[.size] as? Int64, size > 1_000_000 {
            return true
        }
        return false
    }

    /// Picks the installed regional `.tar` that covers both `start` and `end`, or nil if none covers both.
    nonisolated static func tarURLCovering(start: CLLocationCoordinate2D, end: CLLocationCoordinate2D) -> URL? {
        for region in RegionID.allCases where isInstalledOnDisk(region) {
            if region.contains(start) && region.contains(end) {
                return tarURL(for: region)
            }
        }
        let legacy = legacyTarURL
        if FileManager.default.fileExists(atPath: legacy.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: legacy.path),
           let size = attrs[.size] as? Int64, size > 1_000_000 {
            return legacy
        }
        return nil
    }

    nonisolated static var isOfflinePreferred: Bool {
        if UserDefaults.standard.object(forKey: preferOfflineKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: preferOfflineKey)
    }

    override init() {
        let savedPref = UserDefaults.standard.object(forKey: Self.preferOfflineKey) as? Bool ?? true
        self.preferOffline = savedPref
        super.init()
        refreshAllStates()
        // Maps downloaded before place files existed get them too.
        if RegionID.allCases.contains(where: { Self.isInstalledOnDisk($0) && !OfflinePlaces.isInstalled($0) }) {
            Task { await fetchCatalog() }
        }
    }

    /// Downloads the place file of every installed region that has none or an older one. Quietly: the map works
    /// without it, and the next catalog check tries again.
    private func updatePlaces() {
        guard let manifest = remoteManifest else { return }
        for region in RegionID.allCases where Self.isInstalledOnDisk(region) && !placesDownloading.contains(region) {
            guard let info = info(for: region), let urlText = info.placesUrl, let url = URL(string: urlText) else { continue }
            let release = manifest.placesRelease ?? manifest.version
            if OfflinePlaces.isInstalled(region), UserDefaults.standard.string(forKey: Self.placesKey(for: region)) == release { continue }
            placesDownloading.insert(region)
            Task {
                defer { placesDownloading.remove(region) }
                guard let (temp, response) = try? await URLSession.shared.download(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { return }
                let dest = OfflinePlaces.fileURL(for: region)
                OfflinePlaces.shared.close()
                try? FileManager.default.createDirectory(at: Self.directoryURL, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: dest)
                guard (try? FileManager.default.moveItem(at: temp, to: dest)) != nil else { return }
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var destURL = dest
                try? destURL.setResourceValues(values)
                UserDefaults.standard.set(release, forKey: Self.placesKey(for: region))
            }
        }
    }

    func state(for region: RegionID) -> RegionState {
        states[region] ?? .notInstalled
    }

    func info(for region: RegionID) -> RegionInfo? {
        remoteManifest?.regions.first { $0.id == region.rawValue }
    }

    func hasUpdate(for region: RegionID) -> Bool {
        guard case .installed(let current, _) = state(for: region),
              let remoteVer = remoteManifest?.version, !remoteVer.isEmpty else { return false }
        return remoteVer != current
    }

    func refreshAllStates() {
        for region in RegionID.allCases {
            refreshState(for: region)
        }
    }

    func refreshState(for region: RegionID) {
        if activeTasks[region] != nil { return }
        let path = Self.tarURL(for: region).path
        if Self.isInstalledOnDisk(region),
           let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = attrs[.size] as? Int64 {
            let ver = UserDefaults.standard.string(forKey: Self.versionKey(for: region)) ?? L("Đã tải", "Downloaded")
            states[region] = .installed(version: ver, sizeBytes: size)
        } else {
            states[region] = .notInstalled
        }
    }

    func fetchCatalog() async {
        isCheckingCatalog = true
        catalogError = nil
        defer { isCheckingCatalog = false }
        do {
            var req = URLRequest(url: Self.defaultManifestURL)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw NSError(domain: "OfflineMap", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: L("Dữ liệu bản đồ đang được cập nhật trên máy chủ. Vui lòng thử lại sau ít phút.",
                                                                      "Offline map data is being prepared. Please try again in a few minutes.")])
            }
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            remoteManifest = manifest
            updatePlaces()
        } catch {
            catalogError = L("Dữ liệu bản đồ đang được chuẩn bị. Vui lòng thử lại sau ít phút.",
                             "Offline map data is being prepared. Please try again shortly.")
        }
    }

    func startDownload(region: RegionID) {
        guard activeTasks[region] == nil else { return }
        states[region] = .checking
        Task {
            if info(for: region) == nil {
                await fetchCatalog()
            }
            guard let item = info(for: region), let url = URL(string: item.url) else {
                states[region] = .failed(catalogError ?? L("Không thể tải dữ liệu khu vực này lúc này. Vui lòng thử lại sau.",
                                                           "Unable to download this region right now. Please try again later."))
                return
            }
            states[region] = .downloading(progress: 0, written: 0, total: item.sizeBytes)
            let task = downloadSession.downloadTask(with: url)
            activeTasks[region] = task
            taskToRegion[task.taskIdentifier] = region
            task.resume()
        }
    }

    func cancelDownload(region: RegionID) {
        if let task = activeTasks.removeValue(forKey: region) {
            taskToRegion.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        refreshState(for: region)
    }

    func deleteRegion(_ region: RegionID) {
        cancelDownload(region: region)
        ValhallaRouter.shared.close()
        try? FileManager.default.removeItem(at: Self.tarURL(for: region))
        UserDefaults.standard.removeObject(forKey: Self.versionKey(for: region))
        OfflinePlaces.shared.close()
        try? FileManager.default.removeItem(at: OfflinePlaces.fileURL(for: region))
        UserDefaults.standard.removeObject(forKey: Self.placesKey(for: region))
        states[region] = .notInstalled
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }

    private func finishDownload(region: RegionID, tempURL: URL) {
        if let task = activeTasks.removeValue(forKey: region) {
            taskToRegion.removeValue(forKey: task.taskIdentifier)
        }
        do {
            let fm = FileManager.default
            var dirURL = Self.directoryURL
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            var dirValues = URLResourceValues()
            dirValues.isExcludedFromBackup = true
            try? dirURL.setResourceValues(dirValues)

            ValhallaRouter.shared.close()
            var destURL = Self.tarURL(for: region)
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.moveItem(at: tempURL, to: destURL)
            var fileValues = URLResourceValues()
            fileValues.isExcludedFromBackup = true
            try? destURL.setResourceValues(fileValues)

            let version = remoteManifest?.version ?? Self.todayVersion()
            UserDefaults.standard.set(version, forKey: Self.versionKey(for: region))
            ValhallaRouter.shared.reload()
            refreshState(for: region)
            updatePlaces()
        } catch {
            states[region] = .failed(L("Lưu bản đồ thất bại. Kiểm tra dung lượng trống trên máy.",
                                       "Could not save map. Please check available device storage."))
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
        let tid = downloadTask.taskIdentifier
        Task { @MainActor in
            guard let region = self.taskToRegion[tid] else { return }
            let expected = totalBytesExpectedToWrite > 0
                ? totalBytesExpectedToWrite
                : (self.info(for: region)?.sizeBytes ?? 0)
            let progress = expected > 0 ? min(1, max(0, Double(totalBytesWritten) / Double(expected))) : 0
            self.states[region] = .downloading(progress: progress, written: totalBytesWritten, total: expected)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let tid = downloadTask.taskIdentifier
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("vietnam-region-\(UUID().uuidString).tar")
        do {
            try FileManager.default.moveItem(at: location, to: staging)
            Task { @MainActor in
                guard let region = self.taskToRegion[tid] else {
                    try? FileManager.default.removeItem(at: staging)
                    return
                }
                self.finishDownload(region: region, tempURL: staging)
            }
        } catch {
            Task { @MainActor in
                if let region = self.taskToRegion[tid] {
                    self.activeTasks.removeValue(forKey: region)
                    self.taskToRegion.removeValue(forKey: tid)
                    self.states[region] = .failed(L("Không thể xử lý tệp tải về. Vui lòng thử lại.",
                                                    "Could not process downloaded file. Please retry."))
                }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let tid = task.taskIdentifier
        let ns = error as NSError
        Task { @MainActor in
            guard let region = self.taskToRegion.removeValue(forKey: tid) else { return }
            self.activeTasks.removeValue(forKey: region)
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                self.refreshState(for: region)
            } else {
                self.states[region] = .failed(L("Tải bị gián đoạn. Vui lòng kiểm tra mạng và thử lại.",
                                                "Download interrupted. Please check your connection and retry."))
            }
        }
    }
}
