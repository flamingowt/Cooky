import Foundation
import UserNotifications
import SwiftUI

/// 第一阶段（v1）本地智能推送与转化归因引擎
/// - 基于 UNUserNotificationCenter 本地动态排程，零服务器推送成本、天然千人千面
/// - 支持：工作日晚餐灵感（周二/周四 16:45）、周末厨房营业（周六 09:45）、收藏防吃灰唤醒（3天后 17:00）、月度复盘（每月1日 10:00）、烹饪计时器后台到点提醒
/// - 完整埋点：push_permission_result / push_scheduled / push_open / push_conversion（点击后 2 小时内看菜/开做/打卡自动归因）
@MainActor
public final class CookyNotificationManager: NSObject, ObservableObject {
    public static let shared = CookyNotificationManager()

    public static let didTapPushRouteNotification = Notification.Name("CookyDidTapPushRoute")

    public enum PushRoute {
        case dish(String)
        case pendingQueue
        case calendar
    }

    // MARK: - Published Settings
    @Published public var authorizationStatus: UNAuthorizationStatus = .notDetermined

    @Published public var weekdayDinnerEnabled: Bool {
        didSet {
            UserDefaults.standard.set(weekdayDinnerEnabled, forKey: weekdayDinnerKey)
            rescheduleSmartNotifications()
        }
    }
    @Published public var weekdayDinnerHour: Int {
        didSet {
            UserDefaults.standard.set(weekdayDinnerHour, forKey: weekdayHourKey)
            rescheduleSmartNotifications()
        }
    }
    @Published public var weekdayDinnerMinute: Int {
        didSet {
            UserDefaults.standard.set(weekdayDinnerMinute, forKey: weekdayMinuteKey)
            rescheduleSmartNotifications()
        }
    }
    @Published public var weekendKitchenEnabled: Bool {
        didSet {
            UserDefaults.standard.set(weekendKitchenEnabled, forKey: weekendKitchenKey)
            rescheduleSmartNotifications()
        }
    }
    @Published public var pendingWakeupEnabled: Bool {
        didSet {
            UserDefaults.standard.set(pendingWakeupEnabled, forKey: pendingWakeupKey)
            rescheduleSmartNotifications()
        }
    }
    @Published public var monthlyRecapEnabled: Bool {
        didSet {
            UserDefaults.standard.set(monthlyRecapEnabled, forKey: monthlyRecapKey)
            rescheduleSmartNotifications()
        }
    }

    public var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    public var weekdayTimeLabel: String {
        String(format: "%02d:%02d", weekdayDinnerHour, weekdayDinnerMinute)
    }

    // MARK: - Private Keys
    private let weekdayDinnerKey = "cooky_push_weekday_dinner_enabled"
    private let weekdayHourKey = "cooky_push_weekday_hour"
    private let weekdayMinuteKey = "cooky_push_weekday_minute"
    private let weekendKitchenKey = "cooky_push_weekend_enabled"
    private let pendingWakeupKey = "cooky_push_pending_wakeup_enabled"
    private let monthlyRecapKey = "cooky_push_monthly_recap_enabled"
    private let reportedScheduleKeysKey = "cooky_push_reported_schedule_keys_v1"

    // 2 小时内转化归因窗口
    private let lastOpenTypeKey = "cooky_push_last_open_type"
    private let lastOpenDishIdKey = "cooky_push_last_open_dish_id"
    private let lastOpenDishNameKey = "cooky_push_last_open_dish_name"
    private let lastOpenTimeKey = "cooky_push_last_open_ts"
    private let lastOpenConvertedKey = "cooky_push_last_open_converted"

    private let smartIdPrefix = "cooky.smart."
    private let timerNotificationId = "cooky.cooking.timer"
    private let delegateProxy = NotificationCenterDelegateProxy()

    private override init() {
        let ud = UserDefaults.standard
        if ud.object(forKey: weekdayDinnerKey) == nil { ud.set(true, forKey: weekdayDinnerKey) }
        if ud.object(forKey: weekdayHourKey) == nil { ud.set(16, forKey: weekdayHourKey) }
        if ud.object(forKey: weekdayMinuteKey) == nil { ud.set(45, forKey: weekdayMinuteKey) }
        if ud.object(forKey: weekendKitchenKey) == nil { ud.set(true, forKey: weekendKitchenKey) }
        if ud.object(forKey: pendingWakeupKey) == nil { ud.set(true, forKey: pendingWakeupKey) }
        if ud.object(forKey: monthlyRecapKey) == nil { ud.set(true, forKey: monthlyRecapKey) }

        self.weekdayDinnerEnabled = ud.bool(forKey: weekdayDinnerKey)
        self.weekdayDinnerHour = ud.integer(forKey: weekdayHourKey)
        self.weekdayDinnerMinute = ud.integer(forKey: weekdayMinuteKey)
        self.weekendKitchenEnabled = ud.bool(forKey: weekendKitchenKey)
        self.pendingWakeupEnabled = ud.bool(forKey: pendingWakeupKey)
        self.monthlyRecapEnabled = ud.bool(forKey: monthlyRecapKey)

        super.init()
        UNUserNotificationCenter.current().delegate = delegateProxy
        Task { await refreshAuthorizationStatus() }
    }

    // MARK: - Authorization

    public func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        self.authorizationStatus = settings.authorizationStatus
    }

    @discardableResult
    public func requestAuthorization(triggerSource: String) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let current = await center.notificationSettings()
        self.authorizationStatus = current.authorizationStatus

        if current.authorizationStatus == .authorized || current.authorizationStatus == .provisional {
            return true
        }
        if current.authorizationStatus == .denied {
            return false
        }

        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorizationStatus()
            AnalyticsManager.shared.track(eventName: "push_permission_result", properties: [
                "trigger_source": triggerSource,
                "granted": granted
            ])
            if granted {
                rescheduleSmartNotifications()
            }
            return granted
        } catch {
            return false
        }
    }

    // MARK: - Conversion Attribution (2小时内看菜 / 开始制作 / 日历打卡自动归因)

    public func trackConversionIfAttributed(action: String, dishId: String = "", dishName: String = "") {
        let ud = UserDefaults.standard
        guard !ud.bool(forKey: lastOpenConvertedKey),
              let openTs = ud.object(forKey: lastOpenTimeKey) as? Date,
              Date().timeIntervalSince(openTs) <= 2 * 3600 else {
            return
        }
        let pushType = ud.string(forKey: lastOpenTypeKey) ?? ""
        guard !pushType.isEmpty else { return }

        ud.set(true, forKey: lastOpenConvertedKey)
        let resolvedDishId = dishId.isEmpty ? (ud.string(forKey: lastOpenDishIdKey) ?? "") : dishId
        let resolvedDishName = dishName.isEmpty ? (ud.string(forKey: lastOpenDishNameKey) ?? "") : dishName

        AnalyticsManager.shared.track(eventName: "push_conversion", properties: [
            "type": pushType,
            "conversion_action": action,
            "dish_id": resolvedDishId,
            "dish_name": resolvedDishName
        ])
    }

    // MARK: - Cooking Timer Background Notification

    public func scheduleCookingTimerNotification(seconds: Int, dishName: String, label: String) {
        guard seconds > 0 else { return }
        Task {
            let granted = await requestAuthorization(triggerSource: "timer")
            guard granted else { return }

            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [timerNotificationId])

            let content = UNMutableNotificationContent()
            content.title = "⏰ 计时结束 · \(dishName)"
            content.body = "「\(label)」时间到啦，记得及时查看火候或关火！"
            content.sound = .default
            content.userInfo = [
                "push_type": "cooking_timer",
                "dish_name": dishName,
                "scheduled_ts": Date().addingTimeInterval(TimeInterval(seconds)).timeIntervalSince1970
            ]

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(seconds), repeats: false)
            let req = UNNotificationRequest(identifier: timerNotificationId, content: content, trigger: trigger)
            try? await center.add(req)

            AnalyticsManager.shared.track(eventName: "push_scheduled", properties: [
                "type": "cooking_timer",
                "dish_name": dishName,
                "hour": Calendar.current.component(.hour, from: Date())
            ])
        }
    }

    public func cancelCookingTimerNotification() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [timerNotificationId])
    }

    // MARK: - Test Notification (5 秒后弹出，方便真机验收全链路)

    public func scheduleTestNotification() async -> Bool {
        let granted = await requestAuthorization(triggerSource: "settings_test")
        guard granted else { return false }

        let dm = RecipeDataManager.shared
        let sampleDish = dm.categories.flatMap(\.dishes).first
        let dishId = sampleDish?.id ?? ""
        let dishName = sampleDish?.name ?? "番茄肥牛滑蛋饭"
        let shortTime = sampleDish?.shortTime ?? "15分钟"

        let content = UNMutableNotificationContent()
        content.title = "今晚吃什么不用纠结啦 🍳"
        content.body = "\(shortTime)搞定「\(dishName)」，点击直接查看备料清单 →"
        content.sound = .default
        content.userInfo = [
            "push_type": "test_push",
            "dish_id": dishId,
            "dish_name": dishName,
            "route": dishId.isEmpty ? "calendar" : "dish:\(dishId)",
            "scheduled_ts": Date().addingTimeInterval(5).timeIntervalSince1970
        ]

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        let req = UNNotificationRequest(identifier: "cooky.test.\(UUID().uuidString.prefix(6))", content: content, trigger: trigger)
        try? await UNUserNotificationCenter.current().add(req)

        AnalyticsManager.shared.track(eventName: "push_scheduled", properties: [
            "type": "test_push",
            "dish_id": dishId,
            "dish_name": dishName,
            "hour": Calendar.current.component(.hour, from: Date())
        ])
        AnalyticsManager.shared.flush()
        return true
    }

    // MARK: - Smart Local Scheduler (进入后台或切换设置时重排未来 7 天)

    public func rescheduleSmartNotifications() {
        Task {
            await refreshAuthorizationStatus()
            guard isAuthorized else { return }

            let center = UNUserNotificationCenter.current()
            let existing = await center.pendingNotificationRequests()
            let oldSmartIds = existing.map(\.identifier).filter { $0.hasPrefix(smartIdPrefix) }
            if !oldSmartIds.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: oldSmartIds)
            }

            let dm = RecipeDataManager.shared
            let allDishes = dm.categories.flatMap(\.dishes)
            guard !allDishes.isEmpty else { return }

            let records = CookingRecord.loadSaved(dishes: allDishes)
            let cal = Calendar.current
            let now = Date()

            let recent14DayDishIds: Set<String> = Set(records.compactMap { rec in
                guard let daysAgo = cal.dateComponents([.day], from: rec.date, to: now).day, daysAgo <= 14 else { return nil }
                return rec.dishId.isEmpty ? nil : rec.dishId
            })
            let hasCookedToday = records.contains { cal.isDateInToday($0.date) }

            // 1. 工作日晚餐灵感：周二(3)、周四(5) 默认 16:45（选 <=25 分钟且 14 天内没做过的快手菜）
            if weekdayDinnerEnabled {
                let quickCandidates = allDishes.filter { !recent14DayDishIds.contains($0.id) && parsedMinutes($0.shortTime) <= 25 }
                let pool = quickCandidates.isEmpty ? allDishes : quickCandidates
                for (offsetIdx, targetWeekday) in [3, 5].enumerated() {
                    if let fireDate = nextDate(weekday: targetWeekday, hour: weekdayDinnerHour, minute: weekdayDinnerMinute, from: now) {
                        if cal.isDateInToday(fireDate) && hasCookedToday { continue }
                        let dish = pool[offsetIdx % pool.count]
                        let ingCount = max(2, dish.mainIngredientItems.count + dish.auxiliaryIngredientItems.count)
                        await addSmartRequest(
                            id: "\(smartIdPrefix)weekday_\(targetWeekday)",
                            pushType: "weekday_dinner",
                            title: "今晚吃什么不用纠结啦 🍳",
                            body: "\(dish.shortTime)搞定「\(dish.name)」，下班顺路备齐 \(ingCount) 样食材就行 →",
                            fireDate: fireDate,
                            route: "dish:\(dish.id)",
                            dishId: dish.id,
                            dishName: dish.name
                        )
                    }
                }
            }

            // 2. 周末厨房营业：周六(7) 09:45（选耗时更长或招牌硬菜）
            if weekendKitchenEnabled {
                let signatureCandidates = allDishes.filter { !recent14DayDishIds.contains($0.id) && parsedMinutes($0.shortTime) >= 20 }
                let dish = (signatureCandidates.first ?? allDishes.last ?? allDishes[0])
                if let fireDate = nextDate(weekday: 7, hour: 9, minute: 45, from: now) {
                    await addSmartRequest(
                        id: "\(smartIdPrefix)weekend_sat",
                        pushType: "weekend_kitchen",
                        title: "周末厨房营业 ✨",
                        body: "之前收藏的「\(dish.name)」还没安排上，今天慢慢做一顿好的？",
                        fireDate: fireDate,
                        route: "dish:\(dish.id)",
                        dishId: dish.id,
                        dishName: dish.name
                    )
                }
            }

            // 3. 收藏防「吃灰」唤醒：3 天后 17:00
            if pendingWakeupEnabled {
                let pendingCount = PendingRecipeQueueManager.shared.pendingItems.count
                if let fireDate = cal.date(byAdding: .day, value: 3, to: now).flatMap({
                    cal.date(bySettingHour: 17, minute: 0, second: 0, of: $0)
                }) {
                    if pendingCount > 0 {
                        await addSmartRequest(
                            id: "\(smartIdPrefix)pending_wakeup",
                            pushType: "pending_wakeup",
                            title: "待入库有 \(pendingCount) 道新菜谱等你归档 📥",
                            body: "别让收藏的美味吃灰啦，今晚挑一道收入你的私厨吧 →",
                            fireDate: fireDate,
                            route: "pending_queue",
                            dishId: "",
                            dishName: ""
                        )
                    } else if let uncookDish = allDishes.first(where: { !recent14DayDishIds.contains($0.id) }) {
                        await addSmartRequest(
                            id: "\(smartIdPrefix)pending_wakeup",
                            pushType: "pending_wakeup",
                            title: "私厨里还有一道宝藏菜等你翻牌",
                            body: "收藏的「\(uncookDish.name)」只要 \(uncookDish.shortTime)，今晚试试看？",
                            fireDate: fireDate,
                            route: "dish:\(uncookDish.id)",
                            dishId: uncookDish.id,
                            dishName: uncookDish.name
                        )
                    }
                }
            }

            // 4. 月度下厨复盘：每月 1 号 10:00
            if monthlyRecapEnabled {
                var comps = cal.dateComponents([.year, .month], from: now)
                comps.day = 1
                comps.hour = 10
                comps.minute = 0
                if let thisMonthFirst = cal.date(from: comps),
                   let nextMonthFirst = cal.date(byAdding: .month, value: 1, to: thisMonthFirst) {
                    let countText = records.isEmpty ? "开启新月份的第一顿下厨打卡吧" : "快来看看你的私厨美食月历与常做招牌菜 →"
                    await addSmartRequest(
                        id: "\(smartIdPrefix)monthly_recap",
                        pushType: "monthly_recap",
                        title: "你的私厨下厨月历已生成 📅",
                        body: countText,
                        fireDate: nextMonthFirst,
                        route: "calendar",
                        dishId: "",
                        dishName: ""
                    )
                }
            }
        }
    }

    private func addSmartRequest(
        id: String,
        pushType: String,
        title: String,
        body: String,
        fireDate: Date,
        route: String,
        dishId: String,
        dishName: String
    ) async {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: fireDate)
        // 严格静默时段保护（22:00 - 08:30 绝不排程）
        if hour >= 22 || hour < 8 { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = [
            "push_type": pushType,
            "dish_id": dishId,
            "dish_name": dishName,
            "route": route,
            "scheduled_ts": fireDate.timeIntervalSince1970
        ]

        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let req = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try? await UNUserNotificationCenter.current().add(req)

        // 按「pushType + 日期」去重上报 push_scheduled，避免频繁切后台虚增排程数
        let dayKey = "\(pushType)_\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)"
        var reported = Set(UserDefaults.standard.stringArray(forKey: reportedScheduleKeysKey) ?? [])
        if !reported.contains(dayKey) {
            reported.insert(dayKey)
            if reported.count > 60 {
                reported = Set(reported.suffix(40))
            }
            UserDefaults.standard.set(Array(reported), forKey: reportedScheduleKeysKey)
            AnalyticsManager.shared.track(eventName: "push_scheduled", properties: [
                "type": pushType,
                "dish_id": dishId,
                "dish_name": dishName,
                "hour": hour
            ])
        }
    }

    private func nextDate(weekday: Int, hour: Int, minute: Int, from now: Date) -> Date? {
        var comps = DateComponents()
        comps.weekday = weekday
        comps.hour = hour
        comps.minute = minute
        return Calendar.current.nextDate(after: now, matching: comps, matchingPolicy: .nextTime)
    }

    private func parsedMinutes(_ shortTime: String) -> Int {
        let digits = shortTime.filter(\.isNumber)
        return Int(digits) ?? 20
    }
    fileprivate func handleNotificationTap(
        pushType: String,
        dishId: String,
        dishName: String,
        routeStr: String,
        delayMinutes: Int
    ) {
        let ud = UserDefaults.standard
        ud.set(pushType, forKey: self.lastOpenTypeKey)
        ud.set(dishId, forKey: self.lastOpenDishIdKey)
        ud.set(dishName, forKey: self.lastOpenDishNameKey)
        ud.set(Date(), forKey: self.lastOpenTimeKey)
        ud.set(false, forKey: self.lastOpenConvertedKey)

        AnalyticsManager.shared.track(eventName: "push_open", properties: [
            "type": pushType,
            "dish_id": dishId,
            "dish_name": dishName,
            "delay_minutes": delayMinutes
        ])
        AnalyticsManager.shared.flush()

        if routeStr.hasPrefix("dish:") {
            let id = String(routeStr.dropFirst(5))
            NotificationCenter.default.post(name: Self.didTapPushRouteNotification, object: PushRoute.dish(id))
        } else if routeStr == "pending_queue" {
            NotificationCenter.default.post(name: Self.didTapPushRouteNotification, object: PushRoute.pendingQueue)
        } else if routeStr == "calendar" {
            NotificationCenter.default.post(name: Self.didTapPushRouteNotification, object: PushRoute.calendar)
        }
    }
}

// MARK: - Non-MainActor UNUserNotificationCenterDelegate Proxy (彻底避免 iOS 18+ Actor 隔离崩溃)

private final class NotificationCenterDelegateProxy: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let pushType = userInfo["push_type"] as? String ?? "unknown"
        let dishId = userInfo["dish_id"] as? String ?? ""
        let dishName = userInfo["dish_name"] as? String ?? ""
        let routeStr = userInfo["route"] as? String ?? ""
        let scheduledTs = userInfo["scheduled_ts"] as? Double ?? Date().timeIntervalSince1970
        let delayMinutes = max(0, Int((Date().timeIntervalSince1970 - scheduledTs) / 60.0))

        DispatchQueue.main.async {
            CookyNotificationManager.shared.handleNotificationTap(
                pushType: pushType,
                dishId: dishId,
                dishName: dishName,
                routeStr: routeStr,
                delayMinutes: delayMinutes
            )
            completionHandler()
        }
    }
}
