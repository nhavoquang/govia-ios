import Foundation
import Security
import StoreKit
import SwiftUI

/// Manages GoVia Pro (Lifetime StoreKit 2 Non-Consumable IAP) and a Keychain-backed
/// 7-day free trial with clock-rollback protection so uninstalling or changing the
/// system date cannot reset or extend the trial.
@MainActor
final class ProStore: ObservableObject {
    static let shared = ProStore()

    /// Non-Consumable IAP product ID configured in App Store Connect (69.000đ / $2.99).
    static let lifetimeProductID = "com.nhavo.govia.pro.lifetime"
    private static let trialDurationSeconds: TimeInterval = 7 * 24 * 60 * 60
    private static let kcService = "com.nhavo.govia.pro.v1"
    private static let kcTrialStartKey = "trial_start_ts"
    private static let kcHighWaterKey = "clock_hwm_ts"

    @Published private(set) var product: Product?
    @Published private(set) var isLifetime: Bool = false
    @Published private(set) var trialStartDate: Date?
    @Published private(set) var clockTampered: Bool = false
    @Published private(set) var isPurchasing: Bool = false
    @Published var statusMessage: String?
    @Published var showPaywall: Bool = false

    private var updatesTask: Task<Void, Never>?

    private init() {
        loadTrialStateFromKeychain()
        updatesTask = listenForTransactions()
        Task {
            await loadProducts()
            await refreshEntitlements()
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    // MARK: - Computed Entitlements

    var trialEndDate: Date? {
        trialStartDate?.addingTimeInterval(Self.trialDurationSeconds)
    }

    var trialDaysLeft: Int {
        guard let end = trialEndDate, !clockTampered else { return 0 }
        let rem = end.timeIntervalSinceNow
        guard rem > 0 else { return 0 }
        return max(1, Int(ceil(rem / 86_400.0)))
    }

    var isTrialActive: Bool {
        trialDaysLeft > 0 && !clockTampered
    }

    var canStartTrial: Bool {
        !isLifetime && trialStartDate == nil && !clockTampered
    }

    /// True if user owns Lifetime Pro OR is inside their valid 7-day trial.
    var hasProAccess: Bool {
        refreshClockGuard()
        return isLifetime || isTrialActive
    }

    var priceText: String {
        product?.displayPrice ?? "69.000đ"
    }

    // MARK: - Actions

    func startFreeTrial() {
        refreshClockGuard()
        guard canStartTrial else { return }
        let now = Date().timeIntervalSince1970
        saveKeychainDouble(now, account: Self.kcTrialStartKey)
        saveKeychainDouble(now, account: Self.kcHighWaterKey)
        trialStartDate = Date(timeIntervalSince1970: now)
        statusMessage = nil
        showPaywall = false
    }

    func loadProducts() async {
        do {
            let loaded = try await Product.products(for: [Self.lifetimeProductID])
            if let item = loaded.first {
                product = item
            }
        } catch {
            // Keep graceful fallback price text until StoreKit connects
        }
    }

    func purchaseLifetime() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }

        if product == nil {
            await loadProducts()
        }
        guard let item = product else {
            statusMessage = L(
                "Chưa tải được gói mua từ App Store. Vui lòng kiểm tra mạng và thử lại.",
                "Could not load product from the App Store. Check your connection and try again."
            )
            return
        }

        do {
            let result = try await item.purchase()
            switch result {
            case .success(let verification):
                let tx = try checkVerified(verification)
                if tx.productID == Self.lifetimeProductID && tx.revocationDate == nil {
                    isLifetime = true
                    showPaywall = false
                    statusMessage = nil
                }
                await tx.finish()
            case .userCancelled:
                break
            case .pending:
                statusMessage = L(
                    "Giao dịch đang chờ phê duyệt từ Tài khoản Apple.",
                    "Purchase is pending approval from your Apple Account."
                )
            @unknown default:
                break
            }
        } catch {
            statusMessage = L(
                "Không thể hoàn tất giao dịch. Vui lòng thử lại.",
                "Could not complete the purchase. Please try again."
            )
        }
    }

    func restorePurchases() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if isLifetime {
                showPaywall = false
                statusMessage = nil
            } else {
                statusMessage = L(
                    "Tài khoản Apple hiện tại chưa mua GoVia Pro.",
                    "The signed-in Apple Account doesn't have GoVia Pro."
                )
            }
        } catch {
            statusMessage = L(
                "Không thể khôi phục giao dịch lúc này.",
                "Could not restore purchases right now."
            )
        }
    }

    func refreshEntitlements() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            if let tx = try? checkVerified(result),
               tx.productID == Self.lifetimeProductID,
               tx.revocationDate == nil {
                unlocked = true
            }
        }
        isLifetime = unlocked
    }

    // MARK: - StoreKit 2 Transaction Verification

    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                if case .verified(let tx) = result {
                    if tx.productID == Self.lifetimeProductID {
                        let valid = tx.revocationDate == nil
                        await MainActor.run {
                            self.isLifetime = valid
                            if valid { self.showPaywall = false }
                        }
                    }
                    await tx.finish()
                }
            }
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw StoreError.unverified
        case .verified(let safe):
            return safe
        }
    }

    private enum StoreError: Error { case unverified }

    // MARK: - Keychain Anti-Reset & Clock-Rollback Guard

    private func loadTrialStateFromKeychain() {
        if let startTs = readKeychainDouble(account: Self.kcTrialStartKey) {
            trialStartDate = Date(timeIntervalSince1970: startTs)
        }
        refreshClockGuard()
    }

    private func refreshClockGuard() {
        let now = Date().timeIntervalSince1970
        if let hwm = readKeychainDouble(account: Self.kcHighWaterKey) {
            // If system clock was rolled back by more than 5 minutes, flag tampering
            if now < hwm - 300 {
                clockTampered = true
            } else {
                clockTampered = false
                if now > hwm + 60 {
                    saveKeychainDouble(now, account: Self.kcHighWaterKey)
                }
            }
        } else {
            saveKeychainDouble(now, account: Self.kcHighWaterKey)
        }
    }

    private func readKeychainDouble(account: String) -> Double? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.kcService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8),
              let val = Double(str) else {
            return nil
        }
        return val
    }

    private func saveKeychainDouble(_ value: Double, account: String) {
        let data = Data(String(format: "%.0f", value).utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.kcService,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }
}
