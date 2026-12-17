import Foundation
import SwiftUI
import Combine
#if canImport(WidgetKit)
import WidgetKit
#endif

public struct DeletedDishItem: Identifiable, Hashable, Codable {
    public let id: String
    public let dish: Dish
    public let originalCategoryId: String
    public let originalCategoryName: String
    public let deletedAt: Date
    
    public init(id: String = UUID().uuidString, dish: Dish, originalCategoryId: String, originalCategoryName: String, deletedAt: Date = Date()) {
        self.id = id
        self.dish = dish
        self.originalCategoryId = originalCategoryId
        self.originalCategoryName = originalCategoryName
        self.deletedAt = deletedAt
    }
}

public struct DeletedCategoryItem: Identifiable, Hashable, Codable {
    public let id: String
    public let category: DishCategory
    public let deletedAt: Date
    
    public init(id: String = UUID().uuidString, category: DishCategory, deletedAt: Date = Date()) {
        self.id = id
        self.category = category
        self.deletedAt = deletedAt
    }
}

public enum UndoAction {
    case category(DishCategory, originalIndex: Int)
    case dish(Dish, categoryId: String, originalIndex: Int)
}

@MainActor
public class RecipeDataManager: ObservableObject {
    public static let shared = RecipeDataManager()
    
    @Published public var categories: [DishCategory] = []
    @Published public var deletedCategories: [DeletedCategoryItem] = []
    @Published public var deletedDishes: [DeletedDishItem] = []
    
    // Unified Edit Mode (一级二级菜单状态统一)
    @Published public var isEditing: Bool = false
    
    public var isEditingCategories: Bool {
        get { isEditing }
        set { isEditing = newValue }
    }
    public var isEditingDishes: Bool {
        get { isEditing }
        set { isEditing = newValue }
    }
    
    public func enterEditMode() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            self.isEditing = true
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    
    public func exitEditMode() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            self.isEditing = false
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    
    // Toast Notification & Undo
    @Published public var toastMessage: String? = nil
    @Published public var lastUndoAction: UndoAction? = nil
    private var toastWorkItem: DispatchWorkItem? = nil
    
    // User Profile Avatar (黑白色简约默认风格)
    @Published public var customAvatarData: Data? = nil
    @Published public var selectedAvatarPreset: String = "person.fill"
    
    // User Profile Information (全新安装默认游客态，登录 Apple ID 后分配私厨号与昵称)
    @Published public var userNickname: String = "游客"
    @Published public var userBio: String = ""
    @Published public var userIdNumber: String = ""
    @Published public var isVIP: Bool = false
    @Published public var vipPlanName: String = ""
    
    private let avatarDataKey = "cooky_custom_avatar_data"
    private let avatarPresetKey = "cooky_avatar_preset"
    private let userNicknameKey = "cooky_user_nickname"
    private let userBioKey = "cooky_user_bio"
    private let userIdNumberKey = "cooky_user_id_number"
    private let isVIPKey = "cooky_is_vip"
    private let vipPlanNameKey = "cooky_vip_plan_name"
    
    private let categoriesFileName = "cooky_categories.json"
    private let trashFileName = "cooky_trash.json"
    
    public init() {
        loadData()
    }
    
    // MARK: - Persistence
    private var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    
    private var categoriesFileURL: URL {
        documentsURL.appendingPathComponent(categoriesFileName)
    }
    
    private var trashFileURL: URL {
        documentsURL.appendingPathComponent(trashFileName)
    }
    
    public func loadData() {
        // Load Categories
        if FileManager.default.fileExists(atPath: categoriesFileURL.path) {
            do {
                let data = try Data(contentsOf: categoriesFileURL)
                let decoded = try JSONDecoder().decode([DishCategory].self, from: data)
                if !decoded.isEmpty {
                    var migrated = false
                    let updated = decoded.map { cat -> DishCategory in
                        var newIcon = cat.iconName
                        if cat.id == "rice" && (cat.iconName == "takeoutbag.and.cup.and.straw.fill" || cat.iconName == "fork.knife") {
                            newIcon = "🍚"
                        } else if cat.id == "noodles" && (cat.iconName == "flame.fill" || cat.iconName == "mug.fill") {
                            newIcon = "🍜"
                        } else if cat.id == "stirfry" && cat.iconName == "frying.pan.fill" {
                            newIcon = "🍳"
                        } else if cat.id == "drinks" && cat.iconName == "cup.and.saucer.fill" {
                            newIcon = "🧋"
                        } else if (cat.name.contains("甜点") || cat.name.contains("甜品") || cat.name.contains("蛋糕")) && (cat.iconName == "carrot.fill" || cat.iconName == "birthday.cake.fill") {
                            newIcon = "🍰"
                        }
                        if newIcon != cat.iconName {
                            migrated = true
                            return DishCategory(
                                id: cat.id,
                                name: cat.name,
                                englishName: cat.englishName,
                                subtitle: cat.subtitle,
                                updatedTimeAgo: cat.updatedTimeAgo,
                                iconName: newIcon,
                                dishes: cat.dishes
                            )
                        }
                        return cat
                    }
                    self.categories = updated
                    if migrated {
                        saveCategories()
                    }
                } else {
                    self.categories = DishCategory.sampleCategories
                }
            } catch {
                print("Failed to decode categories, using sample: \(error)")
                self.categories = DishCategory.sampleCategories
            }
        } else {
            self.categories = DishCategory.sampleCategories
            saveCategories()
        }
        
        // Load Trash
        if FileManager.default.fileExists(atPath: trashFileURL.path) {
            do {
                let data = try Data(contentsOf: trashFileURL)
                let decoded = try JSONDecoder().decode(TrashContainer.self, from: data)
                self.deletedCategories = decoded.categories
                self.deletedDishes = decoded.dishes
            } catch {
                print("Failed to decode trash: \(error)")
                self.deletedCategories = []
                self.deletedDishes = []
            }
        }
        
        // Load Avatar
        if let savedData = UserDefaults.standard.data(forKey: avatarDataKey) {
            self.customAvatarData = savedData
        }
        if let savedPreset = UserDefaults.standard.string(forKey: avatarPresetKey) {
            self.selectedAvatarPreset = savedPreset
        }
        
        // Load User Info
        let savedAppleId = UserDefaults.standard.string(forKey: "cooky_account_apple_signin_id") ?? ""
        let isGuest: Bool = {
            if UserDefaults.standard.object(forKey: "cooky_account_guest_mode_v1") == nil {
                return savedAppleId.isEmpty
            }
            return UserDefaults.standard.bool(forKey: "cooky_account_guest_mode_v1")
        }()
        if isGuest {
            self.userNickname = "游客"
            self.userBio = ""
            self.userIdNumber = ""
            self.customAvatarData = nil
            self.selectedAvatarPreset = "person.fill"
            self.isVIP = false
            self.vipPlanName = ""
        } else {
            if let savedNickname = UserDefaults.standard.string(forKey: userNicknameKey), !savedNickname.isEmpty {
                let clamped = Self.clampedNickname(savedNickname.trimmingCharacters(in: .whitespacesAndNewlines))
                self.userNickname = clamped.isEmpty ? "私厨" : clamped
            } else {
                self.userNickname = "私厨"
            }
            if let savedBio = UserDefaults.standard.string(forKey: userBioKey) {
                self.userBio = savedBio
            }
            if let savedId = UserDefaults.standard.string(forKey: userIdNumberKey), !savedId.isEmpty {
                self.userIdNumber = savedId
            }
            self.isVIP = UserDefaults.standard.bool(forKey: isVIPKey)
            if let savedPlan = UserDefaults.standard.string(forKey: vipPlanNameKey) {
                self.vipPlanName = savedPlan
            }
        }
        syncToSharedWidgetContainer()
    }

    // MARK: - Guest Mode Factory Reset & Instant Account Restore

    /// 退出账号切换至游客模式：恢复出厂默认大类/预制菜谱、清空回收站、用户名置为「游客」且无私厨号（不删磁盘图片缓存）
    public func resetToGuestFactoryState() {
        self.categories = DishCategory.sampleCategories
        self.deletedCategories = []
        self.deletedDishes = []
        self.userNickname = "游客"
        self.userBio = ""
        self.userIdNumber = ""
        self.customAvatarData = nil
        self.selectedAvatarPreset = "person.fill"
        self.isVIP = false
        self.vipPlanName = ""

        saveCategories(triggerCloudSync: false)
        saveTrash(triggerCloudSync: false)
        UserDefaults.standard.set("游客", forKey: userNicknameKey)
        UserDefaults.standard.set("", forKey: userBioKey)
        UserDefaults.standard.set("", forKey: userIdNumberKey)
        UserDefaults.standard.removeObject(forKey: avatarDataKey)
        UserDefaults.standard.set("person.fill", forKey: avatarPresetKey)
        UserDefaults.standard.set(false, forKey: isVIPKey)
        UserDefaults.standard.set("", forKey: vipPlanNameKey)
    }

    /// 重新登录 Apple ID 后，从本地缓存快照秒速恢复原账号的全部大类、菜谱、回收站与个人资料
    public func restoreFromAccountVault(
        categories: [DishCategory],
        deletedCategories: [DeletedCategoryItem],
        deletedDishes: [DeletedDishItem],
        userNickname: String,
        userBio: String,
        userIdNumber: String,
        selectedAvatarPreset: String,
        customAvatarData: Data?,
        isVIP: Bool,
        vipPlanName: String
    ) {
        self.categories = categories.isEmpty ? DishCategory.sampleCategories : categories
        self.deletedCategories = deletedCategories
        self.deletedDishes = deletedDishes
        let resolvedName = userNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        self.userNickname = (resolvedName.isEmpty || resolvedName == "游客") ? "船长" : resolvedName
        self.userBio = userBio
        self.userIdNumber = userIdNumber.isEmpty ? "7779559087" : userIdNumber
        self.selectedAvatarPreset = selectedAvatarPreset.isEmpty ? "person.fill" : selectedAvatarPreset
        self.customAvatarData = customAvatarData
        self.isVIP = isVIP
        self.vipPlanName = vipPlanName

        saveCategories(triggerCloudSync: false)
        saveTrash(triggerCloudSync: false)
        UserDefaults.standard.set(self.userNickname, forKey: userNicknameKey)
        UserDefaults.standard.set(self.userBio, forKey: userBioKey)
        UserDefaults.standard.set(self.userIdNumber, forKey: userIdNumberKey)
        UserDefaults.standard.set(self.selectedAvatarPreset, forKey: avatarPresetKey)
        if let avatar = customAvatarData {
            UserDefaults.standard.set(avatar, forKey: avatarDataKey)
        } else {
            UserDefaults.standard.removeObject(forKey: avatarDataKey)
        }
        UserDefaults.standard.set(self.isVIP, forKey: isVIPKey)
        UserDefaults.standard.set(self.vipPlanName, forKey: vipPlanNameKey)
    }
    
    // MARK: - VIP Membership Management
    public func activateVIP(planName: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            self.isVIP = true
            self.vipPlanName = planName
        }
        UserDefaults.standard.set(true, forKey: isVIPKey)
        UserDefaults.standard.set(planName, forKey: vipPlanNameKey)
        showToast("已开通私厨 VIP（\(planName)）")
    }

    /// 由 StoreKit 2 权益同步调用（静默更新本地 VIP 状态，不触发额外提示弹窗）
    public func syncVIPStatus(isVIP: Bool, planName: String) {
        if self.isVIP != isVIP || self.vipPlanName != planName {
            self.isVIP = isVIP
            self.vipPlanName = planName
        }
        UserDefaults.standard.set(isVIP, forKey: isVIPKey)
        UserDefaults.standard.set(planName, forKey: vipPlanNameKey)
    }
    
    // MARK: - User Profile Management
    /// 昵称视觉长度上限：8 单位（中文/非 ASCII 计 2，英文/ASCII 计 1 → 最多 4 个汉字或 8 个英文字母）
    public static let maxNicknameVisualUnits: Int = 8

    public static func nicknameVisualUnits(_ text: String) -> Int {
        text.reduce(0) { sum, ch in
            sum + (ch.isASCII ? 1 : 2)
        }
    }

    public static func clampedNickname(_ text: String) -> String {
        var result = ""
        var units = 0
        for ch in text {
            let weight = ch.isASCII ? 1 : 2
            if units + weight > maxNicknameVisualUnits { break }
            result.append(ch)
            units += weight
        }
        return result
    }

    public func updateProfile(nickname: String, bio: String, triggerCloudSync: Bool = true) {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let clamped = Self.clampedNickname(trimmed)
        self.userNickname = clamped.isEmpty ? "船长" : clamped
        self.userBio = bio
        UserDefaults.standard.set(self.userNickname, forKey: userNicknameKey)
        UserDefaults.standard.set(self.userBio, forKey: userBioKey)
        if triggerCloudSync {
            UserDefaults.standard.set(true, forKey: "cooky_has_completed_nickname_setup_v1")
            showToast("已保存个人资料")
            CookyCloudSyncManager.shared.schedulePush()
        }
    }
    
    // MARK: - Avatar Management
    public func setCustomAvatar(data: Data?) {
        let compressed = data.map { Self.compressedJPEGData(from: $0, maxLongEdge: 400, quality: 0.78) }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            self.customAvatarData = compressed
        }
        if let compressed {
            UserDefaults.standard.set(compressed, forKey: avatarDataKey)
        } else {
            UserDefaults.standard.removeObject(forKey: avatarDataKey)
        }
        showToast("已更新头像")
        CookyCloudSyncManager.shared.schedulePush()
    }
    
    public func setAvatarPreset(_ preset: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            self.selectedAvatarPreset = preset
            self.customAvatarData = nil
        }
        UserDefaults.standard.removeObject(forKey: avatarDataKey)
        UserDefaults.standard.set(preset, forKey: avatarPresetKey)
        showToast("已更换默认头像")
        CookyCloudSyncManager.shared.schedulePush()
    }
    
    public func saveCategories(triggerCloudSync: Bool = true) {
        do {
            let data = try JSONEncoder().encode(categories)
            try data.write(to: categoriesFileURL, options: .atomic)
            syncToSharedWidgetContainer(encodedCategoriesData: data)
            if triggerCloudSync {
                CookyCloudSyncManager.shared.schedulePush()
                CookyECSBackupManager.shared.scheduleBackup()
            }
        } catch {
            print("Failed to save categories: \(error)")
        }
    }

    /// 同步菜谱分类、用户昵称与自定义菜谱封面图至 App Group 共享容器，确保桌面小组件与 App 实时一致
    public func syncToSharedWidgetContainer(encodedCategoriesData: Data? = nil) {
        let appGroupId = "group.com.flamingowt.cooky"
        if let sharedDefaults = UserDefaults(suiteName: appGroupId) {
            sharedDefaults.set(userNickname, forKey: "cooky_user_nickname")
        }
        guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) else {
            return
        }
        let targetFile = containerURL.appendingPathComponent("cooky_categories.json")
        if let data = encodedCategoriesData ?? (try? JSONEncoder().encode(categories)) {
            try? data.write(to: targetFile, options: .atomic)
        }
        // 同步所有自定义菜谱封面图及历史日历打卡照到共享目录，便于小组件加载全部图片
        if let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let sharedImgDir = containerURL.appendingPathComponent("CustomDishImages", isDirectory: true)
            try? FileManager.default.createDirectory(at: sharedImgDir, withIntermediateDirectories: true)
            let customNames = Set(categories.flatMap { $0.dishes }.map(\.imageName).filter { $0.hasPrefix("custom_") })
            for name in customNames {
                let candidates = name.hasSuffix(".jpg") ? [name] : [name, "\(name).jpg"]
                for file in candidates {
                    let src = docsURL.appendingPathComponent(file)
                    let dst = sharedImgDir.appendingPathComponent(file)
                    if FileManager.default.fileExists(atPath: src.path), !FileManager.default.fileExists(atPath: dst.path) {
                        try? FileManager.default.copyItem(at: src, to: dst)
                    }
                }
            }
            // 同步所有日历打卡照（含 App Group 开启前的历史照片）以及日历记录 JSON
            let recordsSrc = docsURL.appendingPathComponent("cooky_cooking_records.json")
            let recordsDst = containerURL.appendingPathComponent("cooky_cooking_records.json")
            if FileManager.default.fileExists(atPath: recordsSrc.path),
               let recData = try? Data(contentsOf: recordsSrc) {
                try? recData.write(to: recordsDst, options: .atomic)
            }
            if let docItems = try? FileManager.default.contentsOfDirectory(atPath: docsURL.path) {
                for file in docItems where file.hasPrefix("calendar_photo_") {
                    let src = docsURL.appendingPathComponent(file)
                    let dst = sharedImgDir.appendingPathComponent(file)
                    if !FileManager.default.fileExists(atPath: dst.path) {
                        try? FileManager.default.copyItem(at: src, to: dst)
                    }
                }
            }
        }
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
    
    public func saveTrash(triggerCloudSync: Bool = true) {
        do {
            let container = TrashContainer(categories: deletedCategories, dishes: deletedDishes)
            let data = try JSONEncoder().encode(container)
            try data.write(to: trashFileURL, options: .atomic)
            if triggerCloudSync {
                CookyCloudSyncManager.shared.schedulePush()
                CookyECSBackupManager.shared.scheduleBackup()
            }
        } catch {
            print("Failed to save trash: \(error)")
        }
    }
    
    // MARK: - Reordering
    public func moveCategory(from sourceIndex: Int, to destinationIndex: Int, autoSave: Bool = true) {
        guard sourceIndex != destinationIndex,
              categories.indices.contains(sourceIndex),
              categories.indices.contains(destinationIndex) else { return }
        
        let item = categories.remove(at: sourceIndex)
        categories.insert(item, at: destinationIndex)
        
        if autoSave {
            saveCategories()
        }
    }
    
    public func moveDish(in categoryId: String, from sourceIndex: Int, to destinationIndex: Int, autoSave: Bool = true) {
        guard let catIndex = categories.firstIndex(where: { $0.id == categoryId }) else { return }
        var cat = categories[catIndex]
        guard sourceIndex != destinationIndex,
              cat.dishes.indices.contains(sourceIndex),
              cat.dishes.indices.contains(destinationIndex) else { return }
        
        var dishes = cat.dishes
        let dish = dishes.remove(at: sourceIndex)
        dishes.insert(dish, at: destinationIndex)
        
        categories[catIndex] = DishCategory(
            id: cat.id,
            name: cat.name,
            englishName: cat.englishName,
            subtitle: cat.subtitle,
            updatedTimeAgo: cat.updatedTimeAgo,
            iconName: cat.iconName,
            dishes: dishes
        )
        
        if autoSave {
            saveCategories()
        }
    }
    
    // MARK: - Add Category
    @discardableResult
    public func addCategory(name: String, subtitle: String, iconName: String = "fork.knife") -> DishCategory {
        let newCat = DishCategory(
            id: UUID().uuidString,
            name: name,
            englishName: "Custom Collection",
            subtitle: subtitle.isEmpty ? "私享定制分类" : subtitle,
            updatedTimeAgo: "刚刚",
            iconName: iconName,
            dishes: []
        )
        withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
            categories.append(newCat)
        }
        saveCategories()
        showToast("已创建新分类「\(name)」")
        return newCat
    }
    
    // MARK: - Add Dish
    public func addDish(_ dish: Dish, toCategoryId categoryId: String) {
        if let catIndex = categories.firstIndex(where: { $0.id == categoryId }) {
            let cat = categories[catIndex]
            var dishes = cat.dishes
            dishes.insert(dish, at: 0)
            withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
                categories[catIndex] = DishCategory(
                    id: cat.id,
                    name: cat.name,
                    englishName: cat.englishName,
                    subtitle: cat.subtitle,
                    updatedTimeAgo: "刚刚",
                    iconName: cat.iconName,
                    dishes: dishes
                )
            }
            saveCategories()
            showToast("已成功导入「\(dish.name)」")
        } else if !categories.isEmpty {
            let cat = categories[0]
            var dishes = cat.dishes
            dishes.insert(dish, at: 0)
            withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
                categories[0] = DishCategory(
                    id: cat.id,
                    name: cat.name,
                    englishName: cat.englishName,
                    subtitle: cat.subtitle,
                    updatedTimeAgo: "刚刚",
                    iconName: cat.iconName,
                    dishes: dishes
                )
            }
            saveCategories()
            showToast("已成功导入「\(dish.name)」")
        }
    }
    
    // MARK: - Update Existing Dish (Full Edit Persistence)
    public func updateDish(_ updatedDish: Dish) {
        var foundOldCatIdx: Int? = nil
        var foundDishIdx: Int? = nil
        
        for (cIdx, cat) in categories.enumerated() {
            if let dIdx = cat.dishes.firstIndex(where: { $0.id == updatedDish.id }) {
                foundOldCatIdx = cIdx
                foundDishIdx = dIdx
                break
            }
        }
        
        guard let oldCatIdx = foundOldCatIdx, let dishIdx = foundDishIdx else {
            addDish(updatedDish, toCategoryId: updatedDish.categoryId)
            return
        }
        
        let oldCat = categories[oldCatIdx]
        if oldCat.id == updatedDish.categoryId {
            var dishes = oldCat.dishes
            dishes[dishIdx] = updatedDish
            categories[oldCatIdx] = DishCategory(
                id: oldCat.id,
                name: oldCat.name,
                englishName: oldCat.englishName,
                subtitle: oldCat.subtitle,
                updatedTimeAgo: "刚刚",
                iconName: oldCat.iconName,
                dishes: dishes
            )
        } else {
            // Move dish to target category
            var oldDishes = oldCat.dishes
            oldDishes.remove(at: dishIdx)
            categories[oldCatIdx] = DishCategory(
                id: oldCat.id,
                name: oldCat.name,
                englishName: oldCat.englishName,
                subtitle: oldCat.subtitle,
                updatedTimeAgo: "刚刚",
                iconName: oldCat.iconName,
                dishes: oldDishes
            )
            if let newCatIdx = categories.firstIndex(where: { $0.id == updatedDish.categoryId }) {
                let newCat = categories[newCatIdx]
                var newDishes = newCat.dishes
                newDishes.insert(updatedDish, at: 0)
                categories[newCatIdx] = DishCategory(
                    id: newCat.id,
                    name: newCat.name,
                    englishName: newCat.englishName,
                    subtitle: newCat.subtitle,
                    updatedTimeAgo: "刚刚",
                    iconName: newCat.iconName,
                    dishes: newDishes
                )
            }
        }
        
        saveCategories()
        showToast("已保存「\(updatedDish.name)」")
    }
    
    // MARK: - Rename Category
    public func renameCategory(id: String, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = categories.firstIndex(where: { $0.id == id }) else { return }
        let old = categories[idx]
        guard old.name != trimmed else { return }
        categories[idx] = DishCategory(
            id: old.id,
            name: trimmed,
            englishName: old.englishName,
            subtitle: old.subtitle,
            updatedTimeAgo: "刚刚",
            iconName: old.iconName,
            dishes: old.dishes
        )
        saveCategories()
        showToast("已重命名为「\(trimmed)」")
    }

    // MARK: - Move Dish Across Categories
    public func moveDishToCategory(dishId: String, fromCategoryId: String, toCategoryId: String) {
        guard fromCategoryId != toCategoryId,
              let fromIdx = categories.firstIndex(where: { $0.id == fromCategoryId }),
              let toIdx = categories.firstIndex(where: { $0.id == toCategoryId }),
              let dishIdx = categories[fromIdx].dishes.firstIndex(where: { $0.id == dishId }) else {
            return
        }
        
        let oldCat = categories[fromIdx]
        let targetCat = categories[toIdx]
        var oldDishes = oldCat.dishes
        let movedDish = oldDishes.remove(at: dishIdx).withCategoryId(toCategoryId)
        
        var targetDishes = targetCat.dishes
        targetDishes.insert(movedDish, at: 0)
        
        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
            categories[fromIdx] = DishCategory(
                id: oldCat.id,
                name: oldCat.name,
                englishName: oldCat.englishName,
                subtitle: oldCat.subtitle,
                updatedTimeAgo: "刚刚",
                iconName: oldCat.iconName,
                dishes: oldDishes
            )
            categories[toIdx] = DishCategory(
                id: targetCat.id,
                name: targetCat.name,
                englishName: targetCat.englishName,
                subtitle: targetCat.subtitle,
                updatedTimeAgo: "刚刚",
                iconName: targetCat.iconName,
                dishes: targetDishes
            )
        }
        saveCategories()
        showToast("已将「\(movedDish.name)」移至「\(targetCat.name)」")
    }
    
    /// 统一像素级 JPEG 压缩工具（强制 scale = 1.0，避免 @3x 屏幕渲染导致像素放大 3 倍）
    public nonisolated static func compressedJPEGData(
        from image: UIImage,
        maxLongEdge: CGFloat = 1200,
        quality: CGFloat = 0.78
    ) -> Data? {
        let pixelWidth: CGFloat
        let pixelHeight: CGFloat
        if let cg = image.cgImage {
            switch image.imageOrientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                pixelWidth = CGFloat(cg.height)
                pixelHeight = CGFloat(cg.width)
            default:
                pixelWidth = CGFloat(cg.width)
                pixelHeight = CGFloat(cg.height)
            }
        } else {
            pixelWidth = image.size.width * image.scale
            pixelHeight = image.size.height * image.scale
        }
        guard pixelWidth > 0, pixelHeight > 0 else {
            return image.jpegData(compressionQuality: quality)
        }
        let maxSide = max(pixelWidth, pixelHeight)
        let ratio = min(1.0, maxLongEdge / maxSide)
        let targetSize = CGSize(
            width: max(1, round(pixelWidth * ratio)),
            height: max(1, round(pixelHeight * ratio))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return rendered.jpegData(compressionQuality: quality)
    }

    public nonisolated static func compressedJPEGData(
        from rawData: Data,
        maxLongEdge: CGFloat = 1200,
        quality: CGFloat = 0.78
    ) -> Data {
        guard let image = UIImage(data: rawData),
              let compressed = compressedJPEGData(from: image, maxLongEdge: maxLongEdge, quality: quality),
              compressed.count < rawData.count else {
            return rawData
        }
        return compressed
    }

    /// 将用户新选的图片压缩落盘到 Documents 目录，返回可供 DishImageLoader 加载的文件名
    public static func saveEditedImage(_ image: UIImage, prefix: String) -> String? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        guard let data = compressedJPEGData(from: image, maxLongEdge: 1200, quality: 0.78) else { return nil }
        let fileName = "\(prefix)_\(UUID().uuidString.prefix(8)).jpg"
        let fileURL = docs.appendingPathComponent(fileName)
        do {
            try data.write(to: fileURL)
            return fileName
        } catch {
            return nil
        }
    }
    
    // MARK: - Delete & Trash
    public func deleteCategory(id: String) {
        guard let index = categories.firstIndex(where: { $0.id == id }) else { return }
        let removed = categories[index]
        withAnimation(.easeInOut(duration: 0.52)) {
            categories.remove(at: index)
        }
        let trashItem = DeletedCategoryItem(category: removed)
        deletedCategories.insert(trashItem, at: 0)
        
        lastUndoAction = .category(removed, originalIndex: index)
        saveCategories()
        saveTrash()
        
        showToast("已将「\(removed.name)」移入回收站", allowUndo: true)
    }
    
    public func deleteDish(dishId: String, in categoryId: String) {
        guard let catIndex = categories.firstIndex(where: { $0.id == categoryId }) else { return }
        let cat = categories[catIndex]
        guard let dishIndex = cat.dishes.firstIndex(where: { $0.id == dishId }) else { return }
        
        var dishes = cat.dishes
        let removedDish = dishes.remove(at: dishIndex)
        
        withAnimation(.easeInOut(duration: 0.52)) {
            categories[catIndex] = DishCategory(
                id: cat.id,
                name: cat.name,
                englishName: cat.englishName,
                subtitle: cat.subtitle,
                updatedTimeAgo: cat.updatedTimeAgo,
                iconName: cat.iconName,
                dishes: dishes
            )
        }
        
        let trashDish = DeletedDishItem(
            dish: removedDish,
            originalCategoryId: categoryId,
            originalCategoryName: cat.name
        )
        deletedDishes.insert(trashDish, at: 0)
        
        lastUndoAction = .dish(removedDish, categoryId: categoryId, originalIndex: dishIndex)
        saveCategories()
        saveTrash()
        
        showToast("已将「\(removedDish.name)」移入回收站", allowUndo: true)
    }
    
    // MARK: - Undo
    public func undoLastDeleted() {
        guard let action = lastUndoAction else { return }
        lastUndoAction = nil
        toastWorkItem?.cancel()
        toastMessage = nil
        
        switch action {
        case .category(let cat, let index):
            // Remove from trash
            deletedCategories.removeAll(where: { $0.category.id == cat.id })
            let safeIndex = min(index, categories.count)
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                categories.insert(cat, at: safeIndex)
            }
            saveCategories()
            saveTrash()
            showToast("已恢复分类「\(cat.name)」", allowUndo: false)
            
        case .dish(let dish, let catId, let index):
            deletedDishes.removeAll(where: { $0.dish.id == dish.id })
            if let catIndex = categories.firstIndex(where: { $0.id == catId }) {
                let cat = categories[catIndex]
                var dishes = cat.dishes
                let safeIndex = min(index, dishes.count)
                dishes.insert(dish, at: safeIndex)
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    categories[catIndex] = DishCategory(
                        id: cat.id,
                        name: cat.name,
                        englishName: cat.englishName,
                        subtitle: cat.subtitle,
                        updatedTimeAgo: cat.updatedTimeAgo,
                        iconName: cat.iconName,
                        dishes: dishes
                    )
                }
            } else {
                // If original category was deleted, restore into first category or create one
                if let firstCat = categories.first {
                    var dishes = firstCat.dishes
                    dishes.append(dish)
                    categories[0] = DishCategory(
                        id: firstCat.id,
                        name: firstCat.name,
                        englishName: firstCat.englishName,
                        subtitle: firstCat.subtitle,
                        updatedTimeAgo: firstCat.updatedTimeAgo,
                        iconName: firstCat.iconName,
                        dishes: dishes
                    )
                }
            }
            saveCategories()
            saveTrash()
            showToast("已恢复菜品「\(dish.name)」", allowUndo: false)
        }
    }
    
    // MARK: - Restore from Trash View
    public func restoreCategory(item: DeletedCategoryItem) {
        deletedCategories.removeAll(where: { $0.id == item.id })
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            categories.append(item.category)
        }
        saveCategories()
        saveTrash()
        showToast("已还原「\(item.category.name)」", allowUndo: false)
    }
    
    public func restoreDish(item: DeletedDishItem) {
        deletedDishes.removeAll(where: { $0.id == item.id })
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            if let catIndex = categories.firstIndex(where: { $0.id == item.originalCategoryId }) {
                let cat = categories[catIndex]
                var dishes = cat.dishes
                dishes.append(item.dish)
                categories[catIndex] = DishCategory(
                    id: cat.id,
                    name: cat.name,
                    englishName: cat.englishName,
                    subtitle: cat.subtitle,
                    updatedTimeAgo: cat.updatedTimeAgo,
                    iconName: cat.iconName,
                    dishes: dishes
                )
            } else if !categories.isEmpty {
                let firstCat = categories[0]
                var dishes = firstCat.dishes
                dishes.append(item.dish)
                categories[0] = DishCategory(
                    id: firstCat.id,
                    name: firstCat.name,
                    englishName: firstCat.englishName,
                    subtitle: firstCat.subtitle,
                    updatedTimeAgo: firstCat.updatedTimeAgo,
                    iconName: firstCat.iconName,
                    dishes: dishes
                )
            }
        }
        saveCategories()
        saveTrash()
        showToast("已还原「\(item.dish.name)」", allowUndo: false)
    }
    
    public func deleteCategoryPermanently(id: String) {
        withAnimation(.easeInOut(duration: 0.48)) {
            deletedCategories.removeAll(where: { $0.id == id })
        }
        saveTrash()
    }
    
    public func deleteDishPermanently(id: String) {
        withAnimation(.easeInOut(duration: 0.48)) {
            deletedDishes.removeAll(where: { $0.id == id })
        }
        saveTrash()
    }
    
    public func clearTrash() {
        withAnimation(.easeInOut(duration: 0.48)) {
            deletedCategories.removeAll()
            deletedDishes.removeAll()
        }
        saveTrash()
        showToast("已清空回收站", allowUndo: false)
    }
    
    // MARK: - Toast Banner
    public func showToast(_ message: String, allowUndo: Bool = false) {
        toastWorkItem?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            self.toastMessage = message
        }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeInOut(duration: 0.3)) {
                self?.toastMessage = nil
                self?.lastUndoAction = nil
            }
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }
}

private struct TrashContainer: Codable {
    let categories: [DeletedCategoryItem]
    let dishes: [DeletedDishItem]
}
