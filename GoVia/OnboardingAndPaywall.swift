import SwiftUI

/// First-launch onboarding flow: Privacy -> Watch setup -> GoVia Pro (7-day trial or Lifetime).
struct OnboardingFlowView: View {
    var onFinish: () -> Void

    @State private var step: Int = 0
    @State private var acceptedPrivacy: Bool = false
    @State private var selectedWatch: String = "huawei"

    var body: some View {
        Group {
            if step == 0 {
                PrivacyOnboardingStep(accepted: $acceptedPrivacy) {
                    withAnimation(.easeInOut(duration: 0.25)) { step = 1 }
                }
            } else if step == 1 {
                WatchOnboardingStep(selected: $selectedWatch) {
                    withAnimation(.easeInOut(duration: 0.25)) { step = 2 }
                }
            } else {
                ProPaywallView(isModal: false, onDismiss: onFinish)
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Step 1: Privacy

private struct PrivacyOnboardingStep: View {
    @Binding var accepted: Bool
    var onContinue: () -> Void
    @State private var showFullPrivacy = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(Theme.teal)
                        .padding(.top, 26)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Quyền riêng tư", "Privacy"))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                        Text(L(
                            "GoVia chỉ sử dụng đúng dữ liệu cần thiết để dẫn đường cho bạn. Đây là bản tóm tắt; chi tiết nằm trong chính sách đầy đủ.",
                            "GoVia uses only the data it needs to guide you. This is a summary; the full policy has the details."
                        ))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }

                    privacyRow(
                        symbol: "location.fill",
                        title: L("Vị trí của bạn", "Your location"),
                        body: L(
                            "Chỉ dùng khi mở ứng dụng và trong suốt chuyến đi để hiển thị bản đồ, tìm đường và chỉ dẫn rẽ. Không bao giờ xin quyền \"Luôn luôn\".",
                            "Used while the app is open and during a trip you start, to show the map, plan routes and give directions. The app never asks for \"Always\" location access."
                        )
                    )
                    privacyRow(
                        symbol: "globe",
                        title: L("Tìm kiếm & dẫn đường", "Search and routing"),
                        body: L(
                            "Địa điểm bạn tìm được xử lý để trả về lộ trình tối ưu cho xe máy và ô tô. Khi tải bản đồ offline, việc tìm đường chạy trực tiếp trên máy.",
                            "Places you search for are used to return motorbike and car routes. With offline maps downloaded, routing runs directly on your iPhone."
                        )
                    )
                    privacyRow(
                        symbol: "applewatch",
                        title: L("Đồng hồ Huawei", "Huawei Watch"),
                        body: L(
                            "Chỉ dẫn rẽ và bản đồ được truyền trực tiếp từ iPhone sang đồng hồ qua Bluetooth và Huawei Health, không đi qua máy chủ trung gian.",
                            "Directions and the map go directly to your watch over Bluetooth and Huawei Health, never through our servers."
                        )
                    )
                    privacyRow(
                        symbol: "eye.slash.fill",
                        title: L("Không quảng cáo, không bán dữ liệu", "No ads, no selling data"),
                        body: L(
                            "Không quảng cáo, không cần tạo tài khoản, không theo dõi và không chia sẻ dữ liệu cá nhân của bạn.",
                            "No ads, no account required, no selling of your data and no tracking."
                        )
                    )

                    Button {
                        showFullPrivacy = true
                    } label: {
                        Label(L("Đọc chính sách bảo mật đầy đủ", "Read the full privacy policy"), systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.teal)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
                .padding(.horizontal, 24)
            }

            VStack(spacing: 14) {
                Button {
                    accepted.toggle()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: accepted ? "checkmark.square.fill" : "square")
                            .font(.system(size: 22))
                            .foregroundStyle(accepted ? Theme.teal : .secondary)
                        Text(L("Tôi đã đọc và đồng ý với chính sách bảo mật", "I have read and agree to the privacy policy"))
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                    }
                }
                .buttonStyle(.plain)

                Button(action: onContinue) {
                    Text(L("Tiếp tục", "Continue"))
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Capsule().fill(Theme.teal).opacity(accepted ? 1 : 0.35))
                }
                .disabled(!accepted)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 22)
            .background(Color(white: 0.08))
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $showFullPrivacy) {
            LegalDocSheet(
                title: L("Chính sách bảo mật", "Privacy Policy"),
                bodyText: LegalCopy.privacy
            )
        }
    }

    private func privacyRow(symbol: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.teal)
                .frame(width: 28, alignment: .center)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(body).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Step 2: Your Watch

private struct WatchOnboardingStep: View {
    @Binding var selected: String
    var onContinue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: "applewatch")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(Theme.teal)
                        .padding(.top, 28)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Đồng hồ của bạn", "Your watch"))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                        Text(L(
                            "Chọn thiết bị bạn đang sử dụng để GoVia tối ưu kết nối và hướng dẫn cài đặt.",
                            "Choose the device you use so GoVia can guide you through connecting it."
                        ))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 0) {
                        watchOption(
                            id: "huawei",
                            badgeText: "H",
                            badgeColor: Color(red: 0.85, green: 0.14, blue: 0.18),
                            title: "Huawei Watch",
                            subtitle: L(
                                "WATCH FIT 3, FIT 4, WATCH GT 4, GT 5 trở lên\nKết nối qua ứng dụng Huawei Health",
                                "WATCH FIT 3, FIT 4, WATCH GT 4, GT 5 and later\nConnects through the Huawei Health app"
                            )
                        )
                        Divider().padding(.leading, 68)
                        watchOption(
                            id: "iphone",
                            badgeSymbol: "iphone",
                            badgeColor: Color(white: 0.25),
                            title: L("Dùng trên iPhone trước", "Use on iPhone first"),
                            subtitle: L(
                                "Dẫn đường trên iPhone, có thể kết nối đồng hồ Huawei bất cứ lúc nào",
                                "Navigate on iPhone now and connect a Huawei watch anytime"
                            )
                        )
                    }
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.11)))

                    if selected == "huawei" {
                        VStack(alignment: .leading, spacing: 12) {
                            Label(L("Mẹo kết nối nhanh lần đầu", "Quick first-time connect tips"), systemImage: "lightbulb.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.teal)

                            tipLine("1", L(
                                "Cài GoVia trên đồng hồ qua mục AppGallery trong ứng dụng Huawei Health.",
                                "Install GoVia on your watch via AppGallery inside the Huawei Health app."
                            ))
                            tipLine("2", L(
                                "Mở sẵn Huawei Health chạy nền (thấy đồng hồ đã kết nối) trước khi bấm Kết nối trong GoVia.",
                                "Open Huawei Health first so it stays running in the background before tapping Connect in GoVia."
                            ))
                            tipLine("3", L(
                                "Nếu lần đầu chuyển sang Huawei Health thấy màn hình đen hoặc chưa hiện trang cấp quyền, chỉ cần quay lại GoVia bấm Kết nối lại 1–2 lần là thành công.",
                                "If Huawei Health opens to a blank/black screen on the first try, simply return to GoVia and tap Connect 1–2 more times."
                            ))
                        }
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Theme.teal.opacity(0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .stroke(Theme.teal.opacity(0.28), lineWidth: 1)
                                )
                        )
                    }

                    Text(L("Bạn có thể thay đổi bất cứ lúc nào trong tab Đồng hồ.", "You can change this any time in the Watch tab."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)
            }

            VStack {
                Button(action: onContinue) {
                    Text(L("Tiếp tục", "Continue"))
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Capsule().fill(Theme.teal))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 22)
            .background(Color(white: 0.08))
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func watchOption(
        id: String,
        badgeText: String? = nil,
        badgeSymbol: String? = nil,
        badgeColor: Color,
        title: String,
        subtitle: String
    ) -> some View {
        let active = selected == id
        return Button {
            selected = id
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(badgeColor).frame(width: 44, height: 44)
                    if let badgeText {
                        Text(badgeText).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    } else if let badgeSymbol {
                        Image(systemName: badgeSymbol).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(active ? Theme.teal : .secondary)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func tipLine(_ num: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(num)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.teal))
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Step 3 / Modal: GoVia Pro Paywall

struct ProPaywallView: View {
    var isModal: Bool = true
    var onDismiss: (() -> Void)? = nil

    @ObservedObject private var store = ProStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showTerms = false
    @State private var showPrivacy = false

    private func close() {
        store.showPaywall = false
        if let onDismiss { onDismiss() } else { dismiss() }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    close()
                } label: {
                    Text(L("Để sau", "Later"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            ScrollView {
                VStack(spacing: 22) {
                    // GoVia emblem
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Theme.gradient)
                            .frame(width: 76, height: 76)
                            .shadow(color: Theme.teal.opacity(0.4), radius: 14, y: 4)
                        Image(systemName: "location.north.fill")
                            .font(.system(size: 36, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .padding(.top, 8)

                    VStack(spacing: 8) {
                        Text("GoVia Pro")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                        Text(L(
                            "Dùng thử miễn phí 7 ngày, sau đó mua một lần dùng trọn đời.",
                            "Try it free for 7 days, then buy once to keep it for good."
                        ))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        featureRow(
                            symbol: "location.north.fill",
                            text: L(
                                "Dẫn đường xe máy tránh cao tốc & bản đồ Offline 3 miền",
                                "Motorbike navigation avoiding expressways & 3-region offline maps"
                            )
                        )
                        featureRow(
                            symbol: "applewatch",
                            text: L(
                                "Chỉ đường 2D & 2.5D trực tiếp trên đồng hồ Huawei",
                                "2D & 2.5D turn-by-turn directions right on your Huawei watch"
                            )
                        )
                        featureRow(
                            symbol: "star.fill",
                            text: L(
                                "Lưu địa điểm yêu thích & chọn điểm đến trên bản đồ",
                                "Save favourite places and pick destinations on the map"
                            )
                        )
                        featureRow(
                            symbol: "hand.raised.fill",
                            text: L(
                                "Không quảng cáo, không tài khoản, không theo dõi",
                                "No ads, no account, no tracking"
                            )
                        )
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 6)
                }
                .padding(.bottom, 20)
            }

            // Bottom purchase dock
            VStack(spacing: 12) {
                if store.isLifetime {
                    Label(L("Bạn đã sở hữu GoVia Pro trọn đời", "You already own GoVia Pro Lifetime"), systemImage: "checkmark.seal.fill")
                        .font(.headline)
                        .foregroundStyle(Theme.teal)
                        .padding(.vertical, 12)
                } else {
                    if store.canStartTrial {
                        Button {
                            store.startFreeTrial()
                            close()
                        } label: {
                            Text(L("Dùng thử miễn phí 7 ngày", "Try Free for 7 Days"))
                                .font(.system(.headline, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .background(Capsule().fill(Theme.teal))
                        }
                        .disabled(store.isPurchasing)
                    }

                    Button {
                        Task {
                            await store.purchaseLifetime()
                            if store.isLifetime { close() }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if store.isPurchasing {
                                ProgressView().tint(Theme.teal)
                            }
                            Text(L("Mua trọn đời · \(store.priceText)", "Buy Once · \(store.priceText)"))
                                .font(.system(.headline, design: .rounded))
                        }
                        .foregroundStyle(store.canStartTrial ? Theme.teal : .white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            Capsule().fill(store.canStartTrial ? Theme.teal.opacity(0.18) : Theme.teal)
                        )
                    }
                    .disabled(store.isPurchasing)
                }

                Text(L(
                    "Thanh toán một lần qua Tài khoản Apple, không tự động gia hạn.",
                    "One payment through your Apple Account, with no renewal."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

                if let msg = store.statusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                } else if store.clockTampered {
                    Text(L(
                        "Đồng hồ thiết bị bị chỉnh lùi. Vui lòng bật ngày giờ tự động để tiếp tục.",
                        "Device clock was rolled back. Turn on automatic date & time to continue."
                    ))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                } else if store.isTrialActive {
                    Text(L(
                        "Đang dùng thử miễn phí · còn \(store.trialDaysLeft) ngày.",
                        "Free trial active · \(store.trialDaysLeft) day(s) left."
                    ))
                    .font(.caption)
                    .foregroundStyle(Theme.teal)
                } else if !store.isLifetime && store.trialStartDate != nil {
                    Text(L(
                        "Đã hết 7 ngày dùng thử miễn phí.",
                        "Your 7-day free trial has ended."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 18) {
                    Button(L("Khôi phục mua hàng", "Restore Purchases")) {
                        Task {
                            await store.restorePurchases()
                            if store.isLifetime { close() }
                        }
                    }
                    Button(L("Điều khoản", "Terms")) { showTerms = true }
                    Button(L("Bảo mật", "Privacy")) { showPrivacy = true }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.teal)
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 22)
            .background(Color(white: 0.08))
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task {
            await store.loadProducts()
            await store.refreshEntitlements()
        }
        .sheet(isPresented: $showTerms) {
            LegalDocSheet(title: L("Điều khoản sử dụng", "Terms of Use"), bodyText: LegalCopy.terms)
        }
        .sheet(isPresented: $showPrivacy) {
            LegalDocSheet(title: L("Chính sách bảo mật", "Privacy Policy"), bodyText: LegalCopy.privacy)
        }
    }

    private func featureRow(symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.teal)
                .frame(width: 24, alignment: .center)
                .padding(.top, 2)
            Text(text)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - In-app Legal Sheets

private struct LegalDocSheet: View {
    let title: String
    let bodyText: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(bodyText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Đóng", "Done")) { dismiss() }
                }
            }
        }
    }
}

private enum LegalCopy {
    static var privacy: String {
        L(
            """
            GoVia tôn trọng quyền riêng tư của bạn:

            1. Vị trí (GPS): Chỉ được sử dụng khi ứng dụng đang mở hoặc trong lúc dẫn đường để hiển thị bản đồ và tính toán chỉ đường. GoVia không lưu lịch sử di chuyển lên máy chủ.

            2. Đồng bộ đồng hồ Huawei: Lộ trình và tín hiệu dẫn đường được truyền trực tiếp từ iPhone sang đồng hồ qua Bluetooth / Huawei Health.

            3. Không tài khoản, không quảng cáo: GoVia không yêu cầu đăng nhập, không chứa SDK quảng cáo và không bán dữ liệu người dùng.

            4. Thanh toán: Mọi giao dịch GoVia Pro được xử lý an toàn trực tiếp bởi Apple App Store (StoreKit).
            """,
            """
            GoVia respects your privacy:

            1. Location (GPS): Used only while the app is open or during active navigation to display the map and guide your trip. GoVia does not store your location history on any server.

            2. Huawei Watch Sync: Routes and turn guidance are sent directly from your iPhone to your watch over Bluetooth / Huawei Health.

            3. No Account, No Ads: GoVia requires no sign-in, contains no ad SDKs, and never sells user data.

            4. Purchases: All GoVia Pro purchases are processed securely by Apple App Store (StoreKit).
            """
        )
    }

    static var terms: String {
        L(
            """
            Điều khoản sử dụng GoVia:

            1. An toàn giao thông: Luôn quan sát đường thực tế và tuân thủ biển báo giao thông. Không thao tác điện thoại khi đang điều khiển phương tiện.

            2. Gói GoVia Pro (Trọn đời): Thanh toán một lần duy nhất qua Tài khoản Apple, không tự động gia hạn. Bạn có thể khôi phục giao dịch trên các thiết bị iOS dùng cùng Tài khoản Apple.

            3. Dùng thử miễn phí 7 ngày: Áp dụng một lần duy nhất cho mỗi thiết bị để trải nghiệm tính năng gửi dẫn đường sang đồng hồ Huawei.
            """,
            """
            GoVia Terms of Use:

            1. Road Safety: Always follow real road signs and traffic laws. Never operate your phone while riding or driving.

            2. GoVia Pro (Lifetime): One-time non-consumable purchase via your Apple Account with no recurring renewal. Purchases can be restored on iOS devices signed into the same Apple Account.

            3. 7-Day Free Trial: Available once per device to experience watch navigation sync before purchasing.
            """
        )
    }
}
