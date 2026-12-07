import SwiftUI
import StoreKit

/// Cooky 极简轻奢私厨会员页（StoreKit 2 真实购买 + 双排慢速菜谱漂浮画廊动效）
public struct VIPMembershipView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var dataManager = RecipeDataManager.shared
    @ObservedObject private var cloudSync = CookyCloudSyncManager.shared
    @ObservedObject private var storeKit = CookyStoreKitManager.shared

    @State private var selectedProductID: CookyProductID = .monthly
    @State private var pendingRenewalProductID: CookyProductID? = nil
    @State private var activeLegalURL: SafariURLItem? = nil

    private let bgColor = Color(red: 0.969, green: 0.965, blue: 0.949) // #F7F6F2
    private let obsidianColor = Color(red: 0.086, green: 0.082, blue: 0.078) // #161514
    private let goldAccent = Color(red: 0.722, green: 0.573, blue: 0.290) // #B8924A
    private let goldSoftBg = Color(red: 0.957, green: 0.929, blue: 0.867)

    private struct PrivilegeRowData: Identifiable {
        let id = UUID()
        let icon: String
        let title: String
        let detail: String
    }

    private let privileges: [PrivilegeRowData] = [
        PrivilegeRowData(
            icon: "sparkles",
            title: "全链路 AI 智能转菜谱",
            detail: "视频、小红书链接、长图与随手拍极速解析成结构化菜谱"
        ),
        PrivilegeRowData(
            icon: "slider.horizontal.3",
            title: "食材图鉴与分阶段烹饪",
            detail: "主辅料清晰配比、调料量化条，备菜与下锅分步从容跟做"
        ),
        PrivilegeRowData(
            icon: "square.and.arrow.up",
            title: "私厨精美卡片导出分享",
            detail: "支持 3:4 杂志组图与长图分享，自定义你的私厨专属署名"
        ),
        PrivilegeRowData(
            icon: "icloud",
            title: "iCloud 私密备份与多端同步",
            detail: "分类菜谱库、做菜打卡日历与待入库列表安全同步不丢失"
        )
    ]

    private var marqueeDishNames: [String] {
        let userDishes = dataManager.categories
            .flatMap(\.dishes)
            .map(\.imageName)
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = userDishes.filter { seen.insert($0).inserted }
        if unique.count >= 6 {
            return Array(unique.prefix(16))
        }
        return (1...16).map { String(format: "preset_%02d_cover", $0) }
    }

    private var isAnyPurchaseBusy: Bool {
        storeKit.purchasingProductID != nil || storeKit.isRestoring
    }

    private var isLifetimeAlreadyOwnedSelected: Bool {
        selectedProductID == .lifetime && (storeKit.hasLifetimeEntitlement || storeKit.activeTier == .lifetime)
    }

    public init() {}

    public var body: some View {
        ZStack(alignment: .bottom) {
            bgColor.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 22) {
                        marqueeAndHeaderSection
                        membershipPlansSection
                        topUpPacksSection
                        privilegesSection
                        complianceNotesSection
                    }
                    .padding(.bottom, 146)
                }
            }

            bottomPurchaseBar
        }
        .sheet(item: $activeLegalURL) { item in
            InAppSafariView(url: item.url)
                .ignoresSafeArea()
        }
        .alert(
            renewalAlertTitle,
            isPresented: Binding(
                get: { pendingRenewalProductID != nil },
                set: { if !$0 { pendingRenewalProductID = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingRenewalProductID = nil
            }
            Button("确认续费支付") {
                if let targetID = pendingRenewalProductID {
                    pendingRenewalProductID = nil
                    executePurchase(targetID)
                }
            }
        } message: {
            Text(renewalAlertMessage)
        }
        .task {
            await storeKit.loadProducts()
            await storeKit.refreshEntitlements()
            cloudSync.refreshMonthlyQuotaIfNeeded()
            syncDefaultSelectedProduct()
        }
        .onAppear {
            syncDefaultSelectedProduct()
            AnalyticsManager.shared.trackPageView("vip_membership", properties: [
                "is_vip": storeKit.activeTier.isVIP,
                "tier": storeKit.activeTier.rawValue
            ])
            AnalyticsManager.shared.track(eventName: "vip_exposure", properties: [
                "is_vip": storeKit.activeTier.isVIP,
                "tier": storeKit.activeTier.rawValue
            ])
        }
        .onDisappear {
            AnalyticsManager.shared.trackPageLeave("vip_membership", properties: [
                "selected_product_id": selectedProductID.rawValue
            ])
        }
    }

    // MARK: - 顶部极简导航栏
    private var topBar: some View {
        HStack {
            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task { await storeKit.restorePurchases() }
            }) {
                HStack(spacing: 4) {
                    if storeKit.isRestoring {
                        ProgressView()
                            .scaleEffect(0.75)
                    }
                    Text("恢复购买")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(Color(red: 0.42, green: 0.40, blue: 0.37))
                }
            }
            .disabled(isAnyPurchaseBusy)

            Spacer()

            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                dismiss()
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(obsidianColor.opacity(0.78))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.85))
                    .clipShape(Circle())
                    .overlay(
                        Circle().stroke(Color.black.opacity(0.06), lineWidth: 0.8)
                    )
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    // MARK: - 菜谱慢速漂浮画廊 + 标题与实时额度胶囊
    private var marqueeAndHeaderSection: some View {
        VStack(spacing: 14) {
            DishMarqueeHeroView(imageNames: marqueeDishNames, fadeBackground: bgColor)
                .padding(.top, 2)

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(goldAccent)
                    Text("COOKY PRIVATE KITCHEN")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .tracking(1.6)
                        .foregroundColor(goldAccent)
                }

                Text("Cooky 私厨会员")
                    .font(.system(size: 27, weight: .bold, design: .serif))
                    .foregroundColor(obsidianColor)
            }
            .padding(.horizontal, 20)

            if storeKit.activeTier.isVIP {
                activeVIPStatusCard
                    .padding(.horizontal, 18)
            } else {
                currentQuotaPill
                    .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - 已开通 VIP 身份卡（与外部卡片完全同色，展示当前套餐、到期时间、立即续费与额度条）
    private var activeVIPStatusCard: some View {
        let tier = storeKit.activeTier
        let theme = tier.cardTheme
        let monthlyRemain = cloudSync.monthlyRemainingCount
        let monthlyAllowance = max(1, cloudSync.currentMonthlyAllowance)
        let topUp = cloudSync.topUpRemainingCount
        let progress = min(1.0, max(0.0, CGFloat(monthlyRemain) / CGFloat(monthlyAllowance)))

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "crown.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(theme.accentColor)

                    Text(tier.displayName)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(theme.primaryText)
                }

                Text(tier == .lifetime ? "永久尊享" : "生效中")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(theme.badgeText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(theme.badgeBg))

                Spacer()

                if tier == .monthly || tier == .annual {
                    HStack(spacing: 6) {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            let targetProduct: CookyProductID = (tier == .annual) ? .annual : .monthly
                            selectedProductID = targetProduct
                            pendingRenewalProductID = targetProduct
                        }) {
                            Text("立即续费")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(theme.ctaText)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(theme.ctaBg))
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task { await storeKit.openManageSubscriptions() }
                        }) {
                            Text("管理")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(theme.secondaryText)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(theme.badgeBg))
                        }
                        .buttonStyle(.plain)
                    }
                } else if tier == .lifetime {
                    Text("LIFETIME")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .foregroundColor(theme.accentColor)
                }
            }

            if tier != .lifetime {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.secondaryText)
                    Text(storeKit.formattedExpirationSummary)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(theme.primaryText.opacity(0.86))
                }
            }

            Rectangle()
                .fill(theme.dividerColor)
                .frame(height: 0.8)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("本月剩余")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.secondaryText)

                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(monthlyRemain)")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor(theme.accentColor)
                            .monospacedDigit()
                        Text("/ \(monthlyAllowance) 次")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.secondaryText)
                            .monospacedDigit()
                    }

                    Spacer()

                    if topUp > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("加量包剩余")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.secondaryText)

                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text("\(topUp)")
                                    .font(.system(size: 17, weight: .bold, design: .rounded))
                                    .foregroundColor(theme.accentColor)
                                    .monospacedDigit()
                                Text("次")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(theme.secondaryText)
                            }
                        }
                    }
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(theme.trackColor)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: theme.accentGradient,
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: monthlyRemain > 0 ? max(6, geo.size.width * progress) : 0)
                    }
                }
                .frame(height: 4.5)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: theme.backgroundColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(theme.borderColor, lineWidth: 0.9)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 14, y: 6)
        )
    }

    private var currentQuotaPill: some View {
        let tier = cloudSync.vipTier
        let monthlyRemain = cloudSync.monthlyRemainingCount
        let monthlyAllowance = cloudSync.currentMonthlyAllowance
        let topUp = cloudSync.topUpRemainingCount

        let planTitle = tier.isVIP ? tier.displayName : "免费版"

        let quotaText: String = {
            if !tier.isVIP {
                return topUp > 0
                    ? "本月剩余 \(monthlyRemain) 次 · 加量包剩余 \(topUp) 次"
                    : "本月剩余 \(monthlyRemain) 次"
            }
            return topUp > 0
                ? "本月剩余 \(monthlyRemain)/\(monthlyAllowance) 次 · 加量包剩余 \(topUp) 次"
                : "本月剩余 \(monthlyRemain)/\(monthlyAllowance) 次"
        }()

        return HStack(spacing: 8) {
            HStack(spacing: 3) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 8.5, weight: .bold))
                Text("VIP")
                    .font(.system(size: 9.5, weight: .black, design: .rounded))
            }
            .foregroundColor(tier.isVIP ? Color(red: 0.24, green: 0.16, blue: 0.04) : Color(red: 0.56, green: 0.55, blue: 0.53))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(
                Capsule().fill(
                    tier.isVIP
                        ? LinearGradient(
                            colors: [Color(red: 0.99, green: 0.88, blue: 0.56), Color(red: 0.90, green: 0.69, blue: 0.30)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        : LinearGradient(
                            colors: [Color(red: 0.92, green: 0.91, blue: 0.89), Color(red: 0.92, green: 0.91, blue: 0.89)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                )
            )
            .overlay(
                Capsule().stroke(tier.isVIP ? Color(red: 0.82, green: 0.64, blue: 0.30).opacity(0.35) : Color.black.opacity(0.06), lineWidth: 0.7)
            )

            Text(planTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(obsidianColor)

            Text("·")
                .foregroundColor(.secondary)

            Text(quotaText)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color(red: 0.38, green: 0.36, blue: 0.33))
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule()
                .fill(Color.white.opacity(0.92))
                .overlay(
                    Capsule().stroke(Color.black.opacity(0.06), lineWidth: 0.8)
                )
        )
    }

    // MARK: - 会员方案（月度 / 年度 / 永久）
    private var membershipPlansSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: "会员方案", subtitle: "按开通日每月周期重置，不累加")

            VStack(spacing: 10) {
                let introEligible = storeKit.isEligibleForMonthlyIntroOffer
                let monthlyBadge: String? = (storeKit.activeTier == .monthly)
                    ? "当前方案"
                    : (introEligible ? "首月特惠" : nil)
                planCard(
                    productID: .monthly,
                    title: "月度私厨",
                    badge: monthlyBadge,
                    badgeFilled: true,
                    quotaText: "每月 60 次 AI 解析 · 随时可取消",
                    priceText: introEligible ? storeKit.monthlyIntroDisplayPrice() : storeKit.displayPrice(for: .monthly),
                    unitText: introEligible ? "/ 首月" : "/ 月",
                    secondaryNote: introEligible ? "次月起 \(storeKit.displayPrice(for: .monthly))/月" : nil
                )

                planCard(
                    productID: .annual,
                    title: "年度私厨",
                    badge: (storeKit.activeTier == .annual) ? "当前方案" : nil,
                    badgeFilled: (storeKit.activeTier == .annual),
                    quotaText: "每月 60 次 AI 解析 · 折合 ¥10.7/月",
                    priceText: storeKit.displayPrice(for: .annual),
                    unitText: "/ 年",
                    secondaryNote: nil
                )

                planCard(
                    productID: .lifetime,
                    title: (storeKit.hasLifetimeEntitlement || storeKit.activeTier == .lifetime) ? "永久会员" : "早鸟永久 VIP",
                    badge: (storeKit.hasLifetimeEntitlement || storeKit.activeTier == .lifetime) ? "当前方案" : "早鸟买断",
                    badgeFilled: (storeKit.hasLifetimeEntitlement || storeKit.activeTier == .lifetime),
                    quotaText: "每月 30 次 AI 解析 · 一次开通永久有效",
                    priceText: storeKit.displayPrice(for: .lifetime),
                    unitText: "/ 永久",
                    secondaryNote: nil
                )
            }
        }
        .padding(.horizontal, 18)
    }

    @ViewBuilder
    private func planCard(
        productID: CookyProductID,
        title: String,
        badge: String?,
        badgeFilled: Bool,
        quotaText: String,
        priceText: String,
        unitText: String,
        secondaryNote: String?
    ) -> some View {
        let isSelected = (selectedProductID == productID)

        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if productID == .lifetime && (storeKit.hasLifetimeEntitlement || storeKit.activeTier == .lifetime) {
                dataManager.showToast("您已经是永久会员")
            } else if productID == .monthly && storeKit.activeTier == .annual {
                dataManager.showToast("您当前已是年度私厨，到期前无需降级为月卡")
            }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                selectedProductID = productID
            }
        }) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(isSelected ? obsidianColor : Color.black.opacity(0.18), lineWidth: 1.6)
                        .frame(width: 20, height: 20)
                    if isSelected {
                        Circle()
                            .fill(obsidianColor)
                            .frame(width: 11, height: 11)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(obsidianColor)

                        if let badge {
                            Text(badge)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(badgeFilled ? .white : goldAccent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    Capsule().fill(badgeFilled ? obsidianColor : goldSoftBg)
                                )
                        }
                    }

                    Text(quotaText)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(Color(red: 0.44, green: 0.42, blue: 0.39))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(priceText)
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                            .foregroundColor(obsidianColor)
                            .monospacedDigit()
                        Text(unitText)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(Color(red: 0.48, green: 0.45, blue: 0.42))
                    }

                    if let secondaryNote {
                        Text(secondaryNote)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(Color(red: 0.50, green: 0.47, blue: 0.44))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(isSelected ? obsidianColor : Color.black.opacity(0.06), lineWidth: isSelected ? 1.8 : 0.8)
                    )
                    .shadow(color: isSelected ? Color.black.opacity(0.06) : Color.black.opacity(0.02), radius: isSelected ? 10 : 4, y: 3)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 补充加量包（永久有效，可叠加）
    private var topUpPacksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: "补充额度", subtitle: "永久有效 · 不清零 · 可叠加购买")

            HStack(spacing: 10) {
                topUpPackCard(
                    productID: .pack20,
                    countTitle: "20 次加量包",
                    unitPriceNote: "折合 ¥0.60/次",
                    badge: nil
                )
                topUpPackCard(
                    productID: .pack60,
                    countTitle: "60 次加量包",
                    unitPriceNote: "折合 ¥0.47/次",
                    badge: nil
                )
            }
        }
        .padding(.horizontal, 18)
    }

    @ViewBuilder
    private func topUpPackCard(
        productID: CookyProductID,
        countTitle: String,
        unitPriceNote: String,
        badge: String?
    ) -> some View {
        let isSelected = (selectedProductID == productID)

        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if productID == .lifetime && (storeKit.hasLifetimeEntitlement || storeKit.activeTier == .lifetime) {
                dataManager.showToast("您已经是永久会员")
            } else if productID == .monthly && storeKit.activeTier == .annual {
                dataManager.showToast("您当前已是年度私厨，到期前无需降级为月卡")
            }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                selectedProductID = productID
            }
        }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(countTitle)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundColor(obsidianColor)
                    Spacer()
                    if let badge {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(goldAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(goldSoftBg))
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(storeKit.displayPrice(for: productID))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(obsidianColor)
                        .monospacedDigit()
                    Spacer()
                    Text(unitPriceNote)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color(red: 0.50, green: 0.47, blue: 0.44))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(isSelected ? obsidianColor : Color.black.opacity(0.06), lineWidth: isSelected ? 1.8 : 0.8)
                    )
                    .shadow(color: isSelected ? Color.black.opacity(0.05) : Color.black.opacity(0.02), radius: isSelected ? 8 : 3, y: 2)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 会员权益精简列表
    private var privilegesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(title: "私厨权益", subtitle: "专为热爱下厨的你打造")

            VStack(spacing: 0) {
                ForEach(Array(privileges.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(obsidianColor)
                            .frame(width: 34, height: 34)
                            .background(bgColor)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(obsidianColor)
                            Text(item.detail)
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundColor(Color(red: 0.45, green: 0.43, blue: 0.40))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 14)

                    if index < privileges.count - 1 {
                        Divider()
                            .padding(.leading, 60)
                            .opacity(0.5)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.black.opacity(0.06), lineWidth: 0.8)
                    )
            )
        }
        .padding(.horizontal, 18)
    }

    private var complianceNotesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("· 订阅与额度说明：月度（首月 ¥12，次月起 ¥18/月）与年度（¥128/年）为自动续费订阅，到期前 24 小时可随时在 iOS「设置 → Apple ID → 订阅」取消。")
            Text("· 额度结算规则：免费用户每月享 2 次解析额度（首月享 5 次）；VIP 月度周期均按开通日起每月重置且不累加，周期额度用尽后自动使用永久加量包。")
        }
        .font(.system(size: 10.5, weight: .regular))
        .foregroundColor(Color(red: 0.54, green: 0.52, blue: 0.49))
        .lineSpacing(3)
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func sectionHeader(title: String, subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(obsidianColor)
            Spacer()
            Text(subtitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(red: 0.50, green: 0.48, blue: 0.45))
        }
        .padding(.horizontal, 2)
    }

    // MARK: - 底部常驻极简购买栏
    private var bottomPurchaseBar: some View {
        VStack(spacing: 10) {
            Button(action: {
                performPurchase()
            }) {
                HStack(spacing: 8) {
                    if storeKit.purchasingProductID != nil {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.85)
                        Text("正在连接 App Store...")
                    } else if isLifetimeAlreadyOwnedSelected {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text("您已经是永久会员")
                    } else {
                        Text(ctaButtonTitle)
                    }
                }
                .font(.system(size: 15.5, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    Capsule()
                        .fill(isLifetimeAlreadyOwnedSelected ? Color(red: 0.55, green: 0.53, blue: 0.50) : obsidianColor)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 12, y: 5)
            }
            .disabled(isAnyPurchaseBusy || isLifetimeAlreadyOwnedSelected)
            .buttonStyle(.plain)

            HStack(spacing: 10) {
                Button("恢复购买") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task { await storeKit.restorePurchases() }
                }
                .disabled(isAnyPurchaseBusy)

                Text("·")
                    .foregroundColor(Color(red: 0.72, green: 0.70, blue: 0.67))

                Button("隐私政策") {
                    activeLegalURL = SafariURLItem(url: CookyLegalURLs.privacy)
                }

                Text("·")
                    .foregroundColor(Color(red: 0.72, green: 0.70, blue: 0.67))

                Button("会员服务条款") {
                    activeLegalURL = SafariURLItem(url: CookyLegalURLs.terms)
                }

                Text("·")
                    .foregroundColor(Color(red: 0.72, green: 0.70, blue: 0.67))

                Button("获取帮助") {
                    activeLegalURL = SafariURLItem(url: CookyLegalURLs.support)
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(Color(red: 0.42, green: 0.40, blue: 0.37))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(
                    Rectangle()
                        .frame(height: 0.6)
                        .foregroundColor(Color.black.opacity(0.06)),
                    alignment: .top
                )
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private var ctaButtonTitle: String {
        switch selectedProductID {
        case .annual:
            let price = storeKit.displayPrice(for: .annual)
            if storeKit.activeTier == .annual {
                return "\(price) · 立即续费年度私厨"
            } else if storeKit.activeTier.isVIP {
                return "\(price) · 立即升级年度私厨"
            }
            return "\(price) · 立即开通年度私厨"
        case .lifetime:
            let price = storeKit.displayPrice(for: .lifetime)
            return storeKit.activeTier.isVIP
                ? "\(price) · 升级早鸟永久 VIP"
                : "\(price) · 解锁早鸟永久 VIP"
        case .monthly:
            let price = storeKit.isEligibleForMonthlyIntroOffer
                ? storeKit.monthlyIntroDisplayPrice()
                : storeKit.displayPrice(for: .monthly)
            if storeKit.activeTier == .monthly {
                return "\(storeKit.displayPrice(for: .monthly)) · 立即续费月度私厨"
            } else if storeKit.activeTier.isVIP {
                return "\(price) · 续费月度私厨"
            }
            let label = storeKit.isEligibleForMonthlyIntroOffer ? "首月体验月度私厨" : "立即开通月度私厨"
            return "\(price) · \(label)"
        case .pack20:
            return "\(storeKit.displayPrice(for: .pack20)) · 购买 20 次加量包"
        case .pack60:
            return "\(storeKit.displayPrice(for: .pack60)) · 购买 60 次加量包"
        }
    }

    private var renewalAlertTitle: String {
        switch pendingRenewalProductID {
        case .annual:
            return storeKit.activeTier == .annual ? "确认续费年度私厨" : "确认升级为年度私厨"
        case .monthly:
            return "确认续费月度私厨"
        case .lifetime:
            return "确认升级早鸟永久 VIP"
        default:
            return "确认续费会员"
        }
    }

    private var renewalAlertMessage: String {
        switch pendingRenewalProductID {
        case .lifetime:
            return "购买早鸟永久 VIP 后，您的账号将立即升级为终身会员（永久有效，每月享 30 次 AI 解析）。"
        case .annual:
            if storeKit.activeTier == .monthly {
                return "您当前为月度私厨，购买年卡后将立即升级为年度私厨（每月 60 次解析），并且原有剩余会员时长会自动叠加延长，不会浪费。"
            }
            return "续费购买成功后，新的 1 年会员时长会在您当前有效期的基础上自动叠加延长，继续享受年度私厨权益。"
        case .monthly:
            return "续费购买成功后，新的 1 个月会员时长会在您当前有效期的基础上自动叠加延长，继续享受每月 60 次 AI 解析权益。"
        default:
            return "续费购买成功后，新购买的会员时长将在当前有效期基础上自动叠加。"
        }
    }

    private func syncDefaultSelectedProduct() {
        switch storeKit.activeTier {
        case .lifetime:
            if !selectedProductID.isConsumablePack {
                selectedProductID = .pack20
            }
        case .annual:
            if selectedProductID == .monthly {
                selectedProductID = .annual
            }
        case .monthly, .free:
            break
        }
    }

    private func performPurchase() {
        guard !isAnyPurchaseBusy else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        if cloudSync.isGuestMode {
            dataManager.showToast("请先登录 Apple 账号后再开通会员")
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                NotificationCenter.default.post(name: CookyCloudSyncManager.requestSignInNotification, object: nil)
            }
            return
        }

        let chosen = selectedProductID

        if chosen == .lifetime && (storeKit.hasLifetimeEntitlement || storeKit.activeTier == .lifetime) {
            dataManager.showToast("您已经是永久会员")
            return
        }

        // 永久会员不允许再次购买月卡/年卡降级；加量包可自由叠加购买
        if (storeKit.hasLifetimeEntitlement || storeKit.activeTier == .lifetime) && !chosen.isConsumablePack {
            dataManager.showToast("您已经是永久会员，如需更多次数可购买加量包")
            return
        }

        // 年度会员不允许降级购买月卡
        if storeKit.activeTier == .annual && chosen == .monthly {
            dataManager.showToast("您当前已是年度私厨，到期前无需降级为月卡")
            return
        }

        // 已是 VIP 时购买会员方案：弹出提示框告知用户会员时长会叠加 / 升级生效
        if storeKit.activeTier.isVIP && !chosen.isConsumablePack {
            pendingRenewalProductID = chosen
            return
        }
        executePurchase(chosen)
    }

    private func executePurchase(_ chosen: CookyProductID) {
        guard !isAnyPurchaseBusy else { return }
        let wasVIP = storeKit.activeTier.isVIP
        AnalyticsManager.shared.track(eventName: "vip_click", properties: [
            "product_id": chosen.rawValue,
            "plan_title": chosen.displayTitle,
            "is_renewal": wasVIP
        ])
        Task {
            let success = await storeKit.purchase(chosen)
            // 仅首次新开 VIP 后自动关闭弹窗；续费/升级或加量包留在页面以便用户直接看到叠加后的卡片与有效期
            if success && !chosen.isConsumablePack && !wasVIP {
                try? await Task.sleep(nanoseconds: 500_000_000)
                dismiss()
            }
        }
    }
}

// MARK: - 双排无间断慢速漂浮菜谱画廊
private struct DishMarqueeHeroView: View {
    let imageNames: [String]
    let fadeBackground: Color

    private var rowOneNames: [String] {
        let half = max(1, imageNames.count / 2)
        let slice = Array(imageNames.prefix(half))
        return slice.isEmpty ? imageNames : slice
    }

    private var rowTwoNames: [String] {
        let half = max(1, imageNames.count / 2)
        let slice = Array(imageNames.dropFirst(half))
        return slice.isEmpty ? imageNames : slice
    }

    var body: some View {
        VStack(spacing: 10) {
            ContinuousDishMarqueeRow(
                imageNames: rowOneNames,
                speedPointsPerSecond: 14,
                movesLeft: true
            )
            ContinuousDishMarqueeRow(
                imageNames: rowTwoNames,
                speedPointsPerSecond: 11,
                movesLeft: false
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: 158)
        .clipped()
        .overlay(
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [fadeBackground, fadeBackground.opacity(0)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 46)
                Spacer()
                LinearGradient(
                    colors: [fadeBackground.opacity(0), fadeBackground],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 46)
            }
            .allowsHitTesting(false)
        )
    }
}

private struct ContinuousDishMarqueeRow: View {
    let imageNames: [String]
    let speedPointsPerSecond: CGFloat
    let movesLeft: Bool

    @State private var startDate = Date()

    private let tileSize: CGFloat = 70
    private let spacing: CGFloat = 10

    private var cycleWidth: CGFloat {
        CGFloat(max(1, imageNames.count)) * (tileSize + spacing)
    }

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: tileSize + 6)
            .overlay(alignment: .leading) {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startDate))
                    let travel = CGFloat(elapsed) * speedPointsPerSecond
                    let mod = travel.truncatingRemainder(dividingBy: cycleWidth)
                    let offsetX: CGFloat = movesLeft ? -mod : -(cycleWidth - mod)

                    HStack(spacing: spacing) {
                        ForEach(0..<3, id: \.self) { copyIdx in
                            ForEach(Array(imageNames.enumerated()), id: \.offset) { idx, name in
                                DishImageView(name)
                                    .scaledToFill()
                                    .frame(width: tileSize, height: tileSize)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .stroke(Color.black.opacity(0.05), lineWidth: 0.6)
                                    )
                                    .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                                    .id("\(copyIdx)-\(idx)")
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: offsetX)
                }
            }
            .clipped()
    }
}
