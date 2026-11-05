import CoreLocation
import SwiftUI

struct ContentView: View {
    @StateObject private var location = LocationManager()
    @StateObject private var nav = NavModel()
    @State private var recenterToken = 0
    @State private var showWatchPreview = false
    @State private var showWatchSheet = false
    @StateObject private var completer = SearchCompleter()
    @FocusState private var searchFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            MapView(destination: nav.destination,
                    route: nav.route?.coordinates ?? [],
                    routeVersion: nav.routeVersion,
                    recenterToken: recenterToken,
                    userLocation: location.location?.coordinate,
                    onPick: { coordinate in
                        searchFocused = false
                        nav.setDestination(coordinate, from: location.location)
                    })
                .ignoresSafeArea()

            // Tapping anywhere outside the search box and its lists hides the keyboard.
            if searchFocused {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { searchFocused = false }
            }

            VStack(spacing: 8) {
                searchBar
                if !nav.results.isEmpty {
                    resultsList
                } else if searchFocused && nav.searchText.isEmpty && !nav.recents.items.isEmpty {
                    RecentList(recents: nav.recents) { place in
                        searchFocused = false
                        nav.choose(place, from: location.location)
                    }
                } else if searchFocused && !completer.suggestions.isEmpty {
                    suggestionList
                } else if !searchFocused {
                    HStack {
                        WatchChip(link: nav.watchLink) { showWatchSheet = true }
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .overlay(alignment: .bottomTrailing) {
            // Hidden while typing: the keyboard would push it up over the search box.
            if !searchFocused {
            Button {
                recenterToken += 1
            } label: {
                Image(systemName: "location.fill")
                    .font(.title3)
                    .padding(14)
                    .background(.regularMaterial, in: Circle())
            }
            .padding(.trailing, 16)
            .padding(.bottom, nav.destination == nil ? 110 : 250)
            }
        }
        .safeAreaInset(edge: .bottom) {
            bottomPanel
                .contentShape(Rectangle())
                .onTapGesture { searchFocused = false }
        }
        .sheet(isPresented: $showWatchSheet) {
            WatchSheet(link: nav.watchLink)
                .presentationDetents([.height(260)])
        }
        .sheet(isPresented: $showWatchPreview) {
            if let watchRoute = nav.watchRoute {
                WatchPreviewView(route: watchRoute)
                    .presentationDetents([.medium])
            }
        }
        .onAppear { location.start() }
        .onOpenURL { url in
            if url.scheme == "govia" {
                openSharedURL(url)
            } else {
                // Huawei Health returns here after the user authorizes GoVia.
                nav.watchLink.handleOpenURL(url)
            }
        }
    }

    /// govia://open?text=... comes from the GoVia share extension (Google Maps > Share > GoVia).
    @MainActor private func openSharedURL(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let text = items.first(where: { $0.name == "text" })?.value, !text.isEmpty else { return }
        searchFocused = false
        Task { @MainActor in
            // On a cold start, give GPS a moment so the route starts from where you are.
            for _ in 0..<15 where location.location == nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            nav.openShared(text, from: location.location)
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Tìm địa điểm, địa chỉ...", text: $nav.searchText)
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
            }
            if searchFocused {
                Button("Huỷ") {
                    searchFocused = false
                    completer.clear()
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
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
                        HStack(spacing: 12) {
                            Image(systemName: "mappin.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.title).foregroundStyle(.primary).lineLimit(1)
                                if !suggestion.subtitle.isEmpty {
                                    Text(suggestion.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 48)
                }
            }
        }
        .frame(maxHeight: 340)
        .scrollDismissesKeyboard(.immediately)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var resultsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(nav.results) { place in
                    Button {
                        searchFocused = false
                        nav.choose(place, from: location.location)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name).foregroundStyle(.primary)
                            if !place.detail.isEmpty {
                                Text(place.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                    }
                    Divider()
                }
            }
        }
        .frame(maxHeight: 280)
        .scrollDismissesKeyboard(.immediately)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: Bottom panel

    private var bottomPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if location.authorization == .denied || location.authorization == .restricted {
                HStack(spacing: 8) {
                    Image(systemName: "location.slash").foregroundStyle(.orange)
                    Text("GoVia cần quyền Vị trí để tìm đường từ chỗ bạn đứng.")
                        .font(.footnote)
                    Spacer(minLength: 4)
                    Button("Mở Cài đặt") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.footnote)
                    .buttonStyle(.bordered)
                }
            }
            if nav.destination == nil {
                Text("Nhấn giữ trên bản đồ hoặc tìm địa chỉ để chọn điểm đến.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Cách đi", selection: $nav.mode) {
                    ForEach(TravelMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: nav.mode) { _ in nav.recalculate(from: location.location) }

                routeSummary

                HStack(spacing: 10) {
                    Button {
                        nav.sendToWatch()
                    } label: {
                        Label("Gửi sang đồng hồ", systemImage: "applewatch.radiowaves.left.and.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(nav.watchRoute == nil || nav.isSending)

                    Button {
                        showWatchPreview = true
                    } label: {
                        Image(systemName: "eye")
                    }
                    .buttonStyle(.bordered)
                    .disabled(nav.watchRoute == nil)
                }
                .controlSize(.large)


                if let status = nav.sendStatus {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }

            if let error = nav.errorText {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            Text("© OpenStreetMap · OpenFreeMap · OSRM")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16)
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var routeSummary: some View {
        if nav.isRouting {
            HStack {
                ProgressView()
                Text("Đang tìm đường...")
            }
        } else if let route = nav.route {
            VStack(alignment: .leading, spacing: 4) {
                Text(nav.destinationName).font(.headline).lineLimit(1)
                Text("\(NavModel.distanceText(route.distance)) · \(NavModel.durationText(route.duration)) · \(route.turns.count) chỗ rẽ")
                    .font(.subheadline)
                if nav.usedDefaultStart {
                    Text("Chưa có vị trí gần đó, đang xuất phát từ Hồ Hoàn Kiếm.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if nav.watchRoute == nil {
                    Text("Đang chuẩn bị bản đồ cho đồng hồ...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Shows whether the watch is reachable and lets the user connect.
struct WatchStatusRow: View {
    @ObservedObject var link: HuaweiWatchLink

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: link.watchName == nil ? "applewatch.slash" : "applewatch")
                .foregroundStyle(link.watchName == nil ? Color.secondary : Color.green)
            Text(link.setupProblem ?? link.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if link.setupProblem == nil {
                if link.isBusy {
                    ProgressView()
                } else {
                    Button("Kết nối") {
                        Task { await link.connect() }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
            }
        }
    }
}

/// Always-visible watch connection state under the search bar; tap for details.
/// Orange: no watch found. Yellow: watch found but the GoVia watch app has not answered. Green: both talk.
struct WatchChip: View {
    @ObservedObject var link: HuaweiWatchLink
    var onTap: () -> Void

    private var color: Color {
        guard link.watchName != nil else { return .orange }
        return link.appReachable ? .green : .yellow
    }

    private var label: String {
        guard let name = link.watchName else { return "Chưa kết nối đồng hồ" }
        return link.appReachable ? "Đã kết nối: \(name)" : "\(name): chưa mở GoVia"
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Image(systemName: "applewatch")
                Text(label)
                    .lineLimit(1)
                if link.isBusy { ProgressView().controlSize(.mini) }
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Details of the watch connection, with the Connect button.
struct WatchSheet: View {
    @ObservedObject var link: HuaweiWatchLink

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Đồng hồ").font(.title3.bold())
            HStack(spacing: 12) {
                Image(systemName: link.watchName == nil ? "applewatch.slash" : "applewatch")
                    .font(.largeTitle)
                    .foregroundStyle(link.watchName == nil ? Color.secondary : Color.green)
                VStack(alignment: .leading, spacing: 4) {
                    Text(link.watchName ?? "Chưa có đồng hồ").font(.headline)
                    Text(link.setupProblem ?? link.statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Text("GoVia gửi lộ trình qua app Huawei Health. Đồng hồ cần được ghép với Huawei Health và đã cài GoVia.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if link.setupProblem == nil {
                Button {
                    Task { await link.connect() }
                } label: {
                    Label(link.watchName == nil ? "Kết nối" : "Kiểm tra lại", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(link.isBusy)
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// "Tìm kiếm gần đây": shown when the search box is focused and empty.
struct RecentList: View {
    @ObservedObject var recents: RecentPlaces
    var onPick: (Place) -> Void

    var body: some View {
        if !recents.items.isEmpty { list }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Tìm kiếm gần đây").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("Xoá hết") { recents.clearAll() }
                    .font(.footnote)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(recents.items) { item in
                        HStack(spacing: 12) {
                            Button {
                                onPick(item.place)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).foregroundStyle(.primary).lineLimit(1)
                                        if !item.detail.isEmpty {
                                            Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button {
                                recents.remove(item)
                            } label: {
                                Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                        Divider().padding(.leading, 48)
                    }
                }
            }
            // As tall as the items (about 62 pt each), at most 300 pt: no empty box under 2 items.
            .frame(height: min(CGFloat(recents.items.count) * 62, 300))
            .scrollDismissesKeyboard(.immediately)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
