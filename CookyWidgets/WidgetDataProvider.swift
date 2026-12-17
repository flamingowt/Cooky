import Foundation
import SwiftUI
import AppIntents
import ImageIO

/// 小组件数据读取中心（优先读取共享容器，自动回退至内置精选数据）
enum WidgetDataProvider {
    static let appGroupId = "group.com.flamingowt.cooky"
    
    static func loadUserNickname() -> String {
        if let defaults = UserDefaults(suiteName: appGroupId),
           let name = defaults.string(forKey: "cooky_user_nickname"),
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "船长"
    }
    
    static func loadCategories() -> [DishCategory] {
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
            let fileURL = containerURL.appendingPathComponent("cooky_categories.json")
            if let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode([DishCategory].self, from: data),
               !decoded.isEmpty {
                return decoded
            }
        }
        return DishCategory.sampleCategories
    }
    
    static func loadCookingRecords(dishes: [Dish]) -> [CookingRecord] {
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
            let fileURL = containerURL.appendingPathComponent("cooky_cooking_records.json")
            if let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode([CookingRecord].self, from: data) {
                return decoded.filter { !$0.isPlanned }
            }
        }
        return CookingRecord.sampleRecords(dishes: dishes)
    }
    
    static func allDishes(from categories: [DishCategory]) -> [Dish] {
        categories.flatMap { $0.dishes }
    }

    static func categoryURL(id: String) -> URL {
        var comps = URLComponents()
        comps.scheme = "cooky"
        comps.host = "category"
        comps.queryItems = [URLQueryItem(name: "id", value: id)]
        return comps.url ?? URL(string: "cooky://home")!
    }
    
    static func latestCookedDish() -> (dish: Dish, record: CookingRecord)? {
        let categories = loadCategories()
        let dishes = allDishes(from: categories)
        let dishMap = Dictionary(uniqueKeysWithValues: dishes.map { ($0.id, $0) })
        let records = loadCookingRecords(dishes: dishes).sorted { $0.date > $1.date }
        for record in records {
            if let dish = dishMap[record.dishId] {
                return (dish, record)
            }
        }
        if let fallback = dishes.first {
            return (fallback, CookingRecord(id: "fallback", date: Date(), dishId: fallback.id, note: nil))
        }
        return nil
    }
}

/// 小组件统一配色体系：浅色模式采用柔和暖雾米灰底色（避免纯白刺眼突兀），深色模式保持系统原生质感
enum WidgetTheme {
    @ViewBuilder
    static func containerBackground(for colorScheme: ColorScheme) -> some View {
        if colorScheme == .dark {
            LinearGradient(
                colors: [
                    Color(red: 0.125, green: 0.125, blue: 0.132),
                    Color(red: 0.102, green: 0.102, blue: 0.108)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            LinearGradient(
                colors: [
                    Color(red: 0.961, green: 0.949, blue: 0.929), // #F5F2ED 柔和暖米白
                    Color(red: 0.933, green: 0.916, blue: 0.886)  // #EEEAE2 温润燕麦灰
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    static func cardSurface(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(uiColor: .secondarySystemGroupedBackground)
            : Color(red: 0.984, green: 0.978, blue: 0.965) // #FBF9F6 柔和象牙卡面
    }

    static func pillSurface(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(uiColor: .secondarySystemGroupedBackground)
            : Color.black.opacity(0.055)
    }

    static func iconCircleSurface(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(uiColor: .tertiarySystemGroupedBackground)
            : Color(red: 0.937, green: 0.922, blue: 0.896)
    }

    static func cardBorder(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.055)
    }
}

/// 小组件统一品牌标识（用户名.de私厨）
struct WidgetBrandLogoView: View {
    let nickname: String
    var fontSize: CGFloat = 12
    var isLightOnDark: Bool = false
    
    var body: some View {
        let inkColor: Color = isLightOnDark ? .white : .primary
        let subColor: Color = isLightOnDark ? .white.opacity(0.85) : .secondary
        
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(nickname)
                .font(.system(size: fontSize, weight: .bold, design: .serif))
                .foregroundColor(inkColor)
            
            Text(".de")
                .font(.system(size: fontSize * 0.78, weight: .medium, design: .serif))
                .italic()
                .foregroundColor(subColor)
            
            Text("私厨")
                .font(.system(size: fontSize * 1.12, weight: .black, design: .serif))
                .foregroundColor(inkColor)
        }
        .lineLimit(1)
        .shadow(color: isLightOnDark ? Color.black.opacity(0.35) : .clear, radius: 2, y: 1)
    }
}

/// 小组件图片视图（支持 Asset Catalog 内置图片及本地自定义图片，强制 ImageIO 像素级降采样以符合 WidgetKit 严格内存与像素上限）
struct WidgetDishImage: View {
    let imageName: String
    var maxPixelSize: CGFloat = 320
    
    var body: some View {
        if imageName.isEmpty {
            placeholderView
        } else if (imageName.hasPrefix("custom_") || imageName.hasPrefix("calendar_photo_")),
                  let uiImg = loadDownsampledCustomImage(named: imageName, maxPixelSize: maxPixelSize) {
            Image(uiImage: uiImg)
                .resizable()
                .scaledToFill()
        } else if let assetImg = loadDownsampledAssetImage(named: imageName, maxPixelSize: maxPixelSize) {
            Image(uiImage: assetImg)
                .resizable()
                .scaledToFill()
        } else {
            placeholderView
        }
    }

    private var placeholderView: some View {
        ZStack {
            Color(uiColor: .secondarySystemGroupedBackground)
            Image(systemName: "fork.knife")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color(uiColor: .tertiaryLabel))
        }
    }
    
    private func loadDownsampledCustomImage(named name: String, maxPixelSize: CGFloat) -> UIImage? {
        guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetDataProvider.appGroupId) else {
            return nil
        }
        let dir = containerURL.appendingPathComponent("CustomDishImages", isDirectory: true)
        let candidates = name.hasSuffix(".jpg") ? [name] : [name, "\(name).jpg"]
        for file in candidates {
            let fileURL = dir.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: fileURL.path),
               let thumb = downsampleImage(at: fileURL, maxPixelSize: maxPixelSize) {
                return thumb
            }
        }
        return nil
    }

    private func loadDownsampledAssetImage(named name: String, maxPixelSize: CGFloat) -> UIImage? {
        guard let img = UIImage(named: name) else { return nil }
        let pxW = img.size.width * img.scale
        let pxH = img.size.height * img.scale
        let maxDim = max(pxW, pxH)
        guard maxDim > maxPixelSize, maxDim > 0 else { return img }
        let ratio = maxPixelSize / maxDim
        let targetSize = CGSize(width: max(1, round(pxW * ratio)), height: max(1, round(pxH * ratio)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            img.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private func downsampleImage(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, sourceOpts) else { return nil }
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts) else { return nil }
        return UIImage(cgImage: cgImg)
    }
}

// MARK: - AppIntents (用于长按编辑「分类食谱」中组件选择大类)

struct CategoryAppEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "菜谱大类"
    static var defaultQuery = CategoryEntityQuery()
    
    let id: String
    let name: String
    
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct CategoryEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [CategoryAppEntity] {
        let categories = WidgetDataProvider.loadCategories()
        return categories
            .filter { identifiers.contains($0.id) }
            .map { CategoryAppEntity(id: $0.id, name: $0.name) }
    }
    
    func suggestedEntities() async throws -> [CategoryAppEntity] {
        WidgetDataProvider.loadCategories().map {
            CategoryAppEntity(id: $0.id, name: $0.name)
        }
    }
    
    func defaultResult() async -> CategoryAppEntity? {
        let categories = WidgetDataProvider.loadCategories()
        let preferred = categories.first(where: { $0.id == "classic_stirfry" }) ?? categories.first
        return preferred.map { CategoryAppEntity(id: $0.id, name: $0.name) }
    }
}

struct SelectCategoryIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "选择菜谱大类"
    static var description = IntentDescription("选择要在中号小组件中展示的菜谱分类")
    
    @Parameter(title: "菜谱大类")
    var category: CategoryAppEntity?
    
    init() {}
    
    init(category: CategoryAppEntity?) {
        self.category = category
    }
}
