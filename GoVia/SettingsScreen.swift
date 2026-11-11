import CoreLocation
import SwiftUI
import UserNotifications

/// Settings tab: grouped rows with coloured icons; permissions shown as coloured labels.
struct SettingsScreen: View {
    @ObservedObject var nav: NavModel
    @ObservedObject var location: LocationManager
    @ObservedObject var link: HuaweiWatchLink
    @Binding var defaultMode: String

    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                watchSection
                WatchSettingsSection(settings: nav.watchSettings, nav: nav)
                navigationSection
                permissionsSection
                aboutSection
                Color.clear
                    .frame(height: Theme.tabBarClearance - 30)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Cài đặt")
        }
        .onAppear(perform: refreshNotifications)
        .onChange(of: scenePhase) { phase in
            if phase == .active { refreshNotifications() }
        }
    }

    // MARK: Sections

    private var watchSection: some View {
        let state = WatchState(link: link)
        return Section {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Color.primary.opacity(0.08)).frame(width: 52, height: 52)
                    Image(systemName: "applewatch").font(.system(size: 24, weight: .semibold)).foregroundStyle(.primary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.title).font(.headline)
                    HStack(spacing: 6) {
                        Circle().fill(state.color).frame(width: 8, height: 8)
                        Text(state.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if link.isBusy {
                    ProgressView()
                } else if link.setupProblem == nil {
                    Button(link.watchName == nil ? "Kết nối" : "Kiểm tra") {
                        Task { await link.connect() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private var navigationSection: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "scooter", color: Theme.teal)
                Text("Phương tiện mặc định")
                Spacer()
                Picker("Phương tiện mặc định", selection: $defaultMode) {
                    ForEach(TravelMode.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .onChange(of: defaultMode) { value in
                    if let mode = TravelMode(rawValue: value), nav.mode != mode { nav.mode = mode }
                }
            }
            HStack(spacing: 12) {
                IconTile(symbol: "bell.badge.fill", color: .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Báo rẽ bằng thông báo")
                    Text("300 m, 60 m trước chỗ rẽ · lệch đường · đến nơi")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Chỉ đường")
        }
    }

    private var permissionsSection: some View {
        Section {
            permissionRow("location.fill", .blue, "Vị trí", locationPill)
            permissionRow("bell.fill", .red, "Thông báo", notificationPill)
            permissionRow("heart.fill", .pink, "Huawei Health",
                          huaweiPill)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                HStack(spacing: 12) {
                    IconTile(symbol: "gear", color: .gray)
                    Text("Mở Cài đặt iPhone")
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
        } header: {
            Text("Quyền")
        } footer: {
            Text("Vị trí để tìm đường và báo rẽ khi khoá màn hình. Thông báo để đồng hồ rung báo rẽ.")
        }
    }

    private var aboutSection: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "location.north.line.fill", color: Theme.deep)
                Text("Phiên bản")
                Spacer()
                Text(version).foregroundStyle(.secondary)
            }
            if let url = URL(string: "https://github.com/voquangnha1998/FitNav-iOS/blob/main/docs/privacy-policy.md") {
                Link(destination: url) {
                    HStack(spacing: 12) {
                        IconTile(symbol: "hand.raised.fill", color: .indigo)
                        Text("Chính sách quyền riêng tư").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
            }
        } header: {
            Text("Giới thiệu")
        } footer: {
            Text("Bản đồ © OpenStreetMap · OpenFreeMap · Tìm đường OSRM")
        }
    }

    // MARK: Helpers

    private func permissionRow(_ symbol: String, _ color: Color, _ title: String, _ pill: (String, Color)) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: symbol, color: color)
            Text(title)
            Spacer()
            StatusPill(text: pill.0, color: pill.1)
        }
    }

    private var huaweiPill: (String, Color) {
        link.isAuthorized ? ("Đã cho phép", Color.secondary) : ("Chưa cho phép", Color.orange)
    }

    private var locationPill: (String, Color) {
        switch location.authorization {
        case .authorizedAlways: return ("Luôn luôn", Color.secondary)
        case .authorizedWhenInUse: return ("Khi dùng app", Color.secondary)
        case .denied, .restricted: return ("Đã tắt", Color.red)
        default: return ("Chưa hỏi", Color.orange)
        }
    }

    private var notificationPill: (String, Color) {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return ("Đã cho phép", Color.secondary)
        case .denied: return ("Đã tắt", Color.red)
        default: return ("Chưa hỏi", Color.orange)
        }
    }

    private func refreshNotifications() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { notificationStatus = status }
        }
    }
}

/// The watch app's own settings, edited here and sent to the watch.
struct WatchSettingsSection: View {
    @ObservedObject var settings: WatchSettings
    @ObservedObject var nav: NavModel

    var body: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "circle.lefthalf.filled")
                Text("Bản đồ")
                Spacer()
                Picker("Bản đồ", selection: $settings.theme) {
                    ForEach(WatchSettings.MapTheme.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 120)
            }
            HStack(spacing: 12) {
                IconTile(symbol: "plus.magnifyingglass")
                Text("Thu phóng")
                Spacer()
                Picker("Thu phóng", selection: $settings.zoom) {
                    ForEach(WatchSettings.Zoom.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 160)
            }
            Toggle(isOn: $settings.autoStart) {
                HStack(spacing: 12) {
                    IconTile(symbol: "play.fill")
                    Text("Tự bắt đầu khi nhận lộ trình")
                }
            }
            Toggle(isOn: $settings.vibrate) {
                HStack(spacing: 12) {
                    IconTile(symbol: "iphone.radiowaves.left.and.right")
                    Text("Rung trước chỗ rẽ")
                }
            }
            Toggle(isOn: $settings.keepScreenOn) {
                HStack(spacing: 12) {
                    IconTile(symbol: "sun.max.fill")
                    Text("Giữ màn hình sáng khi chỉ đường")
                }
            }
        } header: {
            Text("Trên đồng hồ")
        } footer: {
            Text("Được gửi sang đồng hồ cùng lộ trình khi bạn bấm \"Gửi lên đồng hồ\". Bản đồ sáng tốn pin hơn bản đồ tối.")
        }
        .tint(Theme.teal)
    }
}
