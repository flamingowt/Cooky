import SwiftUI

public struct CategoryIconView: View {
    public let iconName: String
    public var size: CGFloat = 18
    public var sfTint: Color = Color(red: 0.85, green: 0.48, blue: 0.16)
    
    public init(iconName: String, size: CGFloat = 18, sfTint: Color = Color(red: 0.85, green: 0.48, blue: 0.16)) {
        self.iconName = iconName
        self.size = size
        self.sfTint = sfTint
    }
    
    private var isEmojiIcon: Bool {
        iconName.unicodeScalars.contains { !$0.isASCII }
    }
    
    public var body: some View {
        if isEmojiIcon {
            Text(iconName)
                .font(.system(size: size))
        } else {
            Image(systemName: iconName)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(sfTint)
        }
    }
}

public struct AddCategorySheet: View {
    @ObservedObject var dataManager: RecipeDataManager
    public var onCreated: ((DishCategory) -> Void)? = nil
    public let onDismiss: () -> Void
    
    @State private var name: String = ""
    @State private var subtitle: String = ""
    @State private var selectedIcon: String = "🍚"
    @State private var userPickedIconManually: Bool = false
    
    private let availableIcons = [
        "🍚", // 米饭 / 盖饭
        "🍜", // 面条 / 粉面
        "🍳", // 经典炒菜 / 煎蛋
        "🧋", // 特色饮品 / 奶茶
        "🍰", // 蛋糕 / 甜点
        "🥐", // 烘焙 / 面包
        "🍔", // 汉堡 / 西餐快餐
        "🥗", // 沙拉 / 轻食
        "💪", // 健身 / 减脂餐
        "🍲", // 汤羹 / 砂锅 / 炖煮
        "🥩", // 硬菜 / 肉食
        "🐟", // 海鲜 / 鱼虾
        "🌶️", // 川湘辣菜 / 下饭菜
        "🥘", // 火锅 / 焖锅
        "🥦", // 素菜 / 时蔬
        "🥟", // 饺子 / 中式点心
        "🍣", // 日料 / 寿司
        "🍕", // 披萨 / 意面
        "🥪", // 早餐 / 三明治
        "☕️", // 咖啡 / 下午茶
        "🍷", // 微醺 / 酒饮
        "🍿", // 零食 / 夜宵小吃
        "🍱", // 便当 / 工作餐
        "⭐️"  // 拿手招牌
    ]
    
    public init(
        dataManager: RecipeDataManager,
        onCreated: ((DishCategory) -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.dataManager = dataManager
        self.onCreated = onCreated
        self.onDismiss = onDismiss
    }
    
    public var body: some View {
        NavigationView {
            Form {
                Section(header: Text("分类基本信息")) {
                    TextField("例如：健身减脂 / 甜点烘焙 / 汉堡西餐", text: $name)
                        .onChange(of: name) { _, newValue in
                            guard !userPickedIconManually else { return }
                            selectedIcon = Self.suggestedIcon(for: newValue)
                        }
                    TextField("副标题介绍（可选，如：少油轻负担）", text: $subtitle)
                }
                
                Section(header: Text("挑选分类图标")) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 14) {
                        ForEach(availableIcons, id: \.self) { icon in
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                userPickedIconManually = true
                                selectedIcon = icon
                            }) {
                                ZStack {
                                    Circle()
                                        .fill(selectedIcon == icon
                                              ? Color(red: 0.95, green: 0.65, blue: 0.35).opacity(0.24)
                                              : Color(uiColor: .secondarySystemBackground))
                                        .frame(width: 46, height: 46)
                                        .overlay(
                                            Circle()
                                                .stroke(
                                                    selectedIcon == icon ? Color(red: 0.90, green: 0.52, blue: 0.18) : Color.clear,
                                                    lineWidth: 2
                                                )
                                        )
                                    
                                    CategoryIconView(iconName: icon, size: 22)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
            .navigationTitle("新建分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        onDismiss()
                    }
                }
                
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("创建") {
                        saveNewCategory()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .font(.system(size: 16, weight: .bold))
                }
            }
        }
    }
    
    private static func suggestedIcon(for text: String) -> String {
        let lower = text.lowercased()
        if lower.contains("米") || lower.contains("饭") || lower.contains("盖浇") { return "🍚" }
        if lower.contains("面") || lower.contains("粉") || lower.contains("拉面") || lower.contains("米线") { return "🍜" }
        if lower.contains("炒") || lower.contains("煎") || lower.contains("家常") { return "🍳" }
        if lower.contains("健身") || lower.contains("增肌") || lower.contains("蛋白") { return "💪" }
        if lower.contains("减脂") || lower.contains("轻食") || lower.contains("沙拉") { return "🥗" }
        if lower.contains("甜") || lower.contains("蛋糕") || lower.contains("慕斯") || lower.contains("布丁") { return "🍰" }
        if lower.contains("烘") || lower.contains("焙") || lower.contains("面包") || lower.contains("吐司") || lower.contains("空气炸锅") { return "🥐" }
        if lower.contains("汉堡") || lower.contains("西餐") || lower.contains("炸鸡") { return "🍔" }
        if lower.contains("披萨") || lower.contains("意面") { return "🍕" }
        if lower.contains("汤") || lower.contains("煲") || lower.contains("炖") || lower.contains("粥") { return "🍲" }
        if lower.contains("火锅") || lower.contains("焖") { return "🥘" }
        if lower.contains("辣") || lower.contains("川") || lower.contains("湘") || lower.contains("烧烤") { return "🌶️" }
        if lower.contains("肉") || lower.contains("牛") || lower.contains("排骨") || lower.contains("硬菜") { return "🥩" }
        if lower.contains("海鲜") || lower.contains("鱼") || lower.contains("虾") || lower.contains("蟹") { return "🐟" }
        if lower.contains("素") || lower.contains("蔬") { return "🥦" }
        if lower.contains("饺") || lower.contains("包") || lower.contains("点心") { return "🥟" }
        if lower.contains("日料") || lower.contains("寿司") { return "🍣" }
        if lower.contains("早") || lower.contains("三明治") { return "🥪" }
        if lower.contains("便当") || lower.contains("带饭") || lower.contains("工作餐") { return "🍱" }
        if lower.contains("咖") { return "☕️" }
        if lower.contains("饮") || lower.contains("茶") || lower.contains("奶") { return "🧋" }
        if lower.contains("酒") || lower.contains("微醺") { return "🍷" }
        if lower.contains("零食") || lower.contains("小吃") || lower.contains("夜宵") { return "🍿" }
        return "🍚"
    }
    
    private func saveNewCategory() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        let newCat = dataManager.addCategory(
            name: trimmedName,
            subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
            iconName: selectedIcon
        )
        onCreated?(newCat)
        onDismiss()
    }
}

