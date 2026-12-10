import SwiftUI

/// Watch tab: connection state, the last route sent, and how the link works.
struct WatchScreen: View {
    @ObservedObject var nav: NavModel
    @ObservedObject var link: HuaweiWatchLink
    var openMap: () -> Void

    @State private var showPreview = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    hero
                    routeCard
                    stepsCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, Theme.tabBarClearance)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(L("Đồng hồ", "Watch"))
        }
        .sheet(isPresented: $showPreview) {
            if let watchRoute = nav.watchRoute {
                WatchPreviewView(route: watchRoute)
                    .presentationDetents([.medium])
            }
        }
    }

    // MARK: Connection

    private var hero: some View {
        let state = WatchState(link: link)
        return VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 112, height: 112)
                Image(systemName: link.watchName == nil ? "applewatch.slash" : "applewatch")
                    .font(.system(size: 50, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .overlay(alignment: .bottomTrailing) {
                Circle().fill(state.color)
                    .frame(width: 24, height: 24)
                    .overlay(Circle().stroke(Color(.secondarySystemGroupedBackground), lineWidth: 4))
                    .offset(x: -4, y: -4)
            }

            VStack(spacing: 4) {
                Text(state.title)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                Text(state.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if link.setupProblem == nil {
                Button {
                    Task { await link.connect() }
                } label: {
                    HStack(spacing: 8) {
                        if link.isBusy { ProgressView().tint(.white) } else { Image(systemName: "arrow.triangle.2.circlepath") }
                        Text(link.watchName == nil ? L("Kết nối đồng hồ", "Connect watch") : L("Kiểm tra lại", "Check again"))
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(link.isBusy)

                if link.availableWatches.count > 1 {
                    VStack(spacing: 8) {
                        ForEach(link.availableWatches, id: \.self) { name in
                            Button {
                                link.selectWatch(name)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "applewatch")
                                        .font(.subheadline)
                                        .foregroundStyle(name == link.watchName ? Color.accentColor : .secondary)
                                    Text(name)
                                        .font(.subheadline.weight(name == link.watchName ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if name == link.watchName {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(name == link.watchName ? 0.10 : 0.04), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 4)
                }

                if link.watchName == nil || !link.isAuthorized {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.teal)
                            .padding(.top, 2)
                        Text(L(
                            "Mẹo: Hãy mở sẵn ứng dụng Huawei Health chạy nền trước khi bấm Kết nối. Nếu lần đầu màn hình đen hoặc chưa hiện trang cấp quyền, quay lại bấm Kết nối thêm 1–2 lần là được.",
                            "Tip: Keep Huawei Health open in the background before tapping Connect. If it opens to a blank screen on the first try, return here and tap Connect 1–2 more times."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    // MARK: Route

    private var routeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("LỘ TRÌNH", "ROUTE"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            if let route = nav.route, nav.destination != nil {
                HStack(spacing: 12) {
                    IconTile(symbol: "flag.checkered")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(nav.destinationName.isEmpty ? L("Điểm đã chọn", "Selected place") : nav.destinationName)
                            .font(.headline)
                            .lineLimit(1)
                        Text(L("\(NavModel.distanceText(route.distance)) · \(NavModel.durationText(route.duration)) · \(route.turns.count) chỗ rẽ", "\(NavModel.distanceText(route.distance)) · \(NavModel.durationText(route.duration)) · \(route.turns.count) turns"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if let status = nav.sendStatus {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button {
                        nav.sendToWatch()
                    } label: {
                        Label(nav.isSending ? L("Đang gửi...", "Sending...") : L("Gửi lại", "Send again"), systemImage: "paperplane.fill")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(nav.watchRoute == nil || nav.isSending)
                    Button {
                        showPreview = true
                    } label: {
                        Label(L("Xem trước", "Preview"), systemImage: "eye")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(nav.watchRoute == nil)
                }
            } else {
                HStack(spacing: 12) {
                    IconTile(symbol: "map", color: .gray)
                    Text(L("Chưa chọn điểm đến.", "No destination yet."))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                Button(action: openMap) {
                    Label(L("Chọn điểm đến", "Choose a destination"), systemImage: "magnifyingglass")
                }
                .buttonStyle(SoftButtonStyle())
            }
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: How it works

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("CÁCH KẾT NỐI", "HOW TO CONNECT"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            step(1, "heart.fill", .red, L("Ghép đồng hồ với Huawei Health", "Pair the watch in Huawei Health"), L("Bật Bluetooth trên iPhone.", "Turn on Bluetooth on the iPhone."))
            step(2, "square.and.arrow.down.fill", .blue, L("Cài GoVia trên đồng hồ", "Install GoVia on the watch"), L("Từ AppGallery trong Huawei Health.", "From AppGallery in Huawei Health."))
            step(3, "applewatch", Theme.teal, L("Mở GoVia trên đồng hồ", "Open GoVia on the watch"), L("Rồi bấm \"Kết nối đồng hồ\" ở trên.", "Then tap \"Connect watch\" above."))
            Divider()
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "bell.badge.fill", color: .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Đồng hồ khác?", "Another watch?")).font(.subheadline.weight(.semibold))
                    Text(L("Nút \"Báo rẽ\" gửi chỗ rẽ thành thông báo, hiện trên mọi đồng hồ Huawei đã bật thông báo cho GoVia trong Huawei Health.", "\"Turn alerts\" sends each turn as a notification, shown on any Huawei watch with GoVia notifications on in Huawei Health."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func step(_ number: Int, _ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(number). \(title)").font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}
