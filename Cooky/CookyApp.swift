import SwiftUI

@main
struct CookyApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Self.resetLegacyUserDataForPresetV2IfNeeded()
        CookyCloudSyncManager.shared.migrateLegacyGuestWorkspaceIfNeeded()
        #if DEBUG
        Self.resetVIPAndQuotaForSandboxRetestIfNeeded()
        CookyCloudSyncManager.shared.resetCurrentAccountVIPOnceIfNeeded()
        Self.resetFirstRunCoachOnDebugReinstall()
        #endif
        IngredientIconMapper.shared.onUnmatchedIngredient = { name, category in
            AnalyticsManager.shared.trackUnmatchedIngredient(rawName: name, category: category)
        }
        AnalyticsManager.shared.contextProvider = {
            let dm = RecipeDataManager.shared
            let totalDishes = dm.categories.reduce(0) { $0 + $1.dishes.count }
            return (isVip: dm.isVIP, dishCount: totalDishes, categoryCount: dm.categories.count)
        }
        _ = CloudKitConfigManager.shared
        _ = CookyStoreKitManager.shared
        _ = AnalyticsManager.shared
        _ = CookyNotificationManager.shared
        MonitorManager.shared.start()
        AnalyticsManager.shared.track(eventName: "app_open", properties: [
            "launch_type": "cold",
            "entry": "icon"
        ])
    }

    /// 一次性清空旧版预设数据、待入库链接队列与「船长」本地用户数据，切换为全新 16 道精选预制菜谱
    private static func resetLegacyUserDataForPresetV2IfNeeded() {
        let migrationKey = "cooky_preset_16_reset_v2"
        guard !UserDefaults.standard.bool(forKey: migrationKey) else { return }

        let fm = FileManager.default
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let filesToRemove = [
                "cooky_categories.json",
                "cooky_trash.json",
                "PendingRetryCache"
            ]
            for name in filesToRemove {
                let url = docs.appendingPathComponent(name)
                if fm.fileExists(atPath: url.path) {
                    try? fm.removeItem(at: url)
                }
            }
            if let items = try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) {
                for item in items where item.lastPathComponent.hasPrefix("custom_dish_") {
                    try? fm.removeItem(at: item)
                }
            }
        }

        let keysToClear = [
            "com.flamingowt.pending_recipe_queue",
            "com.flamingowt.cooky_cooking_records_v1",
            "cooky_custom_avatar_data",
            "cooky_avatar_preset",
            "cooky_user_nickname",
            "cooky_user_bio",
            "cooky_is_vip",
            "cooky_vip_plan_name"
        ]
        for key in keysToClear {
            UserDefaults.standard.removeObject(forKey: key)
        }
        UserDefaults.standard.set(true, forKey: migrationKey)
    }

    #if DEBUG
    /// 一次性清除本地 VIP 状态与额度缓存，便于真机沙盒从零重新验证首购、续费、升档与加量包
    private static func resetVIPAndQuotaForSandboxRetestIfNeeded() {
        let flagKey = "cooky_reset_vip_sandbox_retest_20261205_v1"
        guard !UserDefaults.standard.bool(forKey: flagKey) else { return }

        let keysToReset = [
            "cooky_vip_tier_v2",
            "cooky_vip_expiration_ts_v2",
            "cooky_vip_will_autorenew_v2",
            "cooky_vip_stacked_exp_ts_v1",
            "cooky_vip_stacked_tier_v1",
            "cooky_verified_lifetime_owned_v2",
            "cooky_processed_consumable_tx_ids_v1",
            "cooky_quota_monthly_used_v2",
            "cooky_quota_topup_remaining_v2",
            "cooky_quota_cycle_key_v3",
            "cooky_quota_free_anchor_v3",
            "cooky_quota_vip_anchor_v3",
            "cooky_quota_first_free_month_v2",
            "cooky_free_ai_parse_used_v1",
            "cooky_is_vip",
            "cooky_vip_plan_name",
            "cooky_last_billing_type_v1",
            "cooky_last_vip_tier_v1",
            "cooky_last_quota_source_v1"
        ]
        let ud = UserDefaults.standard
        for key in keysToReset {
            ud.removeObject(forKey: key)
        }
        ud.set(true, forKey: flagKey)
    }

    /// 开发调试阶段通过 Xcode / devicectl 覆盖安装新包时，自动重置首次教学动画标记，
    /// 保证每次重装后首次打开都能完整验收教学引导（同一安装包二次打开不重复弹出）
    private static func resetFirstRunCoachOnDebugReinstall() {
        guard let execURL = Bundle.main.executableURL,
              let values = try? execURL.resourceValues(forKeys: [.contentModificationDateKey]),
              let modDate = values.contentModificationDate else { return }
        let stamp = String(Int(modDate.timeIntervalSince1970))
        let lastKey = "cooky_debug_last_install_exec_stamp"
        if UserDefaults.standard.string(forKey: lastKey) != stamp {
            UserDefaults.standard.set(stamp, forKey: lastKey)
            UserDefaults.standard.set(false, forKey: "cooky_has_seen_first_run_coach_v1")
        }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.light)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                CloudKitConfigManager.shared.fetchRemoteHTTPConfigIfNeeded()
                CookyCloudSyncManager.shared.startAutoSync()
                CookyECSBackupManager.shared.scheduleBackup(delaySeconds: 4.0)
                CookyCloudSyncManager.shared.refreshMonthlyQuotaIfNeeded()
                Task { await CookyStoreKitManager.shared.refreshEntitlements() }
                Task { await CookyNotificationManager.shared.refreshAuthorizationStatus() }
            } else if newPhase == .background {
                CookyNotificationManager.shared.rescheduleSmartNotifications()
            }
        }
    }
}

