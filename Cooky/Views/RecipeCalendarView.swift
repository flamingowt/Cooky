import SwiftUI
import Photos
import PhotosUI
import UniformTypeIdentifiers

public struct RecipeCalendarView: View {
    public let dishes: [Dish]
    @Binding public var cookingRecords: [CookingRecord]
    public let onSelectDish: (Dish, CGRect) -> Void
    public var onSelectCalendarDeck: (([CalendarDeckCardItem], Int, CGRect) -> Void)? = nil
    public let onGoToRecipes: () -> Void
    public var onTapProfile: () -> Void = {}
    
    @ObservedObject private var dataManager = RecipeDataManager.shared
    @ObservedObject private var cloudSync = CookyCloudSyncManager.shared
    @ObservedObject private var storeKit = CookyStoreKitManager.shared
    
    private enum CalendarDisplayMode: String {
        case month = "月"
        case week = "周"
    }
    
    @State private var currentMonth: Date = Date()
    @State private var currentWeekAnchor: Date = Date()
    @State private var calendarMode: CalendarDisplayMode = .month
    @State private var selectedDate: Date? = Date()
    @State private var dayFrames: [Date: CGRect] = [:]
    @State private var suppressDayTapUntil: Date = .distantPast
    
    // Sheets & Modals
    @State private var showSettings: Bool = false
    @State private var showEditProfile: Bool = false
    @State private var showVIPSheet: Bool = false
    @State private var showDishPickerSheet: Bool = false
    @State private var showMonthPlannerSheet: Bool = false
    @State private var showPhotoCaptureSheet: Bool = false
    @State private var showQuickTodayCamera: Bool = false
    @State private var quickCameraTargetDate: Date = Date()
    @State private var selectedDayAlbumPhotoItem: PhotosPickerItem? = nil
    @State private var photoCaptureTargetDate: Date = Date()
    @State private var previewPhotoFileName: String? = nil
    
    // Day Records Edit Mode (长按下方卡片进入编辑态：排序 + 删除)
    @State private var isEditingDayRecords: Bool = false
    @State private var draggingRecordId: String? = nil
    @State private var dragStartIndex: Int = 0
    @State private var dragHoverIndex: Int = 0
    @State private var dragRecordOffsetY: CGFloat = 0
    
    private let calendar = Calendar.current
    private let daysOfWeek = ["一", "二", "三", "四", "五", "六", "日"]
    /// 暂时关闭「一键规划本月」入口，完整代码与弹窗均保留，后续版本一键开启
    private let isMonthlyPlannerEnabled: Bool = false
    
    private var dishMap: [String: Dish] {
        Dictionary(uniqueKeysWithValues: dishes.map { ($0.id, $0) })
    }
    
    public init(
        dishes: [Dish],
        cookingRecords: Binding<[CookingRecord]>,
        onSelectDish: @escaping (Dish, CGRect) -> Void,
        onSelectCalendarDeck: (([CalendarDeckCardItem], Int, CGRect) -> Void)? = nil,
        onGoToRecipes: @escaping () -> Void,
        onTapProfile: @escaping () -> Void = {}
    ) {
        self.dishes = dishes
        self._cookingRecords = cookingRecords
        self.onSelectDish = onSelectDish
        self.onSelectCalendarDeck = onSelectCalendarDeck
        self.onGoToRecipes = onGoToRecipes
        self.onTapProfile = onTapProfile
    }
    
    public var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 16) {
                // Header & Profile Section (Image 1 Exact Layout)
                headerSection
                
                // Monthly Calendar Card
                calendarCard
                
                // Selected Date Detail Section
                selectedDayDetailSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 40)
        }
        .onPreferenceChange(CalendarDayFramePreferenceKey.self) { frames in
            if frames != dayFrames {
                dayFrames = frames
            }
        }
        .onChange(of: selectedDate) { _, _ in
            if isEditingDayRecords {
                withAnimation(.easeOut(duration: 0.2)) {
                    isEditingDayRecords = false
                    draggingRecordId = nil
                }
            }
        }
        .fullScreenCover(isPresented: $showSettings) {
            ProfileView {
                showSettings = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CookyNotificationManager.didTapPushRouteNotification)) { _ in
            showSettings = false
        }
        .onReceive(NotificationCenter.default.publisher(for: CookyCloudSyncManager.openEditProfileSheetNotification)) { _ in
            let wasShowingSettings = showSettings
            showSettings = false
            // 若刚从设置 fullScreenCover 退场，等待其退场动画完成（~0.48s）再弹出编辑资料页，防止 SwiftUI 吞掉弹窗
            let delay: TimeInterval = wasShowingSettings ? 0.50 : 0.18
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                showEditProfile = true
            }
        }
        .fullScreenCover(item: Binding(
            get: { previewPhotoFileName.map { CalendarPhotoPreviewItem(fileName: $0) } },
            set: { previewPhotoFileName = $0?.fileName }
        )) { item in
            CalendarPhotoLightboxView(fileName: item.fileName) {
                previewPhotoFileName = nil
            }
        }
        .sheet(isPresented: $showPhotoCaptureSheet) {
            CalendarCameraPhotoSheet(date: photoCaptureTargetDate) { image, title in
                addPhotoRecord(image: image, title: title, on: photoCaptureTargetDate)
            }
            .presentationDetents([.fraction(0.76), .large])
            .presentationDragIndicator(.visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyTriggerCheckinCamera"))) { _ in
            let today = Date()
            currentMonth = today
            currentWeekAnchor = today
            selectedDate = today
            quickCameraTargetDate = today
            showQuickTodayCamera = true
        }
        .fullScreenCover(isPresented: $showQuickTodayCamera) {
            CalendarSystemCameraPicker { image in
                showQuickTodayCamera = false
                if let image {
                    let targetDate = quickCameraTargetDate
                    currentMonth = targetDate
                    currentWeekAnchor = targetDate
                    addPhotoRecord(image: image, title: "", on: targetDate)
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: selectedDayAlbumPhotoItem) { _, newItem in
            guard let newItem else { return }
            let targetDate = selectedDate ?? Date()
            if isEditingDayRecords {
                isEditingDayRecords = false
            }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    await MainActor.run {
                        addPhotoRecord(image: image, title: "", on: targetDate)
                        selectedDayAlbumPhotoItem = nil
                    }
                } else {
                    await MainActor.run {
                        selectedDayAlbumPhotoItem = nil
                        dataManager.showToast("读取照片失败，请重试")
                    }
                }
            }
        }
        .sheet(isPresented: $showEditProfile) {
            EditProfileSheet(isPresented: $showEditProfile)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showVIPSheet) {
            VIPMembershipView()
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDishPickerSheet) {
            let targetDate = selectedDate ?? Date()
            CalendarDishPickerSheet(
                date: targetDate,
                categories: dataManager.categories,
                existingDishIds: Set(recordsForDate(targetDate).map(\.dishId)),
                onToggleDish: { dish in
                    toggleDish(dish, on: targetDate)
                }
            )
            .presentationDetents([.fraction(0.75), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showMonthPlannerSheet) {
            MonthMealPlannerSheet(
                targetMonth: currentMonth,
                remainingDaysCount: remainingFutureDaysInMonth(currentMonth).count,
                availableDishCount: dishes.count,
                onGeneratePlan: { dishesPerDay in
                    generateMonthlyPlan(dishesPerDay: dishesPerDay, skipExisting: true)
                }
            )
            .presentationDetents([.height(235)])
            .presentationDragIndicator(.visible)
        }
        .onAppear {
            AnalyticsManager.shared.trackPageView("recipe_calendar")
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyPromoAddCalendarPhoto"))) { _ in
            promoAddTodayCalendarPhoto()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("CookyPromoOpenCalendarPhoto"))) { _ in
            promoOpenTodayCalendarPhoto()
        }
        #endif
        .onDisappear {
            AnalyticsManager.shared.trackPageLeave("recipe_calendar")
        }
    }
    
    // MARK: - Header & Profile Section (Image 1 Exact Layout)
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. Top Bar Navigation Icons
            HStack(spacing: 20) {
                // Left 1: Menu icon -> opens Settings
                Button(action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    showSettings = true
                }) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundColor(.primary)
                }
                
                // Left 2: Direct Camera -> captures photo straight into today's calendar
                Button(action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        quickCameraTargetDate = Date()
                        showQuickTodayCamera = true
                    } else {
                        dataManager.showToast("当前设备不支持相机")
                    }
                }) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(.primary)
                }
                
                Spacer()
            }
            .padding(.top, 4)
            
            // 2. Avatar & Username / ID Row (点击头像或用户名统一进入个人资料与头像编辑页，移除页面上的编辑铅笔图标)
            HStack(spacing: 16) {
                // Circular Avatar (游客点击直接弹出登录，登录态进入资料编辑)
                Button(action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if cloudSync.isGuestMode {
                        NotificationCenter.default.post(name: CookyCloudSyncManager.requestSignInNotification, object: nil)
                    } else {
                        showEditProfile = true
                    }
                }) {
                    MinimalistAvatarView(size: 72, showCameraBadge: false)
                }
                .buttonStyle(SpringyBadgeButtonStyle())
                
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        // 点击用户名：游客弹出登录，登录态进入资料编辑
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            if cloudSync.isGuestMode {
                                NotificationCenter.default.post(name: CookyCloudSyncManager.requestSignInNotification, object: nil)
                            } else {
                                showEditProfile = true
                            }
                        }) {
                            Text(dataManager.userNickname)
                                .font(.system(size: 22, weight: .bold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        
                        // 三态徽章：游客无徽章；VIP 显示香槟金 VIP 标；免费用户显示灰白 VIP 标 + 本月剩余次数（点击可开通 VIP）
                        if !cloudSync.isGuestMode {
                            if dataManager.isVIP {
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    showVIPSheet = true
                                }) {
                                    HStack(spacing: 3) {
                                        Image(systemName: "crown.fill")
                                            .font(.system(size: 9.5, weight: .bold))
                                        Text("VIP")
                                            .font(.system(size: 10, weight: .black, design: .rounded))
                                    }
                                    .foregroundColor(Color(red: 0.24, green: 0.16, blue: 0.04))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        Capsule().fill(
                                            LinearGradient(
                                                colors: [Color(red: 0.99, green: 0.88, blue: 0.56), Color(red: 0.90, green: 0.69, blue: 0.30)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                    )
                                    .overlay(
                                        Capsule().stroke(Color(red: 0.82, green: 0.64, blue: 0.30).opacity(0.35), lineWidth: 0.8)
                                    )
                                }
                                .buttonStyle(.plain)
                            } else {
                                HStack(spacing: 5) {
                                    Button(action: {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        showVIPSheet = true
                                    }) {
                                        HStack(spacing: 3) {
                                            Image(systemName: "crown.fill")
                                                .font(.system(size: 9.5, weight: .bold))
                                            Text("VIP")
                                                .font(.system(size: 10, weight: .black, design: .rounded))
                                        }
                                        .foregroundColor(Color(red: 0.54, green: 0.54, blue: 0.56))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule().fill(Color(red: 0.93, green: 0.93, blue: 0.94))
                                        )
                                        .overlay(
                                            Capsule().stroke(Color.black.opacity(0.08), lineWidth: 0.8)
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        showVIPSheet = true
                                    }) {
                                        let freeQuotaText = cloudSync.topUpRemainingCount > 0
                                            ? "本月剩余 \(cloudSync.monthlyRemainingCount)+\(cloudSync.topUpRemainingCount) 次"
                                            : "本月剩余 \(cloudSync.monthlyRemainingCount) 次"
                                        Text(freeQuotaText)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .monospacedDigit()
                                            .foregroundColor(cloudSync.totalRemainingParseCount > 0 ? Color(red: 0.34, green: 0.31, blue: 0.27) : Color(red: 0.54, green: 0.52, blue: 0.49))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3.5)
                                            .background(
                                                Capsule().fill(
                                                    cloudSync.totalRemainingParseCount > 0
                                                        ? Color(red: 0.94, green: 0.92, blue: 0.89)
                                                        : Color(red: 0.94, green: 0.93, blue: 0.91)
                                                )
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }
    
    // MARK: - 外部 VIP 状态卡（与 VIP 内部卡片完全同色，展示剩余次数与有效期）
    private var vipBanner: some View {
        let tier = cloudSync.vipTier
        let theme = tier.cardTheme
        let monthlyRemain = cloudSync.monthlyRemainingCount
        let monthlyAllowance = max(1, cloudSync.currentMonthlyAllowance)
        let topUp = cloudSync.topUpRemainingCount
        let progress: CGFloat = tier.isVIP
            ? min(1.0, max(0.0, CGFloat(monthlyRemain) / CGFloat(monthlyAllowance)))
            : min(1.0, max(0.0, CGFloat(monthlyRemain) / CGFloat(max(1, monthlyAllowance))))

        let actionTitle: String = {
            switch tier {
            case .free: return "开通会员"
            case .monthly, .annual: return "立即续费"
            case .lifetime: return "查看特权"
            }
        }()

        let statusBadgeText: String = {
            switch tier {
            case .free: return "未开通"
            case .monthly, .annual: return "生效中"
            case .lifetime: return "永久尊享"
            }
        }()

        let subtitleText: String = tier.isVIP
            ? storeKit.formattedExpirationSummary
            : "首月享 5 次解析 · 后续每月 2 次"

        let quotaLeftText: String = tier.isVIP
            ? "本月剩余 \(monthlyRemain)/\(monthlyAllowance) 次"
            : "本月剩余 \(monthlyRemain) 次"

        return Button(action: {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            showVIPSheet = true
        }) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(theme.accentColor)

                        Text(tier.isVIP ? tier.displayName : "Cooky 私厨 VIP")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundColor(theme.primaryText)
                    }

                    Text(statusBadgeText)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(theme.badgeText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(theme.badgeBg))

                    Spacer()

                    Text(actionTitle)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(theme.ctaText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(theme.ctaBg))
                }

                if tier != .lifetime {
                    HStack(spacing: 5) {
                        Image(systemName: tier.isVIP ? "calendar" : "sparkles")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(theme.secondaryText)
                        Text(subtitleText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.secondaryText)
                            .lineLimit(1)
                    }
                }

                Rectangle()
                    .fill(theme.dividerColor)
                    .frame(height: 0.7)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(quotaLeftText)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(theme.primaryText)
                            .monospacedDigit()

                        Spacer()

                        if topUp > 0 {
                            Text("加量包剩余 \(topUp) 次")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(theme.badgeText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(theme.badgeBg))
                                .monospacedDigit()
                        }
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(theme.trackColor)
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: theme.accentGradient,
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: monthlyRemain > 0 ? max(8, geo.size.width * progress) : 0)
                        }
                    }
                    .frame(height: 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: theme.backgroundColors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(theme.borderColor, lineWidth: 0.9)
                    )
                    .shadow(color: Color.black.opacity(tier.isVIP ? 0.12 : 0.05), radius: 10, y: 4)
            )
        }
        .buttonStyle(ScaleButtonStyle())
    }
    
    // Helper for Profile Stats Column
    @ViewBuilder
    private func statColumn(count: String, label: String) -> some View {
        VStack(alignment: .center, spacing: 3) {
            Text(count)
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(.primary)
            
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(uiColor: .secondaryLabel))
        }
    }
    
    // Share Kitchen Profile
    private func shareProfile() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let idSuffix = dataManager.userIdNumber.isEmpty ? "" : " · 私厨号: \(dataManager.userIdNumber)"
        let shareText = "【\(dataManager.userNickname)私厨】食谱日历\(idSuffix)\n已记录 \(cookingRecords.count) 道下厨美味，欢迎来我的私厨空间！"
        let activityVC = UIActivityViewController(activityItems: [shareText], applicationActivities: nil)
        
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let rootVC = windowScene.windows.first?.rootViewController {
            var topVC = rootVC
            while let presented = topVC.presentedViewController {
                topVC = presented
            }
            activityVC.popoverPresentationController?.sourceView = topVC.view
            topVC.present(activityVC, animated: true)
        }
    }
    
    // MARK: - Calendar Card (支持「月视图」与「周视图」切换 + 一键规划当月剩余饮食计划)
    private var calendarCard: some View {
        VStack(spacing: 12) {
            // Top Controls Row 1: Month/Week Title + Arrows + Mode Toggle
            HStack(spacing: 8) {
                Text(calendarMode == .month ? monthYearString(from: currentMonth) : weekRangeString(from: currentWeekAnchor))
                    .font(.system(size: 16.5, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                
                HStack(spacing: 4) {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if calendarMode == .month {
                            changeMonth(by: -1)
                        } else {
                            changeWeek(by: -1)
                        }
                    }) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.primary.opacity(0.75))
                            .frame(width: 26, height: 26)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(Circle())
                    }
                    
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if calendarMode == .month {
                            changeMonth(by: 1)
                        } else {
                            changeWeek(by: 1)
                        }
                    }) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.primary.opacity(0.75))
                            .frame(width: 26, height: 26)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(Circle())
                    }
                }
                
                Spacer(minLength: 4)
                
                // 回到今天按钮（置于月/周切换左侧）
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        currentMonth = Date()
                        currentWeekAnchor = Date()
                        selectedDate = Date()
                    }
                }) {
                    Text("回到今天")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.1))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                
                // 月 | 周 轻量切换胶囊
                HStack(spacing: 2) {
                    ForEach([CalendarDisplayMode.month, CalendarDisplayMode.week], id: \.self) { mode in
                        let active = (calendarMode == mode)
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                if mode == .week {
                                    currentWeekAnchor = selectedDate ?? (calendar.isDate(currentMonth, equalTo: Date(), toGranularity: .month) ? Date() : currentMonth)
                                } else {
                                    currentMonth = currentWeekAnchor
                                }
                                calendarMode = mode
                            }
                        }) {
                            Text(mode.rawValue)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(active ? .white : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(active ? Color(red: 0.16, green: 0.14, blue: 0.13) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
            
            // Top Controls Row 2: 一键规划本月（暂隐藏，保留代码，开启开关后显示）
            if isMonthlyPlannerEnabled && !remainingFutureDaysInMonth(currentMonth).isEmpty {
                HStack(spacing: 8) {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        showMonthPlannerSheet = true
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("一键规划本月")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                        .foregroundColor(Color(red: 0.82, green: 0.32, blue: 0.18))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color(red: 0.96, green: 0.44, blue: 0.24).opacity(0.12))
                        )
                        .overlay(
                            Capsule()
                                .stroke(Color(red: 0.90, green: 0.40, blue: 0.22).opacity(0.28), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }
            
            if calendarMode == .month {
                // Days of week header
                HStack {
                    ForEach(daysOfWeek, id: \.self) { day in
                        Text(day)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                            .frame(maxWidth: .infinity)
                    }
                }
                
                // Month Days Grid (使用枚举 offset 作为唯一 ID，彻底修复多个 nil 占位格冲突导致 25-28 号选中圆圈消失/卡死的问题)
                let days = generateDaysInMonth(for: currentMonth)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 8) {
                    ForEach(Array(days.enumerated()), id: \.offset) { _, date in
                        if let date = date {
                            dayCell(for: date)
                        } else {
                            Color.clear
                                .frame(height: 58)
                        }
                    }
                }
            } else {
                // Week View: 纵向 7 行展开每天完整三餐菜名 + 换一道/已完成
                weekViewContent
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
                .shadow(color: Color.black.opacity(0.05), radius: 14, y: 6)
        )
    }
    
    // MARK: - Week View (方案一：周视图纵向 7 行，完整展示每日多道菜名 + 换一道 / 已完成)
    private var weekViewContent: some View {
        let weekDays = generateDaysInWeek(for: currentWeekAnchor)
        return VStack(spacing: 10) {
            ForEach(weekDays, id: \.self) { date in
                let dayKey = calendar.startOfDay(for: date)
                let isToday = calendar.isDateInToday(date)
                let dayRecords = recordsForDate(date)
                let pairedEntries: [(record: CookingRecord, dish: Dish)] = dayRecords.compactMap { rec in
                    guard let d = dishMap[rec.dishId] else { return nil }
                    return (rec, d)
                }
                let weekdayIdx = (calendar.component(.weekday, from: date) + 5) % 7
                let weekdayName = "周\(daysOfWeek[weekdayIdx])"
                let dayNum = calendar.component(.day, from: date)
                
                HStack(alignment: .top, spacing: 12) {
                    // 左侧日期列
                    VStack(spacing: 2) {
                        Text(weekdayName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(isToday ? Color(red: 0.85, green: 0.34, blue: 0.22) : .secondary)
                        Text("\(dayNum)")
                            .font(.system(size: 17, weight: .heavy, design: .rounded))
                            .foregroundColor(isToday ? .white : .primary)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(isToday ? Color(red: 0.85, green: 0.34, blue: 0.22) : Color(uiColor: .secondarySystemBackground))
                            )
                            .background(
                                GeometryReader { geo in
                                    Color.clear
                                        .preference(
                                            key: CalendarDayFramePreferenceKey.self,
                                            value: [dayKey: geo.frame(in: .global)]
                                        )
                                }
                            )
                    }
                    .frame(width: 44)
                    .padding(.top, 2)
                    
                    // 右侧当日全部菜谱（完整菜名不截断）
                    VStack(alignment: .leading, spacing: 6) {
                        if pairedEntries.isEmpty {
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                selectedDate = date
                                showDishPickerSheet = true
                            }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text("点击安排这天菜谱")
                                        .font(.system(size: 12.5, weight: .medium))
                                }
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color.black.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [4]))
                                )
                            }
                            .buttonStyle(.plain)
                        } else {
                            ForEach(pairedEntries, id: \.record.id) { entry in
                                let dish = entry.dish
                                let rec = entry.record
                                HStack(spacing: 8) {
                                    Button(action: {
                                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                        let dayValidRecords = recordsForDate(date).filter { $0.isPhotoCard || dishMap[$0.dishId] != nil }
                                        let idx = dayValidRecords.firstIndex(where: { $0.id == rec.id }) ?? 0
                                        openCardDeck(for: date, initialIndex: idx)
                                    }) {
                                        HStack(spacing: 8) {
                                            if rec.isPlanned {
                                                Text("计划")
                                                    .font(.system(size: 9.5, weight: .bold))
                                                    .foregroundColor(Color(red: 0.82, green: 0.44, blue: 0.14))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2.5)
                                                    .background(Capsule().fill(Color(red: 0.96, green: 0.62, blue: 0.24).opacity(0.18)))
                                            } else {
                                                DishImageView(dish.imageName)
                                                    .scaledToFill()
                                                    .frame(width: 24, height: 24)
                                                    .clipShape(Circle())
                                            }
                                            
                                            Text(dish.name)
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            
                                            Spacer(minLength: 4)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    
                                    if rec.isPlanned {
                                        Button(action: { swapPlannedRecord(rec) }) {
                                            Image(systemName: "arrow.triangle.2.circlepath")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundColor(Color(red: 0.82, green: 0.44, blue: 0.14))
                                                .frame(width: 24, height: 24)
                                                .background(Circle().fill(Color(red: 0.96, green: 0.62, blue: 0.24).opacity(0.14)))
                                        }
                                        .buttonStyle(.plain)
                                        
                                        Button(action: { markRecordCompleted(rec) }) {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10.5, weight: .bold))
                                                .foregroundColor(Color(red: 0.16, green: 0.55, blue: 0.35))
                                                .frame(width: 24, height: 24)
                                                .background(Circle().fill(Color(red: 0.16, green: 0.55, blue: 0.35).opacity(0.14)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    
                                    Button(action: { removeRecord(rec) }) {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                                            .frame(width: 22, height: 22)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(rec.isPlanned ? Color(red: 0.995, green: 0.972, blue: 0.942) : Color(uiColor: .secondarySystemBackground).opacity(0.75))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(
                                                    rec.isPlanned ? Color(red: 0.90, green: 0.56, blue: 0.28).opacity(0.32) : Color.clear,
                                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                                )
                                        )
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.22, maximumDistance: 14) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    selectedDate = date
                    photoCaptureTargetDate = date
                    showPhotoCaptureSheet = true
                }
                
                if date != weekDays.last {
                    Divider().opacity(0.45)
                }
            }
        }
    }
    
    // MARK: - Day Cell (已完成=单张封面圆图[菜谱或照片]+角标；未来计划=2~3字主菜胶囊；长按弹出带照相机的相册)
    @ViewBuilder
    private func dayCell(for date: Date) -> some View {
        let dayKey = calendar.startOfDay(for: date)
        let isSelected = selectedDate.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
        let isToday = calendar.isDateInToday(date)
        let dayRecords = recordsForDate(date)
        let completedRecords = dayRecords.filter { !$0.isPlanned && ($0.isPhotoCard || dishMap[$0.dishId] != nil) }
        let plannedDishes = dayRecords.filter { $0.isPlanned }.compactMap { dishMap[$0.dishId] }
        let firstCompletedRecord = completedRecords.first
        let coverImageName: String? = {
            guard let first = firstCompletedRecord else { return nil }
            if let photo = first.photoFileName, !photo.isEmpty { return photo }
            return dishMap[first.dishId]?.imageName
        }()
        let firstPlannedDish = plannedDishes.first
        let totalCount = completedRecords.count + plannedDishes.count
        let dotColors: [Color] = [
            Color(red: 0.95, green: 0.64, blue: 0.22),
            Color(red: 0.92, green: 0.42, blue: 0.26),
            Color(red: 0.78, green: 0.24, blue: 0.18)
        ]
        
        VStack(spacing: 2) {
            // Day number
            Text("\(calendar.component(.day, from: date))")
                .font(.system(size: 11, weight: isToday ? .bold : .medium))
                .foregroundColor(isToday ? Color.accentColor : (isSelected ? .primary : Color(uiColor: .secondaryLabel)))
            
            // Dish/Photo Icon (已完成) or Compact Text Plan Pill (计划中) or Empty
            ZStack {
                if let imgName = coverImageName {
                    DishImageView(imgName)
                        .scaledToFill()
                        .frame(width: 32, height: 32)
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .stroke(isSelected ? Color.accentColor : Color.white, lineWidth: isSelected ? 2 : 1.5)
                        )
                        .shadow(color: Color.black.opacity(0.18), radius: 3, y: 1.5)
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .preference(
                                        key: CalendarDayFramePreferenceKey.self,
                                        value: [dayKey: geo.frame(in: .global)]
                                    )
                            }
                        )
                        .overlay(alignment: .topTrailing) {
                            if totalCount > 1 {
                                Text("×\(totalCount)")
                                    .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule()
                                            .fill(Color(red: 0.16, green: 0.14, blue: 0.13))
                                            .overlay(
                                                Capsule().stroke(Color.white, lineWidth: 1)
                                            )
                                    )
                                    .offset(x: 6, y: -4)
                            }
                        }
                } else if let planDish = firstPlannedDish {
                    // 未来计划：极简 2~3 字核心主菜文字胶囊 + 虚线暖框
                    let shortTitle = String(planDish.name.prefix(3))
                    Text(shortTitle)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(Color(red: 0.62, green: 0.28, blue: 0.14))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(red: 0.99, green: 0.95, blue: 0.90))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(
                                            isSelected ? Color(red: 0.85, green: 0.34, blue: 0.22) : Color(red: 0.88, green: 0.56, blue: 0.30).opacity(0.55),
                                            style: StrokeStyle(lineWidth: isSelected ? 1.4 : 1, dash: [3, 2])
                                        )
                                )
                        )
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .preference(
                                        key: CalendarDayFramePreferenceKey.self,
                                        value: [dayKey: geo.frame(in: .global)]
                                    )
                            }
                        )
                        .overlay(alignment: .topTrailing) {
                            if plannedDishes.count > 1 {
                                Text("×\(plannedDishes.count)")
                                    .font(.system(size: 7.5, weight: .heavy, design: .rounded))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 3.5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule().fill(Color(red: 0.86, green: 0.42, blue: 0.20))
                                    )
                                    .offset(x: 4, y: -5)
                            }
                        }
                } else {
                    Circle()
                        .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                        .frame(width: 30, height: 30)
                        .overlay(
                            Circle()
                                .stroke(isSelected ? Color.accentColor.opacity(0.65) : Color.clear, lineWidth: 1.2)
                                .frame(width: 26, height: 26)
                        )
                }
            }
            .frame(height: 34)
            
            // 底部小圆点（已完成=暖色实心点，计划中=浅琥珀点）
            HStack(spacing: 2.5) {
                if totalCount > 0 {
                    ForEach(0..<min(totalCount, 3), id: \.self) { idx in
                        Circle()
                            .fill(firstCompletedRecord != nil ? dotColors[idx % dotColors.count] : Color(red: 0.92, green: 0.62, blue: 0.34).opacity(0.75))
                            .frame(width: 3.5, height: 3.5)
                    }
                }
            }
            .frame(height: 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.08) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard Date() > suppressDayTapUntil else { return }
            let dayValidRecords = recordsForDate(date).filter { $0.isPhotoCard || dishMap[$0.dishId] != nil }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                selectedDate = date
            }
            if !dayValidRecords.isEmpty {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                openCardDeck(for: date, initialIndex: 0)
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
        .onLongPressGesture(minimumDuration: 0.22, maximumDistance: 14) {
            suppressDayTapUntil = Date().addingTimeInterval(0.45)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            selectedDate = date
            photoCaptureTargetDate = date
            showPhotoCaptureSheet = true
        }
    }
    
    // MARK: - Selected Day Detail (支持菜单卡 & 照片卡；长按进入编辑态可拖拽移动与删除；底部常驻加号栏添加菜谱)
    @ViewBuilder
    private var selectedDayDetailSection: some View {
        if calendarMode == .month, let activeDate = selectedDate {
            let dayRecords = recordsForDate(activeDate).filter { $0.isPhotoCard || dishMap[$0.dishId] != nil }
            let dateString = formatDateString(activeDate)
            let totalCalories = dayRecords.reduce(0) { sum, rec in
                guard let d = dishMap[rec.dishId] else { return sum }
                return sum + (Int(d.caloriesNumber) ?? 0)
            }
            
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(dateString)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundColor(.primary)
                    
                    if calendar.isDateInToday(activeDate) {
                        Text("今天")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    
                    if !dayRecords.isEmpty {
                        Text("共 \(dayRecords.count) 项\(totalCalories > 0 ? " · \(totalCalories)大卡" : "")")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(Color(uiColor: .secondaryLabel))
                    }
                    
                    Spacer()
                    
                    if isEditingDayRecords {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                isEditingDayRecords = false
                                draggingRecordId = nil
                                dragRecordOffsetY = 0
                            }
                        }) {
                            Text("完成")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color(red: 0.16, green: 0.14, blue: 0.13)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4)
                
                if !dayRecords.isEmpty {
                    let dayKey = calendar.startOfDay(for: activeDate)
                    let rowStep: CGFloat = 96
                    VStack(spacing: 10) {
                        ForEach(Array(dayRecords.enumerated()), id: \.element.id) { idx, record in
                            let isBeingDragged = (draggingRecordId == record.id)
                            let siblingShiftY: CGFloat = {
                                guard draggingRecordId != nil, !isBeingDragged else { return 0 }
                                if dragStartIndex < dragHoverIndex {
                                    // 向下拖：中间卡片上移一格
                                    return (idx > dragStartIndex && idx <= dragHoverIndex) ? -rowStep : 0
                                } else if dragStartIndex > dragHoverIndex {
                                    // 向上拖：中间卡片下移一格
                                    return (idx >= dragHoverIndex && idx < dragStartIndex) ? rowStep : 0
                                }
                                return 0
                            }()

                            let card = dayRecordCard(
                                record: record,
                                idx: idx,
                                totalCount: dayRecords.count,
                                dayKey: dayKey,
                                dayRecords: dayRecords
                            )
                            .offset(y: isBeingDragged ? dragRecordOffsetY : siblingShiftY)
                            .scaleEffect(isBeingDragged ? 1.03 : 1.0)
                            .shadow(color: isBeingDragged ? Color.black.opacity(0.14) : .clear, radius: 14, y: 6)
                            .zIndex(isBeingDragged ? 20 : 1)
                            .animation(.spring(response: 0.26, dampingFraction: 0.84), value: dragHoverIndex)

                            if isEditingDayRecords {
                                card
                                    .highPriorityGesture(
                                        DragGesture(minimumDistance: 6, coordinateSpace: .named("calendarRecordsList"))
                                            .onChanged { value in
                                                if draggingRecordId == nil {
                                                    draggingRecordId = record.id
                                                    dragStartIndex = idx
                                                    dragHoverIndex = idx
                                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                                }
                                                guard draggingRecordId == record.id else { return }
                                                dragRecordOffsetY = value.translation.height
                                                let deltaSlots = Int(round(dragRecordOffsetY / rowStep))
                                                let nextHover = max(0, min(dayRecords.count - 1, dragStartIndex + deltaSlots))
                                                if nextHover != dragHoverIndex {
                                                    dragHoverIndex = nextHover
                                                    UISelectionFeedbackGenerator().selectionChanged()
                                                }
                                            }
                                            .onEnded { _ in
                                                guard draggingRecordId == record.id else { return }
                                                let fromIdx = dragStartIndex
                                                let toIdx = dragHoverIndex
                                                if fromIdx != toIdx,
                                                   fromIdx >= 0, fromIdx < dayRecords.count,
                                                   toIdx >= 0, toIdx < dayRecords.count {
                                                    let fromId = dayRecords[fromIdx].id
                                                    let toId = dayRecords[toIdx].id
                                                    draggingRecordId = nil
                                                    dragRecordOffsetY = 0
                                                    moveRecord(fromId: fromId, toId: toId)
                                                } else {
                                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                                        draggingRecordId = nil
                                                        dragRecordOffsetY = 0
                                                    }
                                                }
                                            }
                                    )
                            } else {
                                card
                            }
                        }
                    }
                    .coordinateSpace(name: "calendarRecordsList")
                } else {
                    // Empty state hint
                    VStack(spacing: 8) {
                        Image(systemName: "frying.pan.fill")
                            .font(.system(size: 26))
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                            .padding(.top, 4)
                        
                        Text("这天还没有记录 · 点下方添加菜谱、拍照或传图")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(Color(uiColor: .secondaryLabel))
                            .multilineTextAlignment(.center)
                            .padding(.bottom, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color(uiColor: .systemBackground).opacity(0.85))
                    )
                }
                
                // 最底部常驻三等分快捷栏：添加菜谱 / 相机 / 相册
                HStack(spacing: 10) {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if isEditingDayRecords {
                            isEditingDayRecords = false
                        }
                        showDishPickerSheet = true
                    }) {
                        calendarBottomActionLabel(icon: "plus", title: "添加菜谱")
                    }
                    .buttonStyle(.plain)
                    
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if isEditingDayRecords {
                            isEditingDayRecords = false
                        }
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            quickCameraTargetDate = activeDate
                            showQuickTodayCamera = true
                        } else {
                            dataManager.showToast("当前设备不支持相机")
                        }
                    }) {
                        calendarBottomActionLabel(icon: "camera", title: "相机")
                    }
                    .buttonStyle(.plain)
                    
                    PhotosPicker(
                        selection: $selectedDayAlbumPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        calendarBottomActionLabel(icon: "photo.on.rectangle", title: "相册")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
    
    @ViewBuilder
    private func calendarBottomActionLabel(icon: String, title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .bold))
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundColor(Color(red: 0.32, green: 0.30, blue: 0.28))
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .systemBackground).opacity(0.9))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.black.opacity(0.10), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                )
        )
    }
    
    @ViewBuilder
    private func dayRecordCard(
        record: CookingRecord,
        idx: Int,
        totalCount: Int,
        dayKey: Date,
        dayRecords: [CookingRecord]
    ) -> some View {
        let dish = dishMap[record.dishId]
        let coverImage = record.isPhotoCard ? (record.photoFileName ?? "") : (dish?.imageName ?? "")
        let titleText = record.isPhotoCard ? (record.customTitle ?? "下厨随手拍") : (dish?.name ?? "美食记录")
        let subtitleText = record.isPhotoCard ? (record.note ?? "美食照片打卡") : (record.note ?? dish?.subtitle ?? "")
        
        ZStack(alignment: .topLeading) {
            HStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    DishImageView(coverImage)
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: Color.black.opacity(0.10), radius: 5, y: 2)
                    
                    if record.isPhotoCard {
                        Text("照片")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(red: 0.16, green: 0.55, blue: 0.35)))
                            .padding(4)
                    } else if record.isPlanned {
                        Text("计划")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(red: 0.86, green: 0.44, blue: 0.18)))
                            .padding(4)
                    } else if idx == 0 && totalCount > 1 {
                        Text("封面")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.black.opacity(0.65)))
                            .padding(4)
                    }
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(titleText)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    
                    Text(subtitleText)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .lineLimit(1)
                    
                    if let dish = dish, !record.isPhotoCard {
                        HStack(spacing: 6) {
                            Label(dish.cookingTime, systemImage: "timer")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(Color.accentColor)
                            Text("·")
                                .foregroundColor(.secondary)
                            Text(dish.calories)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                        }
                    } else if record.isPhotoCard {
                        Label("点击查看大图", systemImage: "photo")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(Color(red: 0.16, green: 0.55, blue: 0.35))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                
                if !isEditingDayRecords && record.isPlanned {
                    // 非编辑态下仅计划卡保留「换一道」和「打卡完成」，取消删除按钮
                    HStack(spacing: 6) {
                        Button(action: { swapPlannedRecord(record) }) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(Color(red: 0.82, green: 0.44, blue: 0.14))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color(red: 0.96, green: 0.62, blue: 0.24).opacity(0.16)))
                        }
                        .buttonStyle(.plain)
                        
                        Button(action: { markRecordCompleted(record) }) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(Color(red: 0.16, green: 0.55, blue: 0.35))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color(red: 0.16, green: 0.55, blue: 0.35).opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(uiColor: .systemBackground))
                    .shadow(color: Color.black.opacity(0.05), radius: 8, y: 3)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onTapGesture {
                guard !isEditingDayRecords else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                openCardDeck(for: record.date, initialIndex: idx)
            }
            .onLongPressGesture(minimumDuration: 0.4) {
                guard !isEditingDayRecords else { return }
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                draggingRecordId = nil
                withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                    isEditingDayRecords = true
                }
            }
            
            // 编辑态左上角红色减号删除按钮（与首页菜单编辑态一致）
            if isEditingDayRecords {
                Button(action: {
                    removeRecord(record)
                    if dayRecords.count <= 1 {
                        isEditingDayRecords = false
                    }
                }) {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(.red)
                        .background(Circle().fill(Color.white).padding(3))
                }
                .buttonStyle(.plain)
                .offset(x: -7, y: -7)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .jiggle(isJiggling: isEditingDayRecords, seed: record.id.hashValue)
    }
    
    // MARK: - Helper Methods
    private var recordsInCurrentMonth: [CookingRecord] {
        cookingRecords.filter { calendar.isDate($0.date, equalTo: currentMonth, toGranularity: .month) }
    }
    
    private var recordsByDay: [Date: [CookingRecord]] {
        Dictionary(grouping: cookingRecords) { calendar.startOfDay(for: $0.date) }
    }
    
    private func recordsForDate(_ date: Date) -> [CookingRecord] {
        let dayStart = calendar.startOfDay(for: date)
        return recordsByDay[dayStart] ?? []
    }

    private func openCardDeck(for date: Date, initialIndex: Int = 0) {
        let validRecords = recordsForDate(date).filter { $0.isPhotoCard || dishMap[$0.dishId] != nil }
        guard !validRecords.isEmpty else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        let dateLabel = f.string(from: date)

        let deckItems: [CalendarDeckCardItem] = validRecords.compactMap { rec in
            if !rec.isPhotoCard, let dish = dishMap[rec.dishId] {
                return .dish(dish)
            } else if let photoName = rec.photoFileName, !photoName.isEmpty {
                let title = (rec.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "下厨随手拍"
                let note = (rec.note?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "记录这一餐的烟火日常"
                return .photo(CalendarPhotoCardPayload(
                    id: rec.id,
                    fileName: photoName,
                    title: title,
                    note: note,
                    dateLabel: dateLabel
                ))
            }
            return nil
        }
        guard !deckItems.isEmpty else { return }
        let safeIndex = min(max(0, initialIndex), deckItems.count - 1)
        let dayKey = calendar.startOfDay(for: date)
        let sourceRect = dayFrames[dayKey] ?? .zero
        if let onSelectCalendarDeck {
            onSelectCalendarDeck(deckItems, safeIndex, sourceRect)
        } else if case .dish(let dish) = deckItems[safeIndex] {
            onSelectDish(dish, sourceRect)
        }
    }
    
    private func toggleDish(_ dish: Dish, on date: Date) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if let idx = cookingRecords.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: date) && $0.dishId == dish.id }) {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                cookingRecords.remove(at: idx)
            }
        } else {
            let todayStart = calendar.startOfDay(for: Date())
            let targetStart = calendar.startOfDay(for: date)
            let isFutureDate = targetStart > todayStart
            let newRecord = CookingRecord(
                date: date,
                dishId: dish.id,
                note: dish.subtitle,
                isPlanned: false
            )
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                cookingRecords.append(newRecord)
            }
            AnalyticsManager.shared.track(eventName: "cook_checkin", properties: [
                "dish_id": dish.id,
                "dish_name": dish.name,
                "entry": isFutureDate ? "calendar_plan_picker" : "calendar_picker"
            ])
        }
    }
    
    /// 获取目标月份中所有尚未到来的日期（含明天及以后；若目标月是未来整月则包含整月）
    private func remainingFutureDaysInMonth(_ month: Date) -> [Date] {
        let todayStart = calendar.startOfDay(for: Date())
        return generateDaysInMonth(for: month).compactMap { $0 }.filter { day in
            calendar.startOfDay(for: day) > todayStart
        }
    }
    
    private func plannedRecordsInMonth(_ month: Date) -> [CookingRecord] {
        let todayStart = calendar.startOfDay(for: Date())
        return cookingRecords.filter {
            $0.isPlanned
            && calendar.isDate($0.date, equalTo: month, toGranularity: .month)
            && calendar.startOfDay(for: $0.date) > todayStart
        }
    }
    
    /// 一键智能规划当月剩余日期的饮食计划（从私房菜谱库尽量不重样排布）
    private func generateMonthlyPlan(dishesPerDay: Int, skipExisting: Bool) {
        let targetDays = remainingFutureDaysInMonth(currentMonth)
        guard !targetDays.isEmpty, !dishes.isEmpty else { return }
        
        var pool = dishes.shuffled()
        var poolIdx = 0
        var lastDayDishIds = Set<String>()
        var addedDays = 0
        var addedDishes = 0
        
        withAnimation(.spring(response: 0.38, dampingFraction: 0.84)) {
            if !skipExisting {
                let targetDayStarts = Set(targetDays.map { calendar.startOfDay(for: $0) })
                cookingRecords.removeAll { rec in
                    rec.isPlanned && targetDayStarts.contains(calendar.startOfDay(for: rec.date))
                }
            }
            
            for day in targetDays {
                let existing = recordsForDate(day)
                if skipExisting && !existing.isEmpty { continue }
                
                var chosenForDay = Set<String>(existing.map(\.dishId))
                var dayPickedCount = 0
                var guardAttempts = 0
                
                while dayPickedCount < dishesPerDay && guardAttempts < dishes.count * 2 {
                    guardAttempts += 1
                    if poolIdx >= pool.count {
                        pool = dishes.shuffled()
                        poolIdx = 0
                    }
                    let candidate = pool[poolIdx]
                    poolIdx += 1
                    
                    if chosenForDay.contains(candidate.id) { continue }
                    if dishes.count > dishesPerDay * 2 && lastDayDishIds.contains(candidate.id) && guardAttempts < dishes.count {
                        continue
                    }
                    
                    chosenForDay.insert(candidate.id)
                    cookingRecords.append(CookingRecord(
                        date: day,
                        dishId: candidate.id,
                        note: "饮食计划 · \(candidate.subtitle)",
                        isPlanned: true
                    ))
                    dayPickedCount += 1
                    addedDishes += 1
                }
                if dayPickedCount > 0 {
                    addedDays += 1
                    lastDayDishIds = chosenForDay
                }
            }
        }
        
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if addedDishes > 0 {
            dataManager.showToast("已为 \(addedDays) 天规划共 \(addedDishes) 道菜谱")
        } else {
            dataManager.showToast("本月剩余日期均已有安排")
        }
    }
    
    private func clearFuturePlansInMonth(_ month: Date) {
        let todayStart = calendar.startOfDay(for: Date())
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            cookingRecords.removeAll { rec in
                rec.isPlanned
                && calendar.isDate(rec.date, equalTo: month, toGranularity: .month)
                && calendar.startOfDay(for: rec.date) > todayStart
            }
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dataManager.showToast("已清空本月未来饮食计划")
    }
    
    private func swapPlannedRecord(_ record: CookingRecord) {
        guard dishes.count > 1,
              let idx = cookingRecords.firstIndex(where: { $0.id == record.id }) else { return }
        let sameDayIds = Set(recordsForDate(record.date).map(\.dishId))
        let candidates = dishes.filter { !sameDayIds.contains($0.id) }
        guard let replacement = (candidates.isEmpty ? dishes.filter { $0.id != record.dishId } : candidates).randomElement() else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            cookingRecords[idx] = CookingRecord(
                id: record.id,
                date: record.date,
                dishId: replacement.id,
                note: "饮食计划 · \(replacement.subtitle)",
                isPlanned: true
            )
        }
    }
    
    private func markRecordCompleted(_ record: CookingRecord) {
        guard let idx = cookingRecords.firstIndex(where: { $0.id == record.id }) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) {
            cookingRecords[idx].isPlanned = false
        }
    }
    
    private func changeWeek(by deltaWeeks: Int) {
        if let next = calendar.date(byAdding: .day, value: deltaWeeks * 7, to: currentWeekAnchor) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                currentWeekAnchor = next
                currentMonth = next
            }
        }
    }
    
    private func generateDaysInWeek(for anchor: Date) -> [Date] {
        let startOfAnchor = calendar.startOfDay(for: anchor)
        let weekday = calendar.component(.weekday, from: startOfAnchor)
        // Monday = 1 -> offset 0; Sunday = 1 -> offset -6
        let daysFromMonday = (weekday + 5) % 7
        guard let monday = calendar.date(byAdding: .day, value: -daysFromMonday, to: startOfAnchor) else {
            return []
        }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: monday) }
    }
    
    private func weekRangeString(from anchor: Date) -> String {
        let week = generateDaysInWeek(for: anchor)
        guard let first = week.first, let last = week.last else { return monthYearString(from: anchor) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M/d"
        return "\(f.string(from: first)) - \(f.string(from: last))"
    }
    
    private func removeRecord(_ record: CookingRecord) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeInOut(duration: 0.52)) {
            cookingRecords.removeAll { $0.id == record.id }
        }
    }
    
    private func moveRecord(fromId: String, toId: String) {
        guard fromId != toId,
              let fromIdx = cookingRecords.firstIndex(where: { $0.id == fromId }),
              let toIdx = cookingRecords.firstIndex(where: { $0.id == toId }) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            let item = cookingRecords.remove(at: fromIdx)
            cookingRecords.insert(item, at: toIdx)
        }
    }
    
    #if DEBUG
    private func promoAddTodayCalendarPhoto() {
        let today = Date()
        currentMonth = today
        currentWeekAnchor = today
        selectedDate = today
        if let img = UIImage(named: "preset_01_cover") {
            addPhotoRecord(image: img, title: "番茄滑蛋肥牛饭", on: today)
        }
    }

    private func promoOpenTodayCalendarPhoto() {
        let today = Date()
        guard let photoRec = cookingRecords.first(where: { rec in
            calendar.isDate(rec.date, inSameDayAs: today) && rec.photoFileName != nil
        }),
              let fn = photoRec.photoFileName else { return }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M月d日"
        let payload = CalendarPhotoCardPayload(
            id: photoRec.id,
            fileName: fn,
            title: photoRec.customTitle ?? "下厨随手拍",
            note: photoRec.note ?? "今日下厨打卡",
            dateLabel: df.string(from: photoRec.date)
        )
        onSelectCalendarDeck?([.photo(payload)], 0, .zero)
    }
    #endif

    private func addPhotoRecord(image: UIImage, title: String, on date: Date) {
        guard let fileName = CookingRecord.savePhoto(image) else {
            dataManager.showToast("照片保存失败，请重试")
            return
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let timeStr = f.string(from: Date())
        let record = CookingRecord(
            date: date,
            dishId: "",
            note: "\(timeStr) 美食随手拍",
            isPlanned: false,
            photoFileName: fileName,
            customTitle: cleanTitle.isEmpty ? "下厨随手拍" : cleanTitle
        )
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            cookingRecords.insert(record, at: 0)
            selectedDate = date
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dataManager.showToast("已保存照片卡片到日历")
    }
    
    private func promoteRecordAsCover(_ record: CookingRecord) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            cookingRecords.removeAll { $0.id == record.id }
            cookingRecords.insert(record, at: 0)
        }
    }
    
    private func changeMonth(by value: Int) {
        if let newMonth = calendar.date(byAdding: .month, value: value, to: currentMonth) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                currentMonth = newMonth
                selectedDate = nil
            }
        }
    }
    
    private func monthYearString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        return formatter.string(from: date)
    }
    
    private func formatDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: date)
    }
    
    private func generateDaysInMonth(for date: Date) -> [Date?] {
        guard let monthInterval = calendar.dateInterval(of: .month, for: date),
              let daysInMonth = calendar.range(of: .day, in: .month, for: date)?.count else {
            return []
        }
        
        let firstDay = monthInterval.start
        var weekday = calendar.component(.weekday, from: firstDay)
        weekday = (weekday + 5) % 7
        
        var days: [Date?] = Array(repeating: nil, count: weekday)
        
        for day in 1...daysInMonth {
            if let d = calendar.date(byAdding: .day, value: day - 1, to: firstDay) {
                days.append(d)
            }
        }
        
        return days
    }
}

// MARK: - Unified Profile & Avatar Edit Sheet
struct EditProfileSheet: View {
    @ObservedObject private var dataManager = RecipeDataManager.shared
    @ObservedObject private var cloudSync = CookyCloudSyncManager.shared
    @ObservedObject private var storeKit = CookyStoreKitManager.shared
    @Binding var isPresented: Bool
    
    @State private var nickname: String = ""
    @State private var bio: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    
    private let presetIcons: [(id: String, name: String, icon: String)] = [
        ("person.fill", "经典人物", "person.fill"),
        ("sailboat.fill", "船长航海", "sailboat.fill"),
        ("fork.knife", "厨房主理", "fork.knife"),
        ("cup.and.saucer.fill", "慢调生活", "cup.and.saucer.fill"),
        ("flame.fill", "生活烟火", "flame.fill"),
        ("sparkles", "灵感闪耀", "sparkles")
    ]
    
    var body: some View {
        NavigationView {
            Form {
                // 1. 头像设置（当前预览 + 相册选择 + 预设图标）
                Section(header: Text("头像")) {
                    VStack(spacing: 16) {
                        MinimalistAvatarView(size: 80, showCameraBadge: false)
                            .padding(.top, 4)
                        
                        PhotosPicker(
                            selection: $selectedPhotoItem,
                            matching: .images,
                            photoLibrary: .shared()
                        ) {
                            HStack(spacing: 6) {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("从相册选取照片")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundColor(.primary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().stroke(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                        .onChange(of: selectedPhotoItem) { _, newItem in
                            guard let item = newItem else { return }
                            Task {
                                if let data = try? await item.loadTransferable(type: Data.self) {
                                    await MainActor.run {
                                        dataManager.setCustomAvatar(data: data)
                                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    }
                                }
                            }
                        }
                        
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                            ForEach(presetIcons, id: \.id) { preset in
                                let isSelected = (dataManager.customAvatarData == nil && dataManager.selectedAvatarPreset == preset.icon)
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    dataManager.setAvatarPreset(preset.icon)
                                }) {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            Circle()
                                                .fill(
                                                    LinearGradient(
                                                        colors: [
                                                            Color(red: 0.16, green: 0.16, blue: 0.18),
                                                            Color(red: 0.08, green: 0.08, blue: 0.09)
                                                        ],
                                                        startPoint: .topLeading,
                                                        endPoint: .bottomTrailing
                                                    )
                                                )
                                                .frame(width: 42, height: 42)
                                            
                                            Image(systemName: preset.icon)
                                                .font(.system(size: 18, weight: .semibold))
                                                .foregroundColor(.white)
                                        }
                                        .overlay(
                                            Circle()
                                                .stroke(
                                                    isSelected ? Color.accentColor : Color.clear,
                                                    lineWidth: isSelected ? 2.2 : 0
                                                )
                                        )
                                        
                                        Text(preset.name)
                                            .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                                            .foregroundColor(isSelected ? Color.accentColor : .secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.65))
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                
                // 2. 私厨身份（限 4 汉字 / 8 字母 + 私厨号）
                Section(
                    header: Text("私厨身份"),
                    footer: Text("昵称最多 4 个汉字或 8 个英文字母，保存后将同步展示在首页「xxx.de私厨」。")
                ) {
                    HStack {
                        Text("昵称")
                            .font(.system(size: 15))
                        Spacer()
                        TextField("最多 4 汉字 / 8 字母", text: $nickname)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: nickname) { _, newValue in
                                let clamped = RecipeDataManager.clampedNickname(newValue)
                                if clamped != newValue {
                                    nickname = clamped
                                }
                            }
                        Text("\(RecipeDataManager.nicknameVisualUnits(nickname))/\(RecipeDataManager.maxNicknameVisualUnits)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                            .monospacedDigit()
                    }
                    
                    if !dataManager.userIdNumber.isEmpty {
                        HStack {
                            Text("私厨号")
                                .font(.system(size: 15))
                            Spacer()
                            Text(dataManager.userIdNumber)
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                        }
                    }
                }
            }
            .navigationTitle("编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        UserDefaults.standard.set(true, forKey: "cooky_has_completed_nickname_setup_v1")
                        isPresented = false
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        dataManager.updateProfile(nickname: nickname, bio: bio)
                        isPresented = false
                    }
                    .font(.system(size: 16, weight: .bold))
                }
            }
            .onAppear {
                nickname = (dataManager.userNickname == "游客") ? "" : dataManager.userNickname
                bio = dataManager.userBio
            }
        }
    }
}

private struct CalendarDayFramePreferenceKey: PreferenceKey {
    static var defaultValue: [Date: CGRect] = [:]
    static func reduce(value: inout [Date: CGRect], nextValue: () -> [Date: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// MARK: - 一键规划本月饮食计划配置弹窗（极简版：默认保留已有安排）
private struct MonthMealPlannerSheet: View {
    let targetMonth: Date
    let remainingDaysCount: Int
    let availableDishCount: Int
    let onGeneratePlan: (Int) -> Void
    
    @Environment(\.dismiss) private var dismiss
    @State private var dishesPerDay: Int = 2
    
    private var monthTitle: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月"
        return f.string(from: targetMonth)
    }
    
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("每天安排几道菜")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.primary)
                    HStack(spacing: 10) {
                        ForEach([1, 2, 3], id: \.self) { count in
                            let selected = (dishesPerDay == count)
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                dishesPerDay = count
                            }) {
                                Text("\(count) 道菜")
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundColor(selected ? .white : .primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(selected ? Color(red: 0.85, green: 0.34, blue: 0.22) : Color(uiColor: .secondarySystemBackground))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                
                Spacer(minLength: 4)
                
                Button(action: {
                    onGeneratePlan(dishesPerDay)
                    dismiss()
                }) {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14, weight: .bold))
                        Text("立即规划\(monthTitle)未来饮食")
                            .font(.system(size: 15.5, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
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
                    .clipShape(Capsule())
                    .shadow(color: Color(red: 0.85, green: 0.30, blue: 0.20).opacity(0.28), radius: 8, y: 4)
                }
                .buttonStyle(.plain)
                .disabled(remainingDaysCount == 0 || availableDishCount == 0)
            }
            .padding(20)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

// MARK: - 日历补录 / 多菜添加选择器
private struct CalendarDishPickerSheet: View {
    let date: Date
    let categories: [DishCategory]
    let existingDishIds: Set<String>
    let onToggleDish: (Dish) -> Void
    
    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var selectedCategoryId: String = "all"
    @State private var localAddedIds: Set<String> = []
    
    private var dateLabel: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: date)
    }
    
    private var filteredDishes: [Dish] {
        let base: [Dish]
        if selectedCategoryId == "all" {
            base = categories.flatMap(\.dishes)
        } else {
            base = categories.first(where: { $0.id == selectedCategoryId })?.dishes ?? []
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { dish in
            dish.name.lowercased().contains(q)
            || dish.subtitle.lowercased().contains(q)
            || dish.ingredients.contains(where: { $0.lowercased().contains(q) })
        }
    }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 搜索框
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                    TextField("搜索菜名或食材...", text: $searchText)
                        .font(.system(size: 14.5))
                    if !searchText.isEmpty {
                        Button(action: { searchText = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 8)
                
                // 分类筛选胶囊
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        categoryChip(id: "all", title: "全部")
                        ForEach(categories) { cat in
                            categoryChip(id: cat.id, title: cat.name)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                
                // 菜谱列表（支持连续多选添加）
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredDishes) { dish in
                            let isAdded = localAddedIds.contains(dish.id)
                            HStack(spacing: 12) {
                                DishImageView(dish.imageName)
                                    .scaledToFill()
                                    .frame(width: 54, height: 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(dish.name)
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Text("\(dish.cookingTime) · \(dish.calories)")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.secondary)
                                }
                                
                                Spacer()
                                
                                Button(action: {
                                    if isAdded {
                                        localAddedIds.remove(dish.id)
                                    } else {
                                        localAddedIds.insert(dish.id)
                                    }
                                    onToggleDish(dish)
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: isAdded ? "checkmark" : "plus")
                                            .font(.system(size: 11, weight: .bold))
                                        Text(isAdded ? "已添加" : "添加")
                                            .font(.system(size: 12.5, weight: .bold))
                                    }
                                    .foregroundColor(isAdded ? Color(red: 0.16, green: 0.55, blue: 0.35) : .white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule().fill(
                                            isAdded
                                                ? Color(red: 0.16, green: 0.55, blue: 0.35).opacity(0.14)
                                                : Color(red: 0.16, green: 0.14, blue: 0.13)
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(10)
                            .background(Color(uiColor: .systemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("添加 \(dateLabel) 菜谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(.system(size: 15, weight: .bold))
                }
            }
            .onAppear {
                localAddedIds = existingDishIds
            }
        }
    }
    
    @ViewBuilder
    private func categoryChip(id: String, title: String) -> some View {
        let selected = (selectedCategoryId == id)
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            selectedCategoryId = id
        }) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(selected ? .white : .primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(selected ? Color(red: 0.85, green: 0.34, blue: 0.22) : Color(uiColor: .systemBackground))
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 日历卡片拖拽排序 Delegate
private struct CalendarRecordDropDelegate: DropDelegate {
    let targetId: String
    @Binding var draggingId: String?
    let onMove: (String, String) -> Void
    
    func dropEntered(info: DropInfo) {
        guard let dragging = draggingId, dragging != targetId else { return }
        onMove(dragging, targetId)
    }
    
    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
    
    func performDrop(info: DropInfo) -> Bool {
        draggingId = nil
        return true
    }
}

// MARK: - 照片卡片全屏大图预览
private struct CalendarPhotoPreviewItem: Identifiable {
    let fileName: String
    var id: String { fileName }
}

private struct CalendarPhotoLightboxView: View {
    let fileName: String
    let onDismiss: () -> Void
    
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            
            VStack {
                Spacer()
                DishImageView(fileName)
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 12)
                Spacer()
            }
            
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.18)))
            }
            .padding(.top, 56)
            .padding(.trailing, 20)
        }
        .onTapGesture {
            onDismiss()
        }
    }
}

// MARK: - 长按日期直接弹出：首格为相机按钮的原生相册网格（支持拍照或点选相册照片直接存为日历卡片）
private struct CalendarCameraPhotoSheet: View {
    let date: Date
    let onPhotoPicked: (UIImage, String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var authStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var assets: [PHAsset] = []
    @State private var loadingAssetId: String? = nil
    @State private var showCamera: Bool = false
    @State private var showCameraUnavailableAlert: Bool = false

    private let imageManager = PHCachingImageManager()
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2.5), count: 3)

    private var dateLabel: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: date)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部极简标题栏
            HStack(spacing: 10) {
                Text("\(dateLabel) · 选择照片")
                    .font(.system(size: 16.5, weight: .bold))
                    .foregroundColor(.primary)

                Spacer()

                if authStatus == .limited {
                    Button("更多照片") {
                        presentLimitedPicker()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
                }

                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color(uiColor: .secondarySystemBackground)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider().opacity(0.45)

            // 3 列原生相册网格（第 1 格固定为照相机按钮，紧接最新照片）
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 2.5) {
                    // 第 1 格：照相机入口
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            showCamera = true
                        } else {
                            showCameraUnavailableAlert = true
                        }
                    }) {
                        GeometryReader { tileGeo in
                            VStack(spacing: 7) {
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 24, weight: .semibold))
                                    .foregroundColor(.primary)
                                Text("拍摄照片")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(.primary)
                            }
                            .frame(width: tileGeo.size.width, height: tileGeo.size.width)
                            .background(Color(uiColor: .secondarySystemBackground))
                        }
                        .aspectRatio(1, contentMode: .fit)
                    }
                    .buttonStyle(.plain)

                    // 第 2..N 格：用户相册最新照片
                    ForEach(assets, id: \.localIdentifier) { asset in
                        CalendarPhotoGridTile(
                            asset: asset,
                            imageManager: imageManager,
                            isLoading: loadingAssetId == asset.localIdentifier
                        ) {
                            selectAsset(asset)
                        }
                    }
                }
                .padding(.top, 2.5)
                .padding(.bottom, 28)

                // 无相册权限时的友好引导（仍可通过第 1 格直接拍照）
                if authStatus == .denied || authStatus == .restricted {
                    VStack(spacing: 10) {
                        Text("未开启相册访问权限")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundColor(.primary)
                        Text("开启后可在此直接挑选相册美食照片，或点击上方「拍摄照片」直接拍照")
                            .font(.system(size: 12.5))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button("前往系统设置开启") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.black))
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 28)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .onAppear {
            loadPhotosWithPermission()
        }
        .fullScreenCover(isPresented: $showCamera) {
            CalendarSystemCameraPicker { image in
                showCamera = false
                if let image {
                    onPhotoPicked(image, "")
                    dismiss()
                }
            }
            .ignoresSafeArea()
        }
        .alert("当前设备不支持相机", isPresented: $showCameraUnavailableAlert) {
            Button("好的", role: .cancel) {}
        } message: {
            Text("模拟器无法调用摄像头，请直接点选相册照片或使用真机拍照。")
        }
    }

    private func loadPhotosWithPermission() {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        authStatus = current
        switch current {
        case .authorized, .limited:
            fetchRecentAssets()
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                DispatchQueue.main.async {
                    self.authStatus = newStatus
                    if newStatus == .authorized || newStatus == .limited {
                        self.fetchRecentAssets()
                    }
                }
            }
        default:
            break
        }
    }

    private func fetchRecentAssets() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 180
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var fetched: [PHAsset] = []
        fetched.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            fetched.append(asset)
        }
        self.assets = fetched
    }

    private func selectAsset(_ asset: PHAsset) {
        guard loadingAssetId == nil else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        loadingAssetId = asset.localIdentifier

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast
        let targetSize = CGSize(width: 1600, height: 1600)

        imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFit,
            options: options
        ) { image, info in
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            if isDegraded { return }
            DispatchQueue.main.async {
                self.loadingAssetId = nil
                if let image {
                    self.onPhotoPicked(image, "")
                    self.dismiss()
                }
            }
        }
    }

    private func presentLimitedPicker() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let rootVC = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var topVC = rootVC
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: topVC) { _ in
            DispatchQueue.main.async {
                self.fetchRecentAssets()
            }
        }
    }
}

private struct CalendarPhotoGridTile: View {
    let asset: PHAsset
    let imageManager: PHCachingImageManager
    let isLoading: Bool
    let onTap: () -> Void

    @State private var thumbnail: UIImage? = nil

    var body: some View {
        Button(action: onTap) {
            GeometryReader { geo in
                ZStack {
                    Color(uiColor: .secondarySystemBackground)
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.width)
                            .clipped()
                    }
                    if isLoading {
                        Color.black.opacity(0.32)
                        ProgressView()
                            .tint(.white)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.width)
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .onAppear {
            guard thumbnail == nil else { return }
            let scale = UIScreen.main.scale
            let pixelSize = CGSize(width: 130 * scale, height: 130 * scale)
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .opportunistic
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            imageManager.requestImage(
                for: asset,
                targetSize: pixelSize,
                contentMode: .aspectFill,
                options: opts
            ) { img, _ in
                if let img {
                    DispatchQueue.main.async {
                        self.thumbnail = img
                    }
                }
            }
        }
    }
}

private struct CalendarSystemCameraPicker: UIViewControllerRepresentable {
    let onPicked: (UIImage?) -> Void
    
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked)
    }
    
    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onPicked: (UIImage?) -> Void
        init(onPicked: @escaping (UIImage?) -> Void) { self.onPicked = onPicked }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let img = info[.originalImage] as? UIImage
            if let captured = img {
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                    guard status == .authorized || status == .limited else { return }
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.creationRequestForAsset(from: captured)
                    }, completionHandler: nil)
                }
            }
            onPicked(img)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onPicked(nil)
        }
    }
}

