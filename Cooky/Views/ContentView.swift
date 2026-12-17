import SwiftUI

public struct ContentView: View {
    @ObservedObject private var dataManager = RecipeDataManager.shared
    @ObservedObject private var workflowManager = RecipeAIWorkflowManager.shared
    @ObservedObject private var queueManager = PendingRecipeQueueManager.shared
    @State private var cookingRecords: [CookingRecord] = []
    
    // Primary page index: 0 = 船长.de私厨, 1 = 菜谱日历（右侧）
    @State private var primaryTab: Int = 0
    
    // Category Detail & 3D Flipping Modal states
    @State private var selectedCategory: DishCategory? = nil
    @State private var selectedDish: Dish? = nil
    @State private var selectedDishFrame: CGRect = .zero
    @State private var selectedDeckItems: [CalendarDeckCardItem] = []
    @State private var selectedDeckInitialIndex: Int = 0
    
    // Profile & Onboarding states
    @State private var showProfile: Bool = false
    @State private var showGlobalSignInSheet: Bool = false
    @State private var showGlobalVIPSheet: Bool = false
    @AppStorage("cooky_has_seen_first_run_coach_v1") private var hasSeenFirstRunCoach: Bool = false
    @State private var showOnboardingCoach: Bool = false
    
    // All dishes flattened for calendar lookup
    private var allDishes: [Dish] {
        dataManager.categories.flatMap { $0.dishes }
    }
    
    // Only allow horizontal paging to calendar on Page 0 when NOT in category detail, NOT viewing a dish, and NOT editing
    private var isPagingDisabled: Bool {
        if primaryTab == 0 {
            return selectedCategory != nil || selectedDish != nil || dataManager.isEditing
        } else {
            return selectedDish != nil
        }
    }
    
    public init() {
        let all = RecipeDataManager.shared.categories.flatMap { $0.dishes }
        _cookingRecords = State(initialValue: CookingRecord.loadSaved(dishes: all))
    }
    
    public var body: some View {
        ZStack {
            // Background
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()
            
            // Primary Fullscreen Paging (Page 0: 船长.de私厨, Page 1: 右边菜谱日历)
            TabView(selection: $primaryTab) {
                // Page 0: 船长.de私厨 (主页)
                CategoryListView(
                    categories: dataManager.categories,
                    selectedCategory: $selectedCategory,
                    selectedDishId: selectedDish?.id,
                    onSelectDish: { dish, frame in
                        if let cat = dataManager.categories.first(where: { $0.dishes.contains(where: { $0.id == dish.id }) }),
                           !cat.dishes.isEmpty {
                            selectedDeckItems = cat.dishes.map { .dish($0) }
                            selectedDeckInitialIndex = cat.dishes.firstIndex(where: { $0.id == dish.id }) ?? 0
                        } else {
                            selectedDeckItems = [.dish(dish)]
                            selectedDeckInitialIndex = 0
                        }
                        selectedDishFrame = frame
                        selectedDish = dish
                    },
                    onTapMore: {
                        showProfile = true
                    },
                    onGoToCalendar: {
                        withAnimation(.spring(response: 0.40, dampingFraction: 0.82)) {
                            primaryTab = 1
                        }
                    }
                )
                .tag(0)
                
                // Page 1: 菜谱日历 (位于右侧，主页向左划/右侧切入)
                RecipeCalendarView(
                    dishes: allDishes,
                    cookingRecords: $cookingRecords,
                    onSelectDish: { dish, frame in
                        selectedDeckItems = []
                        selectedDeckInitialIndex = 0
                        selectedDishFrame = frame
                        selectedDish = dish
                    },
                    onSelectCalendarDeck: { items, index, frame in
                        guard !items.isEmpty else { return }
                        selectedDeckItems = items
                        selectedDeckInitialIndex = index
                        selectedDishFrame = frame
                        if case .dish(let d) = items[min(max(0, index), items.count - 1)] {
                            selectedDish = d
                        } else if let firstDish = items.compactMap({ item -> Dish? in
                            if case .dish(let d) = item { return d }
                            return nil
                        }).first {
                            selectedDish = firstDish
                        } else if let fallback = allDishes.first {
                            selectedDish = fallback
                        }
                    },
                    onGoToRecipes: {
                        withAnimation(.spring(response: 0.40, dampingFraction: 0.82)) {
                            primaryTab = 0
                        }
                    },
                    onTapProfile: {
                        showProfile = true
                    }
                )
                .tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea(edges: .bottom)
            .background(PageScrollViewFinder(disabled: isPagingDisabled))
            
            // Layer 3: 3D Flip & Pull-Down Book-Close Modal (首页单卡 & 日历左右滑多卡统一复用)
            if let dish = selectedDish {
                DishDetailModalView(
                    dish: dish,
                    sourceFrame: selectedDishFrame,
                    deckItems: selectedDeckItems,
                    initialDeckIndex: selectedDeckInitialIndex,
                    onLogCooked: { loggedDish in
                        logTodayCooked(dish: loggedDish)
                    },
                    onDishUpdated: { updatedDish in
                        selectedDish = updatedDish
                        if !selectedDeckItems.isEmpty {
                            selectedDeckItems = selectedDeckItems.map { item in
                                if case .dish(let existing) = item, existing.id == updatedDish.id {
                                    return .dish(updatedDish)
                                }
                                return item
                            }
                        }
                    },
                    onDismiss: {
                        selectedDish = nil
                        selectedDeckItems = []
                        selectedDeckInitialIndex = 0
                    }
                )
                .zIndex(200)
            }
            
            // Layer 4: Global Toast Banner Overlay
            VStack {
                Spacer()
                ToastBannerView(dataManager: dataManager)
                    .padding(.bottom, 28)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .zIndex(300)
            
            // Layer 5: Recipe Parsing Morphing Animation (只要队列有进行中任务就常驻，无任务自动消失)
            if workflowManager.showParsingOverlay || queueManager.hasActiveTasks {
                RecipeParsingMorphView()
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.88).combined(with: .opacity),
                        removal: .scale(scale: 0.92).combined(with: .opacity)
                    ))
                    .zIndex(500)
            }
            
            // Layer 6: Full-Screen First-Run Onboarding Coach (挂载在根 ZStack，eoFill 精准聚光灯圈出真实加号与首卡，最终由按钮确认结束)
            if showOnboardingCoach {
                CookyOnboardingCoachOverlay(
                    onSwitchTab: { targetTab in
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            primaryTab = targetTab
                        }
                    },
                    onFinish: {
                        hasSeenFirstRunCoach = true
                        withAnimation(.easeOut(duration: 0.24)) {
                            showOnboardingCoach = false
                        }
                    }
                )
                .transition(.opacity)
                .zIndex(1300)
            }
        }
        .onAppear {
            if !hasSeenFirstRunCoach {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if !hasSeenFirstRunCoach && selectedDish == nil && selectedCategory == nil {
                        withAnimation(.easeOut(duration: 0.26)) {
                            showOnboardingCoach = true
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showProfile) {
            ProfileView {
                showProfile = false
            }
        }
        .fullScreenCover(isPresented: $showGlobalSignInSheet) {
            AppleSignInView(
                cloudSync: CookyCloudSyncManager.shared,
                onSignedIn: { message in
                    showGlobalSignInSheet = false
                    dataManager.showToast(message)
                },
                onContinueAsGuest: {
                    showGlobalSignInSheet = false
                }
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: CookyCloudSyncManager.requestSignInNotification)) { _ in
            showGlobalSignInSheet = true
        }
        .sheet(isPresented: $showGlobalVIPSheet) {
            VIPMembershipView()
        }
        .onReceive(NotificationCenter.default.publisher(for: CookyCloudSyncManager.requestVIPNotification)) { _ in
            showGlobalVIPSheet = true
        }
        .alert(item: $workflowManager.linkErrorAlert) { alertItem in
            Alert(
                title: Text(alertItem.title),
                message: Text(alertItem.message),
                dismissButton: .default(Text("我知道了"))
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: CookyCloudSyncManager.requestNewUserNicknameSetupNotification)) { _ in
            showGlobalSignInSheet = false
            showProfile = false
            withAnimation(.spring(response: 0.36, dampingFraction: 0.85)) {
                primaryTab = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                NotificationCenter.default.post(name: CookyCloudSyncManager.openEditProfileSheetNotification, object: nil)
            }
        }
        .onChange(of: cookingRecords) { _, updated in
            CookingRecord.save(updated)
        }
        .onReceive(NotificationCenter.default.publisher(for: CookyCloudSyncManager.didRestoreRemoteRecordsNotification)) { note in
            if let restored = note.object as? [CookingRecord] {
                cookingRecords = restored
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CookyNotificationManager.didTapPushRouteNotification)) { note in
            guard let route = note.object as? CookyNotificationManager.PushRoute else { return }
            showProfile = false
            switch route {
            case .dish(let dishId):
                primaryTab = 0
                if let target = allDishes.first(where: { $0.id == dishId }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        selectedDishFrame = .zero
                        selectedDish = target
                    }
                    CookyNotificationManager.shared.trackConversionIfAttributed(
                        action: "dish_view",
                        dishId: target.id,
                        dishName: target.name
                    )
                }
            case .calendar:
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    primaryTab = 1
                }
            case .pendingQueue:
                primaryTab = 0
            }
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        #if DEBUG
        .onAppear {
            runPromoChoreographyIfNeeded()
        }
        #endif
    }

    #if DEBUG
    private func runPromoChoreographyIfNeeded() {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-promoMode"), idx + 1 < args.count else { return }
        let mode = args[idx + 1]
        UserDefaults.standard.set(true, forKey: "cooky_has_seen_first_run_coach_v1")

        switch mode {
        case "import":
            // Home -> open Import Link sheet -> show platforms -> close -> expand 米饭精选
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                NotificationCenter.default.post(
                    name: Notification.Name("CookyTriggerImport"),
                    object: nil,
                    userInfo: ["source": "link"]
                )
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
                NotificationCenter.default.post(name: Notification.Name("CookyPromoDismissImport"), object: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.4) {
                if let rice = dataManager.categories.first(where: { $0.id == "rice" }) {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.84)) {
                        selectedCategory = rice
                    }
                }
            }

        case "detail":
            // Home -> slow expand 米饭精选 -> slow 3D flip 广式腊味煲仔饭 -> slow silky GPU fullscreen expand
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
                if let rice = dataManager.categories.first(where: { $0.id == "rice" }) {
                    withAnimation(.spring(response: 0.78, dampingFraction: 0.88)) {
                        selectedCategory = rice
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) {
                if let dish = allDishes.first(where: { $0.id == "preset_03" }) ?? allDishes.first {
                    selectedDishFrame = .zero
                    selectedDish = dish
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.4) {
                NotificationCenter.default.post(name: Notification.Name("CookyPromoExpandFullscreen"), object: nil)
            }

        case "calendar_photo":
            // Slide to Meal Calendar -> add album food photo to today -> open photo card -> close photo card
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                withAnimation(.spring(response: 0.62, dampingFraction: 0.86)) {
                    primaryTab = 1
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                NotificationCenter.default.post(name: Notification.Name("CookyPromoAddCalendarPhoto"), object: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
                NotificationCenter.default.post(name: Notification.Name("CookyPromoOpenCalendarPhoto"), object: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.9) {
                NotificationCenter.default.post(name: Notification.Name("CookyPromoCloseModal"), object: nil)
            }

        default:
            break
        }
    }
    #endif
    
    // MARK: - Widget Deep Link Handling
    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "cooky" else { return }
        let host = url.host ?? ""
        AnalyticsManager.shared.track(eventName: "widget_open", properties: ["target": host])
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []
        
        switch host {
        case "calendar":
            withAnimation(.spring(response: 0.40, dampingFraction: 0.82)) {
                selectedCategory = nil
                selectedDish = nil
                primaryTab = 1
            }
        case "category":
            if let catId = queryItems.first(where: { $0.name == "id" })?.value,
               let category = dataManager.categories.first(where: { $0.id == catId }) {
                withAnimation(.spring(response: 0.40, dampingFraction: 0.82)) {
                    primaryTab = 0
                    selectedDish = nil
                    selectedCategory = category
                }
            }
        case "dish":
            if let dishId = queryItems.first(where: { $0.name == "id" })?.value,
               let dish = allDishes.first(where: { $0.id == dishId }) {
                selectedDishFrame = .zero
                selectedDish = dish
            }
        case "checkin-camera":
            withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                selectedCategory = nil
                selectedDish = nil
                primaryTab = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                NotificationCenter.default.post(
                    name: Notification.Name("CookyTriggerCheckinCamera"),
                    object: nil
                )
            }
        case "import":
            let source = queryItems.first(where: { $0.name == "source" })?.value ?? "link"
            withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                primaryTab = 0
                selectedCategory = nil
                selectedDish = nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                NotificationCenter.default.post(
                    name: Notification.Name("CookyTriggerImport"),
                    object: nil,
                    userInfo: ["source": source]
                )
            }
        default:
            break
        }
    }
    
    // MARK: - Log Cooking for Today
    private func logTodayCooked(dish: Dish) {
        let calendar = Calendar.current
        let today = Date()
        if let idx = cookingRecords.firstIndex(where: { calendar.isDateInToday($0.date) && $0.dishId == dish.id }) {
            cookingRecords.remove(at: idx)
        } else {
            let record = CookingRecord(
                date: today,
                dishId: dish.id,
                note: "今天亲手做了：\(dish.name)，美味达成！"
            )
            cookingRecords.insert(record, at: 0)
        }
    }
}

// MARK: - UIPageViewController Queuing ScrollView Introspector
public struct PageScrollViewFinder: UIViewRepresentable {
    public var disabled: Bool
    
    public init(disabled: Bool) {
        self.disabled = disabled
    }
    
    public func makeUIView(context: Context) -> UIView {
        let view = PageHelperView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        let coordinator = context.coordinator
        view.onDidMoveToWindow = { [weak coordinator] in
            guard let coordinator = coordinator else { return }
            Self.togglePageScrolling(from: view, disabled: self.disabled, coordinator: coordinator)
        }
        return view
    }
    
    public func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            Self.togglePageScrolling(from: uiView, disabled: disabled, coordinator: context.coordinator)
        }
    }
    
    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    public class Coordinator {
        weak var pageScrollView: UIScrollView?
    }
    
    private static func togglePageScrolling(from view: UIView, disabled: Bool, coordinator: Coordinator) {
        let scrollView: UIScrollView?
        if let cached = coordinator.pageScrollView {
            scrollView = cached
        } else {
            var root: UIView? = view
            while let parent = root?.superview {
                root = parent
            }
            let targetView = view.window ?? root
            scrollView = targetView.flatMap { findPagingScrollView(in: $0) }
            coordinator.pageScrollView = scrollView
        }
        
        if let sv = scrollView {
            if sv.isScrollEnabled == disabled {
                sv.isScrollEnabled = !disabled
                #if DEBUG
                print("[PageScrollViewFinder] Set isScrollEnabled = \(!disabled) on \(type(of: sv))")
                #endif
            }
        }
    }
    
    private static func findPagingScrollView(in root: UIView) -> UIScrollView? {
        if let sv = root as? UIScrollView {
            let name = String(describing: type(of: sv))
            if name.contains("Paging") || name.contains("Queuing") {
                return sv
            }
            if let nextVC = sv.next as? UIViewController, String(describing: type(of: nextVC)).contains("PageViewController") {
                return sv
            }
            if let parentName = sv.superview.map({ String(describing: type(of: $0)) }), parentName.contains("Paging") {
                return sv
            }
        }
        for sub in root.subviews {
            if let found = findPagingScrollView(in: sub) {
                return found
            }
        }
        return nil
    }
}

private class PageHelperView: UIView {
    var onDidMoveToWindow: (() -> Void)?
    
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onDidMoveToWindow?()
        }
    }
}

// MARK: - 引导页真实 UI 锚点共享存储（供全屏聚光灯精准定位加号、首张大类卡片与底部新增分类卡片）
@MainActor
final class OnboardingAnchorStore: ObservableObject {
    static let shared = OnboardingAnchorStore()
    @Published var plusButtonFrame: CGRect = .zero
    @Published var firstCardFrame: CGRect = .zero
    @Published var addCategoryCardFrame: CGRect = .zero
    @Published var scrollCommand: String? = nil

    func updatePlusFrame(_ rect: CGRect) {
        guard rect.width > 10, rect.height > 10 else { return }
        if abs(rect.minX - plusButtonFrame.minX) > 1 || abs(rect.minY - plusButtonFrame.minY) > 1 {
            plusButtonFrame = rect
        }
    }

    func updateFirstCardFrame(_ rect: CGRect) {
        guard rect.width > 40, rect.height > 40 else { return }
        if abs(rect.minX - firstCardFrame.minX) > 1 || abs(rect.minY - firstCardFrame.minY) > 1 || abs(rect.height - firstCardFrame.height) > 1 {
            firstCardFrame = rect
        }
    }

    func updateAddCategoryCardFrame(_ rect: CGRect) {
        guard rect.width > 40, rect.height > 40 else { return }
        if abs(rect.minX - addCategoryCardFrame.minX) > 1 || abs(rect.minY - addCategoryCardFrame.minY) > 1 || abs(rect.height - addCategoryCardFrame.height) > 1 {
            addCategoryCardFrame = rect
        }
    }
}

// MARK: - 全屏精准聚光灯 5 步新手引导（零白边 · eoFill 单通道满帧 · 支持全程左右滑动前进/回退 · 必须点击按钮才结束）
private struct CookyOnboardingCoachOverlay: View {
    let onSwitchTab: (Int) -> Void
    let onFinish: () -> Void

    @ObservedObject private var anchors = OnboardingAnchorStore.shared
    @State private var step: Int = 0
    @State private var pulse: Bool = false
    @State private var swipeOffset: CGFloat = 0
    @State private var interactiveDragX: CGFloat = 0
    @State private var isSettlingAddCardScroll: Bool = false
    @State private var settleScrollTask: Task<Void, Never>? = nil

    // 0: 聚光灯圈出真实「+」按钮
    // 1: 聚光灯圈出真实第一张大类卡片（长按进入编辑）
    // 2: 进入编辑态并滑到底部，聚光灯圈出真实「+ 新增分类」大类空卡片
    // 3: 退出编辑回到顶部，左滑进入饮食日历（可亲自左滑或点按钮切页）
    // 4: 落在真实日历页，底部收尾卡片 + 必须点击「开始使用 Cooky」才结束
    private let totalSteps = 5

    var body: some View {
        GeometryReader { geo in
            let fullSize = geo.size
            let origin = geo.frame(in: .global).origin
            let topSafe = geo.safeAreaInsets.top
            let bottomSafe = geo.safeAreaInsets.bottom

            let plusLocal = localRect(from: anchors.plusButtonFrame, origin: origin)
            let cardLocal = localRect(from: anchors.firstCardFrame, origin: origin)
            let addCardLocal = localRect(from: anchors.addCategoryCardFrame, origin: origin)
            let hasPlus = plusLocal.width > 10 && plusLocal.height > 10
            let hasCard = cardLocal.width > 60 && cardLocal.height > 60
            let hasAddCard = !isSettlingAddCardScroll && addCardLocal.width > 60 && addCardLocal.height > 60 && addCardLocal.maxY > 80 && addCardLocal.minY < fullSize.height

            ZStack {
                // 1. 真正的全屏遮罩（单通道 eoFill 矢量挖孔，100% 覆盖状态栏无白边、零 compositingGroup 卡顿）
                if step == 4 {
                    // 第 5 步（真实饮食日历页）：顶部通透露出日历，底部柔和渐变衬托收尾卡片
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.18),
                            Color.black.opacity(0.28),
                            Color.black.opacity(0.76)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                } else {
                    SpotlightBackdropShape(
                        cutoutRect: currentCutoutRect(
                            plusLocal: plusLocal, hasPlus: hasPlus,
                            cardLocal: cardLocal, hasCard: hasCard,
                            addCardLocal: addCardLocal, hasAddCard: hasAddCard
                        ),
                        cornerRadius: step == 0 ? 28 : 26
                    )
                    .fill(Color.black.opacity(0.66), style: FillStyle(eoFill: true))
                    .ignoresSafeArea()
                    .animation(.spring(response: 0.36, dampingFraction: 0.86), value: step)
                }

                // 2. 高亮元素边缘呼吸光环（精准贴合真实加号 / 真实首张卡片 / 真实底部新增分类卡片）
                if step == 0 && hasPlus {
                    let ringRect = plusLocal.insetBy(dx: -8, dy: -8)
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(pulse ? 0.20 : 0.72), lineWidth: 2)
                            .frame(width: ringRect.width + (pulse ? 18 : 6), height: ringRect.height + (pulse ? 18 : 6))
                        Circle()
                            .stroke(Color.white, lineWidth: 2.5)
                            .frame(width: ringRect.width, height: ringRect.height)
                            .shadow(color: Color.white.opacity(0.55), radius: 10)
                    }
                    .position(x: ringRect.midX, y: ringRect.midY)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                if step == 1 && hasCard {
                    let ringRect = cardLocal.insetBy(dx: -5, dy: -5)
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .stroke(Color.white, lineWidth: 2.5)
                        .frame(width: ringRect.width, height: ringRect.height)
                        .shadow(color: Color.white.opacity(0.45), radius: 12)
                        .position(x: ringRect.midX, y: ringRect.midY)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                if step == 2 && hasAddCard {
                    let ringRect = addCardLocal.insetBy(dx: -5, dy: -5)
                    ZStack {
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .stroke(Color.white.opacity(pulse ? 0.18 : 0.65), lineWidth: 2)
                            .frame(width: ringRect.width + (pulse ? 14 : 4), height: ringRect.height + (pulse ? 14 : 4))
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .stroke(Color.white, lineWidth: 2.5)
                            .frame(width: ringRect.width, height: ringRect.height)
                            .shadow(color: Color.white.opacity(0.50), radius: 12)
                    }
                    .position(x: ringRect.midX, y: ringRect.midY)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                // 3. 精准跟随锚点的提示气泡
                if step == 0 {
                    let anchorX = hasPlus ? plusLocal.midX : (fullSize.width - 90)
                    let anchorBottomY = hasPlus ? (plusLocal.maxY + 14) : (topSafe + 76)
                    VStack(alignment: .trailing, spacing: 8) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                            .offset(y: pulse ? -3 : 2)
                            .padding(.trailing, max(16, fullSize.width - anchorX - 24))

                        tooltipCard(
                            badge: "1 / 5 · 导入菜谱",
                            title: "点这里，一键导入菜谱",
                            subtitle: "拍照、相册或粘贴视频与图文链接\nAI 自动整理成配料清单与清晰步骤"
                        )
                        .padding(.horizontal, 22)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, anchorBottomY)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if step == 1 {
                    let cardBottomY = hasCard ? min(cardLocal.maxY + 18, fullSize.height - bottomSafe - 250) : (fullSize.height * 0.50)
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                            .offset(y: pulse ? -3 : 2)

                        tooltipCard(
                            badge: "2 / 5 · 整理菜单",
                            title: "长按卡片，进入编辑模式",
                            subtitle: "长按任意分类或菜品即可进入编辑态\n自由拖拽排序或删除不需要的菜单"
                        )
                        .padding(.horizontal, 22)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, cardBottomY)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                if step == 2 && !isSettlingAddCardScroll {
                    // 等滚屏完全落地后再一次性淡入提示卡片，彻底杜绝滚屏中途卡片跳动卡顿
                    let tipBottomOffset = hasAddCard
                        ? max(bottomSafe + 150, fullSize.height - addCardLocal.minY + 14)
                        : (fullSize.height * 0.44)
                    VStack(spacing: 8) {
                        tooltipCard(
                            badge: "3 / 5 · 新增分类",
                            title: "滑到底部，点击新增大类分类",
                            subtitle: "编辑态下向上滑到首页最底部\n点击这张加号卡片即可自定义专属私厨大类"
                        )
                        .padding(.horizontal, 22)

                        Image(systemName: "arrow.down")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                            .offset(y: pulse ? 4 : -2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, tipBottomOffset)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                if step == 3 {
                    VStack(spacing: 22) {
                        ZStack {
                            Circle()
                                .fill(Color.white.opacity(0.16))
                                .frame(width: 84, height: 84)
                            Image(systemName: "calendar")
                                .font(.system(size: 34, weight: .semibold))
                                .foregroundColor(.white)
                        }

                        HStack(spacing: 10) {
                            Image(systemName: "chevron.left.2")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.white)
                                .offset(x: swipeOffset * 0.45)
                            Text("向左滑动试试")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.18), in: Capsule())

                        VStack(spacing: 8) {
                            Text("向左滑动，进入饮食日历")
                                .font(.system(size: 23, weight: .bold))
                                .foregroundColor(.white)
                            Text("在屏幕上向左滑一下，或点击下方按钮前往")
                                .font(.system(size: 14.5))
                                .foregroundColor(.white.opacity(0.86))
                                .multilineTextAlignment(.center)
                        }
                        .padding(.horizontal, 28)
                    }
                    .offset(x: interactiveDragX * 0.25)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                // 4. 底部说明卡（Step 4）+ 进度点 + 主操作按钮
                VStack {
                    Spacer()

                    // Step 4（真实日历页）的底部精致说明卡
                    if step == 4 {
                        tooltipCard(
                            badge: "完成 · 饮食日历",
                            title: "这就是你的饮食日历",
                            subtitle: "记录每日下厨与三餐安排，长按任意日期\n还能直接随手拍美食照片打卡"
                        )
                        .padding(.horizontal, 22)
                        .padding(.bottom, 18)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    // 底部进度点 + 必须点击的主操作按钮
                    VStack(spacing: 16) {
                        HStack(spacing: 7) {
                            ForEach(0..<totalSteps, id: \.self) { idx in
                                Capsule()
                                    .fill(idx == step ? Color.white : Color.white.opacity(0.35))
                                    .frame(width: idx == step ? 22 : 7, height: 7)
                                    .animation(.spring(response: 0.30, dampingFraction: 0.80), value: step)
                            }
                        }

                        Button(action: handlePrimaryButton) {
                            HStack(spacing: 6) {
                                Text(primaryButtonTitle)
                                    .font(.system(size: 16.5, weight: .semibold))
                                if step < totalSteps - 1 {
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 13.5, weight: .semibold))
                                }
                            }
                            .foregroundColor(Color(red: 0.08, green: 0.08, blue: 0.08))
                            .frame(width: 212, height: 52)
                            .background(Color.white, in: Capsule())
                            .shadow(color: Color.black.opacity(0.28), radius: 16, y: 6)
                        }
                        .buttonStyle(SpringyBadgeButtonStyle())
                    }
                    .padding(.bottom, max(28, bottomSafe + 18))
                }
            }
            .frame(width: fullSize.width, height: fullSize.height)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.3 else { return }
                    if step == 3 {
                        interactiveDragX = max(-140, min(80, value.translation.width))
                    }
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let predicted = value.predictedEndTranslation.width
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                        interactiveDragX = 0
                    }
                    guard abs(dx) > abs(value.translation.height) * 1.2 else { return }
                    if dx < -45 || predicted < -110 {
                        // 向左滑：前进一步（最后一步不自动结束，需点按钮确认）
                        if step < totalSteps - 1 {
                            goToStep(step + 1)
                        }
                    } else if dx > 45 || predicted > 110 {
                        // 向右滑：返回上一步（支持从日历页、新增分类等任意步骤顺滑回退）
                        if step > 0 {
                            goToStep(step - 1)
                        }
                    }
                }
        )
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                pulse = true
            }
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                swipeOffset = -30
            }
        }
    }

    private var primaryButtonTitle: String {
        switch step {
        case 0, 1, 2: return "下一步"
        case 3: return "去看看饮食日历"
        default: return "开始使用 Cooky"
        }
    }

    private func handlePrimaryButton() {
        if step < totalSteps - 1 {
            goToStep(step + 1)
        } else {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            cleanupHomeEditState()
            onFinish()
        }
    }

    private func goToStep(_ target: Int) {
        let clamped = max(0, min(totalSteps - 1, target))
        guard clamped != step else { return }
        UIImpactFeedbackGenerator(style: clamped > step ? .medium : .light).impactOccurred()

        settleScrollTask?.cancel()
        settleScrollTask = nil

        // 同步底层页面（首页/日历）与编辑态/滚动位置，保证前进与往回滑完全一致
        if clamped == 4 {
            isSettlingAddCardScroll = false
            cleanupHomeEditState()
            onSwitchTab(1)
        } else {
            if step == 4 {
                onSwitchTab(0)
            }
            if clamped == 2 {
                isSettlingAddCardScroll = true
                RecipeDataManager.shared.enterEditMode()
                settleScrollTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    guard !Task.isCancelled else { return }
                    OnboardingAnchorStore.shared.scrollCommand = "add_category_empty_card"
                    // 等待 0.38s 滚屏完全静止后一次性淡入聚光灯与说明卡，零中途跳动
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.22)) {
                        isSettlingAddCardScroll = false
                    }
                }
            } else {
                isSettlingAddCardScroll = false
                cleanupHomeEditState()
            }
        }

        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            step = clamped
        }
    }

    private func cleanupHomeEditState() {
        if RecipeDataManager.shared.isEditing {
            RecipeDataManager.shared.exitEditMode()
        }
        OnboardingAnchorStore.shared.scrollCommand = "category_top_header"
    }

    private func localRect(from globalRect: CGRect, origin: CGPoint) -> CGRect {
        guard globalRect.width > 0, globalRect.height > 0 else { return .zero }
        return CGRect(
            x: globalRect.minX - origin.x,
            y: globalRect.minY - origin.y,
            width: globalRect.width,
            height: globalRect.height
        )
    }

    private func currentCutoutRect(
        plusLocal: CGRect, hasPlus: Bool,
        cardLocal: CGRect, hasCard: Bool,
        addCardLocal: CGRect, hasAddCard: Bool
    ) -> CGRect? {
        switch step {
        case 0:
            return hasPlus ? plusLocal.insetBy(dx: -8, dy: -8) : nil
        case 1:
            return hasCard ? cardLocal.insetBy(dx: -5, dy: -5) : nil
        case 2:
            return hasAddCard ? addCardLocal.insetBy(dx: -5, dy: -5) : nil
        default:
            return nil
        }
    }

    private func tooltipCard(badge: String, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(badge)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(Color(red: 0.98, green: 0.85, blue: 0.52))
            Text(title)
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(.white)
            Text(subtitle)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundColor(.white.opacity(0.86))
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.10, green: 0.10, blue: 0.11).opacity(0.88))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                )
        )
        .shadow(color: Color.black.opacity(0.32), radius: 18, y: 8)
    }
}

/// 单通道 eoFill 聚光灯挖孔形状（支持零卡顿平滑过渡，完全覆盖状态栏）
private struct SpotlightBackdropShape: Shape {
    var cutoutRect: CGRect?
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        if let cutout = cutoutRect, cutout.width > 0, cutout.height > 0 {
            let clampedRadius = min(cornerRadius, min(cutout.width, cutout.height) / 2)
            path.addRoundedRect(in: cutout, cornerSize: CGSize(width: clampedRadius, height: clampedRadius))
        }
        return path
    }
}
