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
    
    // Profile sheet state
    @State private var showProfile: Bool = false
    @State private var showCalendarCoachFinal: Bool = false
    @State private var isWaitingForCalendarCoachSwipe: Bool = false
    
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
                        selectedDishFrame = frame
                        selectedDish = dish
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
            
            // Layer 3: 3D Flip & Pull-Down Book-Close Modal (Video 2 Exact Interaction)
            if let dish = selectedDish {
                DishDetailModalView(
                    dish: dish,
                    sourceFrame: selectedDishFrame,
                    onLogCooked: { loggedDish in
                        logTodayCooked(dish: loggedDish)
                    },
                    onDishUpdated: { updatedDish in
                        selectedDish = updatedDish
                    },
                    onDismiss: {
                        selectedDish = nil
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
            
            // Layer 6: Final Onboarding Confirmation on Calendar Page (用户滑到饮食日历后的最终「知道了」收尾页)
            if showCalendarCoachFinal {
                ZStack {
                    Color.black.opacity(0.46)
                        .ignoresSafeArea()
                    
                    VStack(spacing: 0) {
                        Spacer()
                        
                        VStack(spacing: 20) {
                            ZStack {
                                Circle()
                                    .fill(Color.white.opacity(0.18))
                                    .frame(width: 72, height: 72)
                                Image(systemName: "calendar.badge.checkmark")
                                    .font(.system(size: 30, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            
                            VStack(spacing: 8) {
                                Text("欢迎来到饮食日历")
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.32), radius: 8, y: 2)
                                
                                Text("在这里记录每日下厨、规划整月三餐，随时可滑回首页私厨")
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundColor(.white.opacity(0.90))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 34)
                                    .shadow(color: Color.black.opacity(0.28), radius: 6, y: 1)
                            }
                        }
                        
                        Spacer()
                        
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            UserDefaults.standard.set(true, forKey: "cooky_has_seen_first_run_coach_v1")
                            withAnimation(.easeOut(duration: 0.25)) {
                                showCalendarCoachFinal = false
                            }
                        }) {
                            Text("知道了")
                                .font(.system(size: 16.5, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 176, height: 50)
                                .background(Color.black, in: Capsule())
                                .shadow(color: Color.black.opacity(0.28), radius: 14, y: 6)
                        }
                        .buttonStyle(SpringyBadgeButtonStyle())
                        .padding(.bottom, 50)
                    }
                }
                .transition(.opacity)
                .zIndex(1300)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyCoachEnteredSwipeStage"))) { _ in
            isWaitingForCalendarCoachSwipe = true
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyCoachCancelled"))) { _ in
            isWaitingForCalendarCoachSwipe = false
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyShowCalendarCoachFinal"))) { _ in
            guard !showCalendarCoachFinal else { return }
            isWaitingForCalendarCoachSwipe = false
            withAnimation(.easeOut(duration: 0.30)) {
                showCalendarCoachFinal = true
            }
        }
        .onChange(of: primaryTab) { _, newTab in
            // 兜底监听：若系统 TabView 原生翻页手势直接接管并切到了日历页，同样立即收起首页引导并弹出最终「知道了」提示
            if newTab == 1 && isWaitingForCalendarCoachSwipe {
                isWaitingForCalendarCoachSwipe = false
                NotificationCenter.default.post(name: Notification.Name("CookyCoachDismissHomeOverlay"), object: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                    if !showCalendarCoachFinal {
                        withAnimation(.easeOut(duration: 0.28)) {
                            showCalendarCoachFinal = true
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
        .onChange(of: cookingRecords) { _, updated in
            CookingRecord.save(updated)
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
            // Expand 米饭精选 -> open 广式腊味煲仔饭 floating card -> expand fullscreen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let rice = dataManager.categories.first(where: { $0.id == "rice" }) {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
                        selectedCategory = rice
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                if let dish = allDishes.first(where: { $0.id == "preset_03" }) ?? allDishes.first {
                    selectedDishFrame = .zero
                    selectedDish = dish
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
                NotificationCenter.default.post(name: Notification.Name("CookyPromoExpandFullscreen"), object: nil)
            }

        case "plan":
            // Slide to Meal Plan Calendar -> open smart MonthMealPlannerSheet -> trigger smart generate!
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.84)) {
                    primaryTab = 1
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                NotificationCenter.default.post(name: Notification.Name("CookyPromoOpenPlanner"), object: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.8) {
                NotificationCenter.default.post(name: Notification.Name("CookyPromoGeneratePlan"), object: nil)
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
