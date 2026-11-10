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
            .navigationTitle("Đồng hồ")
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
                    .fill(Theme.gradient)
                    .frame(width: 112, height: 112)
                    .shadow(color: Theme.teal.opacity(0.45), radius: 20, y: 8)
                Image(systemName: link.watchName == nil ? "applewatch.slash" : "applewatch")
                    .font(.system(size: 50, weight: .semibold))
                    .foregroundStyle(.white)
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
                        Text(link.watchName == nil ? "Kết nối đồng hồ" : "Kiểm tra lại")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(link.isBusy)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    // MARK: Route

    private var routeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("LỘ TRÌNH")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            if let route = nav.route, nav.destination != nil {
                HStack(spacing: 12) {
                    IconTile(symbol: "flag.checkered")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(nav.destinationName.isEmpty ? "Điểm đã chọn" : nav.destinationName)
                            .font(.headline)
                            .lineLimit(1)
                        Text("\(NavModel.distanceText(route.distance)) · \(NavModel.durationText(route.duration)) · \(route.turns.count) chỗ rẽ")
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
                        Label(nav.isSending ? "Đang gửi..." : "Gửi lại", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(nav.watchRoute == nil || nav.isSending)
                    Button {
                        showPreview = true
                    } label: {
                        Label("Xem trước", systemImage: "eye")
                    }
                    .buttonStyle(SoftButtonStyle(tint: .secondary))
                    .disabled(nav.watchRoute == nil)
                }
            } else {
                HStack(spacing: 12) {
                    IconTile(symbol: "map", color: .gray)
                    Text("Chưa chọn điểm đến.")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                Button(action: openMap) {
                    Label("Chọn điểm đến", systemImage: "magnifyingglass")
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
            Text("CÁCH KẾT NỐI")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            step(1, "heart.fill", .red, "Ghép đồng hồ với Huawei Health", "Bật Bluetooth trên iPhone.")
            step(2, "square.and.arrow.down.fill", .blue, "Cài GoVia trên đồng hồ", "Từ AppGallery trong Huawei Health.")
            step(3, "applewatch", Theme.teal, "Mở GoVia trên đồng hồ", "Rồi bấm \"Kết nối đồng hồ\" ở trên.")
            Divider()
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "bell.badge.fill", color: .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Đồng hồ khác?").font(.subheadline.weight(.semibold))
                    Text("Nút \"Báo rẽ\" gửi chỗ rẽ thành thông báo, hiện trên mọi đồng hồ Huawei đã bật thông báo cho GoVia trong Huawei Health.")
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
