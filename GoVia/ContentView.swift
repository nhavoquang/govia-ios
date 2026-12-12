import CoreLocation
import SwiftUI

enum AppTab: Hashable { case map, watch, settings }

/// Root: three screens and a floating tab bar. The models live here so every screen shares them.
struct ContentView: View {
    @StateObject private var location = LocationManager()
    @StateObject private var nav = NavModel()
    @ObservedObject private var proStore = ProStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: AppTab = .map
    @State private var keyboardUp = false
    @AppStorage("defaultMode") private var defaultMode = TravelMode.moto.rawValue
    @AppStorage("routeSimEnabled") private var routeSimEnabled = false
    @AppStorage("onboardingDone") private var onboardingDone = false
    /// Cài đặt > Ngôn ngữ. Changing it rebuilds the screens (the route and models are kept).
    @AppStorage(L10n.key) private var appLanguage = "system"

    var body: some View {
        ZStack(alignment: .bottom) {
            // The map stays alive under the other tabs, so it keeps its camera and route.
            MapScreen(nav: nav, location: location, keyboardUp: $keyboardUp, openWatch: { tab = .watch },
                      openAppSettings: { tab = .settings })
                .overlay(alignment: .bottom) {
                    // The watch's map pictures take a while: say so here, so nobody just waits at the watch.
                    if tab == .map && nav.watchMapLoading && !keyboardUp {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(L("Đang gửi bản đồ lên đồng hồ…", "Sending the map to the watch…"))
                                .font(.footnote.weight(.semibold))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 250)
                        .transition(.opacity)
                    }
                }
                .alert(L("Tải bản đồ cho xe máy?", "Download the motorbike map?"),
                       isPresented: Binding(get: { nav.offerOfflineRegion != nil }, set: { if !$0 { nav.offerOfflineRegion = nil } })) {
                    Button(L("Tải về", "Download")) {
                        if let region = nav.offerOfflineRegion {
                            OfflineMapManager.shared.preferOffline = true
                            OfflineMapManager.shared.startDownload(region: region)
                        }
                        nav.offerOfflineRegion = nil
                    }
                    Button(L("Để sau", "Later"), role: .cancel) { nav.offerOfflineRegion = nil }
                } message: {
                    Text(L("Bản đồ \(nav.offerOfflineRegion?.displayName ?? "") giúp tìm đường xe máy nhanh hơn, đi được các kiệt, hẻm và dùng được khi mất mạng. Có thể xoá trong Cài đặt.",
                           "The \(nav.offerOfflineRegion?.displayName ?? "") map routes motorbikes faster, through alleys, and without a connection. You can delete it in Settings."))
                }

            if tab == .map && routeSimEnabled && nav.route != nil && !keyboardUp {
                RouteSimulatorPanel(sim: nav.simulator)
                    .padding(.bottom, 180)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            if tab == .watch {
                WatchScreen(nav: nav, link: nav.watchLink, openMap: { tab = .map })
                    .transition(.opacity)
            } else if tab == .settings {
                SettingsScreen(nav: nav, location: location, link: nav.watchLink, defaultMode: $defaultMode)
                    .transition(.opacity)
            }

            if !keyboardUp {
                FloatingTabBar(tab: $tab, link: nav.watchLink)
                    .padding(.bottom, -12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .id(appLanguage)
        .environment(\.locale, Locale(identifier: L10n.code))
        .tint(Theme.teal)
        .animation(.easeInOut(duration: 0.2), value: keyboardUp)
        .animation(.easeInOut(duration: 0.18), value: tab)
        .onChange(of: scenePhase) { nav.appActive($0 == .active) }
        .onAppear {
            nav.appActive(true)
            location.start()
            if let mode = TravelMode(rawValue: defaultMode) { nav.mode = mode }
        }
        .onChange(of: location.location) { loc in
            if let loc, !nav.simulator.isActive { nav.streamWatchLocation(loc) }
        }
        .onOpenURL { url in
            if url.scheme == "govia" {
                tab = .map
                openSharedURL(url)
            } else {
                // Huawei Health returns here after the user authorizes GoVia.
                nav.watchLink.handleOpenURL(url)
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { !onboardingDone },
            set: { if !$0 { onboardingDone = true } }
        )) {
            OnboardingFlowView {
                onboardingDone = true
            }
        }
        .sheet(isPresented: $proStore.showPaywall) {
            ProPaywallView(isModal: true)
        }
    }

    /// govia://open?text=... comes from the GoVia share extension (Google Maps > Share > GoVia).
    @MainActor private func openSharedURL(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let text = items.first(where: { $0.name == "text" })?.value, !text.isEmpty else { return }
        Task { @MainActor in
            // On a cold start, give GPS a moment so the route starts from where you are.
            for _ in 0..<15 where location.location == nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            nav.openShared(text, from: location.location)
        }
    }
}

// MARK: - Tab bar

struct FloatingTabBar: View {
    @Binding var tab: AppTab
    @ObservedObject var link: HuaweiWatchLink
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 6) {
            item(.watch, L("Đồng hồ", "Watch"), "applewatch", badge: WatchState(link: link).color)
            item(.map, L("Bản đồ", "Map"), "map", badge: nil)
            item(.settings, L("Cài đặt", "Settings"), "gearshape", badge: nil)
        }
        .padding(7)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
        .padding(.horizontal, 20)
    }

    /// Unselected tabs are icons only; the selected one grows into a pill with its name (like the user's other app).
    private func item(_ value: AppTab, _ title: String, _ symbol: String, badge: Color?) -> some View {
        let selected = tab == value
        return Button {
            guard tab != value else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.38, dampingFraction: 0.75)) { tab = value }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .font(.system(size: 21, weight: .semibold))
                    .scaleEffect(selected ? 1.08 : 1)
                    .overlay(alignment: .topTrailing) {
                        if let badge {
                            Circle().fill(badge).frame(width: 9, height: 9)
                                .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
                                .offset(x: 4, y: -3)
                        }
                    }
                if selected {
                    Text(title)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                }
            }
            // Neutral colours: the selected tab is just brighter, no accent colour.
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, selected ? 22 : 0)
            .frame(height: 52)
            .frame(maxWidth: selected ? nil : .infinity)
            .background {
                // One highlight that slides and stretches between the tabs.
                if selected {
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Watch connection summarised for chips, badges and cards.
/// Orange: no watch. Yellow: watch found, GoVia on it has not answered. Green: both talk.
@MainActor
struct WatchState {
    let link: HuaweiWatchLink

    var color: Color {
        guard link.watchName != nil else { return .orange }
        return link.appReachable ? .green : .yellow
    }

    var title: String {
        guard let name = link.watchName else { return L("Chưa kết nối đồng hồ", "Watch not connected") }
        return name
    }

    var subtitle: String {
        if let problem = link.setupProblem { return problem }
        guard link.watchName != nil else { return link.statusText }
        return link.appReachable ? L("Đã kết nối · GoVia đang mở", "Connected · GoVia is open") : L("Hãy mở GoVia trên đồng hồ", "Open GoVia on the watch")
    }

    var short: String {
        guard let name = link.watchName else { return L("Chưa kết nối", "Not connected") }
        return link.appReachable ? name : L("\(name) · chưa mở GoVia", "\(name) · GoVia not open")
    }
}

// MARK: - Map screen

struct MapScreen: View {
    @ObservedObject var nav: NavModel
    @ObservedObject var location: LocationManager
    @ObservedObject private var favStore = FavoriteStore.shared
    @Binding var keyboardUp: Bool
    var openWatch: () -> Void
    var openAppSettings: () -> Void = {}

    @State private var recenterToken = 0
    @State private var isFollowingUser = false
    @State private var showWatchPreview = false
    @State private var cardCollapsed = false
    @State private var presetHint: String?
    @StateObject private var completer = SearchCompleter()
    @FocusState private var searchFocused: Bool

    private var mapTopInset: CGFloat {
        nav.isPhoneNavActive ? 145 : 64
    }

    private var mapBottomInset: CGFloat {
        if searchFocused { return 0 }
        if nav.destination == nil { return 120 }
        return cardCollapsed ? 150 : 300
    }

    /// Effective heading for heading-up camera rotation:
    /// - Route Simulator: bearing along simulated route (`lastLiveLocation.course`)
    /// - Real riding (`speed >= 1.5 m/s` & valid `course`): GPS `course` (immune to bike magnetic interference)
    /// - Stationary / slow (`speed < 1.5 m/s`): phone compass (`CLHeading`)
    private var effectiveHeading: Double? {
        if nav.simulator.isActive {
            if let c = nav.lastLiveLocation?.course, c >= 0 { return c }
            return nil
        }
        if let loc = location.location, loc.speed >= 1.5, loc.course >= 0 {
            return loc.course
        }
        return location.headingDeg
    }

    var body: some View {
        ZStack(alignment: .top) {
            MapView(destination: nav.destination,
                    route: nav.route?.coordinates ?? [],
                    routeVersion: nav.routeVersion,
                    alternatives: nav.alternatives.map(\.coordinates),
                    selectedRoute: nav.selectedRoute,
                    alternativesVersion: nav.alternativesVersion,
                    onSelectRoute: { nav.selectRoute($0) },
                    recenterToken: recenterToken,
                    userLocation: (nav.lastLiveLocation ?? location.location)?.coordinate,
                    liveLocation: nav.lastLiveLocation ?? location.location,
                    effectiveHeading: effectiveHeading,
                    isFollowingUser: isFollowingUser,
                    isNavigating: nav.isPhoneNavActive,
                    signals: nav.mapSignals,
                    speedSigns: nav.mapSpeedSigns,
                    alertsVersion: nav.mapAlertsVersion,
                    topInset: mapTopInset,
                    bottomInset: mapBottomInset,
                    onUserGesture: { isFollowingUser = false },
                    onPick: { coordinate in
                        searchFocused = false
                        nav.setDestination(coordinate, from: location.location)
                    })
                .ignoresSafeArea()

            // Tapping anywhere outside the search box and its lists hides the keyboard.
            if searchFocused {
                Color.black.opacity(0.25)
                    .ignoresSafeArea()
                    .onTapGesture { searchFocused = false }
                    .transition(.opacity)
            }

            VStack(alignment: .leading, spacing: 10) {
                if nav.isPhoneNavActive && !searchFocused {
                    NavTopTurnBanner(
                        turn: nav.activeTurn,
                        nextTurn: nav.nextTurn,
                        distanceMeters: nav.distanceToTurn,
                        fallbackDestination: nav.destinationName
                    )
                    NavLeftHudColumn(
                        speedKmh: nav.currentSpeedKmh,
                        speedLimit: nav.currentSpeedLimit,
                        alert: nav.upcomingAlert
                    )
                } else {
                    searchBar
                    if !searchFocused && nav.results.isEmpty && nav.destination == nil {
                        FavoriteShortcutBar(
                            store: favStore,
                            onSelect: { saved in
                                nav.choose(saved.toPlace(), from: location.location)
                            },
                            onSetupHint: { kind in
                                let lbl = kind == .home ? L("Nhà", "Home") : L("Công ty", "Work")
                                presetHint = L("Tìm địa chỉ rồi bấm nút ★ trên thẻ lộ trình để đặt làm \(lbl).",
                                               "Search a place, then tap ★ on the route card to set it as \(lbl).")
                                searchFocused = true
                            }
                        )
                    }
                    if let hint = presetHint, searchFocused {
                        Label(hint, systemImage: "star.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.teal)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if !nav.results.isEmpty {
                        resultsList
                    } else if searchFocused && nav.searchText.isEmpty && !nav.recents.items.isEmpty {
                        RecentList(recents: nav.recents) { place in
                            searchFocused = false
                            nav.choose(place, from: location.location)
                        }
                    } else if searchFocused && !completer.suggestions.isEmpty {
                        suggestionList
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
        }
        .animation(.easeInOut(duration: 0.2), value: searchFocused)
        .animation(.spring(response: 0.35, dampingFraction: 0.84), value: cardCollapsed)
        .safeAreaInset(edge: .bottom) {
            if !searchFocused {
                VStack(alignment: .trailing, spacing: 12) {
                    locateButton
                    bottomCard
                }
                .padding(.horizontal, 12)
                .padding(.bottom, Theme.tabBarClearance - 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: searchFocused) { keyboardUp = $0 }
        .onChange(of: nav.watchNavigating) { active in
            if active {
                isFollowingUser = true
                cardCollapsed = true
            }
        }
        .onChange(of: nav.simulator.isActive) { active in
            if active {
                isFollowingUser = true
                cardCollapsed = true
            }
        }
        .onChange(of: nav.guidance.isActive) { active in
            if active {
                isFollowingUser = true
                cardCollapsed = true
            }
        }
        .onChange(of: location.location) { loc in
            if let loc, nav.isPhoneNavActive, !nav.simulator.isActive {
                nav.updatePhoneHud(at: loc)
            }
        }
        .sheet(isPresented: $showWatchPreview) {
            if let watchRoute = nav.watchRoute {
                WatchPreviewView(route: watchRoute)
                    .presentationDetents([.medium])
            }
        }
    }

    private var locateButton: some View {
        Button {
            isFollowingUser = true
            recenterToken += 1
        } label: {
            Image(systemName: isFollowingUser ? "location.north.fill" : "location.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isFollowingUser ? Theme.teal : Color.primary)
                .frame(width: 48, height: 48)
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        }
        .accessibilityLabel(L("Về vị trí của tôi", "Go to my location"))
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField(L("Bạn muốn đi đâu?", "Where to?"), text: $nav.searchText)
                .font(.system(.body, design: .rounded))
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit {
                    completer.clear()
                    nav.runSearch(near: location.location?.coordinate, from: location.location)
                }
                .onChange(of: nav.searchText) { text in
                    guard searchFocused else { return }
                    if !nav.results.isEmpty { nav.results = [] }
                    completer.update(text, near: location.location?.coordinate)
                }
            if nav.isSearching {
                ProgressView()
            } else if !nav.searchText.isEmpty || nav.destination != nil {
                Button {
                    nav.clear()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel(L("Xoá", "Clear"))
            }
            if searchFocused {
                Button(L("Huỷ", "Cancel")) {
                    searchFocused = false
                    completer.clear()
                }
                .font(.subheadline.weight(.semibold))
            } else {
                watchDot
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 54)
        .floatingCard(radius: 27)
    }

    private var watchDot: some View {
        WatchDot(link: nav.watchLink, action: openWatch)
    }

    private var suggestionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(completer.suggestions) { suggestion in
                    Button {
                        searchFocused = false
                        Task { @MainActor in
                            nav.isSearching = true
                            let place = await completer.resolve(suggestion)
                            nav.isSearching = false
                            completer.clear()
                            if let place {
                                nav.choose(place, from: location.location)
                            } else {
                                nav.searchText = suggestion.title
                                nav.runSearch(near: location.location?.coordinate, from: location.location)
                            }
                        }
                    } label: {
                        PlaceRow(symbol: "mappin.and.ellipse", color: Theme.teal,
                                 title: suggestion.title,
                                 detail: suggestion.subtitle,
                                 distanceText: suggestion.coordinate.flatMap { distanceBadge(to: $0) })
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 60)
                }
            }
        }
        .frame(height: min(CGFloat(completer.suggestions.count) * 70, 340))
        .scrollDismissesKeyboard(.immediately)
        .floatingCard(radius: 20)
    }

    private var resultsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(nav.results) { place in
                    Button {
                        searchFocused = false
                        nav.choose(place, from: location.location)
                    } label: {
                        PlaceRow(symbol: "mappin", color: .secondary,
                                 title: place.name, detail: place.detail,
                                 distanceText: distanceBadge(to: place.coordinate))
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 60)
                }
            }
        }
        .frame(maxHeight: 300)
        .scrollDismissesKeyboard(.immediately)
        .floatingCard(radius: 20)
    }

    private func distanceBadge(to target: CLLocationCoordinate2D) -> String? {
        guard let here = location.location else { return nil }
        let d = here.distance(from: CLLocation(latitude: target.latitude, longitude: target.longitude))
        return NavModel.distanceText(d)
    }

    // MARK: Bottom card

    @ViewBuilder
    private var bottomCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if location.authorization == .denied || location.authorization == .restricted {
                HStack(spacing: 10) {
                    IconTile(symbol: "location.slash.fill", color: .orange)
                    Text(L("Cần quyền Vị trí để tìm đường từ chỗ bạn đứng.", "Location access is needed to route from where you are."))
                        .font(.footnote)
                    Spacer(minLength: 4)
                    Button(L("Mở", "Open")) { openSettings() }
                        .font(.footnote.weight(.semibold))
                }
            }
            if nav.destination == nil {
                idleContent
            } else {
                routeContent
            }
            if let error = nav.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if !cardCollapsed || nav.destination == nil {
                Text("© OpenStreetMap · OpenFreeMap · Valhalla")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.bottom, -8)
            }
        }
        .padding(.horizontal, cardCollapsed && nav.destination != nil ? 16 : 18)
        .padding(.vertical, cardCollapsed && nav.destination != nil ? 13 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .floatingCard(radius: cardCollapsed && nav.destination != nil ? 24 : 28)
    }

    /// No destination yet: a greeting and the recent places as one-tap chips.
    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Đi đâu hôm nay?", "Where to today?"))
                .font(.system(.title3, design: .rounded).weight(.bold))
            if nav.recents.items.isEmpty {
                Text(L("Tìm địa chỉ, hoặc nhấn giữ trên bản đồ để chọn điểm đến.", "Search an address, or long-press the map to pick a destination."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(nav.recents.items.prefix(8)) { item in
                            Button {
                                nav.choose(item.place, from: location.location)
                            } label: {
                                Label(item.name, systemImage: "clock.arrow.circlepath")
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(Color.primary.opacity(0.07), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var routeContent: some View {
        VStack(alignment: .leading, spacing: cardCollapsed ? 0 : 14) {
            if cardCollapsed {
                collapsedRouteBar
            } else {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(nav.destinationName.isEmpty ? L("Điểm đã chọn", "Selected place") : nav.destinationName)
                            .font(.system(.title3, design: .rounded).weight(.bold))
                            .lineLimit(2)
                        routeMeta
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        if let dest = nav.destination {
                            let isFav = favStore.isSavedFavorite(near: dest)
                            Menu {
                                Button {
                                    favStore.toggleFavorite(name: nav.destinationName, coordinate: dest)
                                } label: {
                                    Label(isFav ? L("Bỏ lưu Yêu thích", "Remove Favourite") : L("Lưu vào Yêu thích", "Save to Favourites"),
                                          systemImage: isFav ? "star.slash" : "star.fill")
                                }
                                Button {
                                    favStore.setPreset(.home, name: nav.destinationName, coordinate: dest)
                                    presetHint = nil
                                } label: {
                                    Label(L("Đặt làm Nhà", "Set as Home"), systemImage: "house.fill")
                                }
                                Button {
                                    favStore.setPreset(.work, name: nav.destinationName, coordinate: dest)
                                    presetHint = nil
                                } label: {
                                    Label(L("Đặt làm Công ty", "Set as Work"), systemImage: "briefcase.fill")
                                }
                            } label: {
                                Image(systemName: isFav ? "star.fill" : "star")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(isFav ? .yellow : .secondary)
                                    .frame(width: 34, height: 34)
                                    .background(Color.primary.opacity(0.08), in: Circle())
                            }
                        }
                        ModePicker(mode: $nav.mode)
                            .onChange(of: nav.mode) { _ in nav.recalculate(from: location.location) }
                        collapseToggleButton
                    }
                }

                if nav.alternatives.count > 1 && !nav.isRouting {
                    RouteChoices(routes: nav.alternatives, selected: nav.selectedRoute) { nav.selectRoute($0) }
                }

                Button {
                    nav.sendToWatch()
                    nav.phoneNavStarted = true
                    if let loc = nav.lastLiveLocation ?? location.location {
                        nav.updatePhoneHud(at: loc)
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                        isFollowingUser = true
                        cardCollapsed = true
                    }
                } label: {
                    HStack(spacing: 8) {
                        if nav.isSending { ProgressView().tint(.white) } else { Image(systemName: "applewatch.radiowaves.left.and.right") }
                        Text(nav.isSending ? L("Đang gửi...", "Sending...") : L("Gửi lên đồng hồ", "Send to watch"))
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(nav.watchRoute == nil || nav.isSending)

                HStack(spacing: 10) {
                    PhoneGuidanceButton(guidance: nav.guidance,
                                        canStart: nav.route != nil && !nav.isRouting,
                                        start: {
                                            nav.startPhoneGuidance()
                                            nav.phoneNavStarted = true
                                            if let loc = nav.lastLiveLocation ?? location.location {
                                                nav.updatePhoneHud(at: loc)
                                            }
                                            withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                                                isFollowingUser = true
                                                cardCollapsed = true
                                            }
                                        })
                    Button {
                        showWatchPreview = true
                    } label: {
                        Label(L("Xem trước", "Preview"), systemImage: "eye")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(nav.watchRoute == nil)
                }

                PhoneGuidanceStatus(guidance: nav.guidance)

                // Online, motorbikes are routed as cars: alleys marked "motorcycles only" are left out.
                if nav.mode == .moto && !ValhallaRouter.shared.isAvailable {
                    Button(action: openAppSettings) {
                        Label(L("Tải bản đồ offline để xe máy đi được các kiệt, hẻm", "Download the offline map so motorbikes can use alleys"),
                              systemImage: "arrow.down.circle")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                }

                if let status = nav.sendStatus {
                    Label(status, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var collapseToggleButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                cardCollapsed.toggle()
            }
        } label: {
            Image(systemName: cardCollapsed ? "chevron.up" : "chevron.down")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(cardCollapsed ? L("Mở rộng", "Expand") : L("Thu gọn", "Collapse"))
    }

    private var etaClockText: String {
        let secs = nav.isPhoneNavActive ? nav.remainingDuration : (nav.route?.duration ?? 0)
        let eta = Date().addingTimeInterval(max(60, secs))
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: eta)
    }

    private var collapsedRouteBar: some View {
        let remDist = nav.isPhoneNavActive && nav.remainingDistance > 0 ? nav.remainingDistance : (nav.route?.distance ?? 0)
        let remDur = nav.isPhoneNavActive && nav.remainingDuration > 0 ? nav.remainingDuration : (nav.route?.duration ?? 0)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(etaClockText)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.teal)
                    .monospacedDigit()
                Text(L("Giờ đến", "ETA"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Divider().frame(height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(NavModel.durationText(remDur))
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Text(L("Thời gian", "Time"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Divider().frame(height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(NavModel.distanceText(remDist))
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Text(L("Quãng đường", "Distance"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            collapseToggleButton
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                cardCollapsed = false
                nav.clear()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.red.opacity(0.90), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Kết thúc dẫn đường", "End navigation"))
        }
    }

    @ViewBuilder
    private var routeMeta: some View {
        if nav.isRouting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L("Đang tìm đường...", "Finding a route...")).font(.subheadline).foregroundStyle(.secondary)
            }
        } else if let route = nav.route {
            // With several routes the choices below show time and distance instead.
            if nav.alternatives.count <= 1 {
                HStack(spacing: 6) {
                    Text(NavModel.durationText(route.duration))
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(Theme.teal)
                    Text("·").foregroundStyle(.secondary)
                    Text(NavModel.distanceText(route.distance))
                    Text("·").foregroundStyle(.secondary)
                    Text(L("\(route.turns.count) chỗ rẽ", "\(route.turns.count) turns"))
                }
                .font(.subheadline)
            }
            if nav.usedDefaultStart {
                Text(L("Chưa có vị trí, đang xuất phát từ Hồ Hoàn Kiếm.", "No location yet, starting from Hoan Kiem Lake."))
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if nav.watchRoute == nil {
                Text(L("Đang chuẩn bị bản đồ cho đồng hồ...", "Preparing the map for the watch..."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// Up to three routes side by side: time, distance and turns; the chosen one is outlined.
/// Times all come from the same router (OSRM), so they can be compared fairly.
/// The same routes are on the map (chosen in blue, others grey and tappable).
struct RouteChoices: View {
    var routes: [RouteResult]
    var selected: Int
    var select: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(routes.indices, id: \.self) { i in
                let route = routes[i]
                let isOn = i == selected
                Button { select(i) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(NavModel.durationText(route.duration))
                            .font(.system(.subheadline, design: .rounded).weight(.bold))
                            .foregroundStyle(isOn ? Theme.teal : .primary)
                        Text(NavModel.distanceText(route.distance))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        // Routes that follow Apple Maps' suggestion say so.
                        Text(route.source == .apple
                             ? L("\(route.turns.count) rẽ · theo Apple", "\(route.turns.count) turns · via Apple")
                             : (route.source == .valhalla
                                ? L("\(route.turns.count) rẽ · Offline", "\(route.turns.count) turns · Offline")
                                : L("\(route.turns.count) chỗ rẽ", "\(route.turns.count) turns")))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(isOn ? 0.04 : 0.07),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isOn ? Theme.teal : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Tuyến \(i + 1)", "Route \(i + 1)"))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}

/// The watch state at a glance, inside the search bar; opens the Watch tab.
struct WatchDot: View {
    @ObservedObject var link: HuaweiWatchLink
    var action: () -> Void

    var body: some View {
        let state = WatchState(link: link)
        Button(action: action) {
            Image(systemName: "applewatch")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 38, height: 38)
                .background(Color.primary.opacity(0.07), in: Circle())
                .overlay(alignment: .topTrailing) {
                    Circle().fill(state.color).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Đồng hồ: \(state.short)", "Watch: \(state.short)"))
    }
}

/// One row of a place list: tinted icon, prominent title, 2-line detailed address subtitle, optional distance.
struct PlaceRow: View {
    var symbol: String
    var color: Color
    var title: String
    var detail: String
    var distanceText: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Color.primary.opacity(0.74))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if let distanceText, !distanceText.isEmpty {
                Text(distanceText)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.teal)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
    }
}

/// Xe máy / Ô tô as two round icon toggles.
struct ModePicker: View {
    @Binding var mode: TravelMode

    var body: some View {
        HStack(spacing: 4) {
            ForEach(TravelMode.allCases) { item in
                Button {
                    mode = item
                } label: {
                    Image(systemName: item.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(mode == item ? Color(.systemBackground) : Color.secondary)
                        .frame(width: 38, height: 34)
                        .background(mode == item ? Color.primary : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.label)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .animation(.easeOut(duration: 0.15), value: mode)
    }
}

/// "Recent searches": shown when the search box is focused and empty.
struct RecentList: View {
    @ObservedObject var recents: RecentPlaces
    var onPick: (Place) -> Void

    var body: some View {
        if !recents.items.isEmpty { list }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("Gần đây", "Recent")).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button(L("Xoá hết", "Clear all")) { recents.clearAll() }
                    .font(.footnote)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(recents.items) { item in
                        HStack(spacing: 0) {
                            Button {
                                onPick(item.place)
                            } label: {
                                PlaceRow(symbol: "clock.arrow.circlepath", color: .secondary,
                                         title: item.name, detail: item.detail)
                            }
                            .buttonStyle(.plain)
                            Button {
                                recents.remove(item)
                            } label: {
                                Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("Xoá \(item.name)", "Remove \(item.name)"))
                        }
                        Divider().padding(.leading, 60)
                    }
                }
            }
            // As tall as the items (about 62 pt each), at most 300 pt: no empty box under 2 items.
            .frame(height: min(CGFloat(recents.items.count) * 62, 300))
            .scrollDismissesKeyboard(.immediately)
        }
        .floatingCard(radius: 20)
    }
}

/// Start or stop turn-by-turn by iPhone notifications.
struct PhoneGuidanceButton: View {
    @ObservedObject var guidance: PhoneGuidance
    var canStart: Bool
    var start: () -> Void

    var body: some View {
        if guidance.isActive {
            Button {
                guidance.stop()
            } label: {
                Label(L("Dừng", "Stop"), systemImage: "stop.fill")
            }
            .buttonStyle(SoftButtonStyle(tint: .red))
        } else {
            Button(action: start) {
                Label(L("Báo rẽ", "Turn alerts"), systemImage: "bell.badge.fill")
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(!canStart)
        }
    }
}

/// The current instruction while notification guidance runs.
struct PhoneGuidanceStatus: View {
    @ObservedObject var guidance: PhoneGuidance

    var body: some View {
        if guidance.isActive {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    IconTile(symbol: "arrow.turn.up.right")
                    Text(guidance.statusLine)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                if guidance.notificationsDenied {
                    Text(L("Chưa cho phép thông báo nên đồng hồ sẽ không rung. Bật trong Cài đặt > GoVia > Thông báo.", "Notifications are off, so the watch will not vibrate. Turn them on in Settings > GoVia > Notifications."))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}
