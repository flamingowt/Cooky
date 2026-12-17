import Foundation
import StoreKit
import SwiftUI

/// 会员卡片统一配色方案（外部个人页卡片与内部 VIP 身份卡共用，保证内外颜色 100% 一致）
public struct CookyVIPCardTheme {
    public let backgroundColors: [Color]
    public let borderColor: Color
    public let primaryText: Color
    public let secondaryText: Color
    public let accentColor: Color
    public let accentGradient: [Color]
    public let badgeBg: Color
    public let badgeText: Color
    public let ctaBg: Color
    public let ctaText: Color
    public let dividerColor: Color
    public let trackColor: Color
}

/// Cooky 会员等级
public enum CookyVIPTier: String, Codable, Equatable {
    case free
    case monthly
    case annual
    case lifetime

    public var cardTheme: CookyVIPCardTheme {
        switch self {
        case .free:
            return CookyVIPCardTheme(
                backgroundColors: [Color.white, Color(red: 0.953, green: 0.945, blue: 0.922)],
                borderColor: Color.black.opacity(0.08),
                primaryText: Color(red: 0.094, green: 0.090, blue: 0.082),
                secondaryText: Color(red: 0.400, green: 0.384, blue: 0.357),
                accentColor: Color(red: 0.604, green: 0.584, blue: 0.549),
                accentGradient: [Color(red: 0.659, green: 0.635, blue: 0.596), Color(red: 0.525, green: 0.506, blue: 0.471)],
                badgeBg: Color(red: 0.925, green: 0.918, blue: 0.894),
                badgeText: Color(red: 0.361, green: 0.345, blue: 0.322),
                ctaBg: Color(red: 0.086, green: 0.082, blue: 0.078),
                ctaText: .white,
                dividerColor: Color.black.opacity(0.06),
                trackColor: Color.black.opacity(0.08)
            )
        case .monthly:
            return CookyVIPCardTheme(
                backgroundColors: [Color(red: 0.110, green: 0.192, blue: 0.157), Color(red: 0.173, green: 0.286, blue: 0.235)],
                borderColor: Color(red: 0.612, green: 0.769, blue: 0.682).opacity(0.36),
                primaryText: .white,
                secondaryText: Color.white.opacity(0.76),
                accentColor: Color(red: 0.745, green: 0.890, blue: 0.804),
                accentGradient: [Color(red: 0.745, green: 0.890, blue: 0.804), Color(red: 0.522, green: 0.722, blue: 0.608)],
                badgeBg: Color(red: 0.745, green: 0.890, blue: 0.804).opacity(0.18),
                badgeText: Color(red: 0.796, green: 0.922, blue: 0.847),
                ctaBg: Color(red: 0.906, green: 0.965, blue: 0.929),
                ctaText: Color(red: 0.086, green: 0.161, blue: 0.125),
                dividerColor: Color.white.opacity(0.12),
                trackColor: Color.white.opacity(0.14)
            )
        case .annual:
            return CookyVIPCardTheme(
                backgroundColors: [Color(red: 0.220, green: 0.157, blue: 0.078), Color(red: 0.349, green: 0.247, blue: 0.118)],
                borderColor: Color(red: 0.949, green: 0.812, blue: 0.514).opacity(0.42),
                primaryText: .white,
                secondaryText: Color.white.opacity(0.78),
                accentColor: Color(red: 0.988, green: 0.882, blue: 0.604),
                accentGradient: [Color(red: 0.988, green: 0.882, blue: 0.604), Color(red: 0.863, green: 0.663, blue: 0.290)],
                badgeBg: Color(red: 0.988, green: 0.882, blue: 0.604).opacity(0.18),
                badgeText: Color(red: 0.988, green: 0.882, blue: 0.604),
                ctaBg: Color(red: 0.988, green: 0.882, blue: 0.604),
                ctaText: Color(red: 0.169, green: 0.114, blue: 0.043),
                dividerColor: Color.white.opacity(0.12),
                trackColor: Color.white.opacity(0.14)
            )
        case .lifetime:
            return CookyVIPCardTheme(
                backgroundColors: [Color(red: 0.078, green: 0.075, blue: 0.071), Color(red: 0.141, green: 0.129, blue: 0.118)],
                borderColor: Color(red: 0.851, green: 0.710, blue: 0.412).opacity(0.45),
                primaryText: .white,
                secondaryText: Color.white.opacity(0.76),
                accentColor: Color(red: 0.980, green: 0.851, blue: 0.510),
                accentGradient: [Color(red: 0.980, green: 0.851, blue: 0.510), Color(red: 0.788, green: 0.600, blue: 0.243)],
                badgeBg: Color(red: 0.980, green: 0.851, blue: 0.510).opacity(0.16),
                badgeText: Color(red: 0.980, green: 0.851, blue: 0.510),
                ctaBg: Color(red: 0.980, green: 0.851, blue: 0.510),
                ctaText: Color(red: 0.102, green: 0.086, blue: 0.063),
                dividerColor: Color.white.opacity(0.10),
                trackColor: Color.white.opacity(0.12)
            )
        }
    }

    public var isVIP: Bool {
        self != .free
    }

    public var displayName: String {
        switch self {
        case .free: return "免费版"
        case .monthly: return "月度私厨"
        case .annual: return "年度私厨"
        case .lifetime: return "永久会员"
        }
    }

    /// 会员每月刷新额度（免费用户按首月 5 次 / 后续每月 2 次单独计算）
    public var monthlyAllowanceForVIP: Int {
        switch self {
        case .free: return 2
        case .monthly: return 60
        case .annual: return 60
        case .lifetime: return 30
        }
    }

    /// 多重权益并存时的优先级（lifetime > annual > monthly > free，确保买永久立刻切为永久卡、月卡买年卡立刻升为年卡）
    public var priorityRank: Int {
        switch self {
        case .free: return 0
        case .monthly: return 1
        case .annual: return 2
        case .lifetime: return 3
        }
    }
}

/// App Store Connect 内购与订阅商品 ID（须与 App Store Connect 后台保持一致）
public enum CookyProductID: String, CaseIterable, Identifiable {
    case monthly  = "com.flamingowt.cooky.vip.monthly"
    case annual   = "com.flamingowt.cooky.vip.annual"
    case lifetime = "com.flamingowt.cooky.vip.lifetime"
    case pack20   = "com.flamingowt.cooky.pack.20"
    case pack60   = "com.flamingowt.cooky.pack.60"

    public var id: String { rawValue }

    public var isConsumablePack: Bool {
        self == .pack20 || self == .pack60
    }

    public var packQuotaAmount: Int {
        switch self {
        case .pack20: return 20
        case .pack60: return 60
        default: return 0
        }
    }

    public var fallbackDisplayPrice: String {
        switch self {
        case .monthly: return "¥18"
        case .annual: return "¥128"
        case .lifetime: return "¥168"
        case .pack20: return "¥12"
        case .pack60: return "¥28"
        }
    }

    public var fallbackIntroPrice: String? {
        switch self {
        case .monthly: return "¥12"
        default: return nil
        }
    }

    public var displayTitle: String {
        switch self {
        case .monthly: return "月度私厨"
        case .annual: return "年度私厨"
        case .lifetime: return "早鸟永久 VIP"
        case .pack20: return "20 次加量包"
        case .pack60: return "60 次加量包"
        }
    }
}

/// StoreKit 2 订阅、永久买断与加量包管理器（支持真机沙盒 & 本地 .storekit 配置文件测试）
@MainActor
public final class CookyStoreKitManager: ObservableObject {
    public static let shared = CookyStoreKitManager()

    @Published public private(set) var products: [CookyProductID: Product] = [:]
    @Published public private(set) var isLoadingProducts: Bool = false
    @Published public private(set) var purchasingProductID: CookyProductID? = nil
    @Published public private(set) var isRestoring: Bool = false
    @Published public private(set) var activeTier: CookyVIPTier = .free
    @Published public private(set) var activeExpirationDate: Date? = nil
    @Published public private(set) var willAutoRenew: Bool = false
    @Published public private(set) var hasLifetimeEntitlement: Bool = false
    @Published public private(set) var isEligibleForMonthlyIntroOffer: Bool = true
    @Published public private(set) var lastStoreMessage: String? = nil

    private var transactionListenerTask: Task<Void, Never>? = nil
    private let processedConsumableTxKey = "cooky_processed_consumable_tx_ids_v1"
    private let vipExpirationStorageKey = "cooky_vip_expiration_ts_v2"
    private let vipAutoRenewStorageKey = "cooky_vip_will_autorenew_v2"
    private let stackedExpirationStorageKey = "cooky_vip_stacked_exp_ts_v1"
    private let stackedTierOverrideStorageKey = "cooky_vip_stacked_tier_v1"
    private let verifiedLifetimeOwnedKey = "cooky_verified_lifetime_owned_v2"

    public func formatExpirationDateText(_ exp: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        if exp.timeIntervalSinceNow < 86_400 {
            f.dateFormat = "yyyy.MM.dd HH:mm"
        } else {
            f.dateFormat = "yyyy年M月d日"
        }
        return f.string(from: exp)
    }

    public var formattedExpirationSummary: String {
        switch activeTier {
        case .free:
            return ""
        case .lifetime:
            return "永久有效 · 终身私厨特权"
        case .monthly, .annual:
            guard let exp = activeExpirationDate else {
                return "订阅生效中"
            }
            let dateStr = formatExpirationDateText(exp)
            let renewSuffix = willAutoRenew ? " · 自动续费" : " · 到期不续费"
            return "有效期至 \(dateStr)\(renewSuffix)"
        }
    }

    public func openManageSubscriptions() async {
        guard let windowScene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            ?? (UIApplication.shared.connectedScenes.first as? UIWindowScene) else {
            return
        }
        try? await AppStore.showManageSubscriptions(in: windowScene)
        await refreshEntitlements()
    }

    private init() {
        let ud = UserDefaults.standard
        let verifiedLifetime = ud.bool(forKey: verifiedLifetimeOwnedKey)
        if verifiedLifetime {
            self.activeTier = .lifetime
            self.hasLifetimeEntitlement = true
        } else if let saved = ud.string(forKey: "cooky_vip_tier_v2"),
           let tier = CookyVIPTier(rawValue: saved) {
            self.activeTier = tier
            self.hasLifetimeEntitlement = (tier == .lifetime)
        }
        let savedExpTs = ud.double(forKey: vipExpirationStorageKey)
        let savedStackedExpTs = ud.double(forKey: stackedExpirationStorageKey)
        let maxTs = max(savedExpTs, savedStackedExpTs)
        self.activeExpirationDate = (self.activeTier == .lifetime) ? nil : (maxTs > 0 ? Date(timeIntervalSince1970: maxTs) : nil)
        self.willAutoRenew = (self.activeTier == .lifetime) ? false : ud.bool(forKey: vipAutoRenewStorageKey)
        startTransactionListener()
        Task {
            await loadProducts()
            await refreshEntitlements()
        }
    }

    deinit {
        transactionListenerTask?.cancel()
    }

    // MARK: - Load StoreKit 2 Products

    public func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        let ids = CookyProductID.allCases.map(\.rawValue)
        do {
            let fetched = try await Product.products(for: ids)
            var map: [CookyProductID: Product] = [:]
            for p in fetched {
                if let pid = CookyProductID(rawValue: p.id) {
                    map[pid] = p
                }
            }
            self.products = map
            if let monthlyProduct = map[.monthly], let sub = monthlyProduct.subscription {
                self.isEligibleForMonthlyIntroOffer = await sub.isEligibleForIntroOffer
            }
            self.lastStoreMessage = nil
        } catch {
            self.lastStoreMessage = "商品信息加载失败：\(error.localizedDescription)"
        }
    }

    public func displayPrice(for id: CookyProductID) -> String {
        products[id]?.displayPrice ?? id.fallbackDisplayPrice
    }

    public func monthlyIntroDisplayPrice() -> String {
        if let intro = products[.monthly]?.subscription?.introductoryOffer {
            return intro.displayPrice
        }
        return CookyProductID.monthly.fallbackIntroPrice ?? "¥12"
    }

    // MARK: - Purchase

    @discardableResult
    public func purchase(_ productID: CookyProductID) async -> Bool {
        if productID == .lifetime && (hasLifetimeEntitlement || activeTier == .lifetime) {
            RecipeDataManager.shared.showToast("您已经是永久会员，无需重复购买")
            return false
        }

        if products[productID] == nil {
            await loadProducts()
        }

        guard let product = products[productID] else {
            let msg = "暂未从 App Store 拉取到商品（\(productID.rawValue)），请检查沙盒账号与后台商品配置"
            lastStoreMessage = msg
            RecipeDataManager.shared.showToast("未拉取到商品，请检查沙盒配置或网络")
            return false
        }

        purchasingProductID = productID
        lastStoreMessage = nil
        defer { purchasingProductID = nil }

        let priceCNY = NSDecimalNumber(decimal: product.price).doubleValue
        let billingCycle: String = {
            switch productID {
            case .monthly: return "monthly"
            case .annual: return "annual"
            case .lifetime: return "lifetime"
            default: return "topup"
            }
        }()
        let baseProps: [String: Any] = [
            "plan_id": productID.rawValue,
            "plan_title": productID.displayTitle,
            "price_cny": priceCNY,
            "billing_cycle": billingCycle,
            "is_consumable": productID.isConsumablePack
        ]
        AnalyticsManager.shared.track(eventName: "vip_purchase_start", properties: baseProps)

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try verifyTransaction(verification)
                // 先 finish 再同步权益，确保 StoreKit 2 沙盒中 Transaction.latest / currentEntitlements 立即落盘可见
                await transaction.finish()
                await handleVerifiedTransaction(transaction, requestedProductID: productID, showUserFeedback: true)
                var okProps = baseProps
                okProps["status"] = "success"
                AnalyticsManager.shared.track(eventName: "vip_purchase_success", properties: okProps)
                return true
            case .userCancelled:
                AnalyticsManager.shared.track(eventName: "vip_purchase_cancel", properties: baseProps)
                return false
            case .pending:
                RecipeDataManager.shared.showToast("支付等待确认中，完成后将自动生效")
                return false
            @unknown default:
                return false
            }
        } catch {
            lastStoreMessage = error.localizedDescription
            var failProps = baseProps
            failProps["error"] = error.localizedDescription
            AnalyticsManager.shared.track(eventName: "vip_purchase_fail", properties: failProps)
            RecipeDataManager.shared.showToast("购买失败：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Restore Purchases

    @discardableResult
    public func restorePurchases() async -> Bool {
        guard !isRestoring else { return false }
        isRestoring = true
        defer { isRestoring = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if activeTier.isVIP {
                RecipeDataManager.shared.showToast("已恢复\(activeTier.displayName)权益")
                return true
            } else {
                RecipeDataManager.shared.showToast("未找到可恢复的有效会员订单")
                return false
            }
        } catch {
            RecipeDataManager.shared.showToast("恢复购买失败：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Entitlement Sync & Transaction Updates

    public func refreshEntitlements() async {
        var bestTier: CookyVIPTier = .free
        var bestAnchorDate: Date? = nil
        var bestExpirationDate: Date? = nil
        var winningProductID: CookyProductID? = nil
        var lifetimeOwned = false
        var lifetimeRevoked = false

        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result else { continue }
            if tx.revocationDate != nil {
                if tx.productID == CookyProductID.lifetime.rawValue {
                    lifetimeRevoked = true
                }
                continue
            }
            if let exp = tx.expirationDate, exp < Date() { continue }

            guard let pid = CookyProductID(rawValue: tx.productID) else { continue }
            switch pid {
            case .annual:
                if CookyVIPTier.annual.priorityRank > bestTier.priorityRank {
                    bestTier = .annual
                    bestAnchorDate = tx.originalPurchaseDate
                    bestExpirationDate = tx.expirationDate
                    winningProductID = .annual
                }
            case .monthly:
                if CookyVIPTier.monthly.priorityRank > bestTier.priorityRank {
                    bestTier = .monthly
                    bestAnchorDate = tx.purchaseDate
                    bestExpirationDate = tx.expirationDate
                    winningProductID = .monthly
                }
            case .lifetime:
                lifetimeOwned = true
                if CookyVIPTier.lifetime.priorityRank > bestTier.priorityRank {
                    bestTier = .lifetime
                    bestAnchorDate = tx.originalPurchaseDate
                    bestExpirationDate = nil
                    winningProductID = .lifetime
                }
            case .pack20, .pack60:
                break
            }
        }

        // 额外显式检查 Transaction.latest(for: lifetime)，避免沙盒中 currentEntitlements 延迟漏掉非消耗型永久会员
        if !lifetimeOwned, let latestLifetime = await Transaction.latest(for: CookyProductID.lifetime.rawValue) {
            if case .verified(let ltx) = latestLifetime {
                if ltx.revocationDate != nil {
                    lifetimeRevoked = true
                } else {
                    lifetimeOwned = true
                    bestTier = .lifetime
                    bestAnchorDate = ltx.originalPurchaseDate
                    bestExpirationDate = nil
                    winningProductID = .lifetime
                }
            }
        }

        let ud = UserDefaults.standard
        if lifetimeRevoked {
            ud.set(false, forKey: verifiedLifetimeOwnedKey)
            if ud.string(forKey: stackedTierOverrideStorageKey) == CookyVIPTier.lifetime.rawValue {
                ud.removeObject(forKey: stackedTierOverrideStorageKey)
            }
        } else if lifetimeOwned {
            ud.set(true, forKey: verifiedLifetimeOwnedKey)
        } else if ud.bool(forKey: verifiedLifetimeOwnedKey) {
            // 已通过 StoreKit 签名验真的永久会员，防止沙盒短暂同步延迟导致退出重进退回月卡
            lifetimeOwned = true
            bestTier = .lifetime
            bestExpirationDate = nil
            winningProductID = .lifetime
        }

        var autoRenew = false
        var scheduledAnnualUpgrade = false
        if let pid = winningProductID, (pid == .monthly || pid == .annual) {
            autoRenew = true
            if let sub = products[pid]?.subscription,
               let statuses = try? await sub.status,
               let match = statuses.first(where: { $0.state == .subscribed || $0.state == .inGracePeriod || $0.state == .inBillingRetryPeriod }),
               case .verified(let renewal) = match.renewalInfo {
                autoRenew = renewal.willAutoRenew
                if pid == .monthly, renewal.autoRenewPreference == CookyProductID.annual.rawValue {
                    scheduledAnnualUpgrade = true
                }
            }
        }

        // 合并用户手动续费/升级叠加的时长（仅适用于月度/年度订阅；永久会员不设有效期）
        var resolvedExpiration = bestExpirationDate
        let stackedExpTs = ud.double(forKey: stackedExpirationStorageKey)
        if bestTier != .lifetime {
            if stackedExpTs > Date().timeIntervalSince1970 {
                let stackedDate = Date(timeIntervalSince1970: stackedExpTs)
                if let existing = resolvedExpiration {
                    resolvedExpiration = max(existing, stackedDate)
                } else if bestTier == .monthly || bestTier == .annual {
                    resolvedExpiration = stackedDate
                }
            } else {
                ud.removeObject(forKey: stackedExpirationStorageKey)
                if ud.string(forKey: stackedTierOverrideStorageKey) != CookyVIPTier.lifetime.rawValue {
                    ud.removeObject(forKey: stackedTierOverrideStorageKey)
                }
            }
        }

        if scheduledAnnualUpgrade && !lifetimeOwned {
            bestTier = .annual
        }

        if let overrideRaw = ud.string(forKey: stackedTierOverrideStorageKey),
           let overrideTier = CookyVIPTier(rawValue: overrideRaw) {
            if overrideTier == .lifetime && lifetimeOwned {
                bestTier = .lifetime
                resolvedExpiration = nil
            } else if overrideTier == .annual && !lifetimeOwned && (bestTier.isVIP || stackedExpTs > Date().timeIntervalSince1970) {
                bestTier = .annual
            }
        }

        if lifetimeOwned || bestTier == .lifetime {
            bestTier = .lifetime
            resolvedExpiration = nil
            autoRenew = false
        }

        self.hasLifetimeEntitlement = lifetimeOwned
        self.activeExpirationDate = resolvedExpiration
        self.willAutoRenew = autoRenew

        if let exp = resolvedExpiration {
            ud.set(exp.timeIntervalSince1970, forKey: vipExpirationStorageKey)
        } else {
            ud.removeObject(forKey: vipExpirationStorageKey)
        }
        ud.set(autoRenew, forKey: vipAutoRenewStorageKey)

        applyVIPTier(bestTier, anchorDate: bestAnchorDate)

        if let monthlyProduct = products[.monthly], let sub = monthlyProduct.subscription {
            self.isEligibleForMonthlyIntroOffer = await sub.isEligibleForIntroOffer
        }
    }

    private func startTransactionListener() {
        transactionListenerTask = Task.detached(priority: .background) { [weak self] in
            for await update in Transaction.updates {
                guard let self else { return }
                await MainActor.run {
                    Task {
                        do {
                            let tx = try self.verifyTransaction(update)
                            await tx.finish()
                            await self.handleVerifiedTransaction(tx, requestedProductID: nil, showUserFeedback: false)
                        } catch {
                            // Ignore unverified transactions
                        }
                    }
                }
            }
        }
    }

    private func verifyTransaction<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified(_, let error):
            throw error
        case .verified(let safe):
            return safe
        }
    }

    private func handleVerifiedTransaction(
        _ tx: StoreKit.Transaction,
        requestedProductID: CookyProductID?,
        showUserFeedback: Bool
    ) async {
        // 优先使用用户本次实际点击购买的商品 ID（解决同订阅组中月卡买年卡时 Apple 返回原月卡 tx.productID 导致卡片不变年卡的问题）
        guard let pid = requestedProductID ?? CookyProductID(rawValue: tx.productID) else { return }

        if pid.isConsumablePack {
            guard !hasProcessedConsumableTx(tx.id) else { return }
            markProcessedConsumableTx(tx.id)
            CookyCloudSyncManager.shared.addTopUpParseQuota(pid.packQuotaAmount)
            if showUserFeedback {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                RecipeDataManager.shared.showToast("已到账 +\(pid.packQuotaAmount) 次永久解析额度")
            }
            AnalyticsManager.shared.track(eventName: "iap_pack_purchased", properties: [
                "product_id": pid.rawValue,
                "quota_added": pid.packQuotaAmount
            ])
        } else {
            let previousTier = self.activeTier
            let previousExpiry = self.activeExpirationDate
            let ud = UserDefaults.standard

            if pid == .lifetime {
                // 先落盘永久会员标志，再刷新权益，彻底杜绝退出重进退回月卡
                ud.set(true, forKey: verifiedLifetimeOwnedKey)
                ud.set(CookyVIPTier.lifetime.rawValue, forKey: stackedTierOverrideStorageKey)
                ud.removeObject(forKey: stackedExpirationStorageKey)
                ud.removeObject(forKey: vipExpirationStorageKey)
                self.hasLifetimeEntitlement = true
                self.activeExpirationDate = nil
                self.willAutoRenew = false
                applyVIPTier(.lifetime, anchorDate: tx.originalPurchaseDate)
                await refreshEntitlements()
            } else if self.hasLifetimeEntitlement || previousTier == .lifetime || ud.bool(forKey: verifiedLifetimeOwnedKey) {
                // 永久会员最高优先级：后台旧订阅自动续费等事件绝不降级或覆盖永久会员状态
                self.hasLifetimeEntitlement = true
                self.activeExpirationDate = nil
                self.willAutoRenew = false
                applyVIPTier(.lifetime, anchorDate: tx.originalPurchaseDate)
            } else {
                await refreshEntitlements()

                if showUserFeedback && previousTier.isVIP {
                    // 在已有月卡/年卡有效期内续费或升档：在原剩余时长基础上叠加新购周期时长
                    let baseDate = max(Date(), previousExpiry ?? Date())
                    let cal = Calendar(identifier: .gregorian)
                    let extendedDate: Date
                    if pid == .annual {
                        extendedDate = cal.date(byAdding: .year, value: 1, to: baseDate) ?? baseDate.addingTimeInterval(365 * 86_400)
                        ud.set(CookyVIPTier.annual.rawValue, forKey: stackedTierOverrideStorageKey)
                    } else {
                        extendedDate = cal.date(byAdding: .month, value: 1, to: baseDate) ?? baseDate.addingTimeInterval(30 * 86_400)
                    }

                    let finalExpiry = max(extendedDate, self.activeExpirationDate ?? extendedDate)
                    let targetTier: CookyVIPTier = (previousTier == .annual || pid == .annual) ? .annual : .monthly
                    ud.set(finalExpiry.timeIntervalSince1970, forKey: stackedExpirationStorageKey)
                    ud.set(finalExpiry.timeIntervalSince1970, forKey: vipExpirationStorageKey)
                    self.activeExpirationDate = finalExpiry
                    applyVIPTier(targetTier, anchorDate: tx.purchaseDate)
                } else if showUserFeedback && pid == .annual {
                    ud.set(CookyVIPTier.annual.rawValue, forKey: stackedTierOverrideStorageKey)
                    applyVIPTier(.annual, anchorDate: tx.originalPurchaseDate)
                }
            }

            if showUserFeedback {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if pid == .lifetime {
                    RecipeDataManager.shared.showToast("已开通永久会员，终身有效")
                } else if previousTier.isVIP, let exp = self.activeExpirationDate {
                    let dateStr = formatExpirationDateText(exp)
                    if previousTier == .monthly && pid == .annual {
                        RecipeDataManager.shared.showToast("已升级为年度私厨，有效期已叠加至 \(dateStr)")
                    } else {
                        RecipeDataManager.shared.showToast("续费成功！有效期已叠加至 \(dateStr)")
                    }
                } else {
                    RecipeDataManager.shared.showToast("已开通 \(pid.displayTitle)")
                }
            }
            AnalyticsManager.shared.track(eventName: "vip_purchase_success", properties: [
                "product_id": pid.rawValue,
                "tier": activeTier.rawValue,
                "is_renewal": previousTier.isVIP
            ])
        }
    }

    private func applyVIPTier(_ tier: CookyVIPTier, anchorDate: Date?) {
        self.activeTier = tier
        UserDefaults.standard.set(tier.rawValue, forKey: "cooky_vip_tier_v2")
        RecipeDataManager.shared.syncVIPStatus(isVIP: tier.isVIP, planName: tier.isVIP ? tier.displayName : "")
        CookyCloudSyncManager.shared.syncVIPTier(tier, anchorDate: anchorDate)
    }

    // MARK: - Consumable Deduplication

    private func hasProcessedConsumableTx(_ id: UInt64) -> Bool {
        let existing = UserDefaults.standard.array(forKey: processedConsumableTxKey) as? [String] ?? []
        return existing.contains(String(id))
    }

    private func markProcessedConsumableTx(_ id: UInt64) {
        var existing = UserDefaults.standard.array(forKey: processedConsumableTxKey) as? [String] ?? []
        let str = String(id)
        if !existing.contains(str) {
            existing.append(str)
            UserDefaults.standard.set(existing, forKey: processedConsumableTxKey)
        }
    }
}
