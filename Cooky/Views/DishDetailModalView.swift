import SwiftUI
import PhotosUI
import AudioToolbox
import Combine

public struct CalendarPhotoCardPayload: Equatable {
    public let id: String
    public let fileName: String
    public let title: String
    public let note: String
    public let dateLabel: String

    public init(id: String, fileName: String, title: String, note: String, dateLabel: String) {
        self.id = id
        self.fileName = fileName
        self.title = title
        self.note = note
        self.dateLabel = dateLabel
    }
}

public enum CalendarDeckCardItem: Identifiable, Equatable {
    case dish(Dish)
    case photo(CalendarPhotoCardPayload)

    public var id: String {
        switch self {
        case .dish(let d): return "dish_\(d.id)"
        case .photo(let p): return "photo_\(p.id)"
        }
    }
}

public struct OriginalRecipeLinkButton: View {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static func platformInfo(for url: URL) -> (name: String, icon: String, tint: Color) {
        let host = (url.host ?? "").lowercased()
        if host.contains("xiaohongshu.com") || host.contains("xhslink.com") || host.contains("xhslink.cn") {
            return ("小红书", "book.pages.fill", Color(red: 0.96, green: 0.22, blue: 0.32))
        } else if host.contains("douyin.com") || host.contains("iesdouyin.com") {
            return ("抖音", "play.rectangle.fill", Color(red: 0.14, green: 0.15, blue: 0.19))
        } else if host.contains("bilibili.com") || host.contains("b23.tv") || host.contains("bili2233.cn") {
            return ("B站", "tv.fill", Color(red: 0.95, green: 0.44, blue: 0.59))
        } else if host.contains("xiachufang.com") {
            return ("下厨房", "flame.fill", Color(red: 0.89, green: 0.35, blue: 0.21))
        } else if host.contains("douguo.com") {
            return ("豆果", "fork.knife", Color(red: 0.94, green: 0.58, blue: 0.14))
        } else if host.contains("youtube.com") || host.contains("youtu.be") {
            return ("YouTube", "play.fill", Color(red: 0.90, green: 0.16, blue: 0.16))
        }
        return ("原链接", "link", Color(red: 0.28, green: 0.26, blue: 0.23))
    }

    /// 提取小红书永久 24 位 noteId（兼容 explore / discovery/item / item 路径）
    public static func extractXiaohongshuNoteId(from urlString: String) -> String? {
        let lower = urlString.lowercased()
        guard lower.contains("xiaohongshu.com") else { return nil }
        let pattern = #"(?:/explore/|/discovery/item/|/item/)([0-9a-fA-F]{24})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: urlString, range: NSRange(urlString.startIndex..., in: urlString)),
              let range = Range(match.range(at: 1), in: urlString) else {
            return nil
        }
        return String(urlString[range])
    }

    /// 提取抖音永久视频 ID
    public static func extractDouyinAwemeId(from urlString: String) -> String? {
        let lower = urlString.lowercased()
        guard lower.contains("douyin.com") || lower.contains("iesdouyin.com") else { return nil }
        let pattern = #"(?:/video/|/note/|modal_id=)(\d{15,22})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: urlString, range: NSRange(urlString.startIndex..., in: urlString)),
              let range = Range(match.range(at: 1), in: urlString) else {
            return nil
        }
        return String(urlString[range])
    }

    /// 提取 B 站 BV 号
    public static func extractBilibiliBvid(from urlString: String) -> String? {
        let lower = urlString.lowercased()
        guard lower.contains("bilibili.com") else { return nil }
        let pattern = #"(BV[0-9A-Za-z]{10})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: urlString, range: NSRange(urlString.startIndex..., in: urlString)),
              let range = Range(match.range(at: 1), in: urlString) else {
            return nil
        }
        return String(urlString[range])
    }

    /// 将带时效签名（如 xsec_token）的链接规整为永久可识别链接
    public static func canonicalPermanentURLString(from rawURLString: String) -> String {
        let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if let noteId = extractXiaohongshuNoteId(from: trimmed) {
            return "https://www.xiaohongshu.com/explore/\(noteId)"
        }
        if let awemeId = extractDouyinAwemeId(from: trimmed) {
            return "https://www.douyin.com/video/\(awemeId)"
        }
        if let bvid = extractBilibiliBvid(from: trimmed) {
            return "https://www.bilibili.com/video/\(bvid)"
        }
        return trimmed
    }

    /// 优先通过原 App 原生深链打开（小红书 xhsdiscover://item/<noteId> 永不过期），未安装时降级为网页打开
    public static func openSmart(_ url: URL) {
        let raw = url.absoluteString
        let deepLink: URL? = {
            if let noteId = extractXiaohongshuNoteId(from: raw) {
                return URL(string: "xhsdiscover://item/\(noteId)")
            }
            if let awemeId = extractDouyinAwemeId(from: raw) {
                return URL(string: "snssdk1128://aweme/detail/\(awemeId)")
            }
            if let bvid = extractBilibiliBvid(from: raw) {
                return URL(string: "bilibili://video/\(bvid)")
            }
            return nil
        }()
        let fallbackURL = URL(string: canonicalPermanentURLString(from: raw)) ?? url

        if let deepLink, UIApplication.shared.canOpenURL(deepLink) {
            UIApplication.shared.open(deepLink, options: [:]) { success in
                if !success {
                    UIApplication.shared.open(fallbackURL, options: [:], completionHandler: nil)
                }
            }
        } else {
            UIApplication.shared.open(fallbackURL, options: [:], completionHandler: nil)
        }
    }

    public var body: some View {
        let info = Self.platformInfo(for: url)
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Self.openSmart(url)
        }) {
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(info.tint.opacity(0.13))
                        .frame(width: 20, height: 20)
                    Image(systemName: info.icon)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(info.tint)
                }

                Text("原始菜谱")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Color(red: 0.14, green: 0.14, blue: 0.14))

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(Color(red: 0.14, green: 0.14, blue: 0.14).opacity(0.55))
            }
            .padding(.leading, 5)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.980, green: 0.976, blue: 0.965),
                                Color(red: 0.949, green: 0.941, blue: 0.922)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                Capsule()
                    .stroke(Color.black.opacity(0.08), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.06), radius: 6, x: 0, y: 2)
            .fixedSize()
        }
        .buttonStyle(OriginalRecipeScaleButtonStyle())
    }
}

private struct OriginalRecipeScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.75), value: configuration.isPressed)
    }
}

public struct DishDetailModalView: View {
    private static var lastDishViewTimestamps: [String: Date] = [:]

    /// 同一菜谱 5 秒内防抖去重，避免卡片/全屏切换或重绘造成 dish_view 虚高
    private static func shouldTrackDishView(dishId: String) -> Bool {
        let now = Date()
        if let prev = lastDishViewTimestamps[dishId], now.timeIntervalSince(prev) < 5.0 {
            return false
        }
        lastDishViewTimestamps[dishId] = now
        return true
    }
    public let dish: Dish
    public let sourceFrame: CGRect
    public let deckItems: [CalendarDeckCardItem]
    public let initialDeckIndex: Int
    public let onLogCooked: ((Dish) -> Void)?
    public let onDishUpdated: ((Dish) -> Void)?
    @ObservedObject private var liveDataManager = RecipeDataManager.shared
    public let onDismiss: () -> Void
    
    // Deck swipe state (日历多卡模式：复用同一 3D 翻转与展开逻辑，仅叠加 1:1 跟手左右带出切换)
    @State private var currentDeckIndex: Int
    @State private var deckSwipeOffsetX: CGFloat = 0.0
    @State private var isHorizontalDeckSwipe: Bool = false
    @State private var isSettlingDeckSwipe: Bool = false
    @State private var deckPageStride: CGFloat = UIScreen.main.bounds.width - 14
    
    // Continuous animation progress states:
    // flipProgress: 0.0 = Original DishCard in grid, 1.0 = Floating Preview Card (3D 180° flip)
    @State private var flipProgress: CGFloat = 0.0
    // fullscreenProgress: 0.0 = Floating Preview Card, 1.0 = Fullscreen Recipe View
    @State private var fullscreenProgress: CGFloat = 0.0
    
    private enum FullscreenDragAxis {
        case undecided
        case rightSwipe
        case topPullDown
        case normalScroll
    }
    
    // Unified vertical scroll + interactive drag states (zero UIScrollView gesture conflict)
    @State private var scrollOffset: CGFloat = 0.0
    @State private var maxScrollOffset: CGFloat = 680.0
    @State private var isScrollAtTop: Bool = true
    @State private var scrollSettledAtTop: Bool = true
    @State private var topSettleTask: Task<Void, Never>? = nil
    @State private var fullscreenDragAxis: FullscreenDragAxis = .undecided
    @State private var dragStartContentOffsetY: CGFloat? = nil
    @State private var scrollViewBox = RecipeScrollViewBox()
    @State private var isDragging: Bool = false
    @State private var dragStartScrollOffset: CGFloat = 0.0
    @State private var dragStartFullscreen: CGFloat = 0.0
    
    @State private var interactiveFlipDrag: CGFloat = 0.0      // 0.0 .. 0.48 while pulling down to close book
    @State private var interactiveFullscreenDrag: CGFloat = 0.0 // delta applied to fullscreenProgress
    @State private var dragTranslation: CGSize = .zero
    @State private var isClosing: Bool = false
    @State private var softDismissProgress: CGFloat = 0.0
    @State private var hasFlipSettled: Bool = false
    @State private var hasTriggeredHaptic: Bool = false
    @State private var hasLoggedToday: Bool = false
    @State private var isEnlargingStep: Bool = false
    
    public init(
        dish: Dish,
        sourceFrame: CGRect = .zero,
        deckItems: [CalendarDeckCardItem] = [],
        initialDeckIndex: Int = 0,
        onLogCooked: ((Dish) -> Void)? = nil,
        onDishUpdated: ((Dish) -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.dish = dish
        self.sourceFrame = sourceFrame
        self.deckItems = deckItems
        let safeIdx = deckItems.isEmpty ? 0 : min(max(0, initialDeckIndex), deckItems.count - 1)
        self.initialDeckIndex = safeIdx
        self._currentDeckIndex = State(initialValue: safeIdx)
        self.onLogCooked = onLogCooked
        self.onDishUpdated = onDishUpdated
        self.onDismiss = onDismiss
    }

    private var isDeckMode: Bool { !deckItems.isEmpty }
    private var hasMultipleDeckItems: Bool { deckItems.count > 1 }

    private var activeDish: Dish {
        let base: Dish
        if isDeckMode, currentDeckIndex < deckItems.count, case .dish(let d) = deckItems[currentDeckIndex] {
            base = d
        } else {
            base = dish
        }
        // 实时从 RecipeDataManager 读取最新菜谱，确保改名/编辑后在卡片、全屏与日历多卡中即时生效
        for cat in liveDataManager.categories {
            if let fresh = cat.dishes.first(where: { $0.id == base.id }) {
                return fresh
            }
        }
        return base
    }

    private var activePhotoCard: CalendarPhotoCardPayload? {
        if isDeckMode, currentDeckIndex < deckItems.count, case .photo(let p) = deckItems[currentDeckIndex] {
            return p
        }
        return nil
    }
    
    private var effectiveFlipProgress: CGFloat {
        max(0.0, min(1.0, flipProgress - interactiveFlipDrag))
    }
    
    private var effectiveFullscreenProgress: CGFloat {
        max(0.0, min(1.0, fullscreenProgress + interactiveFullscreenDrag))
    }
    
    public var body: some View {
        GeometryReader { screenGeo in
            let screenSize = screenGeo.size
            let safeTop = screenGeo.safeAreaInsets.top
            let safeBottom = screenGeo.safeAreaInsets.bottom
            
            // Fallback source frame if not provided (e.g. from Calendar)
            let resolvedSourceFrame: CGRect = (sourceFrame.width > 10 && sourceFrame.height > 10)
                ? sourceFrame
                : CGRect(
                    x: (screenSize.width - 170) / 2.0,
                    y: (screenSize.height - 222) / 2.0,
                    width: 170,
                    height: 222
                )
            
            ZStack {
                // Dimmed backdrop that fades with flipProgress and fullscreenProgress
                Color.black
                    .opacity(Double(effectiveFlipProgress) * (0.30 + Double(effectiveFullscreenProgress) * 0.18) * Double(1.0 - softDismissProgress))
                    .ignoresSafeArea()
                    .onTapGesture {
                        triggerBookClose()
                    }
                
                // 左右滑动时实时带出的邻卡（左滑从右侧带出下一张，右滑从左侧带出上一张，1:1 物理跟手）
                if hasMultipleDeckItems && effectiveFullscreenProgress < 0.05 && abs(deckSwipeOffsetX) > 1 {
                    let stride = max(320, screenSize.width - 14)
                    let neighborIndex: Int? = deckSwipeOffsetX < 0
                        ? (currentDeckIndex + 1 < deckItems.count ? currentDeckIndex + 1 : nil)
                        : (currentDeckIndex - 1 >= 0 ? currentDeckIndex - 1 : nil)
                    if let nIdx = neighborIndex {
                        let neighborItem = deckItems[nIdx]
                        let neighborDish: Dish = {
                            if case .dish(let d) = neighborItem { return d }
                            return dish
                        }()
                        let neighborPhoto: CalendarPhotoCardPayload? = {
                            if case .photo(let p) = neighborItem { return p }
                            return nil
                        }()
                        let progress = min(1.0, abs(deckSwipeOffsetX) / stride)
                        let neighborOffsetX = (deckSwipeOffsetX < 0 ? stride : -stride) + deckSwipeOffsetX

                        TwoSidedFlippingRecipeContainer(
                            dish: neighborDish,
                            photoCard: neighborPhoto,
                            flipProgress: 1.0,
                            fullscreenProgress: 0.0,
                            isFullscreenSettled: false,
                            hasFlipSettled: false,
                            dragTranslation: CGSize(width: neighborOffsetX, height: 0),
                            sourceFrame: resolvedSourceFrame,
                            screenSize: screenSize,
                            safeTop: safeTop,
                            safeBottom: safeBottom,
                            scrollViewBox: RecipeScrollViewBox(),
                            hasLoggedToday: .constant(false),
                            scrollOffset: .constant(0),
                            maxScrollOffset: .constant(680),
                            isScrollAtTop: .constant(true),
                            isEnlargingStep: .constant(false),
                            onLogCooked: nil,
                            onDishUpdated: nil,
                            onTapClose: {},
                            onExpandFullscreen: {}
                        )
                        .id("neighbor_\(neighborItem.id)")
                        .scaleEffect(0.95 + 0.05 * progress)
                        .opacity(Double(0.86 + 0.14 * progress))
                        .allowsHitTesting(false)
                    }
                }

                // Frame-accurate Two-Sided 3D Book Flip + Fullscreen Expansion View
                TwoSidedFlippingRecipeContainer(
                    dish: activeDish,
                    photoCard: activePhotoCard,
                    flipProgress: effectiveFlipProgress,
                    fullscreenProgress: effectiveFullscreenProgress,
                    isFullscreenSettled: fullscreenProgress >= 0.98,
                    hasFlipSettled: hasFlipSettled,
                    dragTranslation: CGSize(
                        width: dragTranslation.width + deckSwipeOffsetX,
                        height: dragTranslation.height
                    ),
                    sourceFrame: resolvedSourceFrame,
                    screenSize: screenSize,
                    safeTop: safeTop,
                    safeBottom: safeBottom,
                    scrollViewBox: scrollViewBox,
                    hasLoggedToday: $hasLoggedToday,
                    scrollOffset: $scrollOffset,
                    maxScrollOffset: $maxScrollOffset,
                    isScrollAtTop: $isScrollAtTop,
                    isEnlargingStep: $isEnlargingStep,
                    onLogCooked: onLogCooked,
                    onDishUpdated: onDishUpdated,
                    onTapClose: {
                        triggerBookClose()
                    },
                    onExpandFullscreen: {
                        guard activePhotoCard == nil else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.90)) {
                            fullscreenProgress = 1.0
                            interactiveFullscreenDrag = 0.0
                        }
                    }
                )
                .id(isDeckMode ? deckItems[currentDeckIndex].id : dish.id)
                .scaleEffect((1.0 - softDismissProgress * 0.12) * (1.0 - 0.04 * min(1.0, abs(deckSwipeOffsetX) / max(320, screenSize.width - 14))))
                .offset(y: softDismissProgress * 110)
                .opacity(Double(1.0 - softDismissProgress))
                .contentShape(Rectangle())
                .gesture(unifiedCardDragGesture, including: fullscreenProgress < 0.98 ? .all : .none)
                .simultaneousGesture(fullscreenCloseGesture, including: fullscreenProgress >= 0.98 ? .all : .none)
                .onAppear {
                    deckPageStride = max(320, screenSize.width - 14)
                }
                .onChange(of: isScrollAtTop) { wasAtTop, atTop in
                    topSettleTask?.cancel()
                    if !atTop {
                        scrollSettledAtTop = false
                    } else {
                        // 从下方滚回最顶部时给一次极轻的触觉反馈，配合原生 ScrollView 顶部弹性回弹提示“已滑到顶”
                        if !wasAtTop && fullscreenProgress >= 0.95 && !isClosing {
                            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.65)
                        }
                        // 等待顶部回弹稳定后再解锁下一次下滑收起，确保向上滚动回顶绝不误触收起
                        topSettleTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 120_000_000)
                            guard !Task.isCancelled, isScrollAtTop else { return }
                            scrollSettledAtTop = true
                        }
                    }
                }

                // 日历多张卡片时底部极简页码圆点（仅悬浮态显示，随翻转与全屏自动淡隐）
                if hasMultipleDeckItems && effectiveFullscreenProgress < 0.15 {
                    VStack {
                        Spacer()
                        HStack(spacing: 7) {
                            HStack(spacing: 5) {
                                ForEach(0..<deckItems.count, id: \.self) { dotIdx in
                                    Capsule()
                                        .fill(dotIdx == currentDeckIndex ? Color.white : Color.white.opacity(0.42))
                                        .frame(width: dotIdx == currentDeckIndex ? 16 : 6, height: 6)
                                        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: currentDeckIndex)
                                }
                            }
                            Text("\(currentDeckIndex + 1)/\(deckItems.count)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.white.opacity(0.95))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.42)))
                        .padding(.bottom, max(24, safeBottom + 14))
                    }
                    .opacity(Double(effectiveFlipProgress) * Double(max(0, 1.0 - effectiveFullscreenProgress * 6.0)) * Double(1.0 - softDismissProgress))
                    .allowsHitTesting(false)
                }
            }
            .frame(width: screenSize.width, height: screenSize.height)
        }
        .ignoresSafeArea()
        .onAppear {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if Self.shouldTrackDishView(dishId: dish.id) {
                AnalyticsManager.shared.track(eventName: "dish_view", properties: [
                    "dish_id": dish.id,
                    "dish_name": dish.name
                ])
            }
            // Phase A: 3D Flip Open from original card into Floating Preview Card
            withAnimation(.spring(response: 0.56, dampingFraction: 0.82)) {
                flipProgress = 1.0
            }
            // 翻转主体动画完成后再静默挂载首屏折叠线以下的辅料/调料/步骤，确保翻转全程锁死 120fps
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) {
                if !isClosing {
                    hasFlipSettled = true
                }
            }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyPromoExpandFullscreen"))) { _ in
            withAnimation(.spring(response: 1.05, dampingFraction: 0.90)) {
                fullscreenProgress = 1.0
                interactiveFullscreenDrag = 0.0
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyPromoCloseModal"))) { _ in
            triggerBookClose()
        }
        #endif
    }
    
    // MARK: - Unified Vertical Scroll + Fullscreen Expand + 3D Book-Close Gesture
    private var unifiedCardDragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                guard !isClosing && !isEnlargingStep else { return }
                if !isDragging {
                    isDragging = true
                    dragStartScrollOffset = scrollOffset
                    dragStartFullscreen = fullscreenProgress
                }
                
                let dy = value.translation.height
                let dx = value.translation.width

                // 0. 日历多卡悬浮态：1:1 跟手左右滑并同步带出邻卡，右滑绝不触发收起（仅下滑收起）
                if isDeckMode && dragStartFullscreen < 0.5 && !isSettlingDeckSwipe {
                    if !isHorizontalDeckSwipe && abs(dx) > 8 && abs(dx) > abs(dy) * 0.90 {
                        isHorizontalDeckSwipe = true
                    }
                    if isHorizontalDeckSwipe {
                        interactiveFlipDrag = 0.0
                        interactiveFullscreenDrag = 0.0
                        dragTranslation = .zero
                        let canSwipeLeft = currentDeckIndex < deckItems.count - 1
                        let canSwipeRight = currentDeckIndex > 0
                        if (dx < 0 && canSwipeLeft) || (dx > 0 && canSwipeRight) {
                            deckSwipeOffsetX = dx
                        } else {
                            // 边界柔和阻尼
                            deckSwipeOffsetX = dx * 0.24
                        }
                        return
                    }
                }
                
                // 1. Right swipe gesture (仅首页单卡模式生效；日历卡片模式仅下滑收起):
                //    - 手指不离开屏幕：1:1 跟手控制 3D 翻转收起进度
                //    - 划一下离开屏幕：在 onEnded 中立刻续接完成整套 3D 收起动画
                if !isDeckMode && dx > 10 && dx > abs(dy) * 0.85 {
                    let swipeRightAmount = dx - 10
                    interactiveFlipDrag = min(0.88, swipeRightAmount / 235.0)
                    dragTranslation = CGSize(width: swipeRightAmount * 0.12, height: 0)
                    interactiveFullscreenDrag = -min(1.0, swipeRightAmount / 150.0)
                    scrollOffset = dragStartScrollOffset
                    return
                }
                
                if dragStartFullscreen < 0.5 {
                    // Started in Floating Preview Card mode
                    if dy < 0 && activePhotoCard == nil {
                        // Swiping UP -> smoothly expand floating card to Fullscreen (pure GPU progress, zero extra state churn)
                        interactiveFlipDrag = 0.0
                        dragTranslation = .zero
                        let expandPull = -dy
                        interactiveFullscreenDrag = min(1.0, expandPull / 190.0)
                    } else if dy > 10 && dy > abs(dx) * 0.85 {
                        // 悬浮态下拉：手指不离屏则 1:1 跟手 3D 翻转，松手快划则在 onEnded 完整收起
                        let pullDownAmount = dy - 10
                        interactiveFullscreenDrag = 0.0
                        interactiveFlipDrag = min(0.88, pullDownAmount / 235.0)
                        dragTranslation = CGSize(width: 0, height: pullDownAmount * 0.14)
                        scrollOffset = 0
                    } else {
                        interactiveFullscreenDrag = 0.0
                        interactiveFlipDrag = 0.0
                        dragTranslation = .zero
                        scrollOffset = 0
                    }
                } else {
                    // Started in Fullscreen mode
                    let proposedScroll = dragStartScrollOffset - dy
                    
                    if proposedScroll > 0 {
                        // Content is NOT at the top yet -> scroll the recipe content, strictly clamped at maxScrollOffset (no overscroll past bottom button!)
                        interactiveFullscreenDrag = 0.0
                        interactiveFlipDrag = 0.0
                        dragTranslation = .zero
                        let newOffset = min(maxScrollOffset, proposedScroll)
                        if abs(newOffset - scrollOffset) > 0.5 {
                            scrollOffset = newOffset
                        }
                    } else {
                        // Content HAS reached the very top (scrollOffset == 0) and user is pulling down!
                        scrollOffset = 0
                        let overshootDown = -proposedScroll // >= 0
                        
                        // 仅当本次手势一开始就在顶部（dragStartScrollOffset <= 1）时，再次下拉才触发跟手收起
                        if dragStartScrollOffset <= 1.0 && overshootDown > 0 && dy > abs(dx) * 0.8 {
                            let shrinkProgress = min(1.0, overshootDown / 130.0)
                            interactiveFullscreenDrag = -shrinkProgress
                            let flipPull = max(0, overshootDown - 100.0)
                            interactiveFlipDrag = min(0.85, flipPull / 220.0)
                            dragTranslation = CGSize(width: 0, height: overshootDown * 0.12)
                        } else {
                            interactiveFullscreenDrag = 0.0
                            interactiveFlipDrag = 0.0
                            dragTranslation = .zero
                        }
                    }
                }
            }
            .onEnded { value in
                guard !isClosing && !isEnlargingStep else { return }
                isDragging = false
                hasTriggeredHaptic = false
                
                let dy = value.translation.height
                let dx = value.translation.width
                let predictedY = value.predictedEndTranslation.height
                let predictedX = value.predictedEndTranslation.width

                // 0. 日历多卡悬浮态：松手后平滑跟进到整屏位移，落地瞬间无闪烁原子切卡
                if isHorizontalDeckSwipe {
                    isHorizontalDeckSwipe = false
                    let stride = deckPageStride
                    if (dx < -55 || predictedX < -130) && currentDeckIndex < deckItems.count - 1 {
                        isSettlingDeckSwipe = true
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            deckSwipeOffsetX = -stride
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.27) {
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                scrollViewBox.scrollView = nil
                                isScrollAtTop = true
                                scrollSettledAtTop = true
                                scrollOffset = 0
                                fullscreenDragAxis = .undecided
                                currentDeckIndex = min(deckItems.count - 1, currentDeckIndex + 1)
                                deckSwipeOffsetX = 0
                                isSettlingDeckSwipe = false
                            }
                        }
                    } else if (dx > 55 || predictedX > 130) && currentDeckIndex > 0 {
                        isSettlingDeckSwipe = true
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            deckSwipeOffsetX = stride
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.27) {
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                scrollViewBox.scrollView = nil
                                isScrollAtTop = true
                                scrollSettledAtTop = true
                                scrollOffset = 0
                                fullscreenDragAxis = .undecided
                                currentDeckIndex = max(0, currentDeckIndex - 1)
                                deckSwipeOffsetX = 0
                                isSettlingDeckSwipe = false
                            }
                        }
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                            deckSwipeOffsetX = 0
                        }
                    }
                    return
                }
                
                // 1. Right swipe to close (仅首页单卡模式生效；日历卡片模式仅下滑收起):
                if !isDeckMode && (dx > 52 || predictedX > 95) && dx > abs(dy) * 0.65 {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    triggerBookClose()
                    return
                }
                
                // 右滑未达到关闭阈值：弹簧自然回弹到打开状态
                if !isDeckMode && dx > 10 && dx > abs(dy) * 0.72 {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        interactiveFullscreenDrag = 0.0
                        interactiveFlipDrag = 0.0
                        dragTranslation = .zero
                        scrollOffset = dragStartScrollOffset
                    }
                    return
                }
                
                if dragStartFullscreen < 0.5 {
                    if activePhotoCard == nil && (dy < -32 || predictedY < -85) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        isScrollAtTop = true
                        scrollSettledAtTop = true
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.90)) {
                            fullscreenProgress = 1.0
                            interactiveFullscreenDrag = 0.0
                            interactiveFlipDrag = 0.0
                            dragTranslation = .zero
                        }
                    } else if (dy > 55 || predictedY > 95) && dy > abs(dx) * 0.75 {
                        // 悬浮态下拉轻划一下或慢拖过阈值：直接完成完整 3D 收起动画
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        triggerBookClose()
                    } else {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                            interactiveFullscreenDrag = 0.0
                            interactiveFlipDrag = 0.0
                            dragTranslation = .zero
                            scrollOffset = 0
                        }
                    }
                } else {
                    let proposedScroll = dragStartScrollOffset - dy
                    let overshootDown = -proposedScroll
                    let velocityY = predictedY - dy
                    
                    if overshootDown > 0 && dragStartScrollOffset <= 1.0 {
                        let isDownwardsDominant = (dy > abs(dx) * 1.1)
                        if isDownwardsDominant && (overshootDown > 58 || predictedY > 95) {
                            // 全屏顶部首次下滑：先顺滑收回到悬浮原卡片位置，再次下滑才 3D 翻转关闭
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            collapseToFloatingCard()
                        } else {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                                interactiveFullscreenDrag = 0.0
                                interactiveFlipDrag = 0.0
                                dragTranslation = .zero
                                scrollOffset = 0
                            }
                        }
                    } else {
                        // Strict clamp to [0, maxScrollOffset] so it stops right at the bottom check-in tab!
                        let projectedScroll = proposedScroll - velocityY * 0.45
                        let clampedScroll = max(0.0, min(maxScrollOffset, projectedScroll))
                        
                        withAnimation(.interpolatingSpring(stiffness: 280, damping: 30)) {
                            scrollOffset = clampedScroll
                            interactiveFullscreenDrag = 0.0
                            interactiveFlipDrag = 0.0
                            dragTranslation = .zero
                        }
                    }
                }
            }
    }
    
    // MARK: - Fullscreen Close Gesture
    // 规则：
    // 1. ScrollView 禁用顶部回弹（bounces = false），从下方快速滑到顶部时稳稳停在顶部，绝不误收；
    // 2. 当页面已停在顶部后，再次发起向下滑（或任意位置向右滑），1:1 跟手纯 GPU 缩回悬浮卡片。
    private var fullscreenCloseGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                guard !isClosing && !isEnlargingStep else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                
                // 单次手势只判定一次方向并锁定：未在顶部开始的下滑永远属于 normalScroll，滑到顶后再次下滑才收成卡片
                if fullscreenDragAxis == .undecided {
                    guard hypot(dx, dy) >= 8 else { return }
                    let atTopNow: Bool
                    if let sv = scrollViewBox.scrollView, sv.window != nil {
                        let topOffset = sv.contentOffset.y + sv.adjustedContentInset.top
                        atTopNow = (topOffset <= 2.0) && !sv.isDecelerating
                    } else {
                        // 必须以真实活体 UIScrollView 偏移为准，未绑定前绝不误判为在顶部
                        atTopNow = false
                    }
                    
                    if dx > 10 && dx > abs(dy) * 1.25 {
                        fullscreenDragAxis = .rightSwipe
                        if let sv = scrollViewBox.scrollView {
                            sv.panGestureRecognizer.isEnabled = false
                            sv.panGestureRecognizer.isEnabled = true
                        }
                    } else if atTopNow && scrollSettledAtTop && dy > 8 && dy > abs(dx) * 1.15 {
                        fullscreenDragAxis = .topPullDown
                        if let sv = scrollViewBox.scrollView {
                            sv.panGestureRecognizer.isEnabled = false
                            sv.panGestureRecognizer.isEnabled = true
                        }
                    } else {
                        fullscreenDragAxis = .normalScroll
                    }
                }
                
                switch fullscreenDragAxis {
                case .undecided, .normalScroll:
                    return
                case .rightSwipe:
                    // 仅跟手缩回悬浮卡片（纯 GPU 缩放，零 3D 旋转、零卡顿）
                    let pull = max(0, dx - 10)
                    interactiveFullscreenDrag = -min(1.0, pull / 190.0)
                    interactiveFlipDrag = 0.0
                    dragTranslation = .zero
                case .topPullDown:
                    // 顶部再次下滑：跟手纯 GPU 缩回悬浮卡片
                    let pull = max(0, dy - 8)
                    interactiveFullscreenDrag = -min(1.0, pull / 200.0)
                    interactiveFlipDrag = 0.0
                    dragTranslation = .zero
                }
            }
            .onEnded { value in
                let axis = fullscreenDragAxis
                fullscreenDragAxis = .undecided
                dragStartContentOffsetY = nil
                guard !isClosing && !isEnlargingStep else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let predictedX = value.predictedEndTranslation.width
                let predictedY = value.predictedEndTranslation.height

                switch axis {
                case .rightSwipe:
                    if dx > 52 || predictedX > 90 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        collapseToFloatingCard()
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                            interactiveFullscreenDrag = 0.0
                            interactiveFlipDrag = 0.0
                            dragTranslation = .zero
                        }
                    }
                case .topPullDown:
                    if dy > 52 || predictedY > 90 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        collapseToFloatingCard()
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                            interactiveFullscreenDrag = 0.0
                            interactiveFlipDrag = 0.0
                            dragTranslation = .zero
                        }
                    }
                case .undecided, .normalScroll:
                    if interactiveFullscreenDrag != 0 || interactiveFlipDrag != 0 || dragTranslation != .zero {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                            interactiveFullscreenDrag = 0.0
                            interactiveFlipDrag = 0.0
                            dragTranslation = .zero
                        }
                    }
                }
            }
    }

    /// 第一段收回：从全屏顺滑收回到悬浮原卡片位置（此时可左右滑切卡，再次下滑才 3D 翻转关闭）
    private func collapseToFloatingCard() {
        guard !isEnlargingStep else { return }
        if let sv = scrollViewBox.scrollView {
            let topY = -sv.adjustedContentInset.top
            if sv.contentOffset.y > topY + 1 {
                sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: topY), animated: false)
            }
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.90)) {
            fullscreenProgress = 0.0
            interactiveFullscreenDrag = 0.0
            interactiveFlipDrag = 0.0
            dragTranslation = .zero
            scrollOffset = 0
        }
    }

    // MARK: - Trigger 3D Book-Close Flip Back to Original Card
    private func triggerBookClose() {
        guard !isClosing else { return }
        isClosing = true

        let hasRealSourceCard = (sourceFrame.width > 10 && sourceFrame.height > 10)
        if hasRealSourceCard {
            withAnimation(.spring(response: 0.62, dampingFraction: 0.86)) {
                fullscreenProgress = 0.0
                interactiveFullscreenDrag = 0.0
                interactiveFlipDrag = 0.0
                dragTranslation = .zero
                scrollOffset = 0.0
                flipProgress = 0.0
            }
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.62) {
                onDismiss()
            }
        } else {
            // 从推送/深链打开（无原位卡片）：优雅下滑 + 轻缩放 + 渐隐收起，避免凭空消失
            withAnimation(.easeOut(duration: 0.28)) {
                softDismissProgress = 1.0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.29) {
                onDismiss()
            }
        }
    }
}

// MARK: - Animatable Two-Sided 3D Flip + Fullscreen Morph Container
private struct TwoSidedFlippingRecipeContainer: View, Animatable {
    let dish: Dish
    let photoCard: CalendarPhotoCardPayload?
    var flipProgress: CGFloat       // 0.0 = Grid Card (Front), 1.0 = Floating Card (Back)
    var fullscreenProgress: CGFloat // 0.0 = Floating Card, 1.0 = Fullscreen Sheet
    let isFullscreenSettled: Bool
    let hasFlipSettled: Bool
    let dragTranslation: CGSize
    let sourceFrame: CGRect
    let screenSize: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let scrollViewBox: RecipeScrollViewBox
    @Binding var hasLoggedToday: Bool
    @Binding var scrollOffset: CGFloat
    @Binding var maxScrollOffset: CGFloat
    @Binding var isScrollAtTop: Bool
    @Binding var isEnlargingStep: Bool
    let onLogCooked: ((Dish) -> Void)?
    let onDishUpdated: ((Dish) -> Void)?
    let onTapClose: () -> Void
    let onExpandFullscreen: () -> Void
    
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(flipProgress, fullscreenProgress) }
        set {
            flipProgress = newValue.first
            fullscreenProgress = newValue.second
        }
    }
    
    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
    
    private func computedFloatingHeight(floatingWidth: CGFloat) -> CGFloat {
        if photoCard != nil {
            return min(screenSize.height * 0.70, 560)
        }
        let tileWidth = max(56, (floatingWidth - 44 - 30) / 4.0)
        let tileRowHeight = tileWidth + 37.0
        let mainCount = dish.mainIngredientItems.count
        let auxCount = dish.auxiliaryIngredientItems.count
        let mainRows = mainCount > 0 ? min(2, (mainCount + 3) / 4) : 0
        let auxRows = auxCount > 0 ? min(2, (auxCount + 3) / 4) : 0
        
        var target: CGFloat = 296.0 // 盘子 + 标题副标题 + 4列指标区
        if mainRows > 0 {
            target += 32.0 + CGFloat(mainRows) * tileRowHeight + CGFloat(max(0, mainRows - 1)) * 12.0
        }
        if auxRows > 0 {
            target += (mainRows > 0 ? 59.0 : 32.0) + CGFloat(auxRows) * tileRowHeight + CGFloat(max(0, auxRows - 1)) * 12.0
        }
        target += 22.0 // 统一的底部留白，不因 1 行或 2 行而变大或变小
        return min(target, screenSize.height * 0.84)
    }
    
    var body: some View {
        let p = max(0.0, min(1.0, flipProgress))
        let f = max(0.0, min(1.0, fullscreenProgress))
        
        // Floating Preview Card target rect — iPhone 保持原尺寸不变；iPad 按 76% 宽、~80% 高大比例居中展示
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let floatingWidth: CGFloat = isPad
            ? min(640, screenSize.width * 0.76)
            : min(368, screenSize.width - 28)
        let floatingHeight: CGFloat = {
            if isPad {
                if photoCard != nil {
                    return min(screenSize.height * 0.76, floatingWidth * 1.25)
                }
                return min(screenSize.height * 0.80, max(floatingWidth * 1.40, computedFloatingHeight(floatingWidth: floatingWidth)))
            }
            return computedFloatingHeight(floatingWidth: floatingWidth)
        }()
        let floatingRect = CGRect(
            x: (screenSize.width - floatingWidth) / 2.0,
            y: (screenSize.height - floatingHeight) / 2.0 + (isPad ? 0 : 4),
            width: floatingWidth,
            height: floatingHeight
        )
        
        // Fullscreen target rect
        let fullscreenRect = CGRect(
            x: 0,
            y: 0,
            width: screenSize.width,
            height: screenSize.height
        )
        
        // Interpolate sourceFrame -> floatingRect (via p) -> fullscreenRect (via f)
        let stage1Width = lerp(sourceFrame.width, floatingRect.width, p)
        let stage1Height = lerp(sourceFrame.height, floatingRect.height, p)
        let stage1MidX = lerp(sourceFrame.midX, floatingRect.midX, p)
        let stage1MidY = lerp(sourceFrame.midY, floatingRect.midY, p)
        
        let currentWidth = lerp(stage1Width, fullscreenRect.width, f)
        let currentHeight = lerp(stage1Height, fullscreenRect.height, f)
        let currentMidX = lerp(stage1MidX, fullscreenRect.midX, f)
        let currentMidY = lerp(stage1MidY, fullscreenRect.midY, f)
        let isCircularSource = sourceFrame.width > 0 && sourceFrame.width <= 60
        let sourceCornerRadius: CGFloat = isCircularSource ? (sourceFrame.width / 2.0) : 18
        let currentCornerRadius = lerp(lerp(sourceCornerRadius, 28, p), 44, f)
        
        // 3D Rotation Math (避开精确 ±90° 奇异投影矩阵，防止任何子视图手势逆变换出现 NaN):
        let isShowingFrontFace = (p < 0.5)
        let rawYRotation: Double = isShowingFrontFace
            ? Double(-180.0 * p)
            : Double(180.0 * (1.0 - p))
        let yRotationDegrees: Double = abs(abs(rawYRotation) - 90.0) < 0.25
            ? (rawYRotation >= 0 ? 90.25 : -90.25)
            : rawYRotation
        
        let midFlipIntensity = sin(Double(p) * .pi) * Double(1.0 - f)
        let xTiltDegrees: Double = -6.0 * midFlipIntensity
        
        // 当完全展开全屏或过渡缩放中，控制阴影轻量渲染以保持 120fps 丝滑
        let shadowOpacity = 0.16 * Double(p) * max(0.0, 1.0 - Double(f))
        let shadowRadius: CGFloat = (f >= 0.08) ? 0 : 18
        
        // 关键性能优化（120fps ProMotion 真正零重排）：
        // 1. 正反两面常驻 ZStack，仅靠 opacity 在 p=0.5 切换，零视图重建尖峰；
        // 2. 背面食谱容器尺寸恒定为 fullscreenRect (width × height)，展开全屏 ↔ 收回悬浮卡全程
        //    不改内部 ScrollView / LazyVGrid / 封面图高度，仅用纯 GPU 均匀缩放 + 顶部圆角蒙版裁剪，
        //    彻底消除 UIScrollView 帧级重排与回弹抖动！
        let backLayoutWidth = fullscreenRect.width
        let backLayoutHeight: CGFloat = (photoCard != nil)
            ? (floatingRect.height / max(0.01, floatingRect.width / max(1.0, fullscreenRect.width)))
            : fullscreenRect.height
        let uniformScale = currentWidth / max(1.0, backLayoutWidth)
        let visibleMaskHeight = min(backLayoutHeight, currentHeight / max(0.01, uniformScale))
        let unscaledCornerRadius = currentCornerRadius / max(0.01, uniformScale)
        let maskCenterShiftY = (backLayoutHeight - visibleMaskHeight) * 0.5 * uniformScale
        let frontBaseWidth = max(1.0, sourceFrame.width)
        let frontBaseHeight = max(1.0, sourceFrame.height)
        let frontScaleX = currentWidth / frontBaseWidth
        let frontScaleY = currentHeight / frontBaseHeight
        
        ZStack {
            // Front Face: 与网格菜谱卡片像素级一致（封面图 + 底部渐变遮罩与标题元数据直接绑定在正面，翻转展开/收回全程无缝零延时）
            ZStack(alignment: .bottom) {
                DishImageView(photoCard?.fileName ?? dish.imageName)
                    .scaledToFill()
                    .frame(width: frontBaseWidth, height: frontBaseHeight)
                    .clipped()
                
                if !isCircularSource && photoCard == nil {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.35),
                            .init(color: Color.black.opacity(0.35), location: 0.65),
                            .init(color: Color.black.opacity(0.85), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: frontBaseWidth, height: frontBaseHeight)
                    
                    VStack(alignment: .leading, spacing: 5) {
                        Text(dish.name)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        
                        HStack(spacing: 6) {
                            HStack(spacing: 2.5) {
                                Image(systemName: "clock")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(dish.shortTime)
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text("·")
                                .font(.system(size: 10, weight: .bold))
                                .opacity(0.65)
                            Text("\(dish.caloriesNumber)大卡")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("·")
                                .font(.system(size: 10, weight: .bold))
                                .opacity(0.65)
                            Text(dish.difficulty)
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundColor(Color.white.opacity(0.88))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    }
                    .padding(.horizontal, 11)
                    .padding(.bottom, 12)
                }
            }
            .frame(width: frontBaseWidth, height: frontBaseHeight)
            .clipShape(RoundedRectangle(cornerRadius: sourceCornerRadius, style: .continuous))
            .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
            .scaleEffect(x: frontScaleX, y: frontScaleY)
            .opacity(isShowingFrontFace ? 1.0 : 0.0)
            .allowsHitTesting(false)
            
            // 轻量化卡片底板与阴影（与重型 ScrollView 解耦，避免阴影逐帧重绘）
            RoundedRectangle(cornerRadius: currentCornerRadius, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
                .shadow(
                    color: Color.black.opacity(shadowOpacity),
                    radius: shadowRadius,
                    x: 0,
                    y: 12
                )
                .frame(width: currentWidth, height: currentHeight)
                .opacity(isShowingFrontFace ? 0.0 : 1.0)
                .allowsHitTesting(false)
            
            // Back Face (Recipe Detail Card 或 同容器照片卡) — 恒定全屏尺寸 + 纯 GPU 缩放与顶部蒙版
            Group {
                if let photo = photoCard {
                    VStack(spacing: 0) {
                        DishImageView(photo.fileName)
                            .scaledToFill()
                            .frame(width: backLayoutWidth, height: backLayoutHeight * 0.76)
                            .clipped()

                        VStack(alignment: .leading, spacing: 8) {
                            Text(photo.title)
                                .font(.system(size: 24, weight: .heavy, design: .serif))
                                .foregroundColor(Color(red: 0.12, green: 0.12, blue: 0.12))
                                .lineLimit(1)

                            Text(photo.note)
                                .font(.system(size: 13.5))
                                .foregroundColor(.secondary)
                                .lineLimit(2)

                            Spacer(minLength: 4)

                            HStack(spacing: 8) {
                                Label(photo.dateLabel, systemImage: "calendar")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(Color(uiColor: .secondaryLabel))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))

                                Label("美食随手拍", systemImage: "camera")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(Color(red: 0.16, green: 0.55, blue: 0.35))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color(red: 0.16, green: 0.55, blue: 0.35).opacity(0.10)))

                                Spacer()
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .background(Color(uiColor: .systemBackground))
                } else {
                    RecipeCleanWhiteBackFaceView(
                        dish: dish,
                        fullscreenProgress: f,
                        isFullscreenSettled: isFullscreenSettled,
                        hasFlipSettled: hasFlipSettled,
                        containerWidth: backLayoutWidth,
                        containerHeight: backLayoutHeight,
                        cornerRadius: currentCornerRadius,
                        safeTop: safeTop,
                        safeBottom: safeBottom,
                        scrollViewBox: scrollViewBox,
                        hasLoggedToday: $hasLoggedToday,
                        scrollOffset: $scrollOffset,
                        maxScrollOffset: $maxScrollOffset,
                        isScrollAtTop: $isScrollAtTop,
                        isEnlargingStep: $isEnlargingStep,
                        onLogCooked: onLogCooked,
                        onDishUpdated: onDishUpdated,
                        onTapClose: onTapClose,
                        onExpandFullscreen: onExpandFullscreen
                    )
                }
            }
            .frame(width: backLayoutWidth, height: backLayoutHeight)
            .mask(alignment: .top) {
                RoundedRectangle(cornerRadius: unscaledCornerRadius, style: .continuous)
                    .frame(width: backLayoutWidth, height: visibleMaskHeight)
            }
            .scaleEffect(x: uniformScale, y: uniformScale)
            .offset(y: maskCenterShiftY)
            .opacity(isShowingFrontFace ? 0.0 : 1.0)
            .allowsHitTesting(!isShowingFrontFace)
            
            // 卡片外描边（纯轻量矢量，紧贴当前可见区域）
            RoundedRectangle(cornerRadius: currentCornerRadius, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.35 * Double(1.0 - f)), lineWidth: 1.0)
                .frame(width: currentWidth, height: currentHeight)
                .opacity(isShowingFrontFace ? 0.0 : 1.0)
                .allowsHitTesting(false)
        }
        .rotation3DEffect(
            .degrees(abs(yRotationDegrees) < 0.05 ? 0 : yRotationDegrees),
            axis: (x: 0, y: 1, z: 0),
            anchor: .center,
            perspective: 0.58
        )
        .rotation3DEffect(
            .degrees(abs(xTiltDegrees) < 0.05 ? 0 : xTiltDegrees),
            axis: (x: 1, y: 0, z: 0),
            anchor: .center,
            perspective: 0.58
        )
        .position(x: currentMidX, y: currentMidY)
        .offset(dragTranslation)
    }
}

// MARK: - Fullscreen Original Cover Image Viewer (待入库与菜谱详情共用，点击封面查看完整原图)
public struct CoverImagePreviewPayload: Identifiable {
    public let id = UUID()
    public let image: UIImage
    public init(image: UIImage) {
        self.image = image
    }
}

public struct FullscreenCoverImageViewer: View {
    public let uiImage: UIImage
    public let onClose: () -> Void
    
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    
    public init(uiImage: UIImage, onClose: @escaping () -> Void) {
        self.uiImage = uiImage
        self.onClose = onClose
    }
    
    public var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
                .ignoresSafeArea()
                .onTapGesture {
                    onClose()
                }
            
            GeometryReader { geo in
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(scale)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = max(1.0, min(4.0, lastScale * value))
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale < 1.05 {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                        scale = 1.0
                                        lastScale = 1.0
                                    }
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                            if scale > 1.1 {
                                scale = 1.0
                                lastScale = 1.0
                            } else {
                                scale = 2.2
                                lastScale = 2.2
                            }
                        }
                    }
                    .onTapGesture {
                        onClose()
                    }
            }
            .ignoresSafeArea()
            
            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onClose()
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(0.18)))
            }
            .padding(.top, 14)
            .padding(.trailing, 18)
        }
    }
}

// MARK: - Enlarged Step Lightbox Info
private struct EnlargedStepInfo: Identifiable, Equatable {
    let id = UUID()
    let number: String
    let text: String
    let imageName: String
}

// MARK: - Recipe Clean White Back Face View
// Exact Reference Structure:
// 1. Clean White Background (和首页一致)
// 2. Top Plate Hero with Share Button (左上角箭头已移除，纯净极简)
// 3. Title & Author Info + 4 Metrics Row
// 4. Ingredients divided into: 主料、辅料、调料 (无横滑，整体一体化卡片布局)
// 5. Steps (一行一句步骤，带图，点击可放大看大图，再次点击收回)
// 6. Bottom "今日做了这道菜 · 记入日历" tab strictly stops at bottom
private struct RecipeCleanWhiteBackFaceView: View {
    let dish: Dish
    let fullscreenProgress: CGFloat
    let isFullscreenSettled: Bool
    let hasFlipSettled: Bool
    let containerWidth: CGFloat
    let containerHeight: CGFloat
    let cornerRadius: CGFloat
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let scrollViewBox: RecipeScrollViewBox
    @Binding var hasLoggedToday: Bool
    @Binding var scrollOffset: CGFloat
    @Binding var maxScrollOffset: CGFloat
    @Binding var isScrollAtTop: Bool
    @Binding var isEnlargingStep: Bool
    let onLogCooked: ((Dish) -> Void)?
    let onDishUpdated: ((Dish) -> Void)?
    let onTapClose: () -> Void
    let onExpandFullscreen: () -> Void
    
    @State private var showShareSheet: Bool = false
    @State private var showEditSheet: Bool = false
    @State private var showFullscreenCoverImage: Bool = false
    @State private var activeStepGalleryIndex: Int? = nil
    @State private var cookingOverlayProgress: CGFloat = 0.0
    @State private var isClosingCookingOverlay: Bool = false
    @State private var showAIDisclaimer: Bool = false
    @State private var aiDisclaimerTask: Task<Void, Never>? = nil
    
    // Fullscreen Cooking Mode Timer State
    @State private var showTimerDrawer: Bool = false
    @State private var timerTotalSeconds: Int = 0
    @State private var timerRemainingSeconds: Int = 0
    @State private var timerIsRunning: Bool = false
    @State private var timerFinished: Bool = false
    @State private var timerLabel: String = "烹饪计时"
    @State private var pickerMinutes: Int = 5
    @State private var pickerSeconds: Int = 0
    
    private var shareItems: [Any] {
        let text = """
        【船长.de私厨】精选菜谱：《\(dish.name)》
        \(dish.subtitle)
        烹饪用时：\(dish.cookingTime) · 卡路里：\(dish.calories)
        主要用料：\(dish.ingredients.joined(separator: "、"))
        
        分享自 船长.de私厨 App
        """
        if let image = DishImageLoader.uiImage(for: dish.imageName) {
            return [text, image]
        }
        return [text]
    }
    
    // Clean styling tokens
    private let titleColor = Color(red: 0.12, green: 0.12, blue: 0.12)       // #1F1F1F Deep Charcoal
    private let subtextColor = Color(red: 0.50, green: 0.50, blue: 0.50)     // #808080 Muted Gray
    private let tileBg = Color(red: 0.955, green: 0.955, blue: 0.948)        // #F3F3F1 Soft warm-neutral tile
    private let trackBg = Color(red: 0.925, green: 0.925, blue: 0.920)       // #ECECEB Ratio bar background track

    private var dishAllIngredientNames: [String] {
        dish.mainIngredientItems.map(\.name)
            + dish.auxiliaryIngredientItems.map(\.name)
            + dish.seasoningItems.map(\.name)
    }
    
    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
    
    var body: some View {
        let effectiveSafeTop = max(54, safeTop)
        let effectiveSafeBottom = max(24, safeBottom)
        // 恒定封面高度与内边距，避免上滑全屏/下滑收卡期间触发 ScrollView 每帧布局重算
        let heroHeight: CGFloat = 276
        let topControlsOffsetY = lerp(0, effectiveSafeTop - 10, fullscreenProgress)
        let belowFoldOpacity = Double(min(1.0, max(0.0, (fullscreenProgress - 0.02) / 0.16)))
        
        ZStack(alignment: .top) {
            // 1. Pure White Background (保持白色和首页一致)
            Color(uiColor: .systemBackground)
            
            // Native 120Hz ScrollView (zero SwiftUI per-frame re-render, native tap-vs-scroll disambiguation)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    RecipeScrollViewIntrospector(box: scrollViewBox, dishId: dish.id)
                        .frame(width: 0, height: 0)
                    GeometryReader { topGeo in
                        Color.clear
                            .preference(
                                key: RecipeScrollAtTopKey.self,
                                value: topGeo.frame(in: .named("recipeScroll")).minY >= -4
                            )
                    }
                    .frame(height: 0)
                    // 1. Full-Bleed Edge-to-Edge Hero Dish Image (铺满卡片顶部的大图封面)
                    ZStack(alignment: .top) {
                        DishImageView(dish.imageName)
                            .scaledToFill()
                            .frame(width: containerWidth, height: heroHeight)
                            .clipped()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                showFullscreenCoverImage = true
                                if dish.isAIGenerated {
                                    triggerAIDisclaimer()
                                }
                            }
                        
                        // 顶部轻柔渐变保护层，确保右上角按钮在任意浅色美食图上都清晰可读
                        LinearGradient(
                            colors: [Color.black.opacity(0.28), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 84 + effectiveSafeTop)
                        .allowsHitTesting(false)
                        
                        // 顶部右侧编辑与分享按钮（纯 GPU offset 避让灵动岛，零布局重排）
                        HStack(alignment: .center, spacing: 10) {
                            Spacer()
                            
                            // Edit Recipe Button (编辑食谱封面、配料与全部流程)
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                showEditSheet = true
                            }) {
                                Image(systemName: "pencil")
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 38, height: 38)
                                    .background(
                                        Circle()
                                            .fill(Color.black.opacity(0.46))
                                    )
                                    .shadow(color: Color.black.opacity(0.18), radius: 5, y: 2)
                            }
                            .buttonStyle(SpringyBadgeButtonStyle())
                            
                            // Top-right Apple Share Button (苹果分享按钮，点击分享菜谱卡片给别人)
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                AnalyticsManager.shared.track(eventName: "dish_share_click", properties: [
                                    "dish_id": dish.id,
                                    "dish_name": dish.name
                                ])
                                showShareSheet = true
                            }) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundColor(.white)
                                    .offset(y: -1) // Optical alignment for SF Symbol
                                    .frame(width: 38, height: 38)
                                    .background(
                                        Circle()
                                            .fill(Color.black.opacity(0.46))
                                    )
                                    .shadow(color: Color.black.opacity(0.18), radius: 5, y: 2)
                            }
                            .buttonStyle(SpringyBadgeButtonStyle())
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .offset(y: topControlsOffsetY)
                        .zIndex(5)
                        
                        // 右下角 AI 生成标识与提示
                        if dish.isAIGenerated {
                            VStack {
                                Spacer()
                                HStack {
                                    Spacer()
                                    if showAIDisclaimer {
                                        Text("AI 根据画面推演制作流程，可能包含误差")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.black.opacity(0.76)))
                                            .transition(.opacity)
                                    } else {
                                        Button(action: {
                                            triggerAIDisclaimer()
                                        }) {
                                            HStack(spacing: 4) {
                                                Image(systemName: "sparkles")
                                                    .font(.system(size: 10, weight: .bold))
                                                Text("AI 生成")
                                                    .font(.system(size: 11, weight: .bold))
                                            }
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Capsule().fill(Color.black.opacity(0.56)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.bottom, 12)
                            }
                            .zIndex(6)
                        }
                    }
                    .frame(width: containerWidth, height: heroHeight)
                    .padding(.bottom, 18)
                    
                    // 2. Dish Title & Right-Aligned Original Recipe Link
                    HStack(alignment: .center, spacing: 12) {
                        Text(dish.name)
                            .font(.system(size: 26, weight: .heavy, design: .serif))
                            .foregroundColor(titleColor)
                            .tracking(0.3)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                        
                        Spacer(minLength: 6)
                        
                        if let originalURL = dish.extractedSourceURL {
                            OriginalRecipeLinkButton(url: originalURL)
                        } else if dish.isPreset {
                            Text("预置")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(Color(red: 0.72, green: 0.45, blue: 0.18))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule()
                                        .fill(Color(red: 0.95, green: 0.65, blue: 0.35).opacity(0.16))
                                )
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 8)
                    
                    // 3. 4-Column Metrics Row (难度 / 时间 / 食材数量 / 热量卡路里)
                    HStack(spacing: 0) {
                        metricColumn(label: "难度", value: dish.difficulty)
                        metricColumn(label: "时间", value: dish.shortTime)
                        metricColumn(label: "食材数量", value: "\(dish.totalIngredientCount)")
                        metricColumn(label: "热量卡路里", value: dish.caloriesNumber)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 14)
                    .padding(.bottom, 14)
                    
                    // 4. Section: 主料、辅料、调料（翻转落地后静默预挂载，上滑全屏/收卡全程零挂载销毁）
                    VStack(alignment: .leading, spacing: 16) {
                        // (1) 主料 (4列方图平铺，无外框留白，文字在下方)
                        if !dish.mainIngredientItems.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                RecipeSectionStyle.ingredientGroupHeader(
                                    title: "主料",
                                    count: dish.mainIngredientItems.count,
                                    accentColor: RecipeSectionStyle.mainColor
                                )
                                
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4),
                                    alignment: .leading,
                                    spacing: 12
                                ) {
                                    ForEach(Array(dish.mainIngredientItems.enumerated()), id: \.offset) { _, item in
                                        ingredientGridTile(name: item.name, imageName: item.imageName, amount: item.amount)
                                    }
                                }
                            }
                        }
                        
                        // (2) 辅料 (翻转落地后即预挂载完整列表，悬浮态由外层圆角蒙版自然裁剪，零动效期列表突变)
                        if !dish.auxiliaryIngredientItems.isEmpty {
                            let visibleAuxItems = hasFlipSettled
                                ? dish.auxiliaryIngredientItems
                                : Array(dish.auxiliaryIngredientItems.prefix(8))
                            VStack(alignment: .leading, spacing: 10) {
                                Divider().opacity(0.45)
                                RecipeSectionStyle.ingredientGroupHeader(
                                    title: "辅料",
                                    count: dish.auxiliaryIngredientItems.count,
                                    accentColor: RecipeSectionStyle.auxiliaryColor
                                )
                                .padding(.top, 2)
                                
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4),
                                    alignment: .leading,
                                    spacing: 12
                                ) {
                                    ForEach(Array(visibleAuxItems.enumerated()), id: \.offset) { _, item in
                                        ingredientGridTile(name: item.name, imageName: item.imageName, amount: item.amount)
                                    }
                                }
                            }
                        }
                        
                        // (3) 调料（翻转落地后静默预挂载，仅用纯 GPU opacity 淡入淡出，彻底消除展开/收起卡顿）
                        if hasFlipSettled, !dish.seasoningItems.isEmpty {
                            let orderedSeasonings = RecipeSectionStyle.sortedByStepOrder(
                                dish.seasoningItems,
                                name: { $0.name },
                                stepTexts: dish.stepList.map(\.text)
                            )
                            VStack(alignment: .leading, spacing: 12) {
                                Divider().opacity(0.45)
                                RecipeSectionStyle.ingredientGroupHeader(
                                    title: "调料",
                                    count: orderedSeasonings.count,
                                    accentColor: RecipeSectionStyle.seasoningColor
                                )
                                .padding(.top, 2)
                                
                                VStack(spacing: 10) {
                                    ForEach(Array(orderedSeasonings.enumerated()), id: \.offset) { _, seasoning in
                                        HStack(spacing: 14) {
                                            // Left: Seasoning Name + English
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(seasoning.name)
                                                    .font(.system(size: 13.5, weight: .bold))
                                                    .foregroundColor(titleColor)
                                                    .lineLimit(1)
                                                Text(seasoning.english)
                                                    .font(.system(size: 10.5, weight: .medium))
                                                    .foregroundColor(subtextColor)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 70, alignment: .leading)
                                            
                                            // Right: Proportion Horizontal Bar (移除每行的嵌套 GeometryReader，大幅减少滑动时的布局重算)
                                            let r = Double((seasoning.colorHex >> 16) & 0xFF) / 255.0
                                            let g = Double((seasoning.colorHex >> 8) & 0xFF) / 255.0
                                            let b = Double(seasoning.colorHex & 0xFF) / 255.0
                                            let pillColor = Color(red: r, green: g, blue: b)
                                            let trackWidth = max(80, containerWidth - 128)
                                            
                                            ZStack(alignment: .leading) {
                                                // Background light gray track
                                                Capsule()
                                                    .fill(trackBg)
                                                
                                                // Active colored proportion pill
                                                Capsule()
                                                    .fill(pillColor)
                                                    .frame(width: max(48, trackWidth * seasoning.ratio))
                                                
                                                // Amount label on the colored pill
                                                Text(seasoning.amount)
                                                    .font(.system(size: 11, weight: .heavy))
                                                    .foregroundColor(.white)
                                                    .padding(.leading, 12)
                                            }
                                            .frame(width: trackWidth, height: 28)
                                        }
                                    }
                                }
                            }
                            .opacity(belowFoldOpacity)
                        }
                    }
                    .padding(.horizontal, 22)
                    
                    // 5. Section: Steps (翻转落地后静默预挂载，仅用纯 GPU opacity 淡入淡出，彻底消除展开/收起抖动)
                    if hasFlipSettled {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Steps")
                            .font(.system(size: 22, weight: .heavy, design: .serif))
                            .foregroundColor(titleColor)
                        
                        let indexedSteps = Array(dish.stepList.enumerated())
                        let prepSteps = indexedSteps.filter { $0.element.isPrepStage }
                        let cookSteps = indexedSteps.filter { !$0.element.isPrepStage }
                        
                        VStack(alignment: .leading, spacing: 18) {
                            if !prepSteps.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    RecipeSectionStyle.stepStageHeader(isPrep: true, count: prepSteps.count)
                                    VStack(spacing: 12) {
                                        ForEach(prepSteps, id: \.offset) { idx, step in
                                            stepCardRow(idx: idx, step: step)
                                        }
                                    }
                                }
                            }
                            
                            if !cookSteps.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    if !prepSteps.isEmpty {
                                        Divider().opacity(0.45)
                                    }
                                    RecipeSectionStyle.stepStageHeader(isPrep: false, count: cookSteps.count)
                                    VStack(spacing: 12) {
                                        ForEach(cookSteps, id: \.offset) { idx, step in
                                            stepCardRow(idx: idx, step: step)
                                        }
                                    }
                                }
                            }
                        }
                        
                        // 5.5 Tips (烹饪贴士 / 原主厨复盘)
                        if !dish.chefNotes.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Tips")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundColor(titleColor)
                                
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(dish.chefNotes, id: \.self) { note in
                                        HStack(alignment: .top, spacing: 8) {
                                            Image(systemName: "lightbulb.fill")
                                                .font(.system(size: 12))
                                                .foregroundColor(.orange)
                                                .padding(.top, 3)
                                            
                                            Text(note)
                                                .font(.system(size: 13.5, weight: .medium))
                                                .foregroundColor(titleColor.opacity(0.85))
                                                .lineSpacing(3)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(tileBg)
                                )
                            }
                        }
                        
                        // 6. Bottom Actions: 打卡日历 + 最底部「开始制作」主按钮
                        VStack(spacing: 12) {
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                hasLoggedToday.toggle()
                                AnalyticsManager.shared.track(eventName: "cook_checkin", properties: [
                                    "dish_id": dish.id,
                                    "dish_name": dish.name,
                                    "checked_in": hasLoggedToday
                                ])
                                onLogCooked?(dish)
                            }) {
                                HStack(spacing: 8) {
                                    Image(systemName: hasLoggedToday ? "checkmark.circle.fill" : "calendar.badge.plus")
                                    Text(hasLoggedToday ? "已打卡至今日菜谱日历" : "今日做了这道菜 · 记入日历")
                                }
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(hasLoggedToday ? .white : titleColor)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(hasLoggedToday ? Color.green : tileBg)
                                )
                            }
                            .buttonStyle(.plain)
                            
                            if !dish.stepList.isEmpty {
                                Button(action: {
                                    openCookingMode(at: 0)
                                }) {
                                    HStack(spacing: 8) {
                                        Image(systemName: "flame.fill")
                                            .font(.system(size: 15, weight: .bold))
                                        Text("开始制作")
                                            .font(.system(size: 16, weight: .bold))
                                    }
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 15)
                                    .background(
                                        LinearGradient(
                                            colors: [
                                                Color(red: 0.88, green: 0.34, blue: 0.22),
                                                Color(red: 0.78, green: 0.24, blue: 0.16)
                                            ],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .shadow(color: Color(red: 0.85, green: 0.30, blue: 0.20).opacity(0.28), radius: 10, x: 0, y: 5)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 10)
                        .padding(.bottom, effectiveSafeBottom + 14)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 22)
                    .opacity(belowFoldOpacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .coordinateSpace(name: "recipeScroll")
            .scrollDisabled(!isFullscreenSettled)
            .onPreferenceChange(RecipeScrollAtTopKey.self) { atTop in
                if isScrollAtTop != atTop {
                    isScrollAtTop = atTop
                }
            }
            .clipped()
            
            // 7. Fullscreen Cooking Mode & Step Gallery Overlay (共用 CookingModeOverlayView，收起时平滑缩放归位至底部「开始制作」按钮)
            if let initialStep = activeStepGalleryIndex {
                let p = cookingOverlayProgress
                let screenH = UIScreen.main.bounds.height
                let collapseOffsetY = (1.0 - p) * (screenH * 0.42)
                let sharedSteps: [CookingModeStepEntry] = dish.stepList.map { st in
                    CookingModeStepEntry(
                        number: st.number,
                        text: st.text,
                        isPrepStage: st.isPrepStage,
                        imageName: st.imageName,
                        imageData: nil
                    )
                }
                
                CookingModeOverlayView(
                    dishName: dish.name,
                    steps: sharedSteps,
                    ingredientNames: dishAllIngredientNames,
                    initialStepIndex: initialStep,
                    containerWidth: containerWidth,
                    safeTop: effectiveSafeTop,
                    safeBottom: effectiveSafeBottom,
                    usesSystemSafeArea: false,
                    onClose: {
                        closeCookingMode()
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: lerp(32, 0, p), style: .continuous))
                .scaleEffect(lerp(0.22, 1.0, p), anchor: .center)
                .offset(y: collapseOffsetY)
                .opacity(Double(min(1.0, p * 2.2)))
                .zIndex(200)
            }
        }
        .onChange(of: activeStepGalleryIndex != nil) { _, isEnlarged in
            isEnlargingStep = isEnlarged
        }
        .fullScreenCover(isPresented: $showFullscreenCoverImage) {
            if let uiImg = DishImageLoader.uiImage(for: dish.imageName) ?? UIImage(named: dish.imageName) {
                FullscreenCoverImageViewer(uiImage: uiImg) {
                    showFullscreenCoverImage = false
                }
            } else {
                Color.black.ignoresSafeArea()
                    .onTapGesture { showFullscreenCoverImage = false }
            }
        }
        .sheet(isPresented: $showShareSheet) {
            RecipeShareCardSheet(dish: dish)
        }
        .sheet(isPresented: $showEditSheet) {
            DishEditorSheetView(dish: dish) { updatedDish in
                RecipeDataManager.shared.updateDish(updatedDish)
                onDishUpdated?(updatedDish)
            }
        }
        .onAppear {
            AnalyticsManager.shared.trackPageView("dish_detail", properties: [
                "dish_id": dish.id,
                "dish_name": dish.name
            ])
        }
        .onDisappear {
            AnalyticsManager.shared.trackPageLeave("dish_detail", properties: [
                "dish_id": dish.id,
                "max_mode": fullscreenProgress >= 0.9 ? "fullscreen" : "card"
            ])
        }
    }
    
    // MARK: - Helper Subviews
    private func openCookingMode(at index: Int) {
        CookyNotificationManager.shared.trackConversionIfAttributed(
            action: "start_cooking",
            dishId: dish.id,
            dishName: dish.name
        )
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isEnlargingStep = true
        isClosingCookingOverlay = false
        cookingOverlayProgress = 0.0
        activeStepGalleryIndex = index
        withAnimation(.spring(response: 0.44, dampingFraction: 0.84)) {
            cookingOverlayProgress = 1.0
        }
    }
    
    private func closeCookingMode() {
        guard !isClosingCookingOverlay else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        isClosingCookingOverlay = true
        showTimerDrawer = false
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            cookingOverlayProgress = 0.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
            activeStepGalleryIndex = nil
            isClosingCookingOverlay = false
            isEnlargingStep = false
        }
    }
    
    @ViewBuilder
    private func stepCardRow(idx: Int, step: DishStepItem) -> some View {
        let hasStepImage = !step.imageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(alignment: .center, spacing: 14) {
            // Step Image (有步骤图时才显示缩略图；无步骤图如单张拍照解析则纯文字展示)
            if hasStepImage {
                Button(action: {
                    openCookingMode(at: idx)
                }) {
                    ZStack(alignment: .bottomTrailing) {
                        DishImageView(step.imageName)
                            .scaledToFill()
                            .frame(width: 92, height: 66)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.black.opacity(0.06), lineWidth: 0.8)
                            )
                            .shadow(color: Color.black.opacity(0.06), radius: 4, y: 2)
                        
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(4)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .padding(4)
                    }
                }
                .buttonStyle(.plain)
            }
            
            // Step Number + Step Description (包含的材料自动加粗深色高亮)
            HStack(alignment: .top, spacing: 8) {
                Text(step.number)
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .foregroundColor(step.isPrepStage ? RecipeSectionStyle.auxiliaryColor : RecipeSectionStyle.mainColor)
                    .frame(width: 24, alignment: .leading)
                
                Text(RecipeSectionStyle.highlightedStepText(
                    step.text,
                    ingredientNames: dishAllIngredientNames,
                    baseFont: .system(size: 13.5, weight: .regular),
                    highlightFont: .system(size: 14, weight: .heavy),
                    baseColor: titleColor.opacity(0.72),
                    highlightColor: Color(red: 0.06, green: 0.06, blue: 0.08)
                ))
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tileBg.opacity(0.65))
        )
    }
    
    // MARK: - Fullscreen Cooking Timer Components
    private func formattedTimerClock(_ totalSec: Int) -> String {
        let clamped = max(0, totalSec)
        let hrs = clamped / 3600
        let mins = (clamped % 3600) / 60
        let secs = clamped % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }
    
    private func startCookingTimer(seconds: Int, label: String = "烹饪计时") {
        guard seconds > 0 else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        CookyNotificationManager.shared.scheduleCookingTimerNotification(
            seconds: seconds,
            dishName: dish.name,
            label: label
        )
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            timerTotalSeconds = seconds
            timerRemainingSeconds = seconds
            timerLabel = label
            timerFinished = false
            timerIsRunning = true
            showTimerDrawer = false
        }
    }
    
    private var timerProgress: CGFloat {
        guard timerTotalSeconds > 0 else { return 0 }
        return CGFloat(timerRemainingSeconds) / CGFloat(timerTotalSeconds)
    }
    
    /// 顶部悬浮实时倒计时胶囊条（纯净白底卡片，滚动步骤时常驻可见）
    private var liveTimerDock: some View {
        HStack(spacing: 12) {
            // 迷你环形进度表盘
            ZStack {
                Circle()
                    .stroke(Color.black.opacity(0.08), lineWidth: 3.2)
                    .frame(width: 34, height: 34)
                Circle()
                    .trim(from: 0, to: timerFinished ? 1.0 : timerProgress)
                    .stroke(
                        AngularGradient(
                            colors: timerFinished
                                ? [Color(red: 0.92, green: 0.26, blue: 0.18), Color(red: 0.96, green: 0.54, blue: 0.20)]
                                : [Color(red: 0.94, green: 0.50, blue: 0.20), Color(red: 0.86, green: 0.32, blue: 0.18)],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 3.2, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 34, height: 34)
                    .animation(.linear(duration: 0.9), value: timerRemainingSeconds)
                
                Image(systemName: timerFinished ? "bell.fill" : (timerIsRunning ? "flame.fill" : "pause.fill"))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(Color(red: 0.88, green: 0.34, blue: 0.18))
            }
            
            VStack(alignment: .leading, spacing: 2) {
                Text(timerFinished ? "时间到！可以查看锅里啦" : timerLabel)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(timerFinished ? Color(red: 0.84, green: 0.24, blue: 0.16) : Color(red: 0.45, green: 0.45, blue: 0.48))
                Text(timerFinished ? "00:00" : formattedTimerClock(timerRemainingSeconds))
                    .font(.system(size: 20, weight: .heavy, design: .monospaced))
                    .foregroundColor(Color(red: 0.10, green: 0.10, blue: 0.12))
            }
            
            Spacer()
            
            if !timerFinished {
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    timerTotalSeconds += 60
                    timerRemainingSeconds += 60
                }) {
                    Text("+1分")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(Color(red: 0.24, green: 0.24, blue: 0.26))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.06)))
                }
                .buttonStyle(.plain)
                
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    timerIsRunning.toggle()
                }) {
                    Image(systemName: timerIsRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color(red: 0.86, green: 0.36, blue: 0.18)))
                }
                .buttonStyle(.plain)
            }
            
            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    timerIsRunning = false
                    timerFinished = false
                    timerTotalSeconds = 0
                    timerRemainingSeconds = 0
                }
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(red: 0.35, green: 0.35, blue: 0.38))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.black.opacity(0.06)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(
                    timerFinished
                        ? Color(red: 1.0, green: 0.95, blue: 0.93)
                        : Color(red: 0.975, green: 0.972, blue: 0.968)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(
                            timerFinished
                                ? Color(red: 0.92, green: 0.38, blue: 0.24).opacity(0.45)
                                : Color.black.opacity(0.07),
                            lineWidth: 1
                        )
                )
                .shadow(color: Color.black.opacity(0.07), radius: 12, y: 4)
        )
    }
    
    /// 底部滑出的精致厨房计时器设定抽屉（纯白极简 + 陶红表盘）
    private var cookingTimerDrawer: some View {
        let presets: [(String, Int)] = [
            ("1 分钟", 60),
            ("3 分钟", 180),
            ("5 分钟", 300),
            ("10 分钟", 600),
            ("15 分钟", 900),
            ("30 分钟", 1800)
        ]
        let selectedTotal = pickerMinutes * 60 + pickerSeconds
        
        return VStack(spacing: 18) {
            Capsule()
                .fill(Color.black.opacity(0.14))
                .frame(width: 38, height: 4)
                .padding(.top, 12)
                .padding(.bottom, 2)
            
            // 居中圆形表盘预览 + 精细加减微调
            HStack(spacing: 18) {
                VStack(spacing: 8) {
                    timerStepperButton(label: "+1 分") {
                        pickerMinutes = min(180, pickerMinutes + 1)
                    }
                    timerStepperButton(label: "-1 分") {
                        pickerMinutes = max(0, pickerMinutes - 1)
                    }
                }
                
                ZStack {
                    Circle()
                        .fill(Color(red: 0.975, green: 0.97, blue: 0.96))
                        .frame(width: 132, height: 132)
                    Circle()
                        .stroke(
                            AngularGradient(
                                colors: [
                                    Color(red: 0.94, green: 0.56, blue: 0.24),
                                    Color(red: 0.86, green: 0.32, blue: 0.20),
                                    Color(red: 0.94, green: 0.56, blue: 0.24)
                                ],
                                center: .center
                            ),
                            lineWidth: 4
                        )
                        .frame(width: 132, height: 132)
                    
                    VStack(spacing: 3) {
                        Text(formattedTimerClock(selectedTotal))
                            .font(.system(size: 30, weight: .heavy, design: .monospaced))
                            .foregroundColor(Color(red: 0.10, green: 0.10, blue: 0.12))
                        Text("倒计时")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(Color(red: 0.48, green: 0.45, blue: 0.42))
                    }
                }
                
                VStack(spacing: 8) {
                    timerStepperButton(label: "+15 秒") {
                        let next = selectedTotal + 15
                        pickerMinutes = min(180, next / 60)
                        pickerSeconds = next % 60
                    }
                    timerStepperButton(label: "-15 秒") {
                        let next = max(0, selectedTotal - 15)
                        pickerMinutes = next / 60
                        pickerSeconds = next % 60
                    }
                }
            }
            .padding(.vertical, 2)
            
            // 常用快捷预设（3列2行）
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(presets, id: \.1) { title, sec in
                    let isSelected = (selectedTotal == sec)
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        pickerMinutes = sec / 60
                        pickerSeconds = sec % 60
                    }) {
                        Text(title)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(isSelected ? .white : Color(red: 0.22, green: 0.22, blue: 0.24))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isSelected ? Color(red: 0.86, green: 0.34, blue: 0.18) : Color(red: 0.955, green: 0.952, blue: 0.945))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isSelected ? Color.clear : Color.black.opacity(0.06), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            
            // 开始计时主按钮
            Button(action: {
                startCookingTimer(seconds: max(15, selectedTotal), label: "烹饪计时")
            }) {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text(selectedTotal > 0 ? "开始 \(RecipeSectionStyle.formatDurationBadge(seconds: selectedTotal)) 倒计时" : "请先选择时长")
                        .font(.system(size: 15.5, weight: .bold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    LinearGradient(
                        colors: selectedTotal > 0
                            ? [Color(red: 0.90, green: 0.38, blue: 0.22), Color(red: 0.80, green: 0.26, blue: 0.16)]
                            : [Color.black.opacity(0.18), Color.black.opacity(0.14)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(Capsule())
                .shadow(color: Color(red: 0.86, green: 0.32, blue: 0.18).opacity(selectedTotal > 0 ? 0.28 : 0), radius: 12, y: 6)
            }
            .disabled(selectedTotal <= 0)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.white.ignoresSafeArea())
    }
    
    @ViewBuilder
    private func timerStepperButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        }) {
            Text(label)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Color(red: 0.20, green: 0.20, blue: 0.22))
                .frame(width: 64, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(red: 0.955, green: 0.952, blue: 0.945))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 0.8)
                )
        }
        .buttonStyle(.plain)
    }
    
    private func triggerAIDisclaimer() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        aiDisclaimerTask?.cancel()
        withAnimation(.easeIn(duration: 0.2)) {
            showAIDisclaimer = true
        }
        aiDisclaimerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 1.0)) {
                showAIDisclaimer = false
            }
        }
    }
    
    @ViewBuilder
    private func ingredientGridTile(name: String, imageName: String, amount: String) -> some View {
        VStack(alignment: .center, spacing: 6) {
            IngredientThumbnailView(
                name: name,
                imageName: imageName,
                cornerRadius: 14,
                isSquareFill: true
            )
            
            VStack(alignment: .center, spacing: 2) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(titleColor)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if !amount.isEmpty {
                    Text(amount)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(subtextColor)
                        .lineLimit(1)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
    
    @ViewBuilder
    private func metricColumn(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(subtextColor)
            Text(value)
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .foregroundColor(titleColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Top Ceramic Plate Hero Image Component
private struct CeramicPlateHeroImage: View {
    let imageName: String
    let diameter: CGFloat
    
    var body: some View {
        ZStack {
            // Outer stoneware ceramic rim
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.55, green: 0.46, blue: 0.39),
                            Color(red: 0.38, green: 0.30, blue: 0.24)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: diameter, height: diameter)
                .shadow(color: Color(red: 0.22, green: 0.15, blue: 0.10).opacity(0.28), radius: 18, x: 0, y: 12)
            
            // Inner off-white ceramic glaze rim
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.96, green: 0.95, blue: 0.93),
                            Color(red: 0.85, green: 0.82, blue: 0.78)
                        ],
                        center: .center,
                        startRadius: diameter * 0.32,
                        endRadius: diameter * 0.48
                    )
                )
                .frame(width: diameter - 8, height: diameter - 8)
            
            // Subtle inner plate well shadow
            Circle()
                .stroke(Color.black.opacity(0.08), lineWidth: 2)
                .frame(width: diameter - 26, height: diameter - 26)
            
            // Plated Dish Main Photo
            DishImageView(imageName)
                .scaledToFill()
                .frame(width: diameter - 28, height: diameter - 28)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                )
        }
        .drawingGroup()
    }
}

private final class RecipeScrollViewBox {
    weak var scrollView: UIScrollView?
}

private struct RecipeScrollViewIntrospector: UIViewRepresentable {
    let box: RecipeScrollViewBox
    let dishId: String

    func makeUIView(context: Context) -> IntrospectorView {
        let view = IntrospectorView()
        view.box = box
        view.isHidden = true
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: IntrospectorView, context: Context) {
        uiView.box = box
        uiView.resolveScrollViewIfNeeded()
        DispatchQueue.main.async { [weak uiView] in
            uiView?.resolveScrollViewIfNeeded()
        }
    }

    final class IntrospectorView: UIView {
        weak var box: RecipeScrollViewBox?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            resolveScrollViewIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.resolveScrollViewIfNeeded()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            resolveScrollViewIfNeeded()
        }

        func resolveScrollViewIfNeeded() {
            guard window != nil, let box = box else { return }
            var current = superview
            while let candidate = current {
                if let sv = candidate as? UIScrollView {
                    if sv.bounces {
                        sv.bounces = false
                    }
                    if box.scrollView !== sv {
                        box.scrollView = sv
                    }
                    return
                }
                current = candidate.superview
            }
        }
    }
}

private struct RecipeScrollAtTopKey: PreferenceKey {
    static var defaultValue: Bool = true
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue()
    }
}

public struct FlowLayout: Layout {
    public var spacing: CGFloat
    
    public init(spacing: CGFloat = 8) {
        self.spacing = spacing
    }
    
    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > width && currentX > 0 {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + spacing
        }
        return CGSize(width: width, height: currentY + rowHeight)
    }
    
    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX: CGFloat = bounds.minX
        var currentY: CGFloat = bounds.minY
        var rowHeight: CGFloat = 0
        
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > bounds.maxX && currentX > bounds.minX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: .unspecified)
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + spacing
        }
    }
}

// MARK: - Native iOS Share Activity View Controller
public struct ActivityViewController: UIViewControllerRepresentable {
    public let activityItems: [Any]
    public let applicationActivities: [UIActivity]? = nil

    public init(activityItems: [Any]) {
        self.activityItems = activityItems
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: activityItems,
            applicationActivities: applicationActivities
        )
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 菜谱详情分组大标题 & 步骤材料加粗高亮工具
public enum RecipeSectionStyle {
    /// 主料：暖珊瑚红（视觉最重）
    public static let mainColor = Color(red: 0.85, green: 0.30, blue: 0.21)
    /// 辅料：鲜蔬翠绿（清新区分）
    public static let auxiliaryColor = Color(red: 0.16, green: 0.55, blue: 0.35)
    /// 配料/调料：琥珀酱金（温暖层次）
    public static let seasoningColor = Color(red: 0.80, green: 0.48, blue: 0.09)

    @ViewBuilder
    public static func ingredientGroupHeader(title: String, count: Int, accentColor: Color) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(accentColor)
                .frame(width: 4.5, height: 19)

            Text(title)
                .font(.system(size: 18, weight: .heavy))
                .foregroundColor(accentColor)

            Text("\(count) 种")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(accentColor.opacity(0.9))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule().fill(accentColor.opacity(0.12))
                )

            Spacer(minLength: 0)
        }
    }
    
    /// 步骤两阶段分组标题：备菜准备 vs 下锅制作
    @ViewBuilder
    public static func stepStageHeader(isPrep: Bool, count: Int) -> some View {
        let color = isPrep ? auxiliaryColor : mainColor
        let icon = isPrep ? "leaf.fill" : "flame.fill"
        let title = isPrep ? "备菜准备" : "下锅制作"
        let subtitle = isPrep ? "洗切 · 腌制 · 调汁" : "烹饪 · 调味 · 出锅"
        
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(color.opacity(0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(color)
            }
            
            Text(title)
                .font(.system(size: 17, weight: .heavy))
                .foregroundColor(color)
            
            Text(subtitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(color.opacity(0.75))
            
            Spacer(minLength: 0)
            
            Text("\(count) 步")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(color)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(color.opacity(0.12)))
        }
    }
    
    /// 从步骤正文中自动识别时长（如「炖 15 分钟」「焖 30 秒」「炖 1 小时」），返回建议倒计时秒数
    public static func extractSuggestedSeconds(from text: String) -> Int? {
        let patterns: [(String, Int)] = [
            (#"(\d+)\s*(?:分钟|分种|min|mins)"#, 60),
            (#"(\d+)\s*(?:小时|钟头)"#, 3600),
            (#"(\d+)\s*(?:秒钟|秒)"#, 1)
        ]
        for (pattern, multiplier) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: text),
               let val = Int(text[range]), val > 0 {
                let total = val * multiplier
                if total >= 10 && total <= 4 * 3600 {
                    return total
                }
            }
        }
        return nil
    }
    
    public static func formatDurationBadge(seconds: Int) -> String {
        if seconds >= 3600 {
            let h = seconds / 3600
            let m = (seconds % 3600) / 60
            return m > 0 ? "\(h)小时\(m)分钟" : "\(h)小时"
        } else if seconds >= 60 {
            let m = seconds / 60
            let s = seconds % 60
            return s > 0 ? "\(m)分\(s)秒" : "\(m)分钟"
        }
        return "\(seconds)秒"
    }

    /// 将步骤说明中出现的食材名称自动以加粗深色字体标出（优先最长匹配，避免拆分复合词）
    public static func highlightedStepText(
        _ text: String,
        ingredientNames: [String],
        baseFont: Font = .system(size: 13.5, weight: .regular),
        highlightFont: Font = .system(size: 14, weight: .heavy),
        baseColor: Color = Color(red: 0.28, green: 0.28, blue: 0.30),
        highlightColor: Color = Color(red: 0.06, green: 0.06, blue: 0.08)
    ) -> AttributedString {
        var result = AttributedString(text)
        result.font = baseFont
        result.foregroundColor = baseColor

        // 提取并展开候选材料词（如 "鸡蛋（打散）" -> ["鸡蛋（打散）", "鸡蛋"]）
        var tokenSet = Set<String>()
        for raw in ingredientNames {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            tokenSet.insert(trimmed)

            let stripped = trimmed
                .replacingOccurrences(of: #"[（(][^）)]*[）)]"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                tokenSet.insert(stripped)
            }
            for part in stripped.components(separatedBy: CharacterSet(charactersIn: "/、，, ")) {
                let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !p.isEmpty {
                    tokenSet.insert(p)
                }
            }
        }

        // 按长度降序匹配，优先命中更完整的食材名（如 "小葱花" 优先于 "葱"）
        let sortedTokens = tokenSet
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }

        guard !sortedTokens.isEmpty else { return result }

        let nsText = text as NSString
        var occupied = IndexSet()

        for token in sortedTokens {
            var searchStart = 0
            while searchStart < nsText.length {
                let searchRange = NSRange(location: searchStart, length: nsText.length - searchStart)
                let found = nsText.range(of: token, options: [.caseInsensitive], range: searchRange)
                guard found.location != NSNotFound, found.length > 0 else { break }

                let rangeIndices = IndexSet(integersIn: found.location..<(found.location + found.length))
                if occupied.intersection(rangeIndices).isEmpty,
                   let swiftRange = Range(found, in: text),
                   let attrStart = AttributedString.Index(swiftRange.lowerBound, within: result),
                   let attrEnd = AttributedString.Index(swiftRange.upperBound, within: result) {
                    result[attrStart..<attrEnd].font = highlightFont
                    result[attrStart..<attrEnd].foregroundColor = highlightColor
                    occupied.formUnion(rangeIndices)
                }
                searchStart = found.location + found.length
            }
        }

        return result
    }
    
    /// 按照在步骤正文中「首次使用出现的顺序」从上到下排序（未在步骤中明确提到的保留原序排在后面）
    public static func sortedByStepOrder<T>(_ items: [T], name: (T) -> String, stepTexts: [String]) -> [T] {
        guard items.count > 1, !stepTexts.isEmpty else { return items }
        let indexed = items.enumerated().map { (origIdx, item) -> (stepIdx: Int, charLoc: Int, origIdx: Int, item: T) in
            let raw = name(item).trimmingCharacters(in: .whitespacesAndNewlines)
            var tokens: [String] = []
            if !raw.isEmpty {
                tokens.append(raw)
                let stripped = raw
                    .replacingOccurrences(of: #"[（(][^）)]*[）)]"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty && stripped != raw { tokens.append(stripped) }
                for part in stripped.components(separatedBy: CharacterSet(charactersIn: "/、，, ")) {
                    let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !p.isEmpty && !tokens.contains(p) { tokens.append(p) }
                }
            }
            var bestStep = Int.max
            var bestLoc = Int.max
            for (sIdx, stepText) in stepTexts.enumerated() {
                let ns = stepText as NSString
                for tok in tokens {
                    let r = ns.range(of: tok, options: [.caseInsensitive])
                    if r.location != NSNotFound {
                        if sIdx < bestStep || (sIdx == bestStep && r.location < bestLoc) {
                            bestStep = sIdx
                            bestLoc = r.location
                        }
                    }
                }
                if bestStep == sIdx { break }
            }
            return (bestStep, bestLoc, origIdx, item)
        }
        return indexed
            .sorted { a, b in
                if a.stepIdx != b.stepIdx { return a.stepIdx < b.stepIdx }
                if a.charLoc != b.charLoc { return a.charLoc < b.charLoc }
                return a.origIdx < b.origIdx
            }
            .map(\.item)
    }
}

// MARK: - 已入库食谱全量编辑器（封面图片、基本信息、主辅调料、备菜/制作全流程、贴士）
public struct DishEditorSheetView: View {
    public let originalDish: Dish
    public let onSave: (Dish) -> Void
    
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var dataManager = RecipeDataManager.shared
    
    private struct EditableIngredient: Identifiable {
        let id = UUID()
        var name: String
        var amount: String
        var english: String
        var imageName: String
    }
    
    private struct EditableSeasoning: Identifiable {
        let id = UUID()
        var name: String
        var amount: String
        var english: String
        var ratio: Double
        var colorHex: UInt
    }
    
    private struct EditableStep: Identifiable {
        let id = UUID()
        var stage: String // "prep" or "cook"
        var text: String
        var imageName: String
        var pickedUIImage: UIImage? = nil
    }
    
    private struct EditableNote: Identifiable {
        let id = UUID()
        var text: String
    }
    
    // 基本信息与封面
    @State private var name: String
    @State private var subtitle: String
    @State private var descriptionText: String
    @State private var selectedCategoryId: String
    @State private var difficulty: String
    @State private var cookingTime: String
    @State private var calories: String
    
    @State private var coverImageName: String
    @State private var pickedCoverUIImage: UIImage? = nil
    @State private var coverPhotoPickerItem: PhotosPickerItem? = nil
    
    // 配料、步骤、贴士
    @State private var mainItems: [EditableIngredient]
    @State private var auxItems: [EditableIngredient]
    @State private var seasoningItems: [EditableSeasoning]
    @State private var stepItems: [EditableStep]
    @State private var noteItems: [EditableNote]
    
    // 步骤配图选择器状态
    @State private var activeStepPhotoTargetId: UUID? = nil
    @State private var stepPhotoPickerItem: PhotosPickerItem? = nil
    @State private var showStepPhotoPicker: Bool = false
    
    private let seasoningPalette: [UInt] = [0x3D2C26, 0x8F4C38, 0xC87A3E, 0x6B8E23, 0xB85D3B, 0x5C6B73]
    
    public init(dish: Dish, onSave: @escaping (Dish) -> Void) {
        self.originalDish = dish
        self.onSave = onSave
        _name = State(initialValue: dish.name)
        _subtitle = State(initialValue: dish.subtitle)
        _descriptionText = State(initialValue: dish.description)
        _selectedCategoryId = State(initialValue: dish.categoryId)
        _difficulty = State(initialValue: dish.difficulty)
        _cookingTime = State(initialValue: dish.cookingTime)
        _calories = State(initialValue: dish.calories)
        _coverImageName = State(initialValue: dish.imageName)
        
        _mainItems = State(initialValue: dish.mainIngredientItems.map {
            EditableIngredient(name: $0.name, amount: $0.amount, english: $0.english, imageName: $0.imageName)
        })
        _auxItems = State(initialValue: dish.auxiliaryIngredientItems.map {
            EditableIngredient(name: $0.name, amount: $0.amount, english: $0.english, imageName: $0.imageName)
        })
        _seasoningItems = State(initialValue: dish.seasoningItems.map {
            EditableSeasoning(name: $0.name, amount: $0.amount, english: $0.english, ratio: $0.ratio, colorHex: $0.colorHex)
        })
        _stepItems = State(initialValue: dish.stepList.map {
            EditableStep(stage: $0.isPrepStage ? "prep" : "cook", text: $0.text, imageName: $0.imageName)
        })
        _noteItems = State(initialValue: dish.chefNotes.map { EditableNote(text: $0) })
    }
    
    public var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    coverSection
                    basicInfoSection
                    ingredientsSection(
                        title: "主料",
                        accentColor: RecipeSectionStyle.mainColor,
                        items: $mainItems,
                        addLabel: "添加主料"
                    )
                    ingredientsSection(
                        title: "辅料",
                        accentColor: RecipeSectionStyle.auxiliaryColor,
                        items: $auxItems,
                        addLabel: "添加辅料"
                    )
                    seasoningsSection
                    stepsSection
                    notesSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 40)
            }
            .background(Color(red: 0.975, green: 0.968, blue: 0.955).ignoresSafeArea())
            .navigationTitle("编辑食谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundColor(.secondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        commitEdits()
                    }
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundColor(RecipeSectionStyle.mainColor)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onChange(of: coverPhotoPickerItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let img = UIImage(data: data) {
                        await MainActor.run {
                            pickedCoverUIImage = img
                        }
                    }
                }
            }
            .photosPicker(isPresented: $showStepPhotoPicker, selection: $stepPhotoPickerItem, matching: .images)
            .onChange(of: stepPhotoPickerItem) { _, newItem in
                guard let newItem, let targetId = activeStepPhotoTargetId else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let img = UIImage(data: data) {
                        await MainActor.run {
                            if let idx = stepItems.firstIndex(where: { $0.id == targetId }) {
                                stepItems[idx].pickedUIImage = img
                            }
                            stepPhotoPickerItem = nil
                        }
                    }
                }
            }
        }
    }
    
    // MARK: 1. 封面图编辑区
    private var coverSection: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let picked = pickedCoverUIImage {
                        Image(uiImage: picked)
                            .resizable()
                            .scaledToFill()
                    } else {
                        DishImageView(coverImageName)
                            .scaledToFill()
                    }
                }
                .frame(width: 156, height: 156)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white, lineWidth: 5))
                .shadow(color: Color.black.opacity(0.14), radius: 14, y: 6)
                
                PhotosPicker(selection: $coverPhotoPickerItem, matching: .images) {
                    HStack(spacing: 5) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 12, weight: .bold))
                        Text("换封面")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color(red: 0.16, green: 0.14, blue: 0.13)))
                    .shadow(color: Color.black.opacity(0.20), radius: 6, y: 3)
                }
                .offset(x: 6, y: -4)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 6)
    }
    
    // MARK: 2. 基本信息编辑区
    private var basicInfoSection: some View {
        editorCard(title: "基本信息", icon: "doc.text.fill", accent: Color(red: 0.22, green: 0.20, blue: 0.18)) {
            VStack(spacing: 12) {
                labeledField("菜谱名称") {
                    TextField("例如：番茄肥牛煲", text: $name)
                        .font(.system(size: 15, weight: .semibold))
                }
                labeledField("一句话卖点") {
                    TextField("例如：酸甜浓郁 · 拌饭神器", text: $subtitle)
                        .font(.system(size: 14))
                }
                labeledField("风味介绍") {
                    TextField("描述口感与风味特色...", text: $descriptionText, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.system(size: 13.5))
                }
                
                HStack(spacing: 10) {
                    labeledField("所属分类") {
                        Picker("分类", selection: $selectedCategoryId) {
                            ForEach(dataManager.categories) { cat in
                                Text(cat.name).tag(cat.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    labeledField("难度") {
                        Picker("难度", selection: $difficulty) {
                            Text("简单").tag("简单")
                            Text("适中").tag("适中")
                            Text("进阶").tag("进阶")
                        }
                        .pickerStyle(.segmented)
                    }
                }
                
                HStack(spacing: 10) {
                    labeledField("烹饪用时") {
                        TextField("如 20分钟", text: $cookingTime)
                            .font(.system(size: 14))
                    }
                    labeledField("热量估算") {
                        TextField("如 580大卡", text: $calories)
                            .font(.system(size: 14))
                    }
                }
            }
        }
    }
    
    // MARK: 3. 主料 / 辅料编辑区
    @ViewBuilder
    private func ingredientsSection(
        title: String,
        accentColor: Color,
        items: Binding<[EditableIngredient]>,
        addLabel: String
    ) -> some View {
        editorCard(title: title, icon: "basket.fill", accent: accentColor) {
            VStack(spacing: 10) {
                ForEach(items) { $item in
                    HStack(spacing: 8) {
                        TextField("食材名", text: $item.name)
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        
                        TextField("用量", text: $item.amount)
                            .font(.system(size: 13.5))
                            .frame(width: 96)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        
                        Button(action: {
                            let targetId = item.id
                            withAnimation { items.wrappedValue.removeAll { $0.id == targetId } }
                        }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 18))
                                .foregroundColor(.red.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }
                }
                
                Button(action: {
                    withAnimation {
                        items.wrappedValue.append(EditableIngredient(name: "", amount: "", english: "", imageName: ""))
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                        Text(addLabel)
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(accentColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(accentColor.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
    
    // MARK: 4. 调料编辑区
    private var seasoningsSection: some View {
        editorCard(title: "调料", icon: "drop.fill", accent: RecipeSectionStyle.seasoningColor) {
            VStack(spacing: 10) {
                ForEach($seasoningItems) { $item in
                    HStack(spacing: 8) {
                        TextField("调料名", text: $item.name)
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        
                        TextField("用量(如2勺)", text: $item.amount)
                            .font(.system(size: 13.5))
                            .frame(width: 96)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        
                        Button(action: {
                            let targetId = item.id
                            withAnimation { seasoningItems.removeAll { $0.id == targetId } }
                        }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 18))
                                .foregroundColor(.red.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }
                }
                
                Button(action: {
                    let nextColor = seasoningPalette[seasoningItems.count % seasoningPalette.count]
                    withAnimation {
                        seasoningItems.append(EditableSeasoning(name: "", amount: "1勺", english: "Seasoning", ratio: 0.45, colorHex: nextColor))
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                        Text("添加调料")
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(RecipeSectionStyle.seasoningColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(RecipeSectionStyle.seasoningColor.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
    
    // MARK: 5. 备菜 & 制作全流程编辑区
    private var stepsSection: some View {
        editorCard(title: "制作流程（备菜 / 制作）", icon: "flame.fill", accent: RecipeSectionStyle.mainColor) {
            VStack(spacing: 14) {
                ForEach(Array(stepItems.enumerated()), id: \.element.id) { idx, step in
                    let isPrep = (step.stage == "prep")
                    let stageColor = isPrep ? RecipeSectionStyle.auxiliaryColor : RecipeSectionStyle.mainColor
                    
                    VStack(alignment: .leading, spacing: 10) {
                        // 顶部控制栏：序号 + 备菜/制作切换 + 上下调序 + 删除
                        HStack(spacing: 8) {
                            Text(String(format: "%02d", idx + 1))
                                .font(.system(size: 14, weight: .heavy, design: .rounded))
                                .foregroundColor(stageColor)
                            
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                stepItems[idx].stage = isPrep ? "cook" : "prep"
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: isPrep ? "leaf.fill" : "flame.fill")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text(isPrep ? "备菜准备" : "下锅制作")
                                        .font(.system(size: 11.5, weight: .bold))
                                    Image(systemName: "arrow.left.arrow.right")
                                        .font(.system(size: 9))
                                }
                                .foregroundColor(stageColor)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(Capsule().fill(stageColor.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            
                            Spacer()
                            
                            Button(action: {
                                guard idx > 0 else { return }
                                withAnimation { stepItems.swapAt(idx, idx - 1) }
                            }) {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(idx > 0 ? .secondary : .secondary.opacity(0.25))
                                    .frame(width: 26, height: 26)
                                    .background(Circle().fill(Color(uiColor: .secondarySystemBackground)))
                            }
                            .disabled(idx == 0)
                            .buttonStyle(.plain)
                            
                            Button(action: {
                                guard idx < stepItems.count - 1 else { return }
                                withAnimation { stepItems.swapAt(idx, idx + 1) }
                            }) {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(idx < stepItems.count - 1 ? .secondary : .secondary.opacity(0.25))
                                    .frame(width: 26, height: 26)
                                    .background(Circle().fill(Color(uiColor: .secondarySystemBackground)))
                            }
                            .disabled(idx == stepItems.count - 1)
                            .buttonStyle(.plain)
                            
                            Button(action: {
                                let targetId = step.id
                                withAnimation { stepItems.removeAll { $0.id == targetId } }
                            }) {
                                Image(systemName: "trash")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.red.opacity(0.75))
                                    .frame(width: 26, height: 26)
                                    .background(Circle().fill(Color.red.opacity(0.08)))
                            }
                            .buttonStyle(.plain)
                        }
                        
                        // 步骤图 + 步骤说明文字
                        HStack(alignment: .top, spacing: 10) {
                            Button(action: {
                                activeStepPhotoTargetId = step.id
                                showStepPhotoPicker = true
                            }) {
                                ZStack(alignment: .bottomTrailing) {
                                    Group {
                                        if let picked = step.pickedUIImage {
                                            Image(uiImage: picked)
                                                .resizable()
                                                .scaledToFill()
                                        } else if !step.imageName.isEmpty {
                                            DishImageView(step.imageName)
                                                .scaledToFill()
                                        } else {
                                            ZStack {
                                                Color(uiColor: .secondarySystemBackground)
                                                Image(systemName: "photo.badge.plus")
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                    }
                                    .frame(width: 82, height: 64)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    
                                    Image(systemName: "camera.fill")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(4)
                                        .background(Circle().fill(Color.black.opacity(0.62)))
                                        .padding(4)
                                }
                            }
                            .buttonStyle(.plain)
                            
                            TextField("输入该步骤的具体操作与火候时长...", text: $stepItems[idx].text, axis: .vertical)
                                .lineLimit(2...6)
                                .font(.system(size: 13.5))
                                .padding(9)
                                .background(Color(uiColor: .secondarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(12)
                    .background(Color(red: 0.985, green: 0.982, blue: 0.976))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(stageColor.opacity(0.22), lineWidth: 1)
                    )
                }
                
                HStack(spacing: 10) {
                    Button(action: {
                        withAnimation {
                            stepItems.append(EditableStep(stage: "prep", text: "", imageName: coverImageName))
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle.fill")
                            Text("添加备菜步骤")
                        }
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(RecipeSectionStyle.auxiliaryColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RecipeSectionStyle.auxiliaryColor.opacity(0.11))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    
                    Button(action: {
                        withAnimation {
                            stepItems.append(EditableStep(stage: "cook", text: "", imageName: coverImageName))
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle.fill")
                            Text("添加制作步骤")
                        }
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(RecipeSectionStyle.mainColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RecipeSectionStyle.mainColor.opacity(0.11))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
    
    // MARK: 6. 主厨贴士编辑区
    private var notesSection: some View {
        editorCard(title: "主厨贴士 (Tips)", icon: "lightbulb.fill", accent: .orange) {
            VStack(spacing: 10) {
                ForEach($noteItems) { $note in
                    HStack(alignment: .top, spacing: 8) {
                        TextField("填写火候、去腥或避坑小技巧...", text: $note.text, axis: .vertical)
                            .lineLimit(1...4)
                            .font(.system(size: 13.5))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        
                        Button(action: {
                            let targetId = note.id
                            withAnimation { noteItems.removeAll { $0.id == targetId } }
                        }) {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 18))
                                .foregroundColor(.red.opacity(0.75))
                                .padding(.top, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                
                Button(action: {
                    withAnimation { noteItems.append(EditableNote(text: "")) }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                        Text("添加主厨贴士")
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.orange.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
    
    // MARK: Helper Builders
    @ViewBuilder
    private func editorCard<Content: View>(
        title: String,
        icon: String,
        accent: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(accent)
                Text(title)
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundColor(accent)
            }
            content()
        }
        .padding(16)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.04), radius: 8, y: 3)
    }
    
    @ViewBuilder
    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)
            content()
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
    
    // MARK: Save Action
    private func commitEdits() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        
        var finalCoverName = coverImageName
        if let newCover = pickedCoverUIImage,
           let savedFile = RecipeDataManager.saveEditedImage(newCover, prefix: "edited_cover_\(originalDish.id.prefix(6))") {
            finalCoverName = savedFile
        }
        
        let finalMain: [DishIngredientItem] = mainItems.compactMap { item in
            let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let mapped = IngredientIconMapper.shared.lookup(name: trimmed, category: .main)
            let resolvedIcon = mapped.iconName ?? item.imageName
            return DishIngredientItem(
                name: trimmed,
                english: item.english.isEmpty ? "Main" : item.english,
                amount: item.amount.trimmingCharacters(in: .whitespacesAndNewlines),
                imageName: resolvedIcon
            )
        }
        
        let finalAux: [DishIngredientItem] = auxItems.compactMap { item in
            let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let mapped = IngredientIconMapper.shared.lookup(name: trimmed, category: .auxiliary)
            let resolvedIcon = mapped.iconName ?? item.imageName
            return DishIngredientItem(
                name: trimmed,
                english: item.english.isEmpty ? "Side" : item.english,
                amount: item.amount.trimmingCharacters(in: .whitespacesAndNewlines),
                imageName: resolvedIcon
            )
        }
        
        let finalSeasonings: [DishSeasoningItem] = seasoningItems.enumerated().compactMap { idx, item in
            let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let amt = item.amount.trimmingCharacters(in: .whitespacesAndNewlines)
            let ratio: Double = amt.contains("3") ? 1.0 : (amt.contains("2") ? 0.78 : (amt.contains("1") ? 0.45 : item.ratio))
            return DishSeasoningItem(
                name: trimmed,
                english: item.english.isEmpty ? "Seasoning" : item.english,
                amount: amt.isEmpty ? "适量" : amt,
                ratio: ratio,
                colorHex: item.colorHex == 0 ? seasoningPalette[idx % seasoningPalette.count] : item.colorHex
            )
        }
        
        // 保持备菜在前、制作在后，自动顺延序号
        let nonEmptySteps = stepItems.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let orderedSteps = nonEmptySteps.filter { $0.stage == "prep" } + nonEmptySteps.filter { $0.stage != "prep" }
        let finalSteps: [DishStepItem] = orderedSteps.enumerated().map { idx, st in
            var stepImgName = st.imageName.isEmpty ? finalCoverName : st.imageName
            if let pickedImg = st.pickedUIImage,
               let savedStepFile = RecipeDataManager.saveEditedImage(pickedImg, prefix: "edited_step_\(originalDish.id.prefix(6))_\(idx + 1)") {
                stepImgName = savedStepFile
            }
            return DishStepItem(
                number: String(format: "%02d", idx + 1),
                text: st.text.trimmingCharacters(in: .whitespacesAndNewlines),
                imageName: stepImgName,
                stage: st.stage
            )
        }
        
        let finalNotes = noteItems
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        
        let allIngNames = finalMain.map(\.name) + finalAux.map(\.name)
        let updatedDish = Dish(
            id: originalDish.id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            englishName: originalDish.englishName,
            categoryId: selectedCategoryId,
            imageName: finalCoverName,
            subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
            description: descriptionText.trimmingCharacters(in: .whitespacesAndNewlines),
            tag: originalDish.tag,
            rating: originalDish.rating,
            cookingTime: cookingTime.trimmingCharacters(in: .whitespacesAndNewlines),
            calories: calories.trimmingCharacters(in: .whitespacesAndNewlines),
            ingredients: allIngNames.isEmpty ? originalDish.ingredients : allIngNames,
            flavor: originalDish.flavor,
            customMainIngredients: finalMain,
            customAuxiliaryIngredients: finalAux,
            customSeasonings: finalSeasonings,
            customSteps: finalSteps.isEmpty ? originalDish.stepList : finalSteps,
            customChefNotes: finalNotes,
            customDifficulty: difficulty,
            isAIGenerated: originalDish.isAIGenerated,
            sourceURL: originalDish.sourceURL
        )
        
        onSave(updatedDish)
        dismiss()
    }
}

// MARK: - 共用全屏「开始制作 / 步骤大图」纯白主题视图（菜谱详情 & 待入库共用同一套代码）
public struct CookingModeStepEntry: Identifiable {
    public let id = UUID()
    public let number: String
    public let text: String
    public let isPrepStage: Bool
    public let imageName: String?
    public let imageData: Data?
    
    public init(number: String, text: String, isPrepStage: Bool, imageName: String? = nil, imageData: Data? = nil) {
        self.number = number
        self.text = text
        self.isPrepStage = isPrepStage
        self.imageName = imageName
        self.imageData = imageData
    }
}

public struct CookingModeOverlayView: View {
    public let dishName: String
    public let steps: [CookingModeStepEntry]
    public let ingredientNames: [String]
    public let initialStepIndex: Int
    public let containerWidth: CGFloat
    public let safeTop: CGFloat
    public let safeBottom: CGFloat
    public let usesSystemSafeArea: Bool
    public let onClose: () -> Void
    
    @State private var showTimerDrawer: Bool = false
    @State private var pickerMinutes: Int = 5
    @State private var pickerSeconds: Int = 0
    @State private var timerTotalSeconds: Int = 0
    @State private var timerRemainingSeconds: Int = 0
    @State private var timerIsRunning: Bool = false
    @State private var timerFinished: Bool = false
    @State private var timerLabel: String = "烹饪计时"
    @State private var previewStepImage: CoverImagePreviewPayload? = nil
    private let cookingTimerTick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    
    public init(
        dishName: String,
        steps: [CookingModeStepEntry],
        ingredientNames: [String],
        initialStepIndex: Int = 0,
        containerWidth: CGFloat = UIScreen.main.bounds.width,
        safeTop: CGFloat = 54,
        safeBottom: CGFloat = 34,
        usesSystemSafeArea: Bool = false,
        onClose: @escaping () -> Void
    ) {
        self.dishName = dishName
        self.steps = steps
        self.ingredientNames = ingredientNames
        self.initialStepIndex = initialStepIndex
        self.containerWidth = containerWidth
        self.safeTop = safeTop
        self.safeBottom = safeBottom
        self.usesSystemSafeArea = usesSystemSafeArea
        self.onClose = onClose
    }
    
    public var body: some View {
        ZStack(alignment: .top) {
            Color.white
                .ignoresSafeArea()
            
            VStack(spacing: 0) {
                // Top Header Bar
                HStack(spacing: 12) {
                    HStack(spacing: 7) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(Color(red: 0.88, green: 0.34, blue: 0.20))
                        
                        Text(dishName)
                            .font(.system(size: 16.5, weight: .bold))
                            .foregroundColor(Color(red: 0.11, green: 0.11, blue: 0.12))
                            .lineLimit(1)
                    }
                    
                    Spacer()
                    
                    if timerTotalSeconds == 0 && !timerFinished {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            showTimerDrawer = true
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "timer")
                                    .font(.system(size: 14, weight: .semibold))
                                Text("计时")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .foregroundColor(Color(red: 0.84, green: 0.34, blue: 0.18))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color(red: 0.88, green: 0.34, blue: 0.20).opacity(0.09)))
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity)
                    }
                    
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Color(red: 0.22, green: 0.22, blue: 0.24))
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.black.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 22)
                .padding(.top, usesSystemSafeArea ? 8 : (max(54, safeTop) + 4))
                .padding(.bottom, 8)
                .background(
                    LinearGradient(
                        colors: [
                            Color.white,
                            Color.white.opacity(0.95),
                            Color.white.opacity(0.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)
                )
                .zIndex(20)
                
                if timerTotalSeconds > 0 || timerFinished {
                    sharedLiveTimerDock
                        .padding(.horizontal, 20)
                        .padding(.top, 2)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(19)
                }
                
                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 0) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                                let isPrep = step.isPrepStage
                                let stageTint = isPrep
                                    ? Color(red: 0.18, green: 0.56, blue: 0.38)
                                    : Color(red: 0.86, green: 0.34, blue: 0.18)
                                
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(step.number)
                                            .font(.system(size: 24, weight: .bold, design: .rounded))
                                            .foregroundColor(stageTint)
                                        
                                        Text(isPrep ? "备菜准备" : "下锅制作")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(Color(red: 0.45, green: 0.45, blue: 0.48))
                                        
                                        Spacer()
                                        
                                        Text("\(idx + 1) / \(steps.count)")
                                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                                            .foregroundColor(Color.black.opacity(0.32))
                                    }
                                    
                                    let hasMedia = (step.imageData != nil) || !((step.imageName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    if hasMedia {
                                        let mediaWidth = max(240, min(containerWidth - 44, 348))
                                        stepMediaView(for: step, width: mediaWidth)
                                            .frame(maxWidth: .infinity, alignment: .center)
                                    }
                                    
                                    Text(RecipeSectionStyle.highlightedStepText(
                                        step.text,
                                        ingredientNames: ingredientNames,
                                        baseFont: .system(size: 17, weight: .regular),
                                        highlightFont: .system(size: 17.5, weight: .heavy),
                                        baseColor: Color(red: 0.28, green: 0.28, blue: 0.30),
                                        highlightColor: Color(red: 0.08, green: 0.08, blue: 0.10)
                                    ))
                                        .lineSpacing(6.5)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.top, idx == 0 ? 8 : 18)
                                .padding(.bottom, 18)
                                .id("shared_step_gallery_\(idx)")
                                
                                if idx < steps.count - 1 {
                                    Rectangle()
                                        .fill(Color.black.opacity(0.07))
                                        .frame(height: 0.5)
                                }
                            }
                            
                            Text("右滑或点右上角收起")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(Color.black.opacity(0.30))
                                .padding(.top, 12)
                                .padding(.bottom, max(44, safeBottom + 28))
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 0)
                    }
                    .onAppear {
                        let clamped = max(0, min(initialStepIndex, max(0, steps.count - 1)))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                scrollProxy.scrollTo("shared_step_gallery_\(clamped)", anchor: .top)
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showTimerDrawer) {
            sharedTimerDrawer
                .presentationDetents([.height(396)])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                .presentationBackground(Color.white)
        }
        .onReceive(cookingTimerTick) { _ in
            guard timerIsRunning, timerRemainingSeconds > 0 else { return }
            timerRemainingSeconds -= 1
            if timerRemainingSeconds <= 0 {
                timerIsRunning = false
                timerFinished = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                AudioServicesPlaySystemSound(1005)
            }
        }
        .fullScreenCover(item: $previewStepImage) { payload in
            FullscreenCoverImageViewer(uiImage: payload.image) {
                previewStepImage = nil
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .onEnded { val in
                    if val.translation.width > 55 && val.translation.width > abs(val.translation.height) * 0.85 {
                        onClose()
                    }
                }
        )
    }
    
    @ViewBuilder
    private func stepMediaView(for step: CookingModeStepEntry, width: CGFloat) -> some View {
        let resolvedImage: UIImage? = {
            if let data = step.imageData, let img = UIImage(data: data) {
                return img
            }
            if let name = step.imageName, !name.isEmpty {
                return DishImageLoader.uiImage(for: name) ?? UIImage(named: name)
            }
            return nil
        }()
        
        if let img = resolvedImage, img.size.width > 0, img.size.height > 0 {
            let naturalHeight = width * (img.size.height / img.size.width)
            let visibleHeight = naturalHeight * 0.90 // 保持宽度和底部不变，仅裁掉顶部 10%
            Image(uiImage: img)
                .resizable()
                .scaledToFit()
                .frame(width: width, height: naturalHeight)
                .frame(width: width, height: visibleHeight, alignment: .bottom)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: Color.black.opacity(0.10), radius: 14, y: 6)
                .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onTapGesture {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    previewStepImage = CoverImagePreviewPayload(image: img)
                }
        } else if let name = step.imageName, !name.isEmpty {
            DishImageView(name)
                .scaledToFit()
                .frame(width: width)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: Color.black.opacity(0.10), radius: 14, y: 6)
        }
    }
    
    private func formattedClock(_ totalSec: Int) -> String {
        let clamped = max(0, totalSec)
        let hrs = clamped / 3600
        let mins = (clamped % 3600) / 60
        let secs = clamped % 60
        return hrs > 0 ? String(format: "%d:%02d:%02d", hrs, mins, secs) : String(format: "%02d:%02d", mins, secs)
    }
    
    private var timerProgress: CGFloat {
        guard timerTotalSeconds > 0 else { return 0 }
        return CGFloat(timerRemainingSeconds) / CGFloat(timerTotalSeconds)
    }
    
    private func startTimer(seconds: Int) {
        guard seconds > 0 else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            timerTotalSeconds = seconds
            timerRemainingSeconds = seconds
            timerLabel = "烹饪计时"
            timerFinished = false
            timerIsRunning = true
            showTimerDrawer = false
        }
    }
    
    private var sharedLiveTimerDock: some View {
        let dockColors: [Color] = {
            if timerFinished {
                return [Color(red: 0.93, green: 0.97, blue: 0.94), Color(red: 0.86, green: 0.94, blue: 0.89)]
            } else if timerIsRunning {
                return [Color(red: 0.996, green: 0.965, blue: 0.925), Color(red: 0.976, green: 0.914, blue: 0.835)]
            } else {
                return [Color(red: 0.965, green: 0.957, blue: 0.941), Color(red: 0.929, green: 0.918, blue: 0.894)]
            }
        }()
        let accentColor: Color = {
            if timerFinished {
                return Color(red: 0.16, green: 0.52, blue: 0.35)
            } else if timerIsRunning {
                return Color(red: 0.84, green: 0.36, blue: 0.17)
            } else {
                return Color(red: 0.44, green: 0.41, blue: 0.38)
            }
        }()
        let ringGradient = AngularGradient(
            colors: timerFinished
                ? [Color(red: 0.24, green: 0.66, blue: 0.45), Color(red: 0.14, green: 0.48, blue: 0.32), Color(red: 0.24, green: 0.66, blue: 0.45)]
                : (timerIsRunning
                   ? [Color(red: 0.95, green: 0.55, blue: 0.26), Color(red: 0.84, green: 0.33, blue: 0.16), Color(red: 0.95, green: 0.55, blue: 0.26)]
                   : [Color(red: 0.54, green: 0.51, blue: 0.48), Color(red: 0.44, green: 0.41, blue: 0.38)]),
            center: .center
        )
        let strokeColor: Color = {
            if timerFinished {
                return Color(red: 0.18, green: 0.56, blue: 0.38).opacity(0.28)
            } else if timerIsRunning {
                return Color(red: 0.88, green: 0.52, blue: 0.28).opacity(0.28)
            } else {
                return Color.black.opacity(0.08)
            }
        }()
        let shadowTint: Color = {
            if timerFinished {
                return Color(red: 0.16, green: 0.48, blue: 0.32).opacity(0.12)
            } else if timerIsRunning {
                return Color(red: 0.78, green: 0.42, blue: 0.18).opacity(0.13)
            } else {
                return Color.black.opacity(0.06)
            }
        }()

        return HStack(spacing: 13) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.72))
                    .frame(width: 42, height: 42)
                Circle()
                    .stroke(accentColor.opacity(0.15), lineWidth: 3.2)
                    .frame(width: 42, height: 42)
                Circle()
                    .trim(from: 0, to: timerFinished ? 1.0 : timerProgress)
                    .stroke(
                        ringGradient,
                        style: StrokeStyle(lineWidth: 3.2, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 42, height: 42)
                    .animation(.linear(duration: 0.9), value: timerRemainingSeconds)
                
                Image(systemName: timerFinished ? "bell.fill" : (timerIsRunning ? "flame.fill" : "pause.fill"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(accentColor)
            }
            
            VStack(alignment: .leading, spacing: 2) {
                Text(timerFinished ? "时间到 · 可以查看锅里啦" : (timerIsRunning ? "\(timerLabel) · 进行中" : "\(timerLabel) · 已暂停"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(accentColor)
                Text(timerFinished ? "00:00" : formattedClock(timerRemainingSeconds))
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(red: 0.13, green: 0.11, blue: 0.10))
            }
            
            Spacer()
            
            if !timerFinished {
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    timerTotalSeconds += 60
                    timerRemainingSeconds += 60
                }) {
                    Text("+1分")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color(red: 0.28, green: 0.24, blue: 0.21))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.86))
                                .overlay(Capsule().stroke(Color.black.opacity(0.06), lineWidth: 0.6))
                        )
                }
                .buttonStyle(.plain)
                
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    timerIsRunning.toggle()
                }) {
                    Image(systemName: timerIsRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: timerIsRunning
                                            ? [Color(red: 0.93, green: 0.48, blue: 0.23), Color(red: 0.83, green: 0.32, blue: 0.16)]
                                            : [Color(red: 0.34, green: 0.31, blue: 0.29), Color(red: 0.24, green: 0.22, blue: 0.20)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        )
                        .shadow(color: accentColor.opacity(0.25), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
            }
            
            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    timerIsRunning = false
                    timerFinished = false
                    timerTotalSeconds = 0
                    timerRemainingSeconds = 0
                }
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(red: 0.42, green: 0.39, blue: 0.36))
                    .frame(width: 30, height: 30)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(0.80))
                            .overlay(Circle().stroke(Color.black.opacity(0.06), lineWidth: 0.6))
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: dockColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.75), lineWidth: 1.0)
                        .padding(0.8)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(strokeColor, lineWidth: 0.9)
                )
                .shadow(color: shadowTint, radius: 14, y: 6)
        )
    }
    
    private var sharedTimerDrawer: some View {
        let presets: [(String, Int)] = [
            ("1 分钟", 60), ("3 分钟", 180), ("5 分钟", 300),
            ("10 分钟", 600), ("15 分钟", 900), ("30 分钟", 1800)
        ]
        let selectedTotal = pickerMinutes * 60 + pickerSeconds
        
        return VStack(spacing: 18) {
            HStack(spacing: 18) {
                VStack(spacing: 8) {
                    stepperBtn("+1 分") { pickerMinutes = min(180, pickerMinutes + 1) }
                    stepperBtn("-1 分") { pickerMinutes = max(0, pickerMinutes - 1) }
                }
                
                ZStack {
                    Circle()
                        .fill(Color(red: 0.975, green: 0.97, blue: 0.96))
                        .frame(width: 132, height: 132)
                    Circle()
                        .stroke(
                            AngularGradient(
                                colors: [Color(red: 0.94, green: 0.56, blue: 0.24), Color(red: 0.86, green: 0.32, blue: 0.20), Color(red: 0.94, green: 0.56, blue: 0.24)],
                                center: .center
                            ),
                            lineWidth: 4
                        )
                        .frame(width: 132, height: 132)
                    VStack(spacing: 3) {
                        Text(formattedClock(selectedTotal))
                            .font(.system(size: 30, weight: .heavy, design: .monospaced))
                            .foregroundColor(Color(red: 0.10, green: 0.10, blue: 0.12))
                        Text("倒计时")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(Color(red: 0.48, green: 0.45, blue: 0.42))
                    }
                }
                
                VStack(spacing: 8) {
                    stepperBtn("+15 秒") {
                        let next = selectedTotal + 15
                        pickerMinutes = min(180, next / 60)
                        pickerSeconds = next % 60
                    }
                    stepperBtn("-15 秒") {
                        let next = max(0, selectedTotal - 15)
                        pickerMinutes = next / 60
                        pickerSeconds = next % 60
                    }
                }
            }
            
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(presets, id: \.1) { title, sec in
                    let isSelected = (selectedTotal == sec)
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        pickerMinutes = sec / 60
                        pickerSeconds = sec % 60
                    }) {
                        Text(title)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(isSelected ? .white : Color(red: 0.22, green: 0.22, blue: 0.24))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isSelected ? Color(red: 0.86, green: 0.34, blue: 0.18) : Color(red: 0.955, green: 0.952, blue: 0.945))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isSelected ? Color.clear : Color.black.opacity(0.06), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            
            Button(action: { startTimer(seconds: max(15, selectedTotal)) }) {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text(selectedTotal > 0 ? "开始 \(RecipeSectionStyle.formatDurationBadge(seconds: selectedTotal)) 倒计时" : "请先选择时长")
                        .font(.system(size: 15.5, weight: .bold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    LinearGradient(
                        colors: selectedTotal > 0
                            ? [Color(red: 0.90, green: 0.38, blue: 0.22), Color(red: 0.80, green: 0.26, blue: 0.16)]
                            : [Color.black.opacity(0.18), Color.black.opacity(0.14)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(Capsule())
                .shadow(color: Color(red: 0.86, green: 0.32, blue: 0.18).opacity(selectedTotal > 0 ? 0.28 : 0), radius: 12, y: 6)
            }
            .disabled(selectedTotal <= 0)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.white.ignoresSafeArea())
    }
    
    @ViewBuilder
    private func stepperBtn(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        }) {
            Text(label)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Color(red: 0.20, green: 0.20, blue: 0.22))
                .frame(width: 64, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(red: 0.955, green: 0.952, blue: 0.945))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 0.8)
                )
        }
        .buttonStyle(.plain)
    }
}


