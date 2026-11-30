import Foundation
import MetricKit
import Network
import UIKit

/// 轻量级客户端埋点管理器（本地持久化队列 + 批量上报 + 页面停留结算 + 未匹配食材自动上报）
public final class AnalyticsManager {
    public static let shared = AnalyticsManager()

    private struct QueuedEvent: Codable {
        let eventId: String
        let appId: String
        let eventName: String
        let deviceId: String
        let userId: String
        let appVersion: String
        let osVersion: String
        let promptVersion: String
        let sessionId: String
        let isVip: Bool
        let networkType: String
        let dishCount: Int
        let categoryCount: Int
        let timestamp: String
        let properties: [String: AnyCodableValue]
    }

    private let queue = DispatchQueue(label: "com.flamingowt.cooky.analytics", qos: .utility)
    private let pathMonitor = NWPathMonitor()
    private var currentNetworkType: String = "wifi"
    private var pendingEvents: [QueuedEvent] = []
    private var reportedMissingThisSession: Set<String> = []
    private var isFlushing = false

    private var sessionId = UUID().uuidString
    private var sessionStartTime = Date()
    private var pagesViewedCount = 0
    private var activePages: [String: (enteredAt: Date, properties: [String: Any])] = [:]
    private let pageLock = NSLock()

    private let deviceIdKey = "com.flamingowt.cooky_analytics_device_id"
    private let flushThreshold = 5

    /// 业务上下文注入（由 CookyApp 注入，避免与 DataManager 循环依赖）
    public var contextProvider: (() -> (isVip: Bool, dishCount: Int, categoryCount: Int))?

    private lazy var cacheFileURL: URL? = {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("cooky_analytics_queue.json")
    }()

    private lazy var deviceId: String = {
        if let existing = UserDefaults.standard.string(forKey: deviceIdKey), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: deviceIdKey)
        return created
    }()

    private init() {
        loadQueueFromDisk()
        startNetworkMonitor()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        // 启动时延迟 2 秒补报上次未发送的埋点
        queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.flush()
        }
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let type: String
            if path.status != .satisfied {
                type = "offline"
            } else if path.usesInterfaceType(.wifi) {
                type = "wifi"
            } else if path.usesInterfaceType(.cellular) {
                type = "cellular"
            } else {
                type = "other"
            }
            self?.currentNetworkType = type
        }
        pathMonitor.start(queue: queue)
    }

    @objc private func handleEnterBackground() {
        pageLock.lock()
        let openPages = Array(activePages.keys)
        pageLock.unlock()
        for page in openPages {
            trackPageLeave(page, properties: ["settled_by": "background"])
        }
        let sessionDurMs = Int(Date().timeIntervalSince(sessionStartTime) * 1000)
        track(eventName: "app_background", properties: [
            "session_duration_ms": sessionDurMs,
            "pages_viewed_count": pagesViewedCount
        ])
        flush()
    }

    @objc private func handleEnterForeground() {
        sessionId = UUID().uuidString
        sessionStartTime = Date()
        pagesViewedCount = 0
        track(eventName: "app_open", properties: [
            "launch_type": "warm",
            "entry": "icon"
        ])
    }

    // MARK: - Helpers
    public static func extractDomain(from urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return host.lowercased()
        }
        if let range = trimmed.range(of: #"https?://([^/\s]+)"#, options: .regularExpression) {
            let sub = String(trimmed[range]).replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
            return sub.lowercased()
        }
        return ""
    }

    // MARK: - Page Dwell API
    public func trackPageView(_ pageName: String, properties: [String: Any] = [:]) {
        pageLock.lock()
        activePages[pageName] = (enteredAt: Date(), properties: properties)
        pagesViewedCount += 1
        pageLock.unlock()

        var props = properties
        props["page_name"] = pageName
        track(eventName: "page_view", properties: props)
    }

    public func trackPageLeave(_ pageName: String, properties: [String: Any] = [:]) {
        pageLock.lock()
        let entry = activePages.removeValue(forKey: pageName)
        pageLock.unlock()

        let durMs = entry.map { max(0, Int(Date().timeIntervalSince($0.enteredAt) * 1000)) } ?? 0
        var props = entry?.properties ?? [:]
        for (k, v) in properties { props[k] = v }
        props["page_name"] = pageName
        props["duration_ms"] = durMs
        props["is_bounce"] = durMs < 300
        track(eventName: "page_leave", properties: props)
    }

    // MARK: - Public API
    public func track(eventName: String, properties: [String: Any] = [:]) {
        let encodedProps = properties.mapValues { AnyCodableValue.from($0) }
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let osVersion = UIDevice.current.systemVersion
        let promptVersion = CloudKitConfigManager.shared.activeConfig.promptVersion
        let isoTs = ISO8601DateFormatter().string(from: Date())
        let ctx = contextProvider?() ?? (isVip: false, dishCount: 0, categoryCount: 0)
        let net = currentNetworkType
        let sid = sessionId

        let event = QueuedEvent(
            eventId: UUID().uuidString,
            appId: "cooky",
            eventName: eventName,
            deviceId: deviceId,
            userId: "",
            appVersion: appVersion,
            osVersion: osVersion,
            promptVersion: promptVersion,
            sessionId: sid,
            isVip: ctx.isVip,
            networkType: net,
            dishCount: ctx.dishCount,
            categoryCount: ctx.categoryCount,
            timestamp: isoTs,
            properties: encodedProps
        )

        queue.async { [weak self] in
            guard let self else { return }
            self.pendingEvents.append(event)
            self.saveQueueToDisk()
            if self.pendingEvents.count >= self.flushThreshold {
                self.flush()
            }
        }
    }

    public func trackUnmatchedIngredient(
        rawName: String,
        dishTitle: String = "",
        category: IngredientCategory = .auxiliary
    ) {
        let clean = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 24 else { return }

        queue.async { [weak self] in
            guard let self else { return }
            guard !self.reportedMissingThisSession.contains(clean) else { return }
            self.reportedMissingThisSession.insert(clean)

            DispatchQueue.main.async {
                self.track(
                    eventName: "ingredient_unmatched",
                    properties: [
                        "raw_name": clean,
                        "dish_title": dishTitle,
                        "category": category.rawValue
                    ]
                )
            }
        }
    }

    public func flush() {
        queue.async { [weak self] in
            guard let self, !self.isFlushing, !self.pendingEvents.isEmpty else { return }
            guard let baseURL = CloudKitConfigManager.shared.resolvedBackendBaseURL(),
                  let url = URL(string: "\(baseURL)/api/v1/analytics/events") else {
                return
            }

            self.isFlushing = true
            let batch = Array(self.pendingEvents.prefix(50))
            let payload: [String: Any] = [
                "events": batch.map { ev -> [String: Any] in
                    [
                        "eventId": ev.eventId,
                        "appId": ev.appId,
                        "eventName": ev.eventName,
                        "deviceId": ev.deviceId,
                        "userId": ev.userId,
                        "appVersion": ev.appVersion,
                        "osVersion": ev.osVersion,
                        "promptVersion": ev.promptVersion,
                        "sessionId": ev.sessionId,
                        "isVip": ev.isVip,
                        "networkType": ev.networkType,
                        "dishCount": ev.dishCount,
                        "categoryCount": ev.categoryCount,
                        "timestamp": ev.timestamp,
                        "properties": ev.properties.mapValues { $0.rawValue }
                    ]
                }
            ]

            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                self.isFlushing = false
                return
            }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 8
            req.httpBody = body

            URLSession.shared.dataTask(with: req) { [weak self] _, resp, error in
                guard let self else { return }
                self.queue.async {
                    defer { self.isFlushing = false }
                    if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), error == nil {
                        let removeCount = min(batch.count, self.pendingEvents.count)
                        self.pendingEvents.removeFirst(removeCount)
                        self.saveQueueToDisk()
                        if !self.pendingEvents.isEmpty {
                            self.flush()
                        }
                    }
                }
            }.resume()
        }
    }

    // MARK: - Persistence
    private func loadQueueFromDisk() {
        guard let url = cacheFileURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([QueuedEvent].self, from: data) else {
            return
        }
        pendingEvents = decoded
    }

    private func saveQueueToDisk() {
        guard let url = cacheFileURL,
              let data = try? JSONEncoder().encode(pendingEvents) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }
}

private enum AnyCodableValue: Codable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)

    var rawValue: Any {
        switch self {
        case .string(let v): return v
        case .int(let v): return v
        case .double(let v): return v
        case .bool(let v): return v
        }
    }

    static func from(_ value: Any) -> AnyCodableValue {
        switch value {
        case let v as Bool: return .bool(v)
        case let v as Int: return .int(v)
        case let v as Double: return .double(v)
        case let v as String: return .string(v)
        default: return .string(String(describing: value))
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let v = try? container.decode(Bool.self) { self = .bool(v); return }
        if let v = try? container.decode(Int.self) { self = .int(v); return }
        if let v = try? container.decode(Double.self) { self = .double(v); return }
        self = .string((try? container.decode(String.self)) ?? "")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        }
    }
}

// MARK: - APM 稳定性与性能监控管理器（MetricKit 崩溃/卡顿 + 异常补报 + 分段耗时）
public final class MonitorManager: NSObject, MXMetricManagerSubscriber {
    public static let shared = MonitorManager()

    private let queue = DispatchQueue(label: "com.flamingowt.cooky.monitor", qos: .utility)
    private let launchStartTime = Date()
    private var hasReportedColdLaunch = false
    private var isStarted = false

    private static var pendingCrashURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("cooky_pending_crash.json")
    }

    private override init() {
        super.init()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        MXMetricManager.shared.add(self)
        installUncaughtExceptionHandler()
        flushPendingCrashFromLastSession()
    }

    public func markFirstFrameRendered() {
        guard !hasReportedColdLaunch else { return }
        hasReportedColdLaunch = true
        let durMs = max(1, Int(Date().timeIntervalSince(launchStartTime) * 1000))
        reportPerf(source: "cold_launch", target: "home_first_frame", statusCode: 200, success: true, durationMs: durMs)
    }

    private func installUncaughtExceptionHandler() {
        NSSetUncaughtExceptionHandler { exception in
            guard let url = MonitorManager.pendingCrashURL else { return }
            let info: [String: String] = [
                "category": "crash",
                "level": "fatal",
                "errorCode": exception.name.rawValue,
                "message": exception.reason ?? exception.name.rawValue,
                "detail": exception.callStackSymbols.prefix(30).joined(separator: "\n")
            ]
            if let data = try? JSONSerialization.data(withJSONObject: info) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func flushPendingCrashFromLastSession() {
        queue.asyncAfter(deadline: .now() + 2.5) {
            guard let url = Self.pendingCrashURL,
                  let data = try? Data(contentsOf: url),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
                return
            }
            try? FileManager.default.removeItem(at: url)
            self.reportError(
                category: dict["category"] ?? "crash",
                level: dict["level"] ?? "fatal",
                platform: "ios",
                errorCode: dict["errorCode"] ?? "NSException",
                message: dict["message"] ?? "Uncaught NSException",
                detail: dict["detail"] ?? ""
            )
        }
    }

    // MetricKit 系统级崩溃/卡顿诊断回调（iOS 14+ 原生零性能开销）
    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            if let crashes = payload.crashDiagnostics {
                for c in crashes {
                    let json = String(data: c.jsonRepresentation(), encoding: .utf8) ?? ""
                    reportError(
                        category: "crash",
                        level: "fatal",
                        platform: "ios",
                        errorCode: "MXCrash:\(c.signal?.intValue ?? 0)",
                        message: c.terminationReason ?? "MetricKit Crash",
                        detail: String(json.prefix(6000))
                    )
                }
            }
            if let hangs = payload.hangDiagnostics {
                for h in hangs {
                    let durMs = Int(h.hangDuration.converted(to: .milliseconds).value)
                    let json = String(data: h.jsonRepresentation(), encoding: .utf8) ?? ""
                    reportError(
                        category: "hang",
                        level: "warn",
                        platform: "ios",
                        errorCode: "MXHang",
                        message: "主线程卡顿 \(durMs)ms",
                        detail: String(json.prefix(6000)),
                        durationMs: durMs
                    )
                }
            }
        }
    }

    public func reportPerf(
        source: String,
        target: String,
        statusCode: Int = 200,
        success: Bool = true,
        durationMs: Int,
        meta: [String: Any] = [:]
    ) {
        let sample: [String: Any] = [
            "appId": "cooky",
            "source": source,
            "target": target,
            "statusCode": statusCode,
            "success": success,
            "durationMs": max(0, durationMs),
            "meta": meta
        ]
        sendPayload(["appId": "cooky", "perfSamples": [sample]])
    }

    public func reportError(
        category: String,
        level: String = "error",
        platform: String = "ios",
        errorCode: String = "",
        message: String,
        detail: String = "",
        durationMs: Int = 0
    ) {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let osVersion = UIDevice.current.systemVersion
        let promptVersion = CloudKitConfigManager.shared.activeConfig.promptVersion
        let deviceId = UserDefaults.standard.string(forKey: "com.flamingowt.cooky_analytics_device_id") ?? ""

        let errObj: [String: Any] = [
            "appId": "cooky",
            "category": category,
            "level": level,
            "platform": platform,
            "errorCode": errorCode,
            "message": String(message.prefix(400)),
            "stackOrDetail": String(detail.prefix(6000)),
            "deviceId": deviceId,
            "appVersion": appVersion,
            "osVersion": osVersion,
            "promptVersion": promptVersion,
            "durationMs": max(0, durationMs)
        ]
        sendPayload(["appId": "cooky", "errors": [errObj]])
    }

    private func sendPayload(_ payload: [String: Any]) {
        queue.async {
            guard let baseURL = CloudKitConfigManager.shared.resolvedBackendBaseURL(),
                  let url = URL(string: "\(baseURL)/api/v1/monitor/report"),
                  let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 8
            req.httpBody = body
            URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
        }
    }
}

