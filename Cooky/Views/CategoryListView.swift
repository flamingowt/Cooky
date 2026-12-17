import SwiftUI
import UIKit
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

private class HomeDisplayLinkDriver: NSObject {
    private var displayLink: CADisplayLink?
    weak var scrollView: UIScrollView?
    var onTick: (() -> Void)?
    
    func start(onTick: @escaping () -> Void) {
        stop()
        self.onTick = onTick
        let dl = CADisplayLink(target: self, selector: #selector(handleTick))
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }
    
    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        onTick = nil
    }
    
    @objc private func handleTick() {
        onTick?()
    }
    
    deinit {
        stop()
    }
}

public struct CategoryListView: View {
    @ObservedObject private var dataManager = RecipeDataManager.shared
    @Binding public var selectedCategory: DishCategory?
    public let selectedDishId: String?
    public let onSelectDish: (Dish, CGRect) -> Void
    public let onTapMore: () -> Void
    public var onGoToCalendar: (() -> Void)? = nil
    
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("cooky_last_clipboard_link_text") private var lastPromptedClipboardLink: String = ""
    @AppStorage("cooky_has_seen_first_run_coach_v1") private var hasSeenFirstRunCoach: Bool = false
    @State private var showFirstRunCoach: Bool = false
    @State private var searchText: String = ""
    @State private var searchCardFrames: [String: CGRect] = [:]
    @FocusState private var isSearchFocused: Bool
    @State private var coachScrollTarget: String? = nil
    @State private var firstCategoryCardFrame: CGRect = .zero
    @State private var addCategoryCardFrame: CGRect = .zero
    @AppStorage("cooky_last_clipboard_change_count") private var lastCheckedPasteboardChangeCount: Int = -1
    @State private var detectedClipboardLink: String? = nil
    @State private var showClipboardEnvelope: Bool = false
    @State private var openedImportFromClipboard: Bool = false
    private static var hasCheckedClipboardOnColdLaunch: Bool = false

    @Namespace private var animationNamespace
    @State private var activeCategory: DishCategory
    @State private var activeCategoryFrame: CGRect = .zero
    @State private var activeFannedDeckCenter: CGPoint = .zero
    @State private var isExpanded: Bool
    @State private var isOverlayActive: Bool
    @State private var showAddCategorySheet: Bool = false
    @State private var showImportRecipeSheet: Bool = false
    @State private var isGooeyMenuOpen: Bool = false
    @State private var showCameraCapture: Bool = false
    @State private var showAlbumPicker: Bool = false
    @State private var selectedPhotosItems: [PhotosPickerItem] = []
    @State private var showPendingQueueSheet: Bool = false
    @ObservedObject private var queueManager = PendingRecipeQueueManager.shared
    @State private var draggedCategoryId: String? = nil
    @State private var isSettlingCategoryDrag: Bool = false
    @State private var dragSessionToken: UUID = UUID()
    @State private var dragStartIndex: Int = 0
    @State private var hoverIndex: Int = 0
    @State private var dragOffsetY: CGFloat = 0
    @State private var dragInitialTouchY: CGFloat = 0
    @State private var dragCurrentTouchY: CGFloat = 0
    @State private var dragInitialScrollY: CGFloat = 0
    @State private var homeDisplayLinkDriver = HomeDisplayLinkDriver()
    
    private let slotStep: CGFloat = 302
    
    public init(
        categories: [DishCategory] = [],
        selectedCategory: Binding<DishCategory?>,
        selectedDishId: String? = nil,
        onSelectDish: @escaping (Dish, CGRect) -> Void,
        onTapMore: @escaping () -> Void,
        onGoToCalendar: (() -> Void)? = nil
    ) {
        self._selectedCategory = selectedCategory
        self.selectedDishId = selectedDishId
        self.onSelectDish = onSelectDish
        self.onTapMore = onTapMore
        self.onGoToCalendar = onGoToCalendar
        
        let initialList = RecipeDataManager.shared.categories
        let initialCategory = selectedCategory.wrappedValue ?? (initialList.first ?? DishCategory.sampleCategories[0])
        let initiallyExpanded = selectedCategory.wrappedValue != nil
        self._activeCategory = State(initialValue: initialCategory)
        self._isExpanded = State(initialValue: initiallyExpanded)
        self._isOverlayActive = State(initialValue: initiallyExpanded)
    }
    
    public var body: some View {
        ZStack(alignment: .top) {
            // Background (tap to exit edit mode)
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    if dataManager.isEditing {
                        dataManager.exitEditMode()
                    }
                }
            
            // Layer 1: Normal Category Cards List (Scrollable, never unmounted)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 18) {
                    // Header: xxx.de私厨 (保持原版宋体 + .de + 家味印章排版风格，动态同步用户名) + 右上角操作区
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 6) {
                            BrandTitleLogoView(nickname: dataManager.userNickname)
                            
                            let totalDishes = dataManager.categories.reduce(0) { $0 + $1.dishes.count }
                            Text("\(dataManager.categories.count) 大分类 · 精选 \(totalDishes) 款风味佳肴")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                        }
                        
                        Spacer()
                        
                        // Top Right: Done button in edit mode, OR Plus + Calendar swipe indicator normally
                        ZStack(alignment: .trailing) {
                            if dataManager.isEditing {
                                Button(action: {
                                    dataManager.exitEditMode()
                                }) {
                                    Text("完成")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .background(Color.primary)
                                        .clipShape(Capsule())
                                        .shadow(color: Color.black.opacity(0.12), radius: 6, y: 2)
                                }
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                            } else {
                                // Top Right Controls: Plus '+' Button (Gooey Menu) + Pending Queue Icon + Chevron swipe-right indicator
                                HStack(spacing: 8) {
                                    // Plus button anchor (actual GooeyImportMenu floats above via overlayPreferenceValue)
                                    Color.clear
                                        .frame(width: 40, height: 40)
                                        .anchorPreference(key: PlusButtonAnchorKey.self, value: .bounds) { $0 }
                                        .background(
                                            GeometryReader { geo in
                                                let frame = geo.frame(in: .global)
                                                Color.clear
                                                    .onAppear { OnboardingAnchorStore.shared.updatePlusFrame(frame) }
                                                    .onChange(of: frame) { _, newFrame in
                                                        OnboardingAnchorStore.shared.updatePlusFrame(newFrame)
                                                    }
                                            }
                                        )
                                    
                                    // Queue Button with pending count badge (加号右边新增待入库队列图标)
                                    ZStack(alignment: .topTrailing) {
                                        FrostedCircleButton(iconName: "tray.full", size: 40, iconSize: 17) {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            AnalyticsManager.shared.track(eventName: "pending_entry_click", properties: [
                                                "pending_count": queueManager.pendingItems.count
                                            ])
                                            showPendingQueueSheet = true
                                        }
                                        
                                        if queueManager.badgeCount > 0 {
                                            Text("\(queueManager.badgeCount)")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundColor(.white)
                                                .frame(minWidth: 16, minHeight: 16)
                                                .padding(.horizontal, 3)
                                                .background(Color.red)
                                                .clipShape(Capsule())
                                                .offset(x: 2, y: -2)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                }
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                            }
                        }
                        .offset(y: 10) // 首页加号往下移一点
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 6)
                    .opacity(isExpanded ? 0.0 : 1.0)
                    .id("category_top_header")
                    
                    // Search Bar & Categories / Search Results (Gooey 菜单展开时整体顺滑下移留出空间，收起时平滑回弹)
                    VStack(spacing: 16) {
                        if !isExpanded && !dataManager.isEditing {
                            homeSearchBar
                        }
                        
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isExpanded && !dataManager.isEditing {
                            homeSearchResultsView
                        } else {
                            VStack(spacing: 18) {
                        ForEach(Array(dataManager.categories.enumerated()), id: \.element.id) { index, category in
                        let isBeingDragged = (draggedCategoryId == category.id)
                        let visualShiftY = calculateCategoryVisualShift(index: index, categoryId: category.id)
                        
                        CategoryCardView(
                            category: category,
                            animationNamespace: animationNamespace,
                            isActiveCategory: activeCategory.id == category.id,
                            isExpanded: isExpanded,
                            hideStaticFanCards: isOverlayActive,
                            isEditing: dataManager.isEditing,
                            isDragging: isBeingDragged,
                            index: index,
                            action: {
                                AnalyticsManager.shared.track(eventName: "category_card_click", properties: [
                                    "category_id": category.id,
                                    "category_name": category.name,
                                    "dish_count": category.dishes.count
                                ])
                                expandCategory(category)
                            },
                            actionWithFrame: { frame, fanCenter in
                                AnalyticsManager.shared.track(eventName: "category_card_click", properties: [
                                    "category_id": category.id,
                                    "category_name": category.name,
                                    "dish_count": category.dishes.count
                                ])
                                expandCategory(category, frame: frame, fanDeckCenter: fanCenter)
                            },
                            onDelete: {
                                AnalyticsManager.shared.track(eventName: "category_edit_action", properties: [
                                    "action": "delete",
                                    "category_id": category.id
                                ])
                                dataManager.deleteCategory(id: category.id)
                            },
                            onLongPress: {
                                AnalyticsManager.shared.track(eventName: "category_edit_action", properties: [
                                    "action": "enter_edit",
                                    "category_id": category.id
                                ])
                                dataManager.enterEditMode()
                            },
                            onRename: { newName in
                                dataManager.renameCategory(id: category.id, newName: newName)
                                if activeCategory.id == category.id,
                                   let fresh = dataManager.categories.first(where: { $0.id == category.id }) {
                                    activeCategory = fresh
                                }
                            }
                        )
                        .offset(y: visualShiftY)
                        .scaleEffect(isBeingDragged && !isSettlingCategoryDrag ? 1.04 : 1.0)
                        .shadow(
                            color: (isBeingDragged && !isSettlingCategoryDrag) ? Color.black.opacity(0.22) : .clear,
                            radius: (isBeingDragged && !isSettlingCategoryDrag) ? 20 : 0,
                            y: (isBeingDragged && !isSettlingCategoryDrag) ? 10 : 0
                        )
                        .zIndex(isBeingDragged ? 999 : Double(50 - index))
                        .transition(.asymmetric(insertion: .opacity, removal: .scale(scale: 0.88).combined(with: .opacity)))
                        .background(
                            Group {
                                if index == 0 {
                                    GeometryReader { geo in
                                        let frame = geo.frame(in: .global)
                                        Color.clear
                                            .onAppear {
                                                firstCategoryCardFrame = frame
                                                OnboardingAnchorStore.shared.updateFirstCardFrame(frame)
                                            }
                                            .onChange(of: frame) { _, newFrame in
                                                firstCategoryCardFrame = newFrame
                                                OnboardingAnchorStore.shared.updateFirstCardFrame(newFrame)
                                            }
                                    }
                                }
                            }
                        )
                        .overlay {
                            ReorderableCardGestureView(
                                isEnabled: dataManager.isEditing && !isExpanded,
                                minimumPressDuration: 0.12,
                                allowsTitleBandTapPassthrough: true,
                                onLongPressBegan: { _ in },
                                onLongPressBeganWithScrollView: { touchLoc, sv in
                                    // 若上一次拖拽残留或正在收尾，先安全重置，防止永久卡死
                                    if draggedCategoryId != nil && draggedCategoryId != category.id {
                                        forceResetCategoryDragState()
                                    }
                                    guard !isSettlingCategoryDrag else { return }
                                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                    let liveIndex = dataManager.categories.firstIndex(where: { $0.id == category.id }) ?? index
                                    if let sv = sv {
                                        homeDisplayLinkDriver.scrollView = sv
                                    }
                                    let token = UUID()
                                    dragSessionToken = token
                                    isSettlingCategoryDrag = false
                                    dragStartIndex = liveIndex
                                    hoverIndex = liveIndex
                                    dragOffsetY = 0
                                    dragInitialTouchY = touchLoc.y
                                    dragCurrentTouchY = touchLoc.y
                                    dragInitialScrollY = sv?.contentOffset.y ?? 0
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                                        draggedCategoryId = category.id
                                    }
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    homeDisplayLinkDriver.start { [self] in
                                        onHomeDisplayLinkTick()
                                    }
                                },
                                onDragChanged: { touchLoc, _ in
                                    guard draggedCategoryId == category.id, !isSettlingCategoryDrag else { return }
                                    dragCurrentTouchY = touchLoc.y
                                    updateCategoryDragPositionAndSlot()
                                },
                                onDragEnded: {
                                    guard draggedCategoryId == category.id, !isSettlingCategoryDrag else { return }
                                    homeDisplayLinkDriver.stop()
                                    let token = dragSessionToken
                                    let maxIdx = max(0, dataManager.categories.count - 1)
                                    let from = min(max(0, dragStartIndex), maxIdx)
                                    let to = min(max(0, hoverIndex), maxIdx)
                                    let targetOffsetY = CGFloat(to - from) * slotStep
                                    
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                        isSettlingCategoryDrag = true
                                        dragOffsetY = targetOffsetY
                                    }
                                    
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                                        guard dragSessionToken == token else { return }
                                        var tx = Transaction()
                                        tx.disablesAnimations = true
                                        withTransaction(tx) {
                                            if from != to && from < dataManager.categories.count && to < dataManager.categories.count {
                                                dataManager.moveCategory(from: from, to: to, autoSave: true)
                                            }
                                            draggedCategoryId = nil
                                            isSettlingCategoryDrag = false
                                            dragOffsetY = 0
                                            hoverIndex = 0
                                            dragStartIndex = 0
                                        }
                                    }
                                },
                                onDragCancelled: {
                                    guard draggedCategoryId == category.id, !isSettlingCategoryDrag else { return }
                                    let token = dragSessionToken
                                    homeDisplayLinkDriver.stop()
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                        isSettlingCategoryDrag = true
                                        hoverIndex = dragStartIndex
                                        dragOffsetY = 0
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                                        guard dragSessionToken == token else { return }
                                        forceResetCategoryDragState()
                                    }
                                }
                            )
                            .allowsHitTesting(dataManager.isEditing && !isExpanded)
                        }
                    }
                    
                    // Empty Card with Big Double-Line Plus (Visible only in Edit Mode)
                    // Matches existing category cards exactly in size, corner radius, background, shadow & padding
                    if dataManager.isEditing && !isExpanded {
                        newCategoryEmptyCard
                            .background(
                                GeometryReader { geo in
                                    let frame = geo.frame(in: .global)
                                    Color.clear
                                        .onAppear {
                                            addCategoryCardFrame = frame
                                            OnboardingAnchorStore.shared.updateAddCategoryCardFrame(frame)
                                        }
                                        .onChange(of: frame) { _, newFrame in
                                            addCategoryCardFrame = newFrame
                                            OnboardingAnchorStore.shared.updateAddCategoryCardFrame(newFrame)
                                        }
                                }
                            )
                            .id("add_category_empty_card")
                    }
                            }
                        }
                    }
                    .offset(y: isGooeyMenuOpen ? 56 : 0)
                    .animation(.spring(response: 0.50, dampingFraction: 0.78), value: isGooeyMenuOpen)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
                .contentShape(Rectangle())
                .onTapGesture {
                    if dataManager.isEditing && draggedCategoryId == nil && !isSettlingCategoryDrag {
                        dataManager.exitEditMode()
                    }
                }
            }
            .scrollDisabled(isOverlayActive || draggedCategoryId != nil || isSettlingCategoryDrag)
            .onReceive(OnboardingAnchorStore.shared.$scrollCommand.compactMap { $0 }) { target in
                coachScrollTarget = target
            }
            .onChange(of: coachScrollTarget) { _, target in
                guard let target = target else { return }
                withAnimation(.easeInOut(duration: 0.36)) {
                    proxy.scrollTo(target, anchor: target == "add_category_empty_card" ? .bottom : .top)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    coachScrollTarget = nil
                }
            }
            }
            .sheet(isPresented: $showAddCategorySheet) {
                AddCategorySheet(dataManager: dataManager) {
                    showAddCategorySheet = false
                }
            }
            .onChange(of: selectedCategory) { _, newCat in
                if let cat = newCat, !isExpanded && !isOverlayActive {
                    expandCategory(cat)
                } else if newCat == nil && isExpanded {
                    collapseCategory()
                }
            }
            
            // Layer 1.5: Transparent backdrop to dismiss Gooey Import Menu on outside tap
            if isGooeyMenuOpen && !dataManager.isEditing && !isExpanded {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.76)) {
                            isGooeyMenuOpen = false
                        }
                    }
                    .zIndex(40)
            }
            
            // Layer 2: Persistent Expanded Category Detail View (never destroyed mid-animation)
            CategoryDetailView(
                category: dataManager.categories.first(where: { $0.id == activeCategory.id }) ?? activeCategory,
                sourceCategoryFrame: activeCategoryFrame,
                sourceFanDeckCenter: activeFannedDeckCenter,
                isExpanded: isExpanded,
                selectedDishId: selectedDishId,
                animationNamespace: animationNamespace,
                onBack: {
                    collapseCategory()
                },
                onSelectDish: { dish, frame in
                    onSelectDish(dish, frame)
                }
            )
            .opacity(isOverlayActive ? 1.0 : 0.0)
            .animation(nil, value: isOverlayActive)
            .allowsHitTesting(isExpanded)
            .zIndex(100)
        }
        .overlayPreferenceValue(PlusButtonAnchorKey.self) { anchor in
            GeometryReader { geo in
                if let anchor = anchor, !dataManager.isEditing && !isExpanded {
                    let rect = geo[anchor]
                    GooeyImportMenu(
                        isOpen: $isGooeyMenuOpen,
                        selectedPhotosItems: $selectedPhotosItems,
                        onSelectCamera: {
                            AnalyticsManager.shared.track(eventName: "import_click", properties: ["source": "camera", "entry": "fab"])
                            launchCameraCapture()
                        },
                        onSelectLink: {
                            AnalyticsManager.shared.track(eventName: "import_click", properties: ["source": "link", "entry": "fab"])
                            openedImportFromClipboard = false
                            showImportRecipeSheet = true
                        }
                    )
                    .position(x: rect.midX, y: rect.midY)
                }
            }
            .zIndex(50)
        }
        .fullScreenCover(isPresented: $showCameraCapture) {
            CameraCaptureView(
                onCaptureImage: { image in
                    Task {
                        await RecipeAIWorkflowManager.shared.processImages(images: [image], sourceTag: "相机拍照")
                    }
                },
                onCaptureVideo: { videoURL in
                    Task {
                        await RecipeAIWorkflowManager.shared.processVideo(url: videoURL, sourceTag: "相机录像")
                    }
                }
            )
            .ignoresSafeArea()
        }
        .photosPicker(
            isPresented: $showAlbumPicker,
            selection: $selectedPhotosItems,
            maxSelectionCount: 20,
            matching: .any(of: [.images, .videos]),
            photoLibrary: .shared()
        )
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyPromoDismissImport"))) { _ in
            showImportRecipeSheet = false
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyTriggerImport"))) { note in
            let source = note.userInfo?["source"] as? String ?? "link"
            AnalyticsManager.shared.track(eventName: "import_click", properties: ["source": source, "entry": "widget"])
            isGooeyMenuOpen = false
            switch source {
            case "camera":
                showCameraCapture = true
            case "album":
                showAlbumPicker = true
            default:
                openedImportFromClipboard = false
                showImportRecipeSheet = true
            }
        }
        .onChange(of: selectedPhotosItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.76)) {
                isGooeyMenuOpen = false
            }
            let picked = newItems
            selectedPhotosItems = []
            Task {
                for item in picked {
                    let isVideoType = item.supportedContentTypes.contains(where: {
                        $0.conforms(to: .movie) || $0.conforms(to: .video) || $0.conforms(to: .quickTimeMovie) || $0.conforms(to: .mpeg4Movie)
                    })
                    if isVideoType, let movie = try? await item.loadTransferable(type: VideoTransferable.self) {
                        await RecipeAIWorkflowManager.shared.processVideo(url: movie.url, sourceTag: "相册视频")
                        return
                    }
                }
                var loadedImages: [UIImage] = []
                for item in picked {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let img = PhotoStitchProcessor.downsampledImage(from: data, maxPixelSize: 1600) {
                        loadedImages.append(img)
                    }
                }
                if !loadedImages.isEmpty {
                    await RecipeAIWorkflowManager.shared.processImages(images: loadedImages, sourceTag: "相册照片")
                }
            }
        }
        .sheet(isPresented: $showImportRecipeSheet, onDismiss: {
            detectedClipboardLink = nil
            openedImportFromClipboard = false
        }) {
            RecipeImportSourcePickerSheet(
                startWithLinkEditor: true,
                prefilledLinkText: detectedClipboardLink,
                autoDetectedClipboardURL: openedImportFromClipboard
            )
            .presentationDetents([.height(420)])
            .presentationDragIndicator(.visible)
            .presentationBackground(Color(uiColor: .systemBackground))
        }
        .sheet(isPresented: $showPendingQueueSheet) {
            PendingRecipesSheetView()
                .presentationDetents([.fraction(0.85), .large])
                .presentationDragIndicator(.visible)
        }
        .overlay {
            if showClipboardEnvelope, let linkText = detectedClipboardLink {
                ClipboardLinkEnvelopeOverlay(
                    rawText: linkText,
                    onConfirmParse: {
                        let urlToProcess = linkText
                        showClipboardEnvelope = false
                        detectedClipboardLink = nil
                        AnalyticsManager.shared.track(eventName: "import_submit", properties: [
                            "kind": "link",
                            "source_tag": "链接导入",
                            "entry": "clipboard_envelope",
                            "link_domain": AnalyticsManager.extractDomain(from: urlToProcess)
                        ])
                        Task {
                            await RecipeAIWorkflowManager.shared.processLink(urlString: urlToProcess)
                        }
                    },
                    onEditLink: {
                        showClipboardEnvelope = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            showImportRecipeSheet = true
                        }
                    },
                    onDismiss: {
                        showClipboardEnvelope = false
                        detectedClipboardLink = nil
                    }
                )
                .zIndex(999)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // 仅在真正从后台/其他 App 切回前台时检测剪贴板，彻底避免日历切换、上滑手势或控制中心误触发
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                checkClipboardForSharedLink()
            }
        }
        .onAppear {
            MonitorManager.shared.markFirstFrameRendered()
            AnalyticsManager.shared.trackPageView("category_list", properties: [
                "category_count": dataManager.categories.count,
                "total_dish_count": dataManager.categories.reduce(0) { $0 + $1.dishes.count },
                "pending_count": queueManager.pendingItems.count
            ])
            if !Self.hasCheckedClipboardOnColdLaunch {
                Self.hasCheckedClipboardOnColdLaunch = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    checkClipboardForSharedLink()
                }
            }
        }
        .onChange(of: dataManager.isEditing) { _, nowEditing in
            if !nowEditing {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                forceResetCategoryDragState()
            }
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                forceResetCategoryDragState()
            }
        }
        .onChange(of: dataManager.categories) { _, cats in
            if let fresh = cats.first(where: { $0.id == activeCategory.id }) {
                activeCategory = fresh
            }
            if let dragged = draggedCategoryId, !cats.contains(where: { $0.id == dragged }) {
                forceResetCategoryDragState()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if draggedCategoryId != nil || isSettlingCategoryDrag {
                forceResetCategoryDragState()
            }
        }
        .onDisappear {
            forceResetCategoryDragState()
            AnalyticsManager.shared.trackPageLeave("category_list")
        }
    }

    // MARK: - 首页搜索栏 & 即时搜索结果
    private var homeSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                
                TextField("搜索菜谱、食材或分类", text: $searchText)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundColor(.primary)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                
                if !searchText.isEmpty {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        searchText = ""
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(uiColor: .systemBackground))
                    .shadow(color: Color.black.opacity(0.045), radius: 8, y: 3)
            )
            
            if isSearchFocused || !searchText.isEmpty {
                Button("取消") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeOut(duration: 0.2)) {
                        searchText = ""
                        isSearchFocused = false
                    }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Color(red: 0.22, green: 0.20, blue: 0.18))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 4)
        .animation(.easeOut(duration: 0.2), value: isSearchFocused)
    }
    
    private var matchedSearchEntries: [(dish: Dish, categoryName: String, matchedIngredient: String?)] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        var results: [(Dish, String, String?)] = []
        for cat in dataManager.categories {
            let catMatches = cat.name.lowercased().contains(q)
            for dish in cat.dishes {
                if dish.name.lowercased().contains(q) || dish.subtitle.lowercased().contains(q) || catMatches {
                    results.append((dish, cat.name, nil))
                    continue
                }
                let allIngs = dish.mainIngredientItems.map(\.name)
                    + dish.auxiliaryIngredientItems.map(\.name)
                    + dish.seasoningItems.map(\.name)
                    + dish.ingredients
                if let hit = allIngs.first(where: { $0.lowercased().contains(q) }) {
                    results.append((dish, cat.name, hit))
                }
            }
        }
        return results
    }
    
    @ViewBuilder
    private var homeSearchResultsView: some View {
        let results = matchedSearchEntries
        if results.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundColor(Color(uiColor: .tertiaryLabel))
                Text("未找到与「\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))」相关的菜谱")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("找到 \(results.count) 道菜谱")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                
                ForEach(results, id: \.dish.id) { entry in
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isSearchFocused = false
                        onSelectDish(entry.dish, searchCardFrames[entry.dish.id] ?? .zero)
                    }) {
                        HStack(spacing: 12) {
                            DishImageView(entry.dish.imageName)
                                .scaledToFill()
                                .frame(width: 66, height: 66)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .shadow(color: Color.black.opacity(0.08), radius: 5, y: 2)
                                .background(
                                    GeometryReader { geo in
                                        let rect = geo.frame(in: .global)
                                        Color.clear
                                            .onAppear { searchCardFrames[entry.dish.id] = rect }
                                            .onChange(of: rect) { _, newRect in
                                                searchCardFrames[entry.dish.id] = newRect
                                            }
                                    }
                                )
                            
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(entry.dish.name)
                                        .font(.system(size: 15.5, weight: .bold))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    
                                    Text(entry.categoryName)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(Color(red: 0.45, green: 0.42, blue: 0.38))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
                                }
                                
                                Text(entry.matchedIngredient != nil ? "含食材：\(entry.matchedIngredient!)" : entry.dish.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundColor(entry.matchedIngredient != nil ? Color(red: 0.85, green: 0.34, blue: 0.22) : .secondary)
                                    .lineLimit(1)
                                
                                HStack(spacing: 6) {
                                    Label(entry.dish.cookingTime, systemImage: "timer")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(Color.accentColor)
                                    Text("·").foregroundColor(.secondary)
                                    Text(entry.dish.calories)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color(uiColor: .systemBackground))
                                .shadow(color: Color.black.opacity(0.05), radius: 8, y: 3)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
    
    // MARK: - 剪贴板分享链接自动识别（零系统弹窗：仅无打扰检测 URL 模式，直接拉起粘贴面板）
    private func checkClipboardForSharedLink() {
        // 已有弹窗打开时不打断当前操作
        guard !showClipboardEnvelope,
              !showImportRecipeSheet,
              !showPendingQueueSheet,
              !showAddCategorySheet,
              !showCameraCapture,
              !showAlbumPicker else {
            return
        }

        let pb = UIPasteboard.general
        let currentChangeCount = pb.changeCount
        guard currentChangeCount != lastCheckedPasteboardChangeCount else { return }

        // 使用 iOS 系统无打扰模式检测剪贴板是否含网页链接，不读取 pb.string 从而彻底避免触发系统粘贴权限弹窗
        pb.detectPatterns(for: [.probableWebURL]) { result in
            guard case .success(let patterns) = result,
                  patterns.contains(.probableWebURL) else {
                DispatchQueue.main.async {
                    self.lastCheckedPasteboardChangeCount = currentChangeCount
                }
                return
            }

            DispatchQueue.main.async {
                self.lastCheckedPasteboardChangeCount = currentChangeCount
                guard !self.showClipboardEnvelope,
                      !self.showImportRecipeSheet,
                      !self.showPendingQueueSheet,
                      !self.showAddCategorySheet,
                      !self.showCameraCapture,
                      !self.showAlbumPicker else {
                    return
                }

                // 仅当确实有新复制的网页链接时读取并预填到粘贴面板，用户只需确认点击「开始解析」
                let pasted = pb.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !pasted.isEmpty,
                      RecipeAIWorkflowManager.extractFirstValidWebURL(from: pasted) != nil else {
                    return
                }

                self.detectedClipboardLink = pasted
                self.openedImportFromClipboard = true
                AnalyticsManager.shared.track(eventName: "import_click", properties: [
                    "source": "link",
                    "entry": "clipboard_auto_sheet"
                ])
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self.showImportRecipeSheet = true
            }
        }
    }
    
    // MARK: - Drag Shift Calculation
    private func forceResetCategoryDragState() {
        homeDisplayLinkDriver.stop()
        dragSessionToken = UUID()
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            draggedCategoryId = nil
            isSettlingCategoryDrag = false
            dragOffsetY = 0
            hoverIndex = 0
            dragStartIndex = 0
        }
    }

    private func calculateCategoryVisualShift(index: Int, categoryId: String) -> CGFloat {
        guard draggedCategoryId != nil else { return 0 }
        if categoryId == draggedCategoryId {
            return dragOffsetY
        }
        if dragStartIndex < hoverIndex {
            if index > dragStartIndex && index <= hoverIndex {
                return -slotStep
            }
        } else if dragStartIndex > hoverIndex {
            if index >= hoverIndex && index < dragStartIndex {
                return slotStep
            }
        }
        return 0
    }
    
    private func updateCategoryDragPositionAndSlot() {
        guard draggedCategoryId != nil, !isSettlingCategoryDrag else { return }
        let currentScrollY = homeDisplayLinkDriver.scrollView?.contentOffset.y ?? dragInitialScrollY
        let newOffsetY = (dragCurrentTouchY - dragInitialTouchY) + (currentScrollY - dragInitialScrollY)
        if abs(newOffsetY - dragOffsetY) > 0.25 {
            dragOffsetY = newOffsetY
        }
        
        let count = dataManager.categories.count
        guard count > 1 else { return }
        let currentEffectiveIndex = CGFloat(dragStartIndex) + (dragOffsetY / slotStep)
        
        var target = hoverIndex
        while currentEffectiveIndex > CGFloat(target) + 0.52 && target < count - 1 {
            target += 1
        }
        while currentEffectiveIndex < CGFloat(target) - 0.52 && target > 0 {
            target -= 1
        }
        
        if target != hoverIndex {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                hoverIndex = target
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
    
    private func onHomeDisplayLinkTick() {
        guard draggedCategoryId != nil, !isSettlingCategoryDrag, let sv = homeDisplayLinkDriver.scrollView else { return }
        let screenHeight = UIScreen.main.bounds.height
        let safeTop = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.windows.first?.safeAreaInsets.top ?? 59
        let topThreshold = safeTop + 65
        let bottomThreshold = screenHeight - 85
        
        var deltaY: CGFloat = 0
        if dragCurrentTouchY > bottomThreshold {
            let overflow = dragCurrentTouchY - bottomThreshold
            deltaY = min(12.0, max(2.0, overflow * 0.18))
        } else if dragCurrentTouchY < topThreshold {
            let overflow = topThreshold - dragCurrentTouchY
            deltaY = -min(12.0, max(2.0, overflow * 0.18))
        }
        
        if deltaY != 0 {
            let maxOffset = max(0, sv.contentSize.height - sv.bounds.height)
            let newOffset = max(0, min(maxOffset, sv.contentOffset.y + deltaY))
            if newOffset != sv.contentOffset.y {
                sv.contentOffset.y = newOffset
            }
        }
        
        // 关键修复：无论边缘自动滚动还是第二根手指主动滚动列表，每帧都实时同步卡片位置与目标槽位换位！
        updateCategoryDragPositionAndSlot()
    }
    

    
    // MARK: - Empty New Category Card (与普通大类卡片完全一致的 284pt 高度与 28pt 圆角)
    private var newCategoryEmptyCard: some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            showAddCategorySheet = true
        }) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                        .frame(width: 58, height: 58)
                    
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(.primary)
                }
                
                VStack(spacing: 4) {
                    Text("添加新分类")
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Text("自定义你的私厨菜单分类")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 284)
            .background(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.78))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(
                        style: StrokeStyle(lineWidth: 1.5, dash: [8, 6])
                    )
                    .foregroundColor(Color(uiColor: .separator).opacity(0.75))
            )
        }
        .buttonStyle(ScaleCardButtonStyle())
        .id("bottom_plus_card")
        .transition(.scale(scale: 0.94).combined(with: .opacity))
    }
    
    private func expandCategory(_ category: DishCategory, frame: CGRect = .zero, fanDeckCenter: CGPoint = .zero) {
        print("[EXPAND] expandCategory called for \(category.name), isExpanded: \(isExpanded), isEditing: \(dataManager.isEditing)")
        print("[EXPAND_FRAME] passed frame: \(frame), fanDeckCenter: \(fanDeckCenter)")
        guard !isExpanded && !isOverlayActive else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        
        let safeTop = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.windows.first?.safeAreaInsets.top ?? 59
        let capturedFrame: CGRect
        let capturedFanCenter: CGPoint
        if frame.height > 10 {
            capturedFrame = frame
            capturedFanCenter = (fanDeckCenter.y > 0)
                ? fanDeckCenter
                : CGPoint(x: frame.midX, y: frame.minY + 182.0)
        } else {
            let idx = dataManager.categories.firstIndex(where: { $0.id == category.id }) ?? 0
            capturedFrame = CGRect(x: 16, y: safeTop + 108 + CGFloat(idx) * 302, width: UIScreen.main.bounds.width - 32, height: 284)
            capturedFanCenter = CGPoint(x: UIScreen.main.bounds.width / 2.0, y: safeTop + 108 + CGFloat(idx) * 302 + 182.0)
        }
        
        // 1. Place overlay cards at exact fan starting anchors without animation
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            activeCategoryFrame = capturedFrame
            activeFannedDeckCenter = capturedFanCenter
            activeCategory = category
            isOverlayActive = true
            isExpanded = false
            selectedCategory = category
        }
        
        // 2. Animate expansion on next render frame (0.02s ensures Frame 0 commits activeCategory & activeCategoryFrame at fan anchors first):
        //    - Cards 0..2 match-transform from fan_slot_0..2 to grid_slot_0..2 & un-rotate to 0°
        //    - Cards 3..5 fade in + move + scale from fan into grid
        //    - Background cross-fades seamlessly with zero flicker or hitch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            withAnimation(.spring(response: 0.48, dampingFraction: 0.85)) {
                isExpanded = true
            }
        }
    }
    
    private func launchCameraCapture() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCameraCapture = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        showCameraCapture = true
                    }
                }
            }
        default:
            break
        }
    }
    
    private func collapseCategory() {
        guard isExpanded else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        
        // 1. Animate collapse smoothly back to activeCategoryFrame:
        //    - Cards 0..2 match-transform back from grid_slot_0..2 to fan_slot_0..2 & rotate to -10°/0°/+10°
        //    - Cards 3..5 fade out + move + scale back toward fan
        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
            isExpanded = false
        }
        
        // 2. After spring fully settles, cleanly deactivate overlay & restore static fan cards with zero jump
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.54) {
            if !isExpanded {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    isOverlayActive = false
                    selectedCategory = nil
                }
            }
        }
    }
}

// MARK: - Double-Line Light Gray Plus Icon (双线条浅灰色加号)
public struct DoubleLinePlusIcon: View {
    private let strokeColor = Color(red: 0.76, green: 0.76, blue: 0.80) // 浅灰色
    private let length: CGFloat = 52
    private let strokeWidth: CGFloat = 2.4
    private let gap: CGFloat = 8
    
    public init() {}
    
    public var body: some View {
        ZStack {
            // Horizontal parallel double lines
            Capsule()
                .fill(strokeColor)
                .frame(width: length, height: strokeWidth)
                .offset(y: -gap / 2)
            
            Capsule()
                .fill(strokeColor)
                .frame(width: length, height: strokeWidth)
                .offset(y: gap / 2)
            
            // Vertical parallel double lines
            Capsule()
                .fill(strokeColor)
                .frame(width: strokeWidth, height: length)
                .offset(x: -gap / 2)
            
            Capsule()
                .fill(strokeColor)
                .frame(width: strokeWidth, height: length)
                .offset(x: gap / 2)
        }
    }
}

private struct PlusButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

// MARK: - Brand Title Logo (1:1 还原原版细瘦宋体「xxx.de私厨 + 家味印章」视觉样式，昵称限 4 字)
private struct BrandTitleLogoView: View {
    let nickname: String
    
    private let sealColor = Color(red: 0.65, green: 0.52, blue: 0.43)
    
    var body: some View {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let clamped = RecipeDataManager.clampedNickname(trimmed)
        let displayName = clamped.isEmpty ? "船长" : clamped
        
        HStack(alignment: .top, spacing: 2) {
            HStack(alignment: .lastTextBaseline, spacing: 0.5) {
                Text(displayName)
                    .font(.custom("HiraMinProN-W3", size: 23))
                    .foregroundColor(.primary)
                
                Text(".de")
                    .font(.custom("TimesNewRomanPSMT", size: 16.5))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 0.5)
                
                Text("私厨")
                    .font(.custom("HiraMinProN-W3", size: 36))
                    .foregroundColor(.primary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .scaleEffect(x: 0.90, y: 1.06, anchor: .bottomLeading)
            
            // 右上角精致「家味」椭圆印章
            VStack(spacing: -1.5) {
                Text("家")
                Text("味")
            }
            .font(.custom("HiraMinProN-W3", size: 7.5))
            .foregroundColor(sealColor)
            .padding(.horizontal, 3)
            .padding(.vertical, 2.5)
            .overlay(
                Capsule()
                    .stroke(sealColor.opacity(0.75), lineWidth: 0.7)
            )
            .padding(.top, 5)
            .offset(x: -10)
        }
        .frame(height: 44, alignment: .leading)
    }
}

// MARK: - Isolated Pulsing Chevron Indicator
private struct PulsingChevronIndicator: View {
    @State private var isHinting: Bool = false
    
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(Color(uiColor: .secondaryLabel).opacity(0.65))
            .offset(x: isHinting ? 3 : 0)
            .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: isHinting)
            .onAppear {
                isHinting = true
            }
    }
}

// MARK: - First-Run Interactive Step-by-Step Coach Overlay
// 流程：1.长按提示动画 → 2.自动模拟进入编辑并滑到底部提示「新增分类」 → 3.自动退出编辑显示「知道了」 → 4.弧线右滑引导，等用户亲手滑到右侧日历 → 5.日历页显示最终「知道了」完成引导
private struct FirstRunCoachOverlay: View {
    let firstCategoryCardFrame: CGRect
    let addCategoryCardFrame: CGRect
    let onEnterEditDemo: () -> Void
    let onScrollToAddCategory: () -> Void
    let onExitEditAndScrollTop: () -> Void
    let onUserSwipedToCalendar: () -> Void
    let onSkipAll: () -> Void
    
    private enum CoachStage: Equatable {
        case longPressPrompt        // 1. 遮罩说明长按进入编辑
        case longPressOnCardDemo    // 2. 在大类菜单卡片上真实演示长按 → 弹出编辑状态
        case autoEditScrollAddHint  // 3. 往下滑到底部，聚光灯圈出「新增分类」提示点击
        case confirmEditDone        // 4. 退出编辑，显示「知道了」
        case swipeToCalendar        // 5. 演示弧线右滑，等用户自己滑到右边
    }
    
    @State private var stage: CoachStage = .longPressPrompt
    @State private var dragPreviewX: CGFloat = 0
    @State private var sequenceTask: Task<Void, Never>? = nil
    @State private var addHintBounce: Bool = false
    @State private var cardDemoHolding: Bool = false
    @State private var cardDemoHoldProgress: CGFloat = 0
    @State private var cardDemoEnteredEdit: Bool = false
    
    var body: some View {
        GeometryReader { overlayGeo in
            let globalOrigin = overlayGeo.frame(in: .global).origin
            let hasValidFirstCard = firstCategoryCardFrame.width > 60 && firstCategoryCardFrame.height > 60
            let localFirstRect = CGRect(
                x: firstCategoryCardFrame.minX - globalOrigin.x,
                y: firstCategoryCardFrame.minY - globalOrigin.y,
                width: firstCategoryCardFrame.width,
                height: firstCategoryCardFrame.height
            )
            let hasValidAddCard = addCategoryCardFrame.width > 60 && addCategoryCardFrame.height > 60
            let localAddRect = CGRect(
                x: addCategoryCardFrame.minX - globalOrigin.x,
                y: addCategoryCardFrame.minY - globalOrigin.y,
                width: addCategoryCardFrame.width,
                height: addCategoryCardFrame.height
            )
            
            ZStack {
                // 1. 半透明暗灰遮罩（在大类演示时淡开、在「新增分类」步骤精准镂空圈出底部加号卡片）
                ZStack {
                    Color.black.opacity(
                        stage == .longPressOnCardDemo
                            ? 0.14
                            : (stage == .autoEditScrollAddHint ? 0.54 : 0.46)
                    )
                    
                    if stage == .autoEditScrollAddHint && hasValidAddCard {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .frame(width: localAddRect.width + 6, height: localAddRect.height + 6)
                            .position(x: localAddRect.midX, y: localAddRect.midY)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.35), value: stage)
                
                // 1.5 在第一个大类菜单卡片上实时演示「长按 → 弹出编辑状态」
                if stage == .longPressOnCardDemo {
                    let targetCenter = hasValidFirstCard
                        ? CGPoint(x: localFirstRect.midX, y: localFirstRect.midY + 8)
                        : CGPoint(x: overlayGeo.size.width / 2, y: overlayGeo.size.height * 0.34)
                    
                    ZStack {
                        // 长按蓄力圆环与完成提示
                        if !cardDemoEnteredEdit {
                            ZStack {
                                Circle()
                                    .stroke(Color.white.opacity(0.42), lineWidth: 3.5)
                                    .frame(width: 56, height: 56)
                                Circle()
                                    .trim(from: 0, to: cardDemoHoldProgress)
                                    .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                                    .frame(width: 56, height: 56)
                                    .rotationEffect(.degrees(-90))
                            }
                            .shadow(color: Color.black.opacity(0.25), radius: 6)
                            .position(x: targetCenter.x, y: targetCenter.y)
                            
                            CoachHandPointerView(scale: cardDemoHolding ? 0.88 : 1.0, showTouchHalo: cardDemoHolding)
                                .position(x: targetCenter.x + 20, y: targetCenter.y + 26)
                        } else {
                            // 弹出编辑状态后，顶部轻量提示「已进入编辑状态」
                            Text("已进入编辑状态 · 可拖拽排序")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Color.black.opacity(0.78), in: Capsule())
                                .shadow(color: Color.black.opacity(0.24), radius: 10, y: 4)
                                .position(
                                    x: overlayGeo.size.width / 2,
                                    y: hasValidFirstCard ? max(110, localFirstRect.maxY + 28) : overlayGeo.size.height * 0.56
                                )
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
                
                // 2. 「新增分类」卡片专属白色高亮圈框 + 中心点击手指 + 上方提示气泡
                if stage == .autoEditScrollAddHint && hasValidAddCard {
                    ZStack {
                        // 脉冲外扩白环
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .stroke(Color.white.opacity(addHintBounce ? 0.15 : 0.72), lineWidth: 2)
                            .frame(width: localAddRect.width + 16, height: localAddRect.height + 16)
                            .scaleEffect(addHintBounce ? 1.03 : 0.99)
                            .position(x: localAddRect.midX, y: localAddRect.midY)
                        
                        // 紧贴卡片的清晰白框
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(Color.white, lineWidth: 2.5)
                            .frame(width: localAddRect.width + 6, height: localAddRect.height + 6)
                            .shadow(color: Color.white.opacity(0.45), radius: 10)
                            .position(x: localAddRect.midX, y: localAddRect.midY)
                        
                        // 卡片中央循环轻点手指动画
                        TapHandCoachView()
                            .position(x: localAddRect.midX + 12, y: localAddRect.midY + 18)
                        
                        // 卡片正上方提示气泡 + 向下箭头
                        VStack(spacing: 8) {
                            VStack(spacing: 4) {
                                Text("点击这里，新增分类")
                                    .font(.system(size: 19, weight: .bold))
                                    .foregroundColor(.white)
                                Text("自定义专属私厨菜单分类")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(.white.opacity(0.88))
                            }
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: Color.black.opacity(0.28), radius: 12, y: 5)
                            
                            Image(systemName: "arrow.down")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundColor(.white)
                                .shadow(color: Color.black.opacity(0.35), radius: 5, y: 2)
                                .offset(y: addHintBounce ? 5 : -2)
                        }
                        .position(x: overlayGeo.size.width / 2, y: max(120, localAddRect.minY - 62))
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                            addHintBounce = true
                        }
                    }
                }
                
                // 3. 常规顶部跳过 + 中央提示 + 底部操作区
                VStack(spacing: 0) {
                    // 顶部极简跳过入口
                    HStack {
                        Spacer()
                        Button(action: {
                            sequenceTask?.cancel()
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onSkipAll()
                        }) {
                            Text("跳过")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.9))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Color.black.opacity(0.32), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 14)
                    
                    Spacer()
                    
                    // 中央动态引导内容
                    switch stage {
                    case .longPressPrompt:
                        VStack(spacing: 22) {
                            VStack(spacing: 8) {
                                Text("长按卡片，进入编辑")
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.32), radius: 8, y: 2)
                                
                                Text("长按任意分类或菜品 · 拖拽即可自由排序")
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundColor(.white.opacity(0.90))
                                    .shadow(color: Color.black.opacity(0.28), radius: 6, y: 1)
                            }
                            .multilineTextAlignment(.center)
                            
                            LongPressHandCoachView()
                                .frame(height: 185)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        
                    case .longPressOnCardDemo, .autoEditScrollAddHint:
                        Color.clear.frame(height: 1)
                        
                    case .confirmEditDone:
                        VStack(spacing: 24) {
                            ZStack {
                                Circle()
                                    .fill(Color.white.opacity(0.18))
                                    .frame(width: 72, height: 72)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 30, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            
                            VStack(spacing: 8) {
                                Text("已学会编辑与新增分类")
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.32), radius: 8, y: 2)
                                
                                Text("随时长按卡片即可调整顺序、删除或滑到底部新增分类")
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundColor(.white.opacity(0.90))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 34)
                                    .shadow(color: Color.black.opacity(0.28), radius: 6, y: 1)
                            }
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        
                    case .swipeToCalendar:
                        VStack(spacing: 22) {
                            VStack(spacing: 8) {
                                Text("向右滑动，进入饮食日历")
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.32), radius: 8, y: 2)
                                
                                Text("现在亲自在屏幕上滑动试试看 →")
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundColor(.white.opacity(0.92))
                                    .shadow(color: Color.black.opacity(0.28), radius: 6, y: 1)
                            }
                            .multilineTextAlignment(.center)
                            
                            CurvedSwipeHandCoachView()
                                .frame(height: 185)
                        }
                        .offset(x: dragPreviewX * 0.28)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                    
                    Spacer()
                    
                    // 底部进度点 + 对应操作按钮
                    if stage == .confirmEditDone || stage == .swipeToCalendar {
                        VStack(spacing: 16) {
                            HStack(spacing: 8) {
                                let activeDot = (stage == .swipeToCalendar) ? 1 : 0
                                ForEach(0..<2, id: \.self) { idx in
                                    Circle()
                                        .fill(idx == activeDot ? Color.black : Color.white.opacity(0.45))
                                        .frame(width: 8, height: 8)
                                        .overlay(
                                            Circle()
                                                .stroke(Color.white.opacity(idx == activeDot ? 0.25 : 0), lineWidth: 1)
                                        )
                                }
                            }
                            
                            if stage == .confirmEditDone {
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    NotificationCenter.default.post(
                                        name: Notification.Name("CookyCoachEnteredSwipeStage"),
                                        object: nil
                                    )
                                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                        stage = .swipeToCalendar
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
                                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                            }
                        }
                        .padding(.bottom, 50)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 16)
                .onChanged { value in
                    guard stage == .swipeToCalendar else { return }
                    dragPreviewX = max(-120, min(120, value.translation.width))
                }
                .onEnded { value in
                    guard stage == .swipeToCalendar else { return }
                    let dx = value.translation.width
                    let predicted = value.predictedEndTranslation.width
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                        dragPreviewX = 0
                    }
                    if abs(dx) > 42 || abs(predicted) > 85 {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onUserSwipedToCalendar()
                    }
                }
        )
        .onAppear {
            startEditDemoSequence()
        }
        .onDisappear {
            sequenceTask?.cancel()
        }
    }
    
    private func startEditDemoSequence() {
        sequenceTask?.cancel()
        sequenceTask = Task { @MainActor in
            // 1. 遮罩清晰说明「长按卡片，进入编辑」，停留 2.7s 让用户完整看完
            try? await Task.sleep(nanoseconds: 2_700_000_000)
            guard !Task.isCancelled else { return }
            
            // 2. 淡开遮罩，在大类菜单卡片上真实演示「手指长按蓄力 → 弹出编辑状态」
            cardDemoHolding = false
            cardDemoHoldProgress = 0
            cardDemoEnteredEdit = false
            withAnimation(.easeInOut(duration: 0.35)) {
                stage = .longPressOnCardDemo
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            
            withAnimation(.easeOut(duration: 0.22)) {
                cardDemoHolding = true
            }
            withAnimation(.linear(duration: 0.95)) {
                cardDemoHoldProgress = 1.0
            }
            try? await Task.sleep(nanoseconds: 980_000_000)
            guard !Task.isCancelled else { return }
            
            // 长按完成瞬间：弹出真实编辑状态（卡片抖动 + 删除角标 + 右上角完成按钮），停留 1.35s 让用户看清楚
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            onEnterEditDemo()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                cardDemoEnteredEdit = true
            }
            try? await Task.sleep(nanoseconds: 1_350_000_000)
            guard !Task.isCancelled else { return }
            
            // 3. 平滑往下滑到底部，聚光灯圈出「新增分类」卡片并展示轻点动画（停留 2.8s）
            onScrollToAddCategory()
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                stage = .autoEditScrollAddHint
            }
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            
            // 4. 自动退出编辑并回到顶部，展示「知道了」确认页
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onExitEditAndScrollTop()
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                stage = .confirmEditDone
            }
        }
    }
}

// MARK: - 轻点点击手指动画（用于圈出「新增分类」卡片中心提示点击）
private struct TapHandCoachView: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let cycle = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.15) / 1.15
            let isTapped = cycle >= 0.20 && cycle <= 0.48
            let ripple = (cycle >= 0.24 && cycle <= 0.86) ? CGFloat((cycle - 0.24) / 0.62) : 0
            
            ZStack {
                if ripple > 0 {
                    Circle()
                        .stroke(Color.black.opacity(Double(1.0 - ripple) * 0.45), lineWidth: 2.2)
                        .frame(width: 34, height: 34)
                        .scaleEffect(0.75 + ripple * 1.9)
                        .offset(x: -16, y: -22)
                }
                
                CoachHandPointerView(scale: isTapped ? 0.88 : 1.0, showTouchHalo: isTapped)
                    .offset(y: isTapped ? 5 : -2)
            }
        }
        .frame(width: 90, height: 90)
    }
}

// MARK: - 拟物半透明描边手指光标（与参考图统一风格）
private struct CoachHandPointerView: View {
    var scale: CGFloat = 1.0
    var showTouchHalo: Bool = true
    
    var body: some View {
        ZStack(alignment: .topLeading) {
            if showTouchHalo {
                // 指尖轻触光圈
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.32))
                        .frame(width: 24, height: 24)
                    Circle()
                        .stroke(Color.white.opacity(0.85), lineWidth: 1.6)
                        .frame(width: 24, height: 24)
                }
                .offset(x: 4, y: -4)
            }
            
            // 外层白色清晰轮廓 + 半透明磨砂填充手势图标
            ZStack {
                Image(systemName: "hand.point.up.left.fill")
                    .font(.system(size: 56, weight: .regular))
                    .foregroundColor(.white)
                    .shadow(color: Color.black.opacity(0.28), radius: 10, y: 5)
                
                Image(systemName: "hand.point.up.left.fill")
                    .font(.system(size: 50, weight: .regular))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.88),
                                Color.white.opacity(0.58)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            .offset(x: 8, y: 6)
        }
        .frame(width: 72, height: 76, alignment: .topLeading)
        .scaleEffect(scale, anchor: .topLeading)
    }
}

// MARK: - Step 0 动画：手指长按蓄力光环 + 扩散波纹
private struct LongPressHandCoachView: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let cycle = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2
            // 0.00~0.18: 下压；0.18~0.72: 长按蓄力填充圆环；0.72~0.88: 抬起；0.88~1.0: 停顿
            let isPressing = cycle >= 0.14 && cycle <= 0.76
            let holdProgress: CGFloat = {
                if cycle < 0.18 { return 0 }
                if cycle <= 0.72 { return CGFloat((cycle - 0.18) / 0.54) }
                return 1.0
            }()
            let rippleProgress: CGFloat = {
                if cycle < 0.22 { return 0 }
                if cycle <= 0.85 { return CGFloat((cycle - 0.22) / 0.63) }
                return 0
            }()
            let handScale: CGFloat = isPressing ? 0.90 : 1.0
            let handOffsetY: CGFloat = isPressing ? 5 : -3
            
            ZStack {
                // 扩散波纹光环
                if rippleProgress > 0 {
                    Circle()
                        .stroke(Color.white.opacity(Double(1.0 - rippleProgress) * 0.70), lineWidth: 2.2)
                        .frame(width: 44, height: 44)
                        .scaleEffect(0.85 + rippleProgress * 1.95)
                        .offset(x: -14, y: -22)
                }
                
                // 长按蓄力进度圆环（360° 顺滑填满）
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.28), lineWidth: 3.5)
                        .frame(width: 48, height: 48)
                    
                    Circle()
                        .trim(from: 0, to: holdProgress)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 3.8, lineCap: .round))
                        .frame(width: 48, height: 48)
                        .rotationEffect(.degrees(-90))
                        .opacity(cycle > 0.84 ? 0 : 1)
                }
                .offset(x: -14, y: -22)
                
                // 拟物白边半透明手指
                CoachHandPointerView(scale: handScale, showTouchHalo: isPressing)
                    .offset(x: 6, y: handOffsetY)
            }
            .frame(width: 240, height: 170)
        }
    }
}

// MARK: - Step 1 动画：弧线虚实渐变箭头 + 手指沿弧线向右丝滑划过（1:1 对标参考图）
private struct CurvedSwipeHandCoachView: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let p0 = CGPoint(x: w * 0.08, y: h * 0.56)
            let p1 = CGPoint(x: w * 0.50, y: h * 0.14)
            let p2 = CGPoint(x: w * 0.89, y: h * 0.50)
            
            TimelineView(.animation) { timeline in
                let raw = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.1) / 2.1
                // 0.0~0.76 沿弧线向右划动（带柔和加减速），0.76~1.0 淡出停顿复位
                let linearT = min(1.0, raw / 0.76)
                let easedT = CGFloat(linearT < 0.5
                    ? 2 * linearT * linearT
                    : 1 - pow(-2 * linearT + 2, 2) / 2)
                let t = 0.08 + easedT * 0.78
                
                // 二次贝塞尔曲线当前指尖坐标
                let inv = 1.0 - t
                let bx = inv * inv * p0.x + 2 * inv * t * p1.x + t * t * p2.x
                let by = inv * inv * p0.y + 2 * inv * t * p1.y + t * t * p2.y
                
                // 进出淡入淡出透明度
                let handOpacity: Double = {
                    if raw < 0.08 { return raw / 0.08 }
                    if raw > 0.76 { return max(0, 1.0 - (raw - 0.76) / 0.14) }
                    return 1.0
                }()
                
                ZStack {
                    // 1. 左侧柔和渐隐虚线弧尾
                    QuadArcPath(p0: p0, p1: p1, p2: p2)
                        .trim(from: 0.0, to: 0.26)
                        .stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.08), Color.white.opacity(0.72)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            style: StrokeStyle(lineWidth: 6, lineCap: .butt, dash: [8, 8])
                        )
                    
                    // 2. 中后段纯净白色实线弧轨
                    QuadArcPath(p0: p0, p1: p1, p2: p2)
                        .trim(from: 0.22, to: 0.98)
                        .stroke(
                            Color.white.opacity(0.96),
                            style: StrokeStyle(lineWidth: 6.5, lineCap: .round)
                        )
                        .shadow(color: Color.black.opacity(0.18), radius: 6, y: 3)
                    
                    // 3. 右端顺沿弧线切向的箭头
                    ArcArrowHeadPath(p1: p1, p2: p2)
                        .stroke(
                            Color.white.opacity(0.98),
                            style: StrokeStyle(lineWidth: 6.5, lineCap: .round, lineJoin: .round)
                        )
                        .shadow(color: Color.black.opacity(0.18), radius: 6, y: 3)
                    
                    // 4. 沿弧线丝滑移动的半透明白边手指
                    CoachHandPointerView(scale: 1.0, showTouchHalo: true)
                        .rotationEffect(.degrees(Double((t - 0.5) * 14)))
                        .position(x: bx + 20, y: by + 28)
                        .opacity(handOpacity)
                }
            }
        }
        .padding(.horizontal, 12)
    }
}

private struct QuadArcPath: Shape {
    let p0: CGPoint
    let p1: CGPoint
    let p2: CGPoint
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: p0)
        path.addQuadCurve(to: p2, control: p1)
        return path
    }
}

private struct ArcArrowHeadPath: Shape {
    let p1: CGPoint
    let p2: CGPoint
    
    func path(in rect: CGRect) -> Path {
        let angle = atan2(p2.y - p1.y, p2.x - p1.x)
        let wingLen: CGFloat = 22
        let spread: CGFloat = .pi * 0.22
        let leftWing = CGPoint(
            x: p2.x - wingLen * cos(angle - spread),
            y: p2.y - wingLen * sin(angle - spread)
        )
        let rightWing = CGPoint(
            x: p2.x - wingLen * cos(angle + spread),
            y: p2.y - wingLen * sin(angle + spread)
        )
        var path = Path()
        path.move(to: leftWing)
        path.addLine(to: p2)
        path.addLine(to: rightWing)
        return path
    }
}
