import Foundation
import UIKit

/// ECS 云端轻量备份与应急数据恢复管理器
/// - 仅向 ECS 同步「文件夹名 + 已入库食谱 ID / Task ID + 食谱链接」（不上传任何图片）
/// - 当 iCloud 空间已满或数据意外丢失时，从 ECS 查库还原结构化食谱文本并按 ID 增量恢复到手机本地
@MainActor
public final class CookyECSBackupManager: ObservableObject {
    public static let shared = CookyECSBackupManager()

    public enum RestoreResult: Equatable {
        case restored(count: Int, folders: [String])
        case noNewData
        case failed(String)
    }

    @Published public private(set) var isBackingUp: Bool = false
    @Published public private(set) var isRestoring: Bool = false
    @Published public private(set) var lastBackupAt: Date? = nil

    private var debounceTask: Task<Void, Never>?

    private init() {}

    // MARK: - User Identity
    private func resolveIdentifiers() -> (appleUserId: String, deviceId: String, nickname: String) {
        let sync = CookyCloudSyncManager.shared
        let appleId = sync.isGuestMode ? "" : sync.appleSignInUserId.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceId = UIDevice.current.identifierForVendor?.uuidString ?? ""
        let nickname = RecipeDataManager.shared.userNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        return (appleId, deviceId, nickname)
    }

    // MARK: - Lightweight Backup to ECS
    public func scheduleBackup(delaySeconds: Double = 2.5) {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.backupNow()
        }
    }

    public func backupNow() async {
        guard !isBackingUp else { return }
        guard let baseURL = CloudKitConfigManager.shared.resolvedBackendBaseURL(),
              let url = URL(string: "\(baseURL)/api/v1/user-backup/sync") else {
            return
        }

        let (appleUserId, deviceId, nickname) = resolveIdentifiers()
        guard !appleUserId.isEmpty || !deviceId.isEmpty else { return }

        let categories = RecipeDataManager.shared.categories
        var foldersPayload: [[String: Any]] = []
        for cat in categories {
            let userDishes = cat.dishes.filter { !$0.isPreset }
            guard !userDishes.isEmpty else { continue }
            let recipesPayload: [[String: Any]] = userDishes.map { dish in
                [
                    "dishId": dish.id,
                    "taskId": dish.parseTaskId ?? "",
                    "recipeUrl": dish.extractedSourceURL?.absoluteString ?? (dish.sourceURL ?? ""),
                    "dishName": dish.name
                ]
            }
            foldersPayload.append([
                "folderId": cat.id,
                "folderName": cat.name,
                "folderIcon": cat.iconName,
                "recipes": recipesPayload
            ])
        }

        let body: [String: Any] = [
            "appleUserId": appleUserId,
            "deviceId": deviceId,
            "nickname": nickname,
            "folders": foldersPayload
        ]

        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return }

        isBackingUp = true
        defer { isBackingUp = false }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 15
        req.httpBody = httpBody

        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                lastBackupAt = Date()
            }
        } catch {
            print("[ECSBackup] backup failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Restore from ECS Cloud DB
    private struct RestoreResponse: Decodable {
        let ok: Bool?
        let totalBackedUp: Int?
        let restorableCount: Int?
        let items: [RestoreItem]?
        let error: String?
    }

    private struct RestoreItem: Decodable {
        let folderId: String?
        let folderName: String?
        let folderIcon: String?
        let dishId: String
        let taskId: String?
        let recipeUrl: String?
        let recipe: RestoredRecipePayload
    }

    private struct RestoredRecipePayload: Decodable {
        let title: String?
        let english_title: String?
        let subtitle: String?
        let description: String?
        let cooking_time: String?
        let calories: String?
        let difficulty: String?
        let main_ingredients: [RestoredIngredient]?
        let auxiliary_ingredients: [RestoredIngredient]?
        let seasonings: [RestoredSeasoning]?
        let steps: [RestoredStep]?
        let chef_notes: [String]?
    }

    private struct RestoredIngredient: Decodable {
        let name: String
        let english: String?
        let amount: String?
    }

    private struct RestoredSeasoning: Decodable {
        let name: String
        let english: String?
        let amount: String?
        let ratio: Double?
    }

    private struct RestoredStep: Decodable {
        let number: String?
        let text: String
        let stage: String?
    }

    public func restoreFromCloud() async -> RestoreResult {
        guard !isRestoring else { return .failed("正在恢复中，请稍候") }
        guard let baseURL = CloudKitConfigManager.shared.resolvedBackendBaseURL(),
              let url = URL(string: "\(baseURL)/api/v1/user-backup/restore") else {
            return .failed("云端服务地址未配置，请检查网络设置")
        }

        let (appleUserId, deviceId, _) = resolveIdentifiers()
        guard !appleUserId.isEmpty || !deviceId.isEmpty else {
            return .failed("无法识别当前账号或设备标识，请先登录 Apple ID 后重试")
        }

        isRestoring = true
        defer { isRestoring = false }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 25
        let payload: [String: Any] = [
            "appleUserId": appleUserId,
            "deviceId": deviceId
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return .failed("云端服务器响应异常，请稍后再试")
            }

            let decoded = try JSONDecoder().decode(RestoreResponse.self, from: data)
            let items = decoded.items ?? []
            guard !items.isEmpty else {
                return .noNewData
            }

            // 收集手机本地已存在的食谱 ID 与 parseTaskId
            let dataManager = RecipeDataManager.shared
            var existingDishIds = Set<String>()
            var existingTaskIds = Set<String>()
            for cat in dataManager.categories {
                for dish in cat.dishes {
                    existingDishIds.insert(dish.id)
                    if let tid = dish.parseTaskId, !tid.isEmpty {
                        existingTaskIds.insert(tid)
                    }
                }
            }

            var updatedCategories = dataManager.categories
            var restoredCount = 0
            var touchedFolders: [String] = []
            let palette: [UInt] = [0x5C3A28, 0xE0A314, 0x5E8C31, 0x544E49]

            for item in items {
                let incomingDishId = item.dishId.trimmingCharacters(in: .whitespacesAndNewlines)
                let incomingTaskId = (item.taskId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if existingDishIds.contains(incomingDishId) { continue }
                if !incomingTaskId.isEmpty && existingTaskIds.contains(incomingTaskId) { continue }

                let folderName = (item.folderName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "云端恢复"
                    : (item.folderName ?? "云端恢复").trimmingCharacters(in: .whitespacesAndNewlines)
                let folderId = (item.folderId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let folderIcon = (item.folderIcon ?? "🍽️").trimmingCharacters(in: .whitespacesAndNewlines)

                // 查找或新建目标文件夹
                var targetCatIdx: Int?
                if !folderId.isEmpty {
                    targetCatIdx = updatedCategories.firstIndex(where: { $0.id == folderId })
                }
                if targetCatIdx == nil {
                    targetCatIdx = updatedCategories.firstIndex(where: { $0.name == folderName })
                }
                if targetCatIdx == nil {
                    let newCatId = folderId.isEmpty ? "cat_restored_\(UUID().uuidString.prefix(8))" : folderId
                    let newCat = DishCategory(
                        id: newCatId,
                        name: folderName,
                        englishName: "Cloud Restored",
                        subtitle: "从云端备份恢复的私房食谱",
                        updatedTimeAgo: "刚刚",
                        iconName: folderIcon.isEmpty ? "🍽️" : folderIcon,
                        dishes: []
                    )
                    updatedCategories.append(newCat)
                    targetCatIdx = updatedCategories.count - 1
                }

                guard let idx = targetCatIdx else { continue }
                let targetCat = updatedCategories[idx]
                let r = item.recipe

                let mains: [DishIngredientItem] = (r.main_ingredients ?? []).map { ing in
                    DishIngredientItem(
                        name: ing.name,
                        english: ing.english ?? "",
                        amount: ing.amount ?? "",
                        imageName: Dish.resolveIngredientIcon(name: ing.name, category: .main)
                    )
                }
                let auxs: [DishIngredientItem] = (r.auxiliary_ingredients ?? []).map { ing in
                    DishIngredientItem(
                        name: ing.name,
                        english: ing.english ?? "",
                        amount: ing.amount ?? "",
                        imageName: Dish.resolveIngredientIcon(name: ing.name, category: .auxiliary)
                    )
                }
                let seasonings: [DishSeasoningItem] = (r.seasonings ?? []).enumerated().map { sIdx, s in
                    DishSeasoningItem(
                        name: s.name,
                        english: s.english ?? "",
                        amount: s.amount ?? "",
                        ratio: s.ratio ?? 0.5,
                        colorHex: palette[sIdx % palette.count]
                    )
                }
                let steps: [DishStepItem] = (r.steps ?? []).enumerated().map { stIdx, st in
                    DishStepItem(
                        number: st.number ?? String(format: "%02d", stIdx + 1),
                        text: st.text,
                        imageName: "",
                        stage: st.stage
                    )
                }

                let allIngNames = mains.map(\.name) + auxs.map(\.name)
                let rawTime = (r.cooking_time ?? "20分钟").trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedTime = rawTime.contains("m") ? rawTime.replacingOccurrences(of: "m", with: "分钟") : rawTime
                let rawCal = (r.calories ?? "450大卡").trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedCal = rawCal.contains("大卡") || rawCal.lowercased().contains("kcal") ? rawCal : "\(rawCal)大卡"

                let restoredDish = Dish(
                    id: incomingDishId,
                    name: (r.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "恢复的食谱" : (r.title ?? "恢复的食谱"),
                    englishName: r.english_title ?? "",
                    categoryId: targetCat.id,
                    imageName: "",
                    subtitle: r.subtitle ?? "",
                    description: r.description ?? "",
                    tag: "云端恢复",
                    rating: 5.0,
                    cookingTime: resolvedTime.isEmpty ? "20分钟" : resolvedTime,
                    calories: resolvedCal,
                    ingredients: allIngNames,
                    flavor: "家常鲜香",
                    customMainIngredients: mains.isEmpty ? nil : mains,
                    customAuxiliaryIngredients: auxs.isEmpty ? nil : auxs,
                    customSeasonings: seasonings.isEmpty ? nil : seasonings,
                    customSteps: steps.isEmpty ? nil : steps,
                    customChefNotes: (r.chef_notes ?? []).isEmpty ? nil : r.chef_notes,
                    customDifficulty: r.difficulty,
                    isAIGenerated: true,
                    sourceURL: (item.recipeUrl ?? "").isEmpty ? nil : item.recipeUrl,
                    parseTaskId: incomingTaskId.isEmpty ? nil : incomingTaskId
                )

                var nextDishes = targetCat.dishes
                nextDishes.insert(restoredDish, at: 0)
                updatedCategories[idx] = DishCategory(
                    id: targetCat.id,
                    name: targetCat.name,
                    englishName: targetCat.englishName,
                    subtitle: targetCat.subtitle,
                    updatedTimeAgo: "刚刚",
                    iconName: targetCat.iconName,
                    dishes: nextDishes
                )

                existingDishIds.insert(incomingDishId)
                if !incomingTaskId.isEmpty {
                    existingTaskIds.insert(incomingTaskId)
                }
                restoredCount += 1
                if !touchedFolders.contains(targetCat.name) {
                    touchedFolders.append(targetCat.name)
                }
            }

            guard restoredCount > 0 else {
                return .noNewData
            }

            dataManager.categories = updatedCategories
            dataManager.saveCategories(triggerCloudSync: true)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return .restored(count: restoredCount, folders: touchedFolders)
        } catch {
            return .failed("恢复失败：\(error.localizedDescription)")
        }
    }
}
