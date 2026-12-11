import CoreLocation
import SwiftUI
import UserNotifications

/// Settings tab: grouped rows with coloured icons; permissions shown as coloured labels.
struct SettingsScreen: View {
    @ObservedObject var nav: NavModel
    @ObservedObject var location: LocationManager
    @ObservedObject var link: HuaweiWatchLink
    @ObservedObject private var proStore = ProStore.shared
    @Binding var defaultMode: String

    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var versionTapCount = 0
    @State private var lastVersionTap = Date.distantPast
    @State private var showLogScreen = false
    @State private var showSimPassAlert = false
    @State private var simPassInput = ""
    @State private var simPassError = false
    @AppStorage(L10n.key) private var appLanguage = "system"
    @AppStorage("routeSimEnabled") private var routeSimEnabled = false
    @AppStorage(VoiceGuidance.enabledKey) private var voiceEnabled = true

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                proSection
                watchSection
                OfflineMapSection(manager: OfflineMapManager.shared)
                languageSection
                GameMode25DSection(settings: nav.watchSettings, nav: nav)
                WatchSettingsSection(settings: nav.watchSettings, nav: nav)
                navigationSection
                permissionsSection
                aboutSection
                Color.clear
                    .frame(height: Theme.tabBarClearance - 30)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L("Cài đặt", "Settings"))
            .navigationDestination(isPresented: $showLogScreen) {
                WatchLogScreen(link: link)
            }
            .alert(L("Mật khẩu chế độ Test", "Test mode password"), isPresented: $showSimPassAlert) {
                SecureField(L("Nhập mật khẩu", "Enter password"), text: $simPassInput)
                Button(L("Xác nhận", "Confirm")) {
                    if simPassInput.trimmingCharacters(in: .whitespacesAndNewlines) == "govia2026" {
                        routeSimEnabled = true
                        simPassError = false
                    } else {
                        simPassError = true
                    }
                    simPassInput = ""
                }
                Button(L("Hủy", "Cancel"), role: .cancel) {
                    simPassInput = ""
                }
            } message: {
                Text(simPassError
                     ? L("Mật khẩu không đúng. Vui lòng thử lại.", "Incorrect password. Please try again.")
                     : L("Nhập mật khẩu để bật chế độ giả lập chạy tuyến.", "Enter the password to enable Route Simulator."))
            }
        }
        .onAppear(perform: refreshNotifications)
        .onChange(of: scenePhase) { phase in
            if phase == .active { refreshNotifications() }
        }
    }

    // MARK: Sections

    private var proSection: some View {
        Section {
            Button {
                proStore.showPaywall = true
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.gradient)
                            .frame(width: 44, height: 44)
                        Image(systemName: proStore.isLifetime ? "checkmark.seal.fill" : "crown.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("GoVia Pro")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text(proSubtitle)
                            .font(.caption)
                            .foregroundStyle(proStore.isLifetime || proStore.isTrialActive ? Theme.teal : .secondary)
                    }
                    Spacer(minLength: 0)
                    if !proStore.isLifetime {
                        Text(proStore.priceText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.teal)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
    }

    private var proSubtitle: String {
        if proStore.isLifetime {
            return L("Đã mở khóa trọn đời", "Lifetime unlocked")
        }
        if proStore.isTrialActive {
            return L("Đang dùng thử miễn phí · còn \(proStore.trialDaysLeft) ngày", "Free trial · \(proStore.trialDaysLeft) day(s) left")
        }
        if proStore.canStartTrial {
            return L("Dùng thử 7 ngày miễn phí · Trọn đời \(proStore.priceText)", "7-day free trial · Lifetime \(proStore.priceText)")
        }
        return L("Mở khóa gửi lộ trình lên đồng hồ trọn đời", "Unlock unlimited watch sync for life")
    }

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
                    Button(link.watchName == nil ? L("Kết nối", "Connect") : L("Kiểm tra", "Check")) {
                        Task { await link.connect() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 6)
            if link.availableWatches.count > 1 {
                ForEach(link.availableWatches, id: \.self) { name in
                    Button {
                        link.selectWatch(name)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "applewatch")
                                .font(.subheadline)
                                .foregroundStyle(name == link.watchName ? Color.accentColor : .secondary)
                            Text(name)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            Spacer()
                            if name == link.watchName {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var languageSection: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "globe")
                Text(L("Ngôn ngữ", "Language"))
                Spacer()
                Picker(L("Ngôn ngữ", "Language"), selection: $appLanguage) {
                    Text(L("Theo máy", "System")).tag("system")
                    Text("Tiếng Việt").tag("vi")
                    Text("English").tag("en")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .onChange(of: appLanguage) { _ in nav.watchSettings.languageChanged() }
            }
        } footer: {
            Text(L("Áp dụng cho app iPhone và cả app trên đồng hồ (gửi kèm lộ trình).",
                   "Used by the iPhone app and the watch app (sent with the route)."))
        }
    }

    private var navigationSection: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "scooter", color: Theme.teal)
                Text(L("Phương tiện mặc định", "Default vehicle"))
                Spacer()
                Picker(L("Phương tiện mặc định", "Default vehicle"), selection: $defaultMode) {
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
            Toggle(isOn: $voiceEnabled) {
                HStack(spacing: 12) {
                    IconTile(symbol: "speaker.wave.2.fill", color: Theme.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Dẫn đường bằng giọng nói", "Voice guidance"))
                        Text(L("Đọc ngã rẽ tiếng Việt / Anh qua tai nghe & loa", "Spoken turn alerts over Bluetooth & speaker"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: voiceEnabled) { on in
                if !on { VoiceGuidance.shared.stop() }
            }
            HStack(spacing: 12) {
                IconTile(symbol: "bell.badge.fill", color: .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Báo rẽ bằng thông báo", "Turn alerts as notifications"))
                    Text(L("300 m, 60 m trước chỗ rẽ · lệch đường · đến nơi", "300 m, 60 m before turns · off route · arrival"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(
                get: { routeSimEnabled },
                set: { wantOn in
                    if wantOn {
                        simPassInput = ""
                        simPassError = false
                        showSimPassAlert = true
                    } else {
                        routeSimEnabled = false
                    }
                }
            )) {
                HStack(spacing: 12) {
                    IconTile(symbol: "play.circle.fill", color: .purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Giả lập chạy tuyến (Test)", "Route Simulator (Test)"))
                        Text(L("Hiện thanh điều khiển chạy thử tại bàn", "Show desk-testing playback controls on Map"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: routeSimEnabled) { enabled in
                if !enabled { nav.simulator.stop() }
            }
        } header: {
            Text(L("Chỉ đường", "Navigation"))
        }
    }

    private var permissionsSection: some View {
        Section {
            permissionRow("location.fill", .blue, L("Vị trí", "Location"), locationPill)
            permissionRow("bell.fill", .red, L("Thông báo", "Notifications"), notificationPill)
            permissionRow("heart.fill", .pink, "Huawei Health",
                          huaweiPill)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                HStack(spacing: 12) {
                    IconTile(symbol: "gear", color: .gray)
                    Text(L("Mở Cài đặt iPhone", "Open iPhone Settings"))
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
        } header: {
            Text(L("Quyền", "Permissions"))
        } footer: {
            Text(L("Vị trí để tìm đường và báo rẽ khi khoá màn hình. Thông báo để đồng hồ rung báo rẽ.", "Location is used for routing and turn alerts while locked. Notifications let the watch vibrate for turns."))
        }
    }

    private var aboutSection: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "location.north.line.fill", color: Theme.deep)
                Text(L("Phiên bản", "Version"))
                Spacer()
                Text(version).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                let now = Date()
                if now.timeIntervalSince(lastVersionTap) > 1.2 {
                    versionTapCount = 1
                } else {
                    versionTapCount += 1
                }
                lastVersionTap = now
                if versionTapCount >= 3 {
                    versionTapCount = 0
                    showLogScreen = true
                }
            }
            // Opens the Telegram app when installed, otherwise the web page.
            if let url = URL(string: "https://t.me/goviasupport") {
                Link(destination: url) {
                    HStack(spacing: 12) {
                        IconTile(symbol: "paperplane.fill", color: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Nhóm hỗ trợ Telegram", "Telegram support group")).foregroundStyle(.primary)
                            Text(L("Hỏi đáp, báo lỗi, góp ý", "Questions, bug reports, feedback"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
            }
            if let url = URL(string: "https://govia-web.vercel.app/privacy") {
                Link(destination: url) {
                    HStack(spacing: 12) {
                        IconTile(symbol: "hand.raised.fill", color: .indigo)
                        Text(L("Chính sách quyền riêng tư", "Privacy policy")).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
            }
        } header: {
            Text(L("Giới thiệu", "About"))
        } footer: {
            Text(L("Bản đồ © OpenStreetMap · OpenFreeMap · Tìm đường OSRM", "Map © OpenStreetMap · OpenFreeMap · Routing OSRM"))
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
        link.isAuthorized ? (L("Đã cho phép", "Allowed"), Color.secondary) : (L("Chưa cho phép", "Not allowed"), Color.orange)
    }

    private var locationPill: (String, Color) {
        switch location.authorization {
        case .authorizedAlways: return (L("Luôn luôn", "Always"), Color.secondary)
        case .authorizedWhenInUse: return (L("Khi dùng app", "While using"), Color.secondary)
        case .denied, .restricted: return (L("Đã tắt", "Off"), Color.red)
        default: return (L("Chưa hỏi", "Not asked"), Color.orange)
        }
    }

    private var notificationPill: (String, Color) {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return (L("Đã cho phép", "Allowed"), Color.secondary)
        case .denied: return (L("Đã tắt", "Off"), Color.red)
        default: return (L("Chưa hỏi", "Not asked"), Color.orange)
        }
    }

    private func refreshNotifications() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { notificationStatus = status }
        }
    }
}

/// Standalone card for choosing the watch navigation view mode (2D Vector, 2D HD Image, or 2.5D Cockpit).
private struct GameMode25DSection: View {
    @ObservedObject var settings: WatchSettings
    @ObservedObject var nav: NavModel

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    IconTile(symbol: settings.hdImageMode || settings.bigPictureMode ? "map.fill" : "car.rear.road.lane", color: Theme.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Chế độ bản đồ đồng hồ", "Watch Map Mode"))
                            .font(.body.weight(.semibold))
                        Text(modeDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Picker(L("Chế độ bản đồ đồng hồ", "Watch Map Mode"), selection: $settings.watchViewMode) {
                    ForEach(WatchSettings.WatchViewMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .onChange(of: settings.watchViewMode) { _ in nav.syncWatchSettingsNow() }

                if settings.watchViewMode == .vector2D {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Nhịp vẽ bản đồ vector (thử)", "Vector redraw interval (test)"))
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 4)
                        Picker("", selection: $settings.vecDt) {
                            ForEach(0..<WatchSettings.vecDtTable.count, id: \.self) { i in
                                Text(i == 0 ? L("Tự động", "Automatic") : "\(WatchSettings.vecDtTable[i]) ms").tag(i)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: settings.vecDt) { _ in nav.syncWatchSettingsNow() }
                    }
                }

                if settings.hdImageMode || settings.bigPictureMode {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Loại bản đồ HD", "HD Map Style"))
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 4)

                        let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                        LazyVGrid(columns: cols, spacing: 10) {
                            ForEach(WatchSettings.HDMapStyle.allCases) { style in
                                HDMapStyleTile(style: style, selected: settings.hdMapStyle == style) {
                                    settings.hdMapStyle = style
                                    nav.syncWatchSettingsNow()
                                }
                            }
                        }

                        if settings.bigPictureMode {
                            Text(L("Định dạng file ảnh (tạm thời)", "Picture file format (temporary)"))
                                .font(.subheadline.weight(.semibold))
                                .padding(.top, 4)
                            Picker("", selection: $settings.pictureFormat) {
                                ForEach(0..<WatchPictureRenderer.formats.count, id: \.self) { i in
                                    Text(WatchPictureRenderer.formats[i].label).tag(i)
                                }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: settings.pictureFormat) { _ in nav.syncWatchSettingsNow() }
                        }
                    }
                }

                if settings.hdImageMode {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Chi tiết bản đồ", "Map Details"))
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 4)

                        Text(L("Chế độ thử gửi ảnh (tạm thời)", "Image send test mode (temporary)"))
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 4)
                        Picker("", selection: $settings.hdTestMode) {
                            ForEach(0..<WatchMapSnapshotter.testModes.count, id: \.self) { i in
                                Text(WatchMapSnapshotter.testModes[i].label).tag(i)
                            }
                        }
                        .pickerStyle(.menu)
                        .onChange(of: settings.hdTestMode) { _ in nav.syncWatchSettingsNow() }

                        HStack(spacing: 10) {
                            HDDetailChip(
                                title: L("Địa điểm", "POIs"),
                                symbol: "mappin.and.ellipse",
                                active: settings.hdShowPOI
                            ) {
                                settings.hdShowPOI.toggle()
                                nav.syncWatchSettingsNow()
                            }
                            HDDetailChip(
                                title: L("Tòa nhà", "Buildings"),
                                symbol: "building.2.fill",
                                active: settings.hdShowBuildings
                            ) {
                                settings.hdShowBuildings.toggle()
                                nav.syncWatchSettingsNow()
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text(L("Giao diện dẫn đường", "Navigation View"))
        }
        .tint(Theme.teal)
    }

    private var modeDescription: String {
        switch settings.watchViewMode {
        case .vector2D:
            return L("Vẽ đường vector trực tiếp trên đồng hồ", "Live vector roads drawn on the watch")
        case .cockpit25D:
            return L("Đường cong phối cảnh 2.5D mượt mà & tiết kiệm pin AMOLED (Mặc định)", "Smooth curved 2.5D view & AMOLED battery savings (Default)")
        case .hdImage2D:
            return L("iPhone dựng ảnh bản đồ HD gửi sang đồng hồ — chọn \"Tối đơn giản\" để nhẹ & nhanh nhất", "iPhone streams HD map images — choose \"Simple Dark\" for fastest updates")
        case .bigPicture:
            return L("Thử nghiệm: gửi nguyên một ảnh lớn có tên đường, kéo được bằng ngón tay", "Experimental: one large picture with street names that you can drag")
        }
    }
}

private struct HDMapStyleTile: View {
    let style: WatchSettings.HDMapStyle
    let selected: Bool
    let action: () -> Void

    private var bg: Color {
        switch style {
        case .darkSimple: return Color(red: 0.05, green: 0.06, blue: 0.08)
        case .darkModern: return Color(red: 0.09, green: 0.14, blue: 0.22)
        case .lightModern: return Color(red: 0.88, green: 0.94, blue: 0.97)
        case .lightSimple: return Color(red: 0.94, green: 0.92, blue: 0.89)
        case .satellite: return Color(red: 0.18, green: 0.25, blue: 0.17)
        }
    }

    private var road: Color {
        switch style {
        case .darkSimple: return Color.white.opacity(0.24)
        case .darkModern: return Color(red: 0.28, green: 0.42, blue: 0.58)
        case .lightModern: return Color.white
        case .lightSimple: return Color.white
        case .satellite: return Color(red: 0.72, green: 0.76, blue: 0.68).opacity(0.65)
        }
    }

    private var block: Color {
        switch style {
        case .darkSimple: return Color.white.opacity(0.06)
        case .darkModern: return Color(red: 0.14, green: 0.21, blue: 0.32)
        case .lightModern: return Color(red: 0.76, green: 0.88, blue: 0.94)
        case .lightSimple: return Color(red: 0.87, green: 0.84, blue: 0.80)
        case .satellite: return Color(red: 0.26, green: 0.35, blue: 0.23)
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(bg)
                    // Simple stylized mini-map preview
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3).fill(block)
                            RoundedRectangle(cornerRadius: 3).fill(block)
                        }
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3).fill(block)
                            RoundedRectangle(cornerRadius: 3).fill(block)
                        }
                    }
                    .padding(6)
                    Rectangle().fill(road).frame(height: 3)
                    Rectangle().fill(road).frame(width: 3)
                    // Teal route accent
                    Rectangle()
                        .fill(Theme.teal)
                        .frame(width: 3, height: 22)
                        .offset(y: -8)
                }
                .frame(height: 52)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(selected ? Theme.teal : Color.secondary.opacity(0.25), lineWidth: selected ? 2.5 : 1)
                )

                Text(style.label)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.teal : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(.plain)
    }
}

private struct HDDetailChip: View {
    let title: String
    let symbol: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(active ? Theme.teal.opacity(0.15) : Color.secondary.opacity(0.10))
            .foregroundStyle(active ? Theme.teal : .secondary)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(active ? Theme.teal : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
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
                Text(L("Bản đồ", "Map"))
                Spacer()
                Picker(L("Bản đồ", "Map"), selection: $settings.theme) {
                    ForEach(WatchSettings.MapTheme.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 120)
                .onChange(of: settings.theme) { _ in nav.syncWatchSettingsNow() }
            }
            HStack(spacing: 12) {
                IconTile(symbol: "plus.magnifyingglass")
                Text(L("Thu phóng", "Zoom"))
                Spacer()
                Picker(L("Thu phóng", "Zoom"), selection: $settings.zoom) {
                    ForEach(WatchSettings.Zoom.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 160)
                .onChange(of: settings.zoom) { _ in nav.syncWatchSettingsNow() }
            }
            HStack(spacing: 12) {
                IconTile(symbol: "road.lanes", color: .blue)
                Text(L("Chi tiết đường", "Road detail"))
                Spacer()
                Picker(L("Chi tiết đường", "Road detail"), selection: $settings.roadDetail) {
                    ForEach(WatchSettings.RoadDetail.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .onChange(of: settings.roadDetail) { _ in nav.syncWatchSettingsNow() }
            }
            if settings.roadDetail == .full {
                Toggle(isOn: $settings.showBlocks) {
                    HStack(spacing: 12) {
                        IconTile(symbol: "building.2.fill", color: .indigo)
                        Text(L("Khối nhà phẳng 2D", "2D building blocks"))
                    }
                }
                .onChange(of: settings.showBlocks) { _ in nav.syncWatchSettingsNow() }
            }
            Toggle(isOn: $settings.showAlerts) {
                HStack(spacing: 12) {
                    IconTile(symbol: "exclamationmark.triangle.fill", color: .orange)
                    Text(L("Cảnh báo camera / đèn đỏ", "Camera & traffic light alerts"))
                }
            }
            .onChange(of: settings.showAlerts) { _ in nav.syncWatchSettingsNow() }
            Toggle(isOn: $settings.showStreetNames) {
                HStack(spacing: 12) {
                    IconTile(symbol: "signpost.right.fill", color: .teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Tên đường trên bản đồ", "Street names on map"))
                        Text(L("Mặc định tắt để nhẹ RAM trên Fit 3/4", "Off by default for lower RAM on Fit 3/4"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: settings.showStreetNames) { _ in nav.syncWatchSettingsNow() }
            Toggle(isOn: $settings.showSpeedLimit) {
                HStack(spacing: 12) {
                    IconTile(symbol: "speedometer", color: .red)
                    Text(L("Biển giới hạn tốc độ", "Speed limit sign"))
                }
            }
            .onChange(of: settings.showSpeedLimit) { _ in nav.syncWatchSettingsNow() }
            Toggle(isOn: $settings.showClock) {
                HStack(spacing: 12) {
                    IconTile(symbol: "clock")
                    Text(L("Hiện giờ khi chỉ đường", "Show the time while navigating"))
                }
            }
            .onChange(of: settings.showClock) { _ in nav.syncWatchSettingsNow() }
            HudLayoutPicker(settings: settings) {
                nav.syncWatchSettingsNow()
            }
            WristAnglePicker(settings: settings) {
                nav.syncWatchSettingsNow()
            }
            Toggle(isOn: $settings.autoStart) {
                HStack(spacing: 12) {
                    IconTile(symbol: "play.fill")
                    Text(L("Tự bắt đầu khi nhận lộ trình", "Start when a route arrives"))
                }
            }
            .onChange(of: settings.autoStart) { _ in nav.syncWatchSettingsNow() }
            Toggle(isOn: $settings.vibrate) {
                HStack(spacing: 12) {
                    IconTile(symbol: "iphone.radiowaves.left.and.right")
                    Text(L("Rung trước chỗ rẽ", "Vibrate before turns"))
                }
            }
            .onChange(of: settings.vibrate) { _ in nav.syncWatchSettingsNow() }
            Toggle(isOn: $settings.keepScreenOn) {
                HStack(spacing: 12) {
                    IconTile(symbol: "sun.max.fill")
                    Text(L("Giữ màn hình sáng khi chỉ đường", "Keep screen on while navigating"))
                }
            }
            .onChange(of: settings.keepScreenOn) { _ in nav.syncWatchSettingsNow() }
        } header: {
            Text(L("Trên đồng hồ", "On the watch"))
        } footer: {
            Text(L("Được gửi sang đồng hồ cùng lộ trình khi bạn bấm \"Gửi lên đồng hồ\". Bản đồ sáng tốn pin hơn bản đồ tối.", "Sent to the watch with the route when you tap \"Send to watch\". The light map uses more battery than the dark one."))
        }
        .tint(Theme.teal)
    }
}

/// Offline Vietnam regional map manager (North, Central & Highlands, South).
private struct OfflineMapSection: View {
    @ObservedObject var manager: OfflineMapManager
    @State private var expanded = false

    private var installedCount: Int {
        OfflineMapManager.RegionID.allCases.filter {
            if case .installed = manager.state(for: $0) { return true }
            return false
        }.count
    }

    var body: some View {
        Section {
            Toggle(isOn: $manager.preferOffline) {
                HStack(spacing: 12) {
                    IconTile(symbol: "arrow.down.circle.fill", color: Theme.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Tối ưu tìm đường Việt Nam & Offline", "Vietnam & Offline routing"))
                        Text(L("Tối ưu tuyến xe máy tránh cao tốc tại Việt Nam, tìm đường cực nhanh cả khi không có mạng 4G",
                               "Optimized motorbike routing in Vietnam without highways, works fast even offline"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Text(L("Chọn khu vực tải về (3 miền)", "Download regions (3 areas)"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    if installedCount > 0 {
                        StatusPill(text: "\(installedCount)/3", color: Theme.teal)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                ForEach(OfflineMapManager.RegionID.allCases) { region in
                    regionRow(region)
                }
            }
        } header: {
            Text(L("Bản đồ Việt Nam ngoại tuyến", "Offline Vietnam Maps"))
        } footer: {
            Text(L("Gói dữ liệu được tối ưu riêng cho đường phố & hẻm xe máy tại Việt Nam, hỗ trợ tìm đường ngay cả khi mất sóng 4G. Nếu đi qua vùng chưa tải, app tự động chuyển sang tìm đường trực tuyến.",
                   "Optimized for Vietnam streets and motorbike routes, working even without cellular signal. Routes outside downloaded regions automatically use online routing."))
        }
        .tint(Theme.teal)
        .task {
            if manager.remoteManifest == nil {
                await manager.fetchCatalog()
            }
        }
    }

    @ViewBuilder
    private func regionRow(_ region: OfflineMapManager.RegionID) -> some View {
        let st = manager.state(for: region)
        let info = manager.info(for: region)
        let subtitle = info?.subtitle ?? region.defaultSubtitle

        switch st {
        case .notInstalled:
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(region.displayName)
                        .font(.subheadline.weight(.semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let info {
                        Text(OfflineMapManager.formatBytes(info.sizeBytes))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 6)
                Button(L("Tải về", "Download")) {
                    manager.startDownload(region: region)
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(Theme.teal)
            }
            .padding(.vertical, 2)

        case .checking:
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(region.displayName).font(.subheadline.weight(.semibold))
                    Text(L("Đang chuẩn bị tải…", "Preparing download…"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                ProgressView()
            }
            .padding(.vertical, 2)

        case .downloading(let progress, let written, let total):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("\(region.displayName) · \(Int((progress * 100).rounded()))%")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(L("Hủy", "Cancel"), role: .cancel) {
                        manager.cancelDownload(region: region)
                    }
                    .font(.caption.weight(.semibold))
                }
                ProgressView(value: progress)
                    .tint(Theme.teal)
                Text("\(OfflineMapManager.formatBytes(written)) / \(total > 0 ? OfflineMapManager.formatBytes(total) : "…")")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

        case .installed(let version, let sizeBytes):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(region.displayName)
                        .font(.subheadline.weight(.semibold))
                    Text(L("Đã tải · \(OfflineMapManager.formatBytes(sizeBytes)) · \(version)",
                           "Downloaded · \(OfflineMapManager.formatBytes(sizeBytes)) · \(version)"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                if manager.hasUpdate(for: region) {
                    Button(L("Cập nhật", "Update")) {
                        manager.startDownload(region: region)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.teal)
                }
                Button(role: .destructive) {
                    manager.deleteRegion(region)
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L("Xóa \(region.displayName)", "Delete \(region.displayName)"))
            }
            .padding(.vertical, 2)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(region.displayName).font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(L("Thử lại", "Retry")) {
                        manager.startDownload(region: region)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.teal)
                }
                Text(message)
                    .font(.caption).foregroundStyle(.red)
            }
            .padding(.vertical, 2)
        }
    }
}

/// Diagnostic log viewer moved out of the Watch tab into Settings -> Log.
private struct WatchLogScreen: View {
    @ObservedObject var link: HuaweiWatchLink
    @State private var copied = false

    var body: some View {
        ScrollView {
            if link.sdkLog.isEmpty {
                Text(L("Chưa có log nào.", "No log entries yet."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            } else {
                Text(link.sdkLog.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(L("Log kết nối", "Connection log"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(copied ? L("Đã chép", "Copied") : L("Sao chép", "Copy")) {
                    UIPasteboard.general.string = link.sdkLog.joined(separator: "\n")
                    copied = true
                }
                .disabled(link.sdkLog.isEmpty)
            }
        }
    }
}
