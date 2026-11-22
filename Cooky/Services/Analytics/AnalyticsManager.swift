import Foundation
import UIKit

/// 轻量级客户端埋点管理器（本地持久化队列 + 批量上报 + 未匹配食材自动上报）
public final class AnalyticsManager {
    public static let shared = AnalyticsManager()

    private struct QueuedEvent: Codable {
        let eventName: String
        let deviceId: String
        let userId: String
        let appVersion: String
        let osVersion: String
        let promptVersion: String
        let sessionId: String
        let timestamp: String
        let properties: [String: AnyCodableValue]
    }

    private let queue = DispatchQueue(label: "com.flamingowt.cooky.analytics", qos: .utility)
    private var pendingEvents: [QueuedEvent] = []
    private var reportedMissingThisSession: Set<String> = []
    private var isFlushing = false

    private let sessionId = UUID().uuidString
    private let deviceIdKey = "com.flamingowt.cooky_analytics_device_id"
    private let flushThreshold = 20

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
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        // 启动时延迟 2 秒补报上次未发送的埋点
        queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.flush()
        }
    }

    @objc private func handleEnterBackground() {
        flush()
    }

    // MARK: - Public API
    public func track(eventName: String, properties: [String: Any] = [:]) {
        let encodedProps = properties.mapValues { AnyCodableValue.from($0) }
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let osVersion = UIDevice.current.systemVersion
        let promptVersion = CloudKitConfigManager.shared.activeConfig.promptVersion
        let isoTs = ISO8601DateFormatter().string(from: Date())

        let event = QueuedEvent(
            eventName: eventName,
            deviceId: deviceId,
            userId: "",
            appVersion: appVersion,
            osVersion: osVersion,
            promptVersion: promptVersion,
            sessionId: sessionId,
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
                        "eventName": ev.eventName,
                        "deviceId": ev.deviceId,
                        "userId": ev.userId,
                        "appVersion": ev.appVersion,
                        "osVersion": ev.osVersion,
                        "promptVersion": ev.promptVersion,
                        "sessionId": ev.sessionId,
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

