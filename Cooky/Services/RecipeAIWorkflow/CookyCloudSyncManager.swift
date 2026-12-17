import Foundation
import CloudKit
import AuthenticationServices
import SwiftUI
import UIKit

/// 账号与 CloudKit 私人库自动同步管理器
/// - 仅保留 Apple ID 登录（Sign in with Apple + iCloud 私人库加密同步）
/// - 支持退出账号切换至游客模式（保留本地数据、暂停云同步）以及注销账号并清除云端数据
@MainActor
public final class CookyCloudSyncManager: NSObject, ObservableObject {
    public static let shared = CookyCloudSyncManager()

    public static let containerIdentifier = "iCloud.com.flamingowt.cooky"
    public static let didRestoreRemoteRecordsNotification = Notification.Name("CookyCloudSyncDidRestoreRemoteRecords")
    public static let requestSignInNotification = Notification.Name("CookyRequestAppleSignIn")
    public static let requestVIPNotification = Notification.Name("CookyRequestVIPMembership")
    public static let requestNewUserNicknameSetupNotification = Notification.Name("CookyRequestNewUserNicknameSetup")
    public static let openEditProfileSheetNotification = Notification.Name("CookyOpenEditProfileSheet")
    public static let freeUserMaxParseQuota: Int = 5

    public enum ParseQuotaCheckResult {
        case allowed
        case guestLoginRequired
        case freeQuotaExhausted
    }

    public enum AppleSignInOutcome {
        case success(String)
        case cancelled
        case failed(String)
    }

    public enum SyncStatus: Equatable {
        case idle
        case syncing
        case synced(Date)
        case unavailable(String)
        case failed(String)

        public var shortLabel: String {
            switch self {
            case .idle:
                return "准备就绪"
            case .syncing:
                return "正在同步..."
            case .synced(let date):
                let f = DateFormatter()
                f.dateFormat = "HH:mm"
                return "已同步 · \(f.string(from: date))"
            case .unavailable(let reason):
                return reason
            case .failed:
                return "同步重试中"
            }
        }
    }

    // MARK: - Published States
    @Published public var isGuestMode: Bool {
        didSet {
            UserDefaults.standard.set(isGuestMode, forKey: guestModeKey)
        }
    }

    @Published public var isSyncEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isSyncEnabled, forKey: syncEnabledKey)
            if isSyncEnabled && !isGuestMode {
                Task { await syncNow(forcePush: false) }
            }
        }
    }
    @Published public var syncStatus: SyncStatus = .idle
    @Published public var lastSyncedAt: Date? = nil
    @Published public var isICloudAccountAvailable: Bool = false
    @Published public var appleICloudUserId: String = ""

    // Apple ID Account Info
    @Published public var appleSignInUserId: String = ""
    @Published public var appleDisplayEmail: String = ""
    @Published public var appleDisplayName: String = ""

    public enum QuotaSource {
        case monthly
        case topUp
    }

    // 会员等级与按开通日滚动月度 AI 解析额度状态
    @Published public private(set) var vipTier: CookyVIPTier = .free
    @Published public private(set) var monthlyUsedCount: Int = 0
    @Published public private(set) var topUpRemainingCount: Int = 0
    @Published public private(set) var isFirstFreeMonth: Bool = true
    @Published public private(set) var currentQuotaCycleKey: String = ""

    private var freeQuotaAnchorDate: Date
    private var vipQuotaAnchorDate: Date?
    private var lastConsumedSources: [QuotaSource] = []

    /// 当前周期总可用月度额度：
    /// - 免费用户：每月 2 次额度，首月 5 次
    /// - 月度/年度 VIP：60 次/月
    /// - 早鸟永久 VIP：30 次/月
    public var currentMonthlyAllowance: Int {
        if vipTier.isVIP {
            return vipTier.monthlyAllowanceForVIP
        }
        return isFirstFreeMonth ? Self.freeUserMaxParseQuota : 2
    }

    public var monthlyRemainingCount: Int {
        max(0, currentMonthlyAllowance - monthlyUsedCount)
    }

    public var totalRemainingParseCount: Int {
        monthlyRemainingCount + topUpRemainingCount
    }

    /// 兼容旧调用方（返回当前总剩余解析次数 = 本周期剩余 + 永久加量包）
    public var freeRemainingParseCount: Int {
        totalRemainingParseCount
    }

    public var quotaBadgeShortText: String {
        if topUpRemainingCount > 0 {
            return "剩余 \(monthlyRemainingCount)+\(topUpRemainingCount) 次"
        }
        return "剩余 \(monthlyRemainingCount)/\(currentMonthlyAllowance) 次"
    }

    public var quotaExhaustedMessage: String {
        if vipTier.isVIP {
            return "本周期 VIP 解析额度已用完，可购买永久加量包继续解析"
        }
        return "本周期免费解析额度已用完，开通 VIP 或购买加量包继续解析"
    }

    /// 按锚定日起每满 1 个自然月计算周期索引（按日粒度归一化，避免重启或 StoreKit 同步毫秒差异误重置已用次数）
    public func refreshMonthlyQuotaIfNeeded(now: Date = Date()) {
        let ud = UserDefaults.standard
        let cal = Calendar(identifier: .gregorian)
        let activeAnchorRaw = vipTier.isVIP ? (vipQuotaAnchorDate ?? now) : freeQuotaAnchorDate
        let anchorDay = cal.startOfDay(for: activeAnchorRaw)
        let todayStart = cal.startOfDay(for: now)
        let elapsedMonths = max(0, cal.dateComponents([.month], from: anchorDay, to: todayStart).month ?? 0)
        let anchorDayStamp = Int(anchorDay.timeIntervalSince1970 / 86_400)
        let cycleKey = "\(vipTier.rawValue)_\(anchorDayStamp)_\(elapsedMonths)"

        if !vipTier.isVIP {
            let firstMonth = (elapsedMonths == 0)
            if isFirstFreeMonth != firstMonth {
                isFirstFreeMonth = firstMonth
                ud.set(firstMonth, forKey: firstFreeMonthKey)
            }
        }

        if currentQuotaCycleKey.isEmpty {
            currentQuotaCycleKey = cycleKey
            ud.set(cycleKey, forKey: quotaCycleKeyStorageKey)
            return
        }
        guard cycleKey != currentQuotaCycleKey else { return }

        currentQuotaCycleKey = cycleKey
        monthlyUsedCount = 0
        ud.set(cycleKey, forKey: quotaCycleKeyStorageKey)
        ud.set(0, forKey: monthlyUsedCountKey)
    }

    public func syncVIPTier(_ tier: CookyVIPTier, anchorDate: Date? = nil) {
        let ud = UserDefaults.standard
        if let anchorDate {
            self.vipQuotaAnchorDate = anchorDate
            ud.set(anchorDate.timeIntervalSince1970, forKey: vipAnchorStorageKey)
        } else if !tier.isVIP {
            self.vipQuotaAnchorDate = nil
            ud.removeObject(forKey: vipAnchorStorageKey)
        }
        if self.vipTier != tier {
            self.vipTier = tier
        }
        ud.set(tier.isVIP ? "paid" : "free", forKey: Self.lastBillingTypeStorageKey)
        ud.set(tier.rawValue, forKey: Self.lastVIPTierStorageKey)
        refreshMonthlyQuotaIfNeeded()
    }

    public func addTopUpParseQuota(_ amount: Int) {
        guard amount > 0 else { return }
        topUpRemainingCount += amount
        UserDefaults.standard.set(topUpRemainingCount, forKey: topUpRemainingKey)
    }

    private static let lastBillingTypeStorageKey = "cooky_last_billing_type_v1"
    private static let lastVIPTierStorageKey = "cooky_last_vip_tier_v1"
    private static let lastQuotaSourceStorageKey = "cooky_last_quota_source_v1"

    public nonisolated static func currentLLMBillingHeaders() -> (billingType: String, vipTier: String, quotaSource: String) {
        let ud = UserDefaults.standard
        let fallbackTier = ud.string(forKey: "cooky_vip_tier_v2") ?? "free"
        let billingType = ud.string(forKey: lastBillingTypeStorageKey) ?? (fallbackTier == "free" ? "free" : "paid")
        let vipTier = ud.string(forKey: lastVIPTierStorageKey) ?? fallbackTier
        let quotaSource = ud.string(forKey: lastQuotaSourceStorageKey) ?? "monthly"
        return (billingType, vipTier, quotaSource)
    }

    private func recordBillingContext(billingType: String, quotaSource: String) {
        let ud = UserDefaults.standard
        ud.set(billingType, forKey: Self.lastBillingTypeStorageKey)
        ud.set(vipTier.rawValue, forKey: Self.lastVIPTierStorageKey)
        ud.set(quotaSource, forKey: Self.lastQuotaSourceStorageKey)
    }

    /// 校验并扣减一次解析额度：
    /// - 游客模式：直接拦截并引导登录
    /// - 已登录用户（含免费与 VIP）：先刷新月度周期，优先消耗本月额度，用完后消耗永久加量包
    public func tryConsumeParseQuota() -> ParseQuotaCheckResult {
        if isGuestMode {
            return .guestLoginRequired
        }
        refreshMonthlyQuotaIfNeeded()

        if monthlyRemainingCount > 0 {
            monthlyUsedCount += 1
            UserDefaults.standard.set(monthlyUsedCount, forKey: monthlyUsedCountKey)
            lastConsumedSources.append(.monthly)
            recordBillingContext(billingType: vipTier.isVIP ? "paid" : "free", quotaSource: "monthly")
            return .allowed
        }

        if topUpRemainingCount > 0 {
            topUpRemainingCount -= 1
            UserDefaults.standard.set(topUpRemainingCount, forKey: topUpRemainingKey)
            lastConsumedSources.append(.topUp)
            recordBillingContext(billingType: "paid", quotaSource: "topUp")
            return .allowed
        }

        return .freeQuotaExhausted
    }

    /// 链接打不开或前置校验失败未调用大模型时，退回本次预扣的 1 次解析额度至原额度池
    public func refundParseQuotaIfNeeded() {
        guard !isGuestMode else { return }
        guard let lastSource = lastConsumedSources.popLast() else {
            if monthlyUsedCount > 0 {
                monthlyUsedCount -= 1
                UserDefaults.standard.set(monthlyUsedCount, forKey: monthlyUsedCountKey)
            }
            return
        }
        switch lastSource {
        case .monthly:
            if monthlyUsedCount > 0 {
                monthlyUsedCount -= 1
                UserDefaults.standard.set(monthlyUsedCount, forKey: monthlyUsedCountKey)
            }
        case .topUp:
            topUpRemainingCount += 1
            UserDefaults.standard.set(topUpRemainingCount, forKey: topUpRemainingKey)
        }
    }

    /// 一次性取消当前账号（含本地快照保险箱）的测试 VIP 状态，用于验收普通用户 5 次剩余解析额度
    public func resetCurrentAccountVIPOnceIfNeeded() {
        let resetFlagKey = "cooky_reset_vip_for_quota_v1"
        guard !UserDefaults.standard.bool(forKey: resetFlagKey) else { return }

        let dm = RecipeDataManager.shared
        dm.isVIP = false
        dm.vipPlanName = ""
        UserDefaults.standard.set(false, forKey: "cooky_is_vip")
        UserDefaults.standard.set("", forKey: "cooky_vip_plan_name")

        // 若本地账号保险箱存在，也同步取消其中的 VIP 状态
        if FileManager.default.fileExists(atPath: accountVaultURL.path),
           let data = try? Data(contentsOf: accountVaultURL),
           let old = try? JSONDecoder().decode(LocalAccountVault.self, from: data) {
            let updated = LocalAccountVault(
                savedAt: old.savedAt,
                categories: old.categories,
                deletedCategories: old.deletedCategories,
                deletedDishes: old.deletedDishes,
                cookingRecords: old.cookingRecords,
                pendingItems: old.pendingItems,
                userNickname: old.userNickname,
                userBio: old.userBio,
                userIdNumber: old.userIdNumber,
                selectedAvatarPreset: old.selectedAvatarPreset,
                customAvatarData: old.customAvatarData,
                isVIP: false,
                vipPlanName: ""
            )
            if let encoded = try? JSONEncoder().encode(updated) {
                try? encoded.write(to: accountVaultURL, options: .atomic)
            }
        }
        UserDefaults.standard.set(true, forKey: resetFlagKey)
    }

    public var isAppleBound: Bool {
        !isGuestMode && (isICloudAccountAvailable || !appleSignInUserId.isEmpty)
    }

    public var isSignedIn: Bool {
        isAppleBound
    }

    public var appleAccountSummary: String {
        if isGuestMode {
            return "游客模式 · 数据仅存本地"
        }
        if !appleDisplayEmail.isEmpty {
            return appleDisplayEmail
        }
        if !appleDisplayName.isEmpty {
            return appleDisplayName
        }
        if !appleSignInUserId.isEmpty {
            return "Apple ID (\(appleSignInUserId.prefix(6))...)"
        }
        if isICloudAccountAvailable {
            return "当前设备 Apple ID (iCloud)"
        }
        return "未登录 Apple ID"
    }

    // MARK: - Private Keys & CloudKit
    private let guestModeKey = "cooky_account_guest_mode_v1"
    private let freeParseUsedKey = "cooky_free_ai_parse_used_v1"
    private let monthlyUsedCountKey = "cooky_quota_monthly_used_v2"
    private let topUpRemainingKey = "cooky_quota_topup_remaining_v2"
    private let firstFreeMonthKey = "cooky_quota_first_free_month_v2"
    private let freeAnchorStorageKey = "cooky_quota_free_anchor_v3"
    private let vipAnchorStorageKey = "cooky_quota_vip_anchor_v3"
    private let quotaCycleKeyStorageKey = "cooky_quota_cycle_key_v3"
    private let hasCompletedNicknameSetupKey = "cooky_has_completed_nickname_setup_v1"
    private let syncEnabledKey = "cooky_icloud_sync_enabled_v1"
    private let localUpdatedAtKey = "cooky_icloud_local_updated_at_v1"
    private let lastSyncedAtKey = "cooky_icloud_last_synced_at_v1"
    private let uploadedMediaSetKey = "cooky_icloud_uploaded_media_v1"
    private let appleSignInIdKey = "cooky_account_apple_signin_id"
    private let appleEmailKey = "cooky_account_apple_email"
    private let appleNameKey = "cooky_account_apple_name"

    private let snapshotRecordType = "CookyLibrarySnapshot"
    private let snapshotRecordName = "primary_library_v1"
    private let mediaRecordType = "CookyMediaAsset"

    private lazy var container: CKContainer = {
        CKContainer(identifier: Self.containerIdentifier)
    }()

    private var privateDB: CKDatabase {
        container.privateCloudDatabase
    }

    private var pushDebounceTask: Task<Void, Never>? = nil
    private var isApplyingRemoteRestore = false
    private var appleAuthContinuation: CheckedContinuation<Result<Void, Error>, Never>? = nil

    private struct CloudLibraryPayload: Codable {
        let schemaVersion: Int
        let updatedAt: Date
        let categories: [DishCategory]
        let deletedCategories: [DeletedCategoryItem]
        let deletedDishes: [DeletedDishItem]
        let cookingRecords: [CookingRecord]
        let userNickname: String
        let userBio: String?
        let userIdNumber: String?
        let selectedAvatarPreset: String
        let hasCustomAvatar: Bool
        // 兼容历史云端快照解码
        let boundPhoneNumber: String?
        let boundWeChatNickname: String?
    }

    /// 本地账号完整快照缓存：退出至游客模式时完整保存在本机（不删任何图片与缓存），重新登录 Apple ID 时秒级无感切回
    private struct LocalAccountVault: Codable {
        let savedAt: Date
        let categories: [DishCategory]
        let deletedCategories: [DeletedCategoryItem]
        let deletedDishes: [DeletedDishItem]
        let cookingRecords: [CookingRecord]
        let pendingItems: [PendingRecipeItem]
        let userNickname: String
        let userBio: String
        let userIdNumber: String
        let selectedAvatarPreset: String
        let customAvatarData: Data?
        let isVIP: Bool
        let vipPlanName: String
    }

    private var accountVaultURL: URL {
        documentsURL.appendingPathComponent("cooky_signed_in_account_vault_v1.json")
    }

    private override init() {
        if UserDefaults.standard.object(forKey: syncEnabledKey) == nil {
            UserDefaults.standard.set(true, forKey: syncEnabledKey)
        }
        let savedAppleId = UserDefaults.standard.string(forKey: appleSignInIdKey) ?? ""
        let savedGuest: Bool
        if UserDefaults.standard.object(forKey: guestModeKey) == nil {
            // 全新安装且尚未登录 Apple ID 时，默认进入干净游客态
            savedGuest = savedAppleId.isEmpty
            UserDefaults.standard.set(savedGuest, forKey: guestModeKey)
        } else {
            savedGuest = UserDefaults.standard.bool(forKey: guestModeKey)
        }
        self.isGuestMode = savedGuest
        self.isSyncEnabled = UserDefaults.standard.bool(forKey: syncEnabledKey)
        self.appleSignInUserId = savedAppleId
        self.appleDisplayEmail = UserDefaults.standard.string(forKey: appleEmailKey) ?? ""
        self.appleDisplayName = UserDefaults.standard.string(forKey: appleNameKey) ?? ""
        let ud = UserDefaults.standard
        if let savedTier = ud.string(forKey: "cooky_vip_tier_v2"),
           let tier = CookyVIPTier(rawValue: savedTier) {
            self.vipTier = tier
        }
        if ud.object(forKey: monthlyUsedCountKey) == nil {
            let legacyUsed = ud.integer(forKey: freeParseUsedKey)
            ud.set(legacyUsed, forKey: monthlyUsedCountKey)
        }
        if ud.object(forKey: freeAnchorStorageKey) == nil {
            ud.set(Date().timeIntervalSince1970, forKey: freeAnchorStorageKey)
        }
        self.freeQuotaAnchorDate = Date(timeIntervalSince1970: ud.double(forKey: freeAnchorStorageKey))
        let savedVIPAnchor = ud.double(forKey: vipAnchorStorageKey)
        self.vipQuotaAnchorDate = savedVIPAnchor > 0 ? Date(timeIntervalSince1970: savedVIPAnchor) : nil

        if ud.object(forKey: firstFreeMonthKey) == nil {
            ud.set(true, forKey: firstFreeMonthKey)
        }
        self.monthlyUsedCount = ud.integer(forKey: monthlyUsedCountKey)
        self.topUpRemainingCount = ud.integer(forKey: topUpRemainingKey)
        self.isFirstFreeMonth = ud.bool(forKey: firstFreeMonthKey)
        self.currentQuotaCycleKey = ud.string(forKey: quotaCycleKeyStorageKey) ?? ""
        if savedGuest {
            self.syncStatus = .unavailable("游客模式 · 仅存本地")
        } else if let ts = UserDefaults.standard.object(forKey: lastSyncedAtKey) as? Date {
            self.lastSyncedAt = ts
            self.syncStatus = .synced(ts)
        }
        super.init()
        refreshMonthlyQuotaIfNeeded()
        NotificationCenter.default.addObserver(
            forName: CookingRecord.didSaveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.schedulePush()
            }
        }
    }

    // MARK: - Lifecycle & Public Sync API

    public func startAutoSync() {
        if isGuestMode {
            migrateLegacyGuestWorkspaceIfNeeded()
            self.syncStatus = .unavailable("游客模式 · 仅存本地")
            return
        }
        Task {
            await refreshAccountStatus()
            if !isGuestMode && isSyncEnabled && isICloudAccountAvailable {
                await syncNow(forcePush: false)
            }
        }
    }

    /// 兼容升级前已处于游客模式的设备：将尚未封存的原账号数据安全存入本地保险箱，并立即将游客前台恢复为出厂预设状态
    public func migrateLegacyGuestWorkspaceIfNeeded() {
        guard isGuestMode else { return }
        guard !FileManager.default.fileExists(atPath: accountVaultURL.path) else { return }

        let dm = RecipeDataManager.shared
        let ud = UserDefaults.standard
        let savedNick = (ud.string(forKey: "cooky_user_nickname") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let savedId = (ud.string(forKey: "cooky_user_id_number") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let allDishes = dm.categories.flatMap { $0.dishes }
        let existingRecords = CookingRecord.loadSaved(dishes: allDishes)
        let pendingItems = PendingRecipeQueueManager.shared.pendingItems
        // 全新安装的干净游客态没有任何历史账号数据，无需创建旧账号保险箱
        let hasLegacyUserData = (!savedNick.isEmpty && savedNick != "游客")
            || !savedId.isEmpty
            || !existingRecords.isEmpty
            || !pendingItems.isEmpty
        guard hasLegacyUserData else { return }

        let resolvedNick = (savedNick.isEmpty || savedNick == "游客") ? "私厨" : savedNick
        let resolvedId = savedId.isEmpty ? String(Int.random(in: 1000000000...9999999999)) : savedId

        let vault = LocalAccountVault(
            savedAt: Date(),
            categories: dm.categories,
            deletedCategories: dm.deletedCategories,
            deletedDishes: dm.deletedDishes,
            cookingRecords: existingRecords,
            pendingItems: PendingRecipeQueueManager.shared.pendingItems,
            userNickname: resolvedNick,
            userBio: ud.string(forKey: "cooky_user_bio") ?? "",
            userIdNumber: resolvedId,
            selectedAvatarPreset: ud.string(forKey: "cooky_avatar_preset") ?? "person.fill",
            customAvatarData: ud.data(forKey: "cooky_custom_avatar_data"),
            isVIP: ud.bool(forKey: "cooky_is_vip"),
            vipPlanName: ud.string(forKey: "cooky_vip_plan_name") ?? ""
        )
        if let data = try? JSONEncoder().encode(vault) {
            try? data.write(to: accountVaultURL, options: .atomic)
        }

        isApplyingRemoteRestore = true
        defer { isApplyingRemoteRestore = false }
        dm.resetToGuestFactoryState()
        CookingRecord.save([], triggerCloudSync: false)
        NotificationCenter.default.post(name: Self.didRestoreRemoteRecordsNotification, object: [CookingRecord]())
        PendingRecipeQueueManager.shared.replaceItemsSilently([])
    }

    public func refreshAccountStatus() async {
        if isGuestMode {
            self.syncStatus = .unavailable("游客模式 · 仅存本地")
            return
        }
        do {
            let status = try await container.accountStatus()
            switch status {
            case .available:
                self.isICloudAccountAvailable = true
                if let recordID = try? await container.userRecordID() {
                    self.appleICloudUserId = recordID.recordName
                }
                if case .unavailable = self.syncStatus {
                    self.syncStatus = lastSyncedAt.map { .synced($0) } ?? .idle
                }
            case .noAccount:
                self.isICloudAccountAvailable = false
                self.syncStatus = .unavailable("未登录 iCloud")
            case .restricted:
                self.isICloudAccountAvailable = false
                self.syncStatus = .unavailable("iCloud 受限")
            case .temporarilyUnavailable:
                self.isICloudAccountAvailable = false
                self.syncStatus = .unavailable("iCloud 暂不可用")
            case .couldNotDetermine:
                self.isICloudAccountAvailable = false
                self.syncStatus = .unavailable("无法检测 iCloud")
            @unknown default:
                self.isICloudAccountAvailable = false
                self.syncStatus = .unavailable("iCloud 状态未知")
            }
        } catch {
            self.isICloudAccountAvailable = false
            self.syncStatus = .unavailable("需在系统设置开启 iCloud")
        }
    }

    /// 本地数据变更后调用（自动防抖 2.5 秒后静默推送到用户的 CloudKit 私人库）
    public func schedulePush() {
        guard !isApplyingRemoteRestore else { return }
        let now = Date()
        UserDefaults.standard.set(now, forKey: localUpdatedAtKey)
        guard !isGuestMode, isSyncEnabled else { return }

        pushDebounceTask?.cancel()
        pushDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, !self.isGuestMode else { return }
            await self.syncNow(forcePush: true)
        }
    }

    /// 双向同步：若云端较新则恢复到本地，否则推送本地最新快照与自定义图片至 iCloud 私人库
    public func syncNow(forcePush: Bool = false) async {
        guard !isGuestMode else {
            self.syncStatus = .unavailable("游客模式 · 仅存本地")
            return
        }
        guard isSyncEnabled else { return }
        if case .syncing = syncStatus { return }

        await refreshAccountStatus()
        guard isICloudAccountAvailable else { return }

        syncStatus = .syncing
        let snapshotID = CKRecord.ID(recordName: snapshotRecordName)

        do {
            let remoteRecord = try await fetchRecordIfExists(id: snapshotID)
            let localUpdatedAt = UserDefaults.standard.object(forKey: localUpdatedAtKey) as? Date

            if !forcePush,
               let remote = remoteRecord,
               let remoteDate = remote["updatedAt"] as? Date,
               let asset = remote["payload"] as? CKAsset,
               let fileURL = asset.fileURL,
               (localUpdatedAt == nil || remoteDate.timeIntervalSince(localUpdatedAt!) > 1.5) {
                let rawData = try Data(contentsOf: fileURL)
                let compression = (remote["compression"] as? String) ?? ""
                let jsonData: Data
                if compression == "zlib",
                   let inflated = try? (rawData as NSData).decompressed(using: .zlib) as Data {
                    jsonData = inflated
                } else {
                    jsonData = rawData
                }
                let decoded = try JSONDecoder().decode(CloudLibraryPayload.self, from: jsonData)
                try await applyRemotePayload(decoded)
                let syncedTime = Date()
                self.lastSyncedAt = syncedTime
                UserDefaults.standard.set(remoteDate, forKey: localUpdatedAtKey)
                UserDefaults.standard.set(syncedTime, forKey: lastSyncedAtKey)
                self.syncStatus = .synced(syncedTime)
                return
            }

            // 否则将本地最新数据推送到 CloudKit 私人库
            try await pushLocalSnapshot(existingRecord: remoteRecord)
            let syncedTime = Date()
            self.lastSyncedAt = syncedTime
            UserDefaults.standard.set(syncedTime, forKey: lastSyncedAtKey)
            self.syncStatus = .synced(syncedTime)
        } catch {
            print("⚠️ [CookyCloudSync] Sync error: \(error.localizedDescription)")
            self.syncStatus = .failed(error.localizedDescription)
        }
    }

    // MARK: - Push & Pull Implementation

    private func fetchRecordIfExists(id: CKRecord.ID) async throws -> CKRecord? {
        do {
            return try await privateDB.record(for: id)
        } catch let ckError as CKError where ckError.code == .unknownItem {
            return nil
        }
    }

    private func pushLocalSnapshot(existingRecord: CKRecord?) async throws {
        let dm = RecipeDataManager.shared
        let allDishes = dm.categories.flatMap { $0.dishes }
        let cookingRecords = CookingRecord.loadSaved(dishes: allDishes)
        let now = Date()

        // 1. 增量上传尚未同步过的本地自定义图片（菜谱封面、步骤图、日历随手拍、自定义头像）
        let mediaFiles = collectReferencedLocalMediaFiles(categories: dm.categories, records: cookingRecords)
        await uploadMissingMediaFiles(mediaFiles)
        if let avatarData = dm.customAvatarData {
            await uploadCustomAvatarIfNeeded(avatarData)
        }

        // 2. 序列化并启用原生 zlib 无损压缩，打包为 CKAsset 写入主快照记录（体积缩减 70%~85%）
        let payload = CloudLibraryPayload(
            schemaVersion: 2,
            updatedAt: now,
            categories: dm.categories,
            deletedCategories: dm.deletedCategories,
            deletedDishes: dm.deletedDishes,
            cookingRecords: cookingRecords,
            userNickname: dm.userNickname,
            userBio: dm.userBio,
            userIdNumber: dm.userIdNumber,
            selectedAvatarPreset: dm.selectedAvatarPreset,
            hasCustomAvatar: dm.customAvatarData != nil,
            boundPhoneNumber: nil,
            boundWeChatNickname: nil
        )
        let jsonData = try JSONEncoder().encode(payload)
        let compressedData = (try? (jsonData as NSData).compressed(using: .zlib) as Data) ?? jsonData
        let isCompressed = compressedData.count < jsonData.count
        let uploadData = isCompressed ? compressedData : jsonData
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cooky_cloud_snapshot_\(UUID().uuidString).\(isCompressed ? "zlib" : "json")")
        try uploadData.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let record = existingRecord ?? CKRecord(recordType: snapshotRecordType, recordID: CKRecord.ID(recordName: snapshotRecordName))
        record["updatedAt"] = now as CKRecordValue
        record["deviceName"] = UIDevice.current.name as CKRecordValue
        record["compression"] = (isCompressed ? "zlib" : "none") as CKRecordValue
        record["payload"] = CKAsset(fileURL: tempURL)

        _ = try await privateDB.save(record)
        UserDefaults.standard.set(now, forKey: localUpdatedAtKey)
    }

    private func applyRemotePayload(_ payload: CloudLibraryPayload) async throws {
        isApplyingRemoteRestore = true
        defer { isApplyingRemoteRestore = false }

        // 先补齐缺失的自定义图片到本地 Documents
        let neededFiles = collectReferencedLocalMediaFiles(categories: payload.categories, records: payload.cookingRecords)
        await downloadMissingMediaFiles(neededFiles)

        let dm = RecipeDataManager.shared
        if !payload.categories.isEmpty {
            dm.categories = payload.categories
            dm.saveCategories(triggerCloudSync: false)
        }
        dm.deletedCategories = payload.deletedCategories
        dm.deletedDishes = payload.deletedDishes
        dm.saveTrash(triggerCloudSync: false)

        let cleanedRecords = payload.cookingRecords.filter { !$0.isPlanned }
        CookingRecord.save(cleanedRecords, triggerCloudSync: false)
        NotificationCenter.default.post(name: Self.didRestoreRemoteRecordsNotification, object: cleanedRecords)

        if !payload.userNickname.isEmpty {
            let resolvedBio = payload.userBio ?? dm.userBio
            dm.updateProfile(nickname: payload.userNickname, bio: resolvedBio, triggerCloudSync: false)
            if payload.userNickname != "船长" && payload.userNickname != "游客" {
                UserDefaults.standard.set(true, forKey: hasCompletedNicknameSetupKey)
            }
        } else if let bio = payload.userBio, bio != dm.userBio {
            dm.updateProfile(nickname: dm.userNickname, bio: bio, triggerCloudSync: false)
        }
        if let idNum = payload.userIdNumber, !idNum.isEmpty {
            dm.userIdNumber = idNum
            UserDefaults.standard.set(idNum, forKey: "cooky_user_id_number")
        }
        if !payload.selectedAvatarPreset.isEmpty {
            dm.selectedAvatarPreset = payload.selectedAvatarPreset
        }
        if payload.hasCustomAvatar {
            if let avatarData = await downloadCustomAvatar() {
                dm.customAvatarData = avatarData
                UserDefaults.standard.set(avatarData, forKey: "cooky_custom_avatar_data")
            }
        }
    }

    // MARK: - Media CKAsset Helpers

    private var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private func collectReferencedLocalMediaFiles(categories: [DishCategory], records: [CookingRecord]) -> [String] {
        var names = Set<String>()
        for cat in categories {
            for dish in cat.dishes {
                if isLocalPhotoFileName(dish.imageName) {
                    names.insert(dish.imageName)
                }
                for step in (dish.customSteps ?? []) {
                    if isLocalPhotoFileName(step.imageName) {
                        names.insert(step.imageName)
                    }
                }
            }
        }
        for rec in records {
            if let photo = rec.photoFileName, isLocalPhotoFileName(photo) {
                names.insert(photo)
            }
        }
        return Array(names)
    }

    private func isLocalPhotoFileName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".png") || lower.hasPrefix("custom_dish_") || lower.hasPrefix("calendar_photo_")
    }

    private func mediaRecordID(for fileName: String) -> CKRecord.ID {
        let safe = fileName.replacingOccurrences(of: "/", with: "_")
        return CKRecord.ID(recordName: "media_\(safe)")
    }

    /// 将本地图片按目标长边与 JPEG 质量压缩为临时文件再上传 iCloud（仅当压缩后更小时采用，兼顾画质与云端空间）
    private func compressedImageDataForCloud(_ rawData: Data, maxLongEdge: CGFloat, quality: CGFloat) -> Data {
        guard let img = UIImage(data: rawData), img.size.width > 0, img.size.height > 0 else {
            return rawData
        }
        let maxDim = max(img.size.width, img.size.height)
        let scale = min(1.0, maxLongEdge / maxDim)
        let targetSize = CGSize(width: max(1, round(img.size.width * scale)), height: max(1, round(img.size.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { _ in
            img.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        if let compressed = rendered.jpegData(compressionQuality: quality), compressed.count < rawData.count {
            return compressed
        }
        return rawData
    }

    private func uploadMissingMediaFiles(_ fileNames: [String]) async {
        var uploaded = Set(UserDefaults.standard.stringArray(forKey: uploadedMediaSetKey) ?? [])
        let fm = FileManager.default
        var changed = false

        for name in fileNames where !uploaded.contains(name) {
            let fileURL = documentsURL.appendingPathComponent(name)
            guard fm.fileExists(atPath: fileURL.path),
                  let rawData = try? Data(contentsOf: fileURL) else { continue }
            let uploadBytes = compressedImageDataForCloud(rawData, maxLongEdge: 1200, quality: 0.78)
            let tempURL = fm.temporaryDirectory.appendingPathComponent("cooky_media_\(UUID().uuidString).jpg")
            let recID = mediaRecordID(for: name)
            do {
                try uploadBytes.write(to: tempURL, options: .atomic)
                defer { try? fm.removeItem(at: tempURL) }
                let record = (try? await fetchRecordIfExists(id: recID)) ?? CKRecord(recordType: mediaRecordType, recordID: recID)
                record["fileName"] = name as CKRecordValue
                record["file"] = CKAsset(fileURL: tempURL)
                _ = try await privateDB.save(record)
                uploaded.insert(name)
                changed = true
            } catch {
                print("⚠️ [CookyCloudSync] Failed to upload media \(name): \(error.localizedDescription)")
            }
        }

        if changed {
            UserDefaults.standard.set(Array(uploaded), forKey: uploadedMediaSetKey)
        }
    }

    private func downloadMissingMediaFiles(_ fileNames: [String]) async {
        let fm = FileManager.default
        for name in fileNames {
            let destURL = documentsURL.appendingPathComponent(name)
            if fm.fileExists(atPath: destURL.path) { continue }
            let recID = mediaRecordID(for: name)
            do {
                if let record = try await fetchRecordIfExists(id: recID),
                   let asset = record["file"] as? CKAsset,
                   let srcURL = asset.fileURL {
                    let data = try Data(contentsOf: srcURL)
                    try data.write(to: destURL, options: .atomic)
                }
            } catch {
                print("⚠️ [CookyCloudSync] Failed to download media \(name): \(error.localizedDescription)")
            }
        }
    }

    private func uploadCustomAvatarIfNeeded(_ data: Data) async {
        let compressed = compressedImageDataForCloud(data, maxLongEdge: 400, quality: 0.78)
        let digestKey = "cooky_icloud_last_avatar_digest_v1"
        let digest = "\(compressed.count)_\(compressed.prefix(32).base64EncodedString())"
        if UserDefaults.standard.string(forKey: digestKey) == digest {
            return
        }
        let recID = CKRecord.ID(recordName: "media_custom_avatar")
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("cooky_avatar_\(UUID().uuidString).jpg")
        do {
            try compressed.write(to: tempURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let record = (try? await fetchRecordIfExists(id: recID)) ?? CKRecord(recordType: mediaRecordType, recordID: recID)
            record["fileName"] = "custom_avatar.jpg" as CKRecordValue
            record["file"] = CKAsset(fileURL: tempURL)
            _ = try await privateDB.save(record)
            UserDefaults.standard.set(digest, forKey: digestKey)
        } catch {
            print("⚠️ [CookyCloudSync] Avatar upload error: \(error.localizedDescription)")
        }
    }

    private func downloadCustomAvatar() async -> Data? {
        let recID = CKRecord.ID(recordName: "media_custom_avatar")
        guard let record = try? await fetchRecordIfExists(id: recID),
              let asset = record["file"] as? CKAsset,
              let srcURL = asset.fileURL else { return nil }
        return try? Data(contentsOf: srcURL)
    }

    // MARK: - Apple ID 登录 / 退出至游客模式 / 注销账号

    /// 将当前已登录账号的完整状态持久化到本地保险箱，退出至游客模式后原数据与图片缓存均不被清理
    private func saveCurrentAccountToLocalVault() {
        let dm = RecipeDataManager.shared
        let allDishes = dm.categories.flatMap { $0.dishes }
        let cookingRecords = CookingRecord.loadSaved(dishes: allDishes)
        let vault = LocalAccountVault(
            savedAt: Date(),
            categories: dm.categories,
            deletedCategories: dm.deletedCategories,
            deletedDishes: dm.deletedDishes,
            cookingRecords: cookingRecords,
            pendingItems: PendingRecipeQueueManager.shared.pendingItems,
            userNickname: dm.userNickname,
            userBio: dm.userBio,
            userIdNumber: dm.userIdNumber,
            selectedAvatarPreset: dm.selectedAvatarPreset,
            customAvatarData: dm.customAvatarData,
            isVIP: dm.isVIP,
            vipPlanName: dm.vipPlanName
        )
        if let data = try? JSONEncoder().encode(vault) {
            try? data.write(to: accountVaultURL, options: .atomic)
        }
    }

    /// 重新登录时从本地保险箱秒级恢复原账号的全部菜单、分类、日历、待入库与个人资料
    @discardableResult
    private func restoreAccountFromLocalVaultIfPresent() -> Bool {
        guard FileManager.default.fileExists(atPath: accountVaultURL.path),
              let data = try? Data(contentsOf: accountVaultURL),
              let vault = try? JSONDecoder().decode(LocalAccountVault.self, from: data) else {
            return false
        }
        isApplyingRemoteRestore = true
        defer { isApplyingRemoteRestore = false }

        RecipeDataManager.shared.restoreFromAccountVault(
            categories: vault.categories,
            deletedCategories: vault.deletedCategories,
            deletedDishes: vault.deletedDishes,
            userNickname: vault.userNickname,
            userBio: vault.userBio,
            userIdNumber: vault.userIdNumber,
            selectedAvatarPreset: vault.selectedAvatarPreset,
            customAvatarData: vault.customAvatarData,
            isVIP: vault.isVIP,
            vipPlanName: vault.vipPlanName
        )
        let cleanedRecords = vault.cookingRecords.filter { !$0.isPlanned }
        CookingRecord.save(cleanedRecords, triggerCloudSync: false)
        NotificationCenter.default.post(name: Self.didRestoreRemoteRecordsNotification, object: cleanedRecords)
        PendingRecipeQueueManager.shared.replaceItemsSilently(vault.pendingItems)
        return true
    }

    /// 通过 Apple ID 登录（优先系统 Sign in with Apple，模拟器/无能力环境平滑回落至 iCloud Apple ID）
    public func signInWithApple() async -> AppleSignInOutcome {
        let provider = ASAuthorizationAppleIDProvider()
        let request = provider.createRequest()
        request.requestedScopes = [.fullName, .email]

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self

        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            self.appleAuthContinuation = continuation
            controller.performRequests()
        }

        switch result {
        case .success:
            self.isGuestMode = false
            self.isSyncEnabled = true
            // 优先从本地缓存快照秒速切回原账号数据，再在后台静默校验 iCloud 增量同步
            let restoredFromVault = restoreAccountFromLocalVaultIfPresent()
            Task {
                await refreshAccountStatus()
                if !isGuestMode && isICloudAccountAvailable {
                    await syncNow(forcePush: false)
                }
                await triggerNewUserNicknameSetupIfNeeded(restoredFromVault: restoredFromVault)
            }
            return .success(restoredFromVault ? "已登录 Apple ID，已为你恢复全部数据" : "已通过 Apple ID 登录并开启云同步")
        case .failure(let error):
            if let authErr = error as? ASAuthorizationError, authErr.code == .canceled {
                return .cancelled
            }
            // 非用户主动取消（例如模拟器未登录 Apple ID 或未开通 Capability），尝试检测当前设备 iCloud
            let wasGuest = self.isGuestMode
            self.isGuestMode = false
            await refreshAccountStatus()
            if isICloudAccountAvailable {
                self.isSyncEnabled = true
                let restoredFromVault = restoreAccountFromLocalVaultIfPresent()
                Task {
                    await syncNow(forcePush: false)
                    await triggerNewUserNicknameSetupIfNeeded(restoredFromVault: restoredFromVault)
                }
                return .success(restoredFromVault ? "已通过 Apple ID 登录并恢复原数据" : "已通过当前设备 Apple ID (iCloud) 登录")
            } else {
                self.isGuestMode = wasGuest
                return .failed("未能完成 Apple ID 登录，请在系统「设置」中登录 Apple 账户后重试")
            }
        }
    }

    /// 新用户首次登录后自动跳转个人主页并弹出编辑资料设置昵称（老用户恢复本地保险箱或云端已有自定义昵称则不打扰）
    private func triggerNewUserNicknameSetupIfNeeded(restoredFromVault: Bool) async {
        guard !isGuestMode else { return }
        if restoredFromVault {
            UserDefaults.standard.set(true, forKey: hasCompletedNicknameSetupKey)
            return
        }
        if UserDefaults.standard.bool(forKey: hasCompletedNicknameSetupKey) {
            return
        }
        let currentNick = RecipeDataManager.shared.userNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentNick.isEmpty && currentNick != "船长" && currentNick != "游客" {
            UserDefaults.standard.set(true, forKey: hasCompletedNicknameSetupKey)
            return
        }
        // 新用户确保拥有私厨号，然后通知主界面切到个人主页并弹出设置昵称面板
        if RecipeDataManager.shared.userIdNumber.isEmpty {
            let newId = String(Int.random(in: 1000000000...9999999999))
            RecipeDataManager.shared.userIdNumber = newId
            UserDefaults.standard.set(newId, forKey: "cooky_user_id_number")
        }
        try? await Task.sleep(nanoseconds: 450_000_000)
        NotificationCenter.default.post(name: Self.requestNewUserNicknameSetupNotification, object: nil)
    }

    /// 退出账号并切换至游客模式：
    /// 1. 完整保存当前账号数据到本地缓存保险箱（不删图片文件、不删云端备份）
    /// 2. 前台立刻恢复出厂预设菜谱、清空日历与待入库，用户名置为「游客」且无私厨号
    /// 3. 下次重新登录 Apple ID 时秒速切回原数据
    public func signOutToGuestMode() {
        pushDebounceTask?.cancel()
        pushDebounceTask = nil

        if !isGuestMode {
            saveCurrentAccountToLocalVault()
        }

        isGuestMode = true
        appleSignInUserId = ""
        appleDisplayEmail = ""
        appleDisplayName = ""
        syncStatus = .unavailable("游客模式 · 仅存本地")

        let keys = [appleSignInIdKey, appleEmailKey, appleNameKey]
        for k in keys {
            UserDefaults.standard.removeObject(forKey: k)
        }

        // 前台切换为干净的游客出厂态
        isApplyingRemoteRestore = true
        defer { isApplyingRemoteRestore = false }
        RecipeDataManager.shared.resetToGuestFactoryState()
        CookingRecord.save([], triggerCloudSync: false)
        NotificationCenter.default.post(name: Self.didRestoreRemoteRecordsNotification, object: [CookingRecord]())
        PendingRecipeQueueManager.shared.replaceItemsSilently([])
    }

    /// 注销账号并清除云端备份与账号绑定信息（符合 App Store 审核规范 5.1.1(v)）
    public func deleteCloudDataAndResetAccount() async {
        pushDebounceTask?.cancel()
        pushDebounceTask = nil
        // 1. 删除 CloudKit 私人库中的主快照记录
        if isICloudAccountAvailable {
            let snapshotID = CKRecord.ID(recordName: snapshotRecordName)
            _ = try? await privateDB.deleteRecord(withID: snapshotID)
            let avatarID = CKRecord.ID(recordName: "media_custom_avatar")
            _ = try? await privateDB.deleteRecord(withID: avatarID)
        }
        // 2. 删除本地账号保险箱快照
        try? FileManager.default.removeItem(at: accountVaultURL)

        // 3. 清除本地绑定状态与同步元数据，并切回游客出厂态
        isGuestMode = true
        appleSignInUserId = ""
        appleDisplayEmail = ""
        appleDisplayName = ""
        lastSyncedAt = nil
        syncStatus = .unavailable("游客模式 · 仅存本地")

        let keys = [
            appleSignInIdKey, appleEmailKey, appleNameKey,
            hasCompletedNicknameSetupKey,
            localUpdatedAtKey, lastSyncedAtKey, uploadedMediaSetKey
        ]
        for k in keys {
            UserDefaults.standard.removeObject(forKey: k)
        }

        isApplyingRemoteRestore = true
        defer { isApplyingRemoteRestore = false }
        RecipeDataManager.shared.resetToGuestFactoryState()
        CookingRecord.save([], triggerCloudSync: false)
        NotificationCenter.default.post(name: Self.didRestoreRemoteRecordsNotification, object: [CookingRecord]())
        PendingRecipeQueueManager.shared.replaceItemsSilently([])
    }
}

extension CookyCloudSyncManager: ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    public nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first(where: { $0.isKeyWindow }) ?? ASPresentationAnchor()
        }
    }

    public nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        Task { @MainActor in
            if let cred = authorization.credential as? ASAuthorizationAppleIDCredential {
                self.appleSignInUserId = cred.user
                UserDefaults.standard.set(cred.user, forKey: self.appleSignInIdKey)
                if let email = cred.email, !email.isEmpty {
                    self.appleDisplayEmail = email
                    UserDefaults.standard.set(email, forKey: self.appleEmailKey)
                }
                if let fullName = cred.fullName {
                    let formatted = PersonNameComponentsFormatter.localizedString(from: fullName, style: .default)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !formatted.isEmpty {
                        self.appleDisplayName = formatted
                        UserDefaults.standard.set(formatted, forKey: self.appleNameKey)
                    }
                }
            }
            self.appleAuthContinuation?.resume(returning: .success(()))
            self.appleAuthContinuation = nil
        }
    }

    public nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        Task { @MainActor in
            self.appleAuthContinuation?.resume(returning: .failure(error))
            self.appleAuthContinuation = nil
        }
    }
}
