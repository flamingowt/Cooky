import SwiftUI
import SafariServices
import StoreKit
import PhotosUI

enum CookyLegalURLs {
    static let base = "https://cooky.feidao-digital.cn"
    static let privacy = URL(string: "\(base)/legal/privacy.html")!
    static let terms = URL(string: "\(base)/legal/terms.html")!
    static let support = URL(string: "\(base)/legal/support.html")!
    static let feedbackEndpoint = URL(string: "\(base)/api/v1/feedback")!
}

struct InAppSafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.dismissButtonStyle = .close
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

struct SafariURLItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// 原生 UIKit 右滑返回识别器：
/// 1. 仅在明确向右水平滑动时触发（不干扰上下滚动与 Toggle 开关）
/// 2. cancelsTouchesInView = true：一旦识别为右滑立即取消底层按钮点击，彻底杜绝按在选项上右滑误触进入子页
/// 3. 直接调用 onDismiss() 走系统默认向下退场动画，无侧滑白屏
private struct RightSwipeDismissInstaller: UIViewRepresentable {
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDismiss: onDismiss)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onDismiss = onDismiss
        DispatchQueue.main.async {
            context.coordinator.attachIfNeeded(from: uiView)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onDismiss: () -> Void
        private weak var attachedView: UIView?
        private var panGesture: UIPanGestureRecognizer?
        private var didTriggerForCurrentGesture = false

        init(onDismiss: @escaping () -> Void) {
            self.onDismiss = onDismiss
        }

        func attachIfNeeded(from anchorView: UIView) {
            // 找到当前 sheet 的顶层宿主视图
            var target: UIView? = anchorView.superview
            while let parent = target?.superview, !(parent is UIWindow) {
                target = parent
            }
            guard let hostView = target, hostView !== attachedView else { return }
            if let old = panGesture, let oldView = attachedView {
                oldView.removeGestureRecognizer(old)
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.cancelsTouchesInView = true
            pan.delaysTouchesBegan = false
            pan.delegate = self
            hostView.addGestureRecognizer(pan)
            attachedView = hostView
            panGesture = pan
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                didTriggerForCurrentGesture = false
            case .changed:
                guard !didTriggerForCurrentGesture else { return }
                let tx = gesture.translation(in: gesture.view).x
                if tx > 68 {
                    didTriggerForCurrentGesture = true
                    onDismiss()
                }
            case .ended:
                guard !didTriggerForCurrentGesture else { return }
                let tx = gesture.translation(in: gesture.view).x
                let vx = gesture.velocity(in: gesture.view).x
                if tx > 48 || vx > 380 {
                    didTriggerForCurrentGesture = true
                    onDismiss()
                }
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // 不拦截 Toggle / Slider 的水平拖动
            var v = touch.view
            while let current = v {
                if current is UISwitch || current is UISlider {
                    return false
                }
                v = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            // 仅在明显向右滑动时接管；点击或上下滚动完全放行
            return v.x > 40 && abs(v.x) > abs(v.y) * 1.6
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // 一旦判定为右滑，禁止与其它手势（含按钮点击/滚动）并发，确保彻底取消点击事件
            return false
        }
    }
}

public struct ProfileView: View {
    public let onDismiss: () -> Void
    @ObservedObject private var dataManager = RecipeDataManager.shared
    @ObservedObject private var cloudSync = CookyCloudSyncManager.shared
    @ObservedObject private var notificationManager = CookyNotificationManager.shared

    @State private var showAccountSheet: Bool = false
    @State private var showSignInSheet: Bool = false
    @State private var showSignOutConfirm: Bool = false
    @State private var showNotificationSheet: Bool = false
    @State private var showTrashCan: Bool = false
    @State private var showFeedbackSheet: Bool = false
    @State private var selectedDetailTitle: String? = nil
    @State private var activeSafariURL: SafariURLItem? = nil
    @State private var isCheckingUpdate: Bool = false
    @State private var updateAlert: UpdateCheckAlert? = nil
    @State private var showECSRestoreConfirm: Bool = false
    @State private var showECSRestoreSheet: Bool = false
    @State private var ecsRestorePhase: ECSRestorePhase = .restoring

    private enum ECSRestorePhase: Equatable {
        case restoring
        case restored(count: Int, folders: [String])
        case noNewData
        case failed(String)
    }

    private struct UpdateCheckAlert: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let storeURL: URL?
    }

    public init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    private var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(short) (\(build))"
    }

    public var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Top Navigation Bar
                HStack {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onDismiss()
                    }) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.primary)
                            .frame(width: 44, height: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }

                    Spacer()

                    Text("设置")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primary)

                    Spacer()

                    Color.clear
                        .frame(width: 44, height: 44)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 6)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 18) {
                        // 分组 0：账号与云同步
                        settingsGroup(title: "账号与云同步") {
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                if cloudSync.isSignedIn {
                                    showAccountSheet = true
                                } else {
                                    showSignInSheet = true
                                }
                            }) {
                                HStack(spacing: 12) {
                                    if cloudSync.isSignedIn {
                                        Image(systemName: "apple.logo")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundColor(.white)
                                            .frame(width: 36, height: 36)
                                            .background(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(Color(red: 0.09, green: 0.09, blue: 0.09))
                                            )
                                    } else {
                                        Image(systemName: "person.fill")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundColor(Color(red: 0.45, green: 0.42, blue: 0.38))
                                            .frame(width: 36, height: 36)
                                            .background(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(Color(red: 0.94, green: 0.92, blue: 0.89))
                                            )
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cloudSync.isSignedIn ? "Apple ID" : "游客模式")
                                            .font(.system(size: 15.5, weight: .semibold))
                                            .foregroundColor(.primary)
                                        Text(cloudSync.isSignedIn ? cloudSync.appleAccountSummary : "仅存本地 · 登录开启跨设备同步")
                                            .font(.system(size: 12))
                                            .foregroundColor(Color(uiColor: .secondaryLabel))
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 8)

                                    if cloudSync.isSignedIn {
                                        Text("已登录")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(Color(red: 0.14, green: 0.56, blue: 0.30))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3.5)
                                            .background(
                                                Capsule().fill(Color(red: 0.14, green: 0.56, blue: 0.30).opacity(0.12))
                                            )
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                                    } else {
                                        Text("登录")
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 13)
                                            .padding(.vertical, 6)
                                            .background(
                                                Capsule().fill(Color(red: 0.09, green: 0.09, blue: 0.09))
                                            )
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            groupDivider

                            HStack(spacing: 12) {
                                Image(systemName: "icloud")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(cloudSync.isGuestMode ? Color(uiColor: .tertiaryLabel) : .primary.opacity(0.8))
                                    .frame(width: 24, alignment: .center)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("iCloud 私人库自动同步")
                                        .font(.system(size: 15, weight: .regular))
                                        .foregroundColor(cloudSync.isGuestMode ? Color(uiColor: .secondaryLabel) : .primary)
                                    Text(cloudSync.isGuestMode ? "登录 Apple ID 后自动开启" : cloudSync.syncStatus.shortLabel)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(Color(uiColor: .secondaryLabel))
                                }

                                Spacer()

                                Toggle("", isOn: Binding(
                                    get: { !cloudSync.isGuestMode && cloudSync.isSyncEnabled },
                                    set: { newVal in
                                        if cloudSync.isGuestMode {
                                            showSignInSheet = true
                                        } else {
                                            cloudSync.isSyncEnabled = newVal
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .tint(.black)
                                .disabled(cloudSync.isGuestMode)
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 56)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if cloudSync.isGuestMode {
                                    showSignInSheet = true
                                }
                            }

                            if !cloudSync.isGuestMode && cloudSync.isSyncEnabled {
                                groupDivider
                                settingRow(
                                    icon: "arrow.triangle.2.circlepath",
                                    title: "立即同步到 iCloud",
                                    isLoading: cloudSync.syncStatus == .syncing
                                ) {
                                    Task {
                                        await cloudSync.syncNow(forcePush: false)
                                        switch cloudSync.syncStatus {
                                        case .synced:
                                            updateAlert = UpdateCheckAlert(
                                                title: "iCloud 同步完成",
                                                message: "你的菜谱、分类与下厨日历已安全保存至个人 iCloud 私人库。",
                                                storeURL: nil
                                            )
                                        case .unavailable(let reason):
                                            updateAlert = UpdateCheckAlert(
                                                title: "暂无法同步",
                                                message: "\(reason)。请在 iPhone「设置 → Apple 账户 → iCloud」中确认已登录并开启 Cooky。",
                                                storeURL: nil
                                            )
                                        case .failed(let msg):
                                            updateAlert = UpdateCheckAlert(
                                                title: "同步未完成",
                                                message: msg,
                                                storeURL: nil
                                            )
                                        default:
                                            break
                                        }
                                    }
                                }
                            }

                            groupDivider
                            settingRow(
                                icon: "arrow.down.doc",
                                title: "数据恢复"
                            ) {
                                AnalyticsManager.shared.track(eventName: "profile_action", properties: ["action": "tap_ecs_restore"])
                                showECSRestoreConfirm = true
                            }
                        }

                        // 分组 1：服务与支持
                        settingsGroup(title: "服务与支持") {
                            settingRow(
                                icon: "bell.badge",
                                title: "下厨提醒设置",
                                trailingText: notificationManager.isAuthorized ? "已开启" : "未开启"
                            ) {
                                showNotificationSheet = true
                            }
                            groupDivider
                            settingRow(icon: "bubble.left.and.text.bubble.right", title: "意见反馈") {
                                AnalyticsManager.shared.track(eventName: "profile_action", properties: ["action": "open_feedback"])
                                showFeedbackSheet = true
                            }
                            groupDivider
                            settingRow(icon: "star", title: "给 Cooky 评分") {
                                AnalyticsManager.shared.track(eventName: "profile_action", properties: ["action": "rate_app"])
                                requestAppReview()
                            }
                            groupDivider
                            let trashCount = dataManager.deletedCategories.count + dataManager.deletedDishes.count
                            settingRow(icon: "trash", title: "我的回收站", badgeCount: trashCount) {
                                AnalyticsManager.shared.track(eventName: "profile_action", properties: ["action": "open_trash"])
                                showTrashCan = true
                            }
                            groupDivider
                            settingRow(icon: "arrow.clockwise.circle", title: "恢复购买") {
                                AnalyticsManager.shared.track(eventName: "profile_action", properties: ["action": "restore_purchase"])
                                Task {
                                    await CookyStoreKitManager.shared.restorePurchases()
                                }
                            }
                        }

                        // 分组 2：隐私与条款
                        settingsGroup(title: "隐私与条款") {
                            settingRow(icon: "hand.raised", title: "隐私政策") {
                                activeSafariURL = SafariURLItem(url: CookyLegalURLs.privacy)
                            }
                            groupDivider
                            settingRow(icon: "doc.text", title: "用户与会员协议") {
                                activeSafariURL = SafariURLItem(url: CookyLegalURLs.terms)
                            }
                            groupDivider
                            settingRow(icon: "questionmark.circle", title: "技术支持与帮助") {
                                activeSafariURL = SafariURLItem(url: CookyLegalURLs.support)
                            }
                            groupDivider
                            settingRow(icon: "sparkles", title: "AI 功能使用规范") {
                                selectedDetailTitle = "AI 功能使用规范"
                            }
                            groupDivider
                            settingRow(icon: "slider.horizontal.3", title: "系统权限管理") {
                                openSystemSettings()
                            }
                            groupDivider
                            settingRow(icon: "chevron.left.forwardslash.chevron.right", title: "开源软件声明") {
                                selectedDetailTitle = "开源软件声明"
                            }
                        }

                        // 分组 3：关于
                        settingsGroup(title: "关于") {
                            settingRow(
                                icon: "arrow.down.circle",
                                title: "检查更新",
                                isLoading: isCheckingUpdate
                            ) {
                                checkForAppStoreUpdate()
                            }
                            groupDivider
                            settingRow(icon: "info.circle", title: "当前版本", detail: appVersionText) {
                                dataManager.showToast("当前版本 \(appVersionText)")
                            }
                        }

                        // 底部退出账号入口（仅已登录态显示）
                        if cloudSync.isSignedIn {
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                showSignOutConfirm = true
                            }) {
                                Text("退出账号")
                                    .font(.system(size: 15.5, weight: .medium))
                                    .foregroundColor(Color(red: 0.80, green: 0.23, blue: 0.19))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 52)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                                    )
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }

                        VStack(spacing: 4) {
                            Text("Cooky 船长私厨")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                            Text("© 2026 飞岛科技 (Feidao Digital)")
                                .font(.system(size: 11))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 32)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                }
            }
        }
        .background(
            RightSwipeDismissInstaller(onDismiss: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onDismiss()
            })
        )
        .confirmationDialog("退出当前 Apple ID？", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
            Button("退出并切换至游客模式", role: .destructive) {
                cloudSync.signOutToGuestMode()
                dataManager.showToast("已退出账号，当前为游客模式")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后将恢复出厂预设菜谱与空白日历，原账号数据已完整保存在本地缓存与 iCloud，重新登录 Apple ID 即可秒速恢复。")
        }
        .alert("数据恢复", isPresented: $showECSRestoreConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认恢复") {
                startECSRestore()
            }
        } message: {
            Text("当 iCloud 存储空间已满或出现数据丢失时，可尝试从云端备份恢复您的食谱数据（不含图片，仅恢复文字与步骤）。是否立即恢复？")
        }
        .sheet(isPresented: $showECSRestoreSheet) {
            ecsRestoreSheetView
                .presentationDetents([.height(340)])
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(ecsRestorePhase == .restoring)
        }
        .sheet(isPresented: $showAccountSheet) {
            AccountManagementSheet(
                cloudSync: cloudSync,
                onSignedOutToGuest: { message in
                    dataManager.showToast(message)
                }
            )
        }
        .fullScreenCover(isPresented: $showSignInSheet) {
            AppleSignInView(
                cloudSync: cloudSync,
                onSignedIn: { message in
                    showSignInSheet = false
                    dataManager.showToast(message)
                },
                onContinueAsGuest: {
                    if !cloudSync.isGuestMode {
                        cloudSync.signOutToGuestMode()
                    }
                    showSignInSheet = false
                }
            )
        }
        .sheet(isPresented: $showNotificationSheet) {
            NotificationSettingsSheet(notificationManager: notificationManager)
        }
        .sheet(isPresented: $showTrashCan) {
            TrashCanView(dataManager: dataManager) {
                showTrashCan = false
            }
        }
        .sheet(isPresented: $showFeedbackSheet) {
            UserFeedbackSheet(
                userNickname: dataManager.userNickname,
                onSuccess: { message in
                    showFeedbackSheet = false
                    dataManager.showToast(message)
                }
            )
        }
        .sheet(item: $activeSafariURL) { item in
            InAppSafariView(url: item.url)
                .ignoresSafeArea()
        }
        .sheet(item: Binding<DetailSheetItem?>(
            get: { selectedDetailTitle.map { DetailSheetItem(title: $0) } },
            set: { selectedDetailTitle = $0?.title }
        )) { item in
            SettingsDetailSheet(title: item.title)
        }
        .alert(item: $updateAlert) { info in
            if let storeURL = info.storeURL {
                return Alert(
                    title: Text(info.title),
                    message: Text(info.message),
                    primaryButton: .default(Text("前往更新")) {
                        UIApplication.shared.open(storeURL)
                    },
                    secondaryButton: .cancel(Text("暂不更新"))
                )
            } else {
                return Alert(
                    title: Text(info.title),
                    message: Text(info.message),
                    dismissButton: .default(Text("好的"))
                )
            }
        }
        .onAppear {
            AnalyticsManager.shared.trackPageView("profile")
            Task { await cloudSync.refreshAccountStatus() }
        }
        .onDisappear {
            AnalyticsManager.shared.trackPageLeave("profile")
        }
    }

    // MARK: - Actions

    private func requestAppReview() {
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) {
            SKStoreReviewController.requestReview(in: scene)
        } else {
            dataManager.showToast("感谢您的支持与鼓励！")
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func checkForAppStoreUpdate() {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        AnalyticsManager.shared.track(eventName: "profile_action", properties: ["action": "check_update"])

        let bundleId = Bundle.main.bundleIdentifier ?? "com.flamingowt.cooky"
        let currentShort = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"

        Task {
            let candidates = [
                URL(string: "https://itunes.apple.com/cn/lookup?bundleId=\(bundleId)"),
                URL(string: "https://itunes.apple.com/lookup?bundleId=\(bundleId)")
            ].compactMap { $0 }

            var foundUpdate: UpdateCheckAlert? = nil
            var lookupSucceeded = false

            for url in candidates {
                var req = URLRequest(url: url)
                req.timeoutInterval = 8
                req.cachePolicy = .reloadIgnoringLocalCacheData
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let results = json["results"] as? [[String: Any]] {
                    lookupSucceeded = true
                    if let first = results.first,
                       let storeVersion = first["version"] as? String,
                       let trackUrlStr = first["trackViewUrl"] as? String,
                       let storeURL = URL(string: trackUrlStr) {
                        if storeVersion.compare(currentShort, options: .numeric) == .orderedDescending {
                            let notes = (first["releaseNotes"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            foundUpdate = UpdateCheckAlert(
                                title: "发现新版本 v\(storeVersion)",
                                message: notes.isEmpty ? "新版本已发布，前往 App Store 更新以获得更好体验。" : notes,
                                storeURL: storeURL
                            )
                        }
                        break
                    }
                }
            }

            await MainActor.run {
                isCheckingUpdate = false
                if let update = foundUpdate {
                    updateAlert = update
                } else if lookupSucceeded {
                    updateAlert = UpdateCheckAlert(
                        title: "已是最新版本",
                        message: "当前版本 v\(currentShort) 已是最新版本，无需更新。",
                        storeURL: nil
                    )
                } else {
                    updateAlert = UpdateCheckAlert(
                        title: "检查更新失败",
                        message: "暂时无法连接 App Store，请检查网络后重试。",
                        storeURL: nil
                    )
                }
            }
        }
    }

    // MARK: - ECS 云端数据恢复

    private func startECSRestore() {
        ecsRestorePhase = .restoring
        showECSRestoreSheet = true
        Task {
            // 保证「正在恢复」过渡界面至少展示 0.65s，避免闪烁
            let start = Date()
            let result = await CookyECSBackupManager.shared.restoreFromCloud()
            let elapsed = Date().timeIntervalSince(start)
            if elapsed < 0.65 {
                try? await Task.sleep(nanoseconds: UInt64((0.65 - elapsed) * 1_000_000_000))
            }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.25)) {
                    switch result {
                    case .restored(let count, let folders):
                        ecsRestorePhase = .restored(count: count, folders: folders)
                    case .noNewData:
                        ecsRestorePhase = .noNewData
                    case .failed(let msg):
                        ecsRestorePhase = .failed(msg)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var ecsRestoreSheetView: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 8)

            switch ecsRestorePhase {
            case .restoring:
                ZStack {
                    Circle()
                        .fill(Color(red: 0.96, green: 0.94, blue: 0.91))
                        .frame(width: 72, height: 72)
                    ProgressView()
                        .scaleEffect(1.35)
                        .tint(Color(red: 0.85, green: 0.36, blue: 0.16))
                }
                Text("正在恢复数据...")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.primary)
                Text("正在连接云端服务器查找您的备份食谱，并与本机数据比对，请稍候。")
                    .font(.system(size: 13.5))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

            case .restored(let count, let folders):
                ZStack {
                    Circle()
                        .fill(Color.green.opacity(0.12))
                        .frame(width: 72, height: 72)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 38))
                        .foregroundColor(.green)
                }
                Text("已成功恢复 \(count) 条数据")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.primary)
                if !folders.isEmpty {
                    Text("已恢复至文件夹：\(folders.joined(separator: "、"))（仅含文字与步骤，不含图片）")
                        .font(.system(size: 13.5))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                Button {
                    showECSRestoreSheet = false
                } label: {
                    Text("完成")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Capsule().fill(Color.black))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 28)
                .padding(.top, 6)

            case .noNewData:
                ZStack {
                    Circle()
                        .fill(Color(uiColor: .secondarySystemFill))
                        .frame(width: 72, height: 72)
                    Image(systemName: "tray")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                }
                Text("没有数据可以恢复")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.primary)
                Text("云端备份中的食谱均已存在于本机，或暂无可恢复的新增记录。")
                    .font(.system(size: 13.5))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button {
                    showECSRestoreSheet = false
                } label: {
                    Text("我知道了")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Capsule().fill(Color.black))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 28)
                .padding(.top, 6)

            case .failed(let message):
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.14))
                        .frame(width: 72, height: 72)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundColor(.orange)
                }
                Text("恢复未能完成")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.primary)
                Text(message)
                    .font(.system(size: 13.5))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                HStack(spacing: 12) {
                    Button {
                        showECSRestoreSheet = false
                    } label: {
                        Text("关闭")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(Color(uiColor: .secondarySystemFill)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        startECSRestore()
                    } label: {
                        Text("重试")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(Color.black))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 28)
                .padding(.top, 6)
            }

            Spacer(minLength: 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }

    // MARK: - Group & Row Builders

    private var groupDivider: some View {
        Divider()
            .padding(.leading, 48)
            .padding(.trailing, 16)
    }

    @ViewBuilder
    private func settingsGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(Color(uiColor: .secondaryLabel))
                .padding(.leading, 8)

            VStack(spacing: 0) {
                content()
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private func settingRow(
        icon: String,
        title: String,
        detail: String? = nil,
        trailingText: String? = nil,
        badgeCount: Int = 0,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        }) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.primary.opacity(0.8))
                    .frame(width: 24, alignment: .center)

                Text(title)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundColor(.primary)

                Spacer()

                if isLoading {
                    ProgressView()
                        .scaleEffect(0.8)
                } else if let detail = detail {
                    Text(detail)
                        .font(.system(size: 14))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                } else {
                    HStack(spacing: 8) {
                        if let trailingText = trailingText {
                            Text(trailingText)
                                .font(.system(size: 13))
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                        }

                        if badgeCount > 0 {
                            Text("\(badgeCount)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.red))
                        }

                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                    }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - 用户意见反馈弹窗

private struct UserFeedbackSheet: View {
    let userNickname: String
    let onSuccess: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    private struct FeedbackCategory: Identifiable {
        let id: String
        let title: String
        let icon: String
    }

    private let categories: [FeedbackCategory] = [
        FeedbackCategory(id: "suggestion", title: "功能建议", icon: "lightbulb"),
        FeedbackCategory(id: "bug", title: "问题报错", icon: "ladybug"),
        FeedbackCategory(id: "recipe", title: "菜谱纠错", icon: "fork.knife"),
        FeedbackCategory(id: "other", title: "其他", icon: "ellipsis.bubble")
    ]

    @State private var selectedCategory: String = "suggestion"
    @State private var content: String = ""
    @State private var contact: String = ""
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var attachedImages: [UIImage] = []
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String? = nil

    private let maxImageCount = 4

    private var canSubmit: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSubmitting
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 分类选择
                    VStack(alignment: .leading, spacing: 10) {
                        Text("反馈类型")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)

                        HStack(spacing: 8) {
                            ForEach(categories) { cat in
                                let isSelected = (selectedCategory == cat.id)
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selectedCategory = cat.id
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: cat.icon)
                                            .font(.system(size: 11.5, weight: .semibold))
                                        Text(cat.title)
                                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                    }
                                    .foregroundColor(isSelected ? .white : .primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(isSelected ? Color.black : Color(uiColor: .secondarySystemGroupedBackground))
                                    )
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                    }

                    // 反馈详情
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("详细描述")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.primary)
                            Spacer()
                            Text("\(content.count)/2000")
                                .font(.system(size: 11.5))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                        }

                        ZStack(alignment: .topLeading) {
                            if content.isEmpty {
                                Text("请告诉我们您遇到的问题、希望新增的功能或菜谱解析建议...")
                                    .font(.system(size: 14.5))
                                    .foregroundColor(Color(uiColor: .placeholderText))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 14)
                                    .allowsHitTesting(false)
                            }

                            TextEditor(text: $content)
                                .font(.system(size: 14.5))
                                .frame(minHeight: 140)
                                .padding(8)
                                .scrollContentBackground(.hidden)
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    // 上传截图/图片（选填，最多 4 张）
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("上传图片（选填）")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.primary)
                            Spacer()
                            Text("\(attachedImages.count)/\(maxImageCount)")
                                .font(.system(size: 11.5))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(Array(attachedImages.enumerated()), id: \.offset) { index, img in
                                    ZStack(alignment: .topTrailing) {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 76, height: 76)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(Color.black.opacity(0.08), lineWidth: 0.5)
                                            )

                                        Button(action: {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            attachedImages.remove(at: index)
                                        }) {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 18))
                                                .foregroundColor(.white)
                                                .background(Circle().fill(Color.black.opacity(0.65)).padding(2))
                                        }
                                        .offset(x: 5, y: -5)
                                    }
                                    .padding(.top, 5)
                                    .padding(.trailing, 5)
                                }

                                if attachedImages.count < maxImageCount {
                                    PhotosPicker(
                                        selection: $selectedPhotoItems,
                                        maxSelectionCount: maxImageCount - attachedImages.count,
                                        matching: .images
                                    ) {
                                        VStack(spacing: 5) {
                                            Image(systemName: "photo.badge.plus")
                                                .font(.system(size: 20, weight: .medium))
                                                .foregroundColor(.secondary)
                                            Text("添加图片")
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(.secondary)
                                        }
                                        .frame(width: 76, height: 76)
                                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                                        )
                                    }
                                    .padding(.top, 5)
                                }
                            }
                        }
                    }
                    .onChange(of: selectedPhotoItems) { newItems in
                        guard !newItems.isEmpty else { return }
                        let itemsToLoad = newItems
                        selectedPhotoItems = []
                        Task {
                            for item in itemsToLoad {
                                if let data = try? await item.loadTransferable(type: Data.self),
                                   let uiImg = UIImage(data: data) {
                                    await MainActor.run {
                                        if attachedImages.count < maxImageCount {
                                            attachedImages.append(uiImg)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 联系方式（选填）
                    VStack(alignment: .leading, spacing: 8) {
                        Text("联系方式（选填）")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)

                        TextField("邮箱 / 微信号，方便我们同步处理进度", text: $contact)
                            .font(.system(size: 14.5))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    if let errorMessage = errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundColor(.red)
                    }

                    Button(action: submitFeedback) {
                        HStack(spacing: 8) {
                            if isSubmitting {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.85)
                                Text("正在提交...")
                            } else {
                                Text("提交反馈")
                            }
                        }
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(canSubmit ? Color.black : Color.black.opacity(0.28))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(!canSubmit)
                    .padding(.top, 4)

                    Text("提交时将附带当前 App 版本与系统版本，仅用于排查与改进产品体验。")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("意见反馈")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func submitFeedback() {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSubmitting = true
        errorMessage = nil

        let deviceId = UserDefaults.standard.string(forKey: "com.flamingowt.cooky_analytics_device_id") ?? ""
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let osVersion = UIDevice.current.systemVersion
        let deviceModel = hardwareModelIdentifier()

        let fields: [(String, String)] = [
            ("app_id", "cooky"),
            ("device_id", deviceId),
            ("user_nickname", userNickname),
            ("category", selectedCategory),
            ("content", String(trimmed.prefix(2000))),
            ("contact", contact.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("app_version", appVersion),
            ("os_version", osVersion),
            ("device_model", deviceModel)
        ]

        let imagesToUpload = Array(attachedImages.prefix(maxImageCount))
        let categorySnapshot = selectedCategory

        DispatchQueue.global(qos: .userInitiated).async {
            let boundary = "Boundary-\(UUID().uuidString)"
            var body = Data()
            for (name, value) in fields {
                body.append("--\(boundary)\r\n".data(using: .utf8)!)
                body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
                body.append("\(value)\r\n".data(using: .utf8)!)
            }

            for (idx, image) in imagesToUpload.enumerated() {
                guard let jpegData = Self.compressForFeedbackUpload(image, maxPixelSide: 1280, maxBytes: 300 * 1024) else { continue }
                body.append("--\(boundary)\r\n".data(using: .utf8)!)
                body.append("Content-Disposition: form-data; name=\"images\"; filename=\"feedback_\(idx + 1).jpg\"\r\n".data(using: .utf8)!)
                body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
                body.append(jpegData)
                body.append("\r\n".data(using: .utf8)!)
            }
            body.append("--\(boundary)--\r\n".data(using: .utf8)!)

            var req = URLRequest(url: CookyLegalURLs.feedbackEndpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 25
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body

            URLSession.shared.dataTask(with: req) { data, response, error in
                DispatchQueue.main.async {
                    isSubmitting = false
                    if let error = error {
                        errorMessage = "网络异常：\(error.localizedDescription)"
                        return
                    }
                    let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if (200...299).contains(statusCode) {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        AnalyticsManager.shared.track(eventName: "feedback_submit", properties: [
                            "category": categorySnapshot,
                            "image_count": imagesToUpload.count
                        ])
                        onSuccess("感谢您的反馈，我们已收到！")
                    } else {
                        if let data = data,
                           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let msg = obj["error"] as? String {
                            errorMessage = msg
                        } else {
                            errorMessage = "提交失败（HTTP \(statusCode)），请稍后重试"
                        }
                    }
                }
            }.resume()
        }
    }

    /// 手机端真像素等比缩放 + 自适应体积压缩（最大边 ≤ 1280px，单张目标 ≤ 300KB，避免传几 MB 原图）
    private static func compressForFeedbackUpload(
        _ image: UIImage,
        maxPixelSide: CGFloat = 1280,
        maxBytes: Int = 300 * 1024
    ) -> Data? {
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        let maxSide = max(pixelW, pixelH)
        let ratio = maxSide > maxPixelSide ? (maxPixelSide / maxSide) : 1.0
        let targetSize = CGSize(
            width: max(1, (pixelW * ratio).rounded()),
            height: max(1, (pixelH * ratio).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        let qualities: [CGFloat] = [0.72, 0.58, 0.45, 0.32, 0.22]
        var bestData: Data? = nil
        for q in qualities {
            if let data = resized.jpegData(compressionQuality: q) {
                bestData = data
                if data.count <= maxBytes {
                    return data
                }
            }
        }
        return bestData
    }

    private func hardwareModelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(validatingUTF8: $0) ?? UIDevice.current.model
            }
        }
    }
}

// MARK: - 本地说明弹窗（AI 使用规范 / 开源声明）

private struct DetailSheetItem: Identifiable {
    let id = UUID()
    let title: String
}

private struct SettingsDetailSheet: View {
    let title: String
    @Environment(\.presentationMode) var presentationMode

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title)
                        .font(.system(size: 20, weight: .bold))
                        .padding(.top, 10)

                    Text(detailContent(for: title))
                        .font(.system(size: 14.5))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .lineSpacing(6)

                    Spacer()
                }
                .padding(20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
    }

    private func detailContent(for title: String) -> String {
        switch title {
        case "AI 功能使用规范":
            return "本应用提供由大语言模型驱动的菜谱解析服务。当您主动提交外部菜谱链接、文本、图片或视频时，相关内容将通过 HTTPS 加密发送至服务端大模型接口以提取结构化的食材与步骤。\n\n1. 请尊重原创作者的知识产权，导入的食谱仅限个人学习与家庭日常烹饪使用；\n2. AI 生成的食材配比、火候与时长仅供参考，请结合食材新鲜度、个人过敏史及食品安全规范自行判断。"
        case "开源软件声明":
            return "Cooky 基于 Apple 官方原生框架（SwiftUI、StoreKit、SafariServices、AVFoundation、Vision、PhotosUI）构建，感谢开源社区与标准技术生态的支持。"
        default:
            return ""
        }
    }
}

// MARK: - Apple ID 高级极简登录页（仅保留 Apple ID 登录 + 游客模式入口）

struct AppleSignInView: View {
    @ObservedObject var cloudSync: CookyCloudSyncManager
    let onSignedIn: (String) -> Void
    let onContinueAsGuest: () -> Void

    @State private var isSigningIn: Bool = false
    @State private var errorMessage: String? = nil
    @State private var activeSafariURL: SafariURLItem? = nil

    var body: some View {
        ZStack {
            // 暖白纸感极简底色 + 极克制的顶部香槟暖光晕
            Color(red: 0.984, green: 0.976, blue: 0.964)
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    Color(red: 0.96, green: 0.86, blue: 0.75).opacity(0.38),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: 0.16),
                startRadius: 10,
                endRadius: 280
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // 顶部极简关闭按钮
                HStack {
                    Spacer()
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onContinueAsGuest()
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.36, green: 0.34, blue: 0.31))
                            .frame(width: 34, height: 34)
                            .background(
                                Circle()
                                    .fill(Color.black.opacity(0.055))
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)

                Spacer(minLength: 20)

                // 品牌视觉锚点
                VStack(spacing: 16) {
                    Image("cooky_brand_icon")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 82, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 21, style: .continuous)
                                .stroke(Color.white.opacity(0.9), lineWidth: 1.2)
                        )
                        .shadow(color: Color(red: 0.35, green: 0.24, blue: 0.12).opacity(0.14), radius: 22, x: 0, y: 10)
                        .shadow(color: Color.black.opacity(0.05), radius: 4, x: 0, y: 2)

                    VStack(spacing: 7) {
                        Text("Cooky")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .tracking(0.4)
                            .foregroundColor(Color(red: 0.10, green: 0.09, blue: 0.08))

                        Text("你的私人食谱库与下厨手账")
                            .font(.system(size: 15, weight: .regular))
                            .foregroundColor(Color(red: 0.45, green: 0.42, blue: 0.39))
                    }
                }

                Spacer(minLength: 30)

                // 三条极简价值卡片（两条 App 核心介绍 + 一条云端同步）
                VStack(spacing: 0) {
                    featureRow(
                        icon: "sparkles",
                        title: "AI一键菜谱图文化",
                        subtitle: "视频、图文或链接自动整理成配料清单与清晰步骤"
                    )
                    Divider()
                        .padding(.leading, 56)
                        .opacity(0.5)
                    featureRow(
                        icon: "calendar",
                        title: "菜谱收藏与下厨手账",
                        subtitle: "分类珍藏拿手好菜，随手拍记录每一餐的烟火日常"
                    )
                    Divider()
                        .padding(.leading, 56)
                        .opacity(0.5)
                    featureRow(
                        icon: "icloud",
                        title: "数据同步不丢失",
                        subtitle: "iCloud 私人库自动加密备份，换机一键无缝恢复"
                    )
                }
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.white.opacity(0.92))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .stroke(Color.black.opacity(0.045), lineWidth: 0.8)
                        )
                        .shadow(color: Color.black.opacity(0.04), radius: 18, x: 0, y: 8)
                )
                .padding(.horizontal, 24)

                Spacer(minLength: 32)

                // 底部登录主按钮 + 游客模式入口 + 协议文案
                VStack(spacing: 14) {
                    if let errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 12.5))
                            .foregroundColor(Color(red: 0.78, green: 0.22, blue: 0.18))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }

                    Button(action: handleAppleSignIn) {
                        HStack(spacing: 9) {
                            if isSigningIn {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.9)
                            } else {
                                Image(systemName: "apple.logo")
                                    .font(.system(size: 18, weight: .semibold))
                            }
                            Text(isSigningIn ? "正在通过 Apple 登录..." : "通过 Apple 登录")
                                .font(.system(size: 16.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(red: 0.08, green: 0.08, blue: 0.08))
                        )
                        .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
                    }
                    .buttonStyle(CookyTactileButtonStyle())
                    .disabled(isSigningIn)

                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onContinueAsGuest()
                    }) {
                        Text("暂不登录，以游客身份继续")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Color(red: 0.45, green: 0.42, blue: 0.39))
                            .frame(height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isSigningIn)

                    HStack(spacing: 3) {
                        Text("登录即代表同意")
                            .foregroundColor(Color(red: 0.58, green: 0.55, blue: 0.51))
                        Button("隐私政策") {
                            activeSafariURL = SafariURLItem(url: CookyLegalURLs.privacy)
                        }
                        .foregroundColor(Color(red: 0.28, green: 0.26, blue: 0.24))
                        Text("与")
                            .foregroundColor(Color(red: 0.58, green: 0.55, blue: 0.51))
                        Button("用户协议") {
                            activeSafariURL = SafariURLItem(url: CookyLegalURLs.terms)
                        }
                        .foregroundColor(Color(red: 0.28, green: 0.26, blue: 0.24))
                    }
                    .font(.system(size: 11.5))
                    .padding(.top, 2)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 26)
            }
        }
        .sheet(item: $activeSafariURL) { item in
            InAppSafariView(url: item.url)
                .ignoresSafeArea()
        }
    }

    private func featureRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(Color(red: 0.16, green: 0.15, blue: 0.14))
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(red: 0.96, green: 0.945, blue: 0.925))
                )

            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(Color(red: 0.12, green: 0.11, blue: 0.10))
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(red: 0.48, green: 0.45, blue: 0.42))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func handleAppleSignIn() {
        guard !isSigningIn else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        errorMessage = nil
        isSigningIn = true
        Task {
            let outcome = await cloudSync.signInWithApple()
            isSigningIn = false
            switch outcome {
            case .success(let msg):
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onSignedIn(msg)
            case .cancelled:
                break
            case .failed(let msg):
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                errorMessage = msg
            }
        }
    }
}

private struct CookyTactileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

// MARK: - 账号管理（Apple ID 登录 + 退出至游客模式 + 注销清除云端数据）

private struct AccountManagementSheet: View {
    @ObservedObject var cloudSync: CookyCloudSyncManager
    let onSignedOutToGuest: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var showSignOutConfirm: Bool = false
    @State private var showDeleteAccountConfirm: Bool = false
    @State private var infoAlertTitle: String = ""
    @State private var infoAlertMessage: String = ""
    @State private var showInfoAlert: Bool = false
    @State private var isVerifyingApple: Bool = false
    @State private var isDeletingAccount: Bool = false

    var body: some View {
        NavigationView {
            List {
                // 1. 当前 Apple ID 登录状态
                Section(
                    header: Text("当前登录账号"),
                    footer: Text("Cooky 通过您的 Apple ID（iCloud 私人库）加密同步食谱、分类与下厨日历，无需额外注册，换机自动恢复。")
                ) {
                    HStack(spacing: 12) {
                        Image(systemName: "apple.logo")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0.09, green: 0.09, blue: 0.09)))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Apple ID")
                                .font(.system(size: 15.5, weight: .semibold))
                            Text(cloudSync.appleAccountSummary)
                                .font(.system(size: 12.5))
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        if isVerifyingApple {
                            ProgressView().scaleEffect(0.85)
                        } else if cloudSync.isSignedIn {
                            Text("已登录")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Color(red: 0.14, green: 0.56, blue: 0.30))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color(red: 0.14, green: 0.56, blue: 0.30).opacity(0.12)))
                        } else {
                            Button("去登录") {
                                verifyApple()
                            }
                            .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        verifyApple()
                    }
                }

                // 2. 退出账号并切换至游客模式
                if cloudSync.isSignedIn {
                    Section(
                        footer: Text("退出后将切换至游客模式（恢复出厂预设菜谱与空白日历），您的原账号数据完整保留在本地缓存与 iCloud，重新登录 Apple ID 即可秒速恢复。")
                    ) {
                        Button(action: {
                            showSignOutConfirm = true
                        }) {
                            HStack(spacing: 8) {
                                Spacer()
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 14, weight: .medium))
                                Text("退出账号（切换至游客模式）")
                                    .font(.system(size: 15, weight: .medium))
                                Spacer()
                            }
                            .foregroundColor(.primary)
                        }
                    }
                }

                // 3. 账号注销与云端数据清理（App Store Guideline 5.1.1(v) 合规必备）
                Section(
                    footer: Text("清除操作将永久删除您保存在 iCloud 私人库中的全部 Cooky 备份快照与媒体资源，并退出至游客模式，不可恢复。")
                ) {
                    Button(role: .destructive) {
                        showDeleteAccountConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            if isDeletingAccount {
                                ProgressView().scaleEffect(0.85)
                            } else {
                                Text("注销账号并清除云端数据")
                                    .font(.system(size: 15, weight: .medium))
                            }
                            Spacer()
                        }
                    }
                    .disabled(isDeletingAccount)
                }
            }
            .navigationTitle("账号管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .confirmationDialog("退出当前 Apple ID？", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
                Button("退出并切换至游客模式", role: .destructive) {
                    cloudSync.signOutToGuestMode()
                    dismiss()
                    onSignedOutToGuest("已退出账号，当前为游客模式")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("退出后将恢复出厂预设菜谱与空白日历，但您的原账号数据已完整保存在本地缓存与 iCloud，重新登录 Apple ID 即可秒速恢复。")
            }
            .alert("确认注销并清除云端数据？", isPresented: $showDeleteAccountConfirm) {
                Button("取消", role: .cancel) {}
                Button("确认清除", role: .destructive) {
                    isDeletingAccount = true
                    Task {
                        await cloudSync.deleteCloudDataAndResetAccount()
                        isDeletingAccount = false
                        dismiss()
                        onSignedOutToGuest("云端数据已清除，已切换至游客模式")
                    }
                }
            } message: {
                Text("此操作会永久删除您 iCloud 私人库中的 Cooky 备份记录，且不可恢复。")
            }
            .alert(infoAlertTitle, isPresented: $showInfoAlert) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(infoAlertMessage)
            }
        }
    }

    private func verifyApple() {
        guard !isVerifyingApple else { return }
        isVerifyingApple = true
        Task {
            let outcome = await cloudSync.signInWithApple()
            isVerifyingApple = false
            switch outcome {
            case .success(let msg):
                infoAlertTitle = "Apple ID 状态"
                infoAlertMessage = msg
                showInfoAlert = true
            case .cancelled:
                break
            case .failed(let msg):
                infoAlertTitle = "Apple ID 状态"
                infoAlertMessage = msg
                showInfoAlert = true
            }
        }
    }
}

// MARK: - 下厨提醒设置（第一阶段本地智能推送控制面板）

private struct NotificationSettingsSheet: View {
    @ObservedObject var notificationManager: CookyNotificationManager
    @Environment(\.dismiss) private var dismiss

    @State private var alertTitle: String = ""
    @State private var alertMessage: String = ""
    @State private var showAlert: Bool = false

    private var weekdayTimeBinding: Binding<Date> {
        Binding<Date>(
            get: {
                var comps = DateComponents()
                comps.hour = notificationManager.weekdayDinnerHour
                comps.minute = notificationManager.weekdayDinnerMinute
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { newDate in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                let h = min(21, max(9, comps.hour ?? 16))
                notificationManager.weekdayDinnerHour = h
                notificationManager.weekdayDinnerMinute = comps.minute ?? 45
            }
        )
    }

    var body: some View {
        NavigationView {
            List {
                // 1. 系统通知权限状态
                Section(
                    header: Text("系统通知权限"),
                    footer: Text("所有灵感推送均基于您的本地菜谱库智能排程，每周最多 2~3 条，当天已打卡自动免打扰，深夜 22:00-08:30 绝不推送。")
                ) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("通知权限")
                                .font(.system(size: 15, weight: .semibold))
                            Text(notificationManager.isAuthorized ? "已开启 · 支持晚餐灵感与计时器后台提醒" : "未开启 · 开启后可接收下厨提醒与关火计时")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if notificationManager.isAuthorized {
                            Text("已开启")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Color(red: 0.14, green: 0.56, blue: 0.30))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color(red: 0.14, green: 0.56, blue: 0.30).opacity(0.12)))
                        } else {
                            Button(notificationManager.authorizationStatus == .denied ? "去系统开启" : "立即开启") {
                                if notificationManager.authorizationStatus == .denied {
                                    if let url = URL(string: UIApplication.openSettingsURLString) {
                                        UIApplication.shared.open(url)
                                    }
                                } else {
                                    Task {
                                        let ok = await notificationManager.requestAuthorization(triggerSource: "settings")
                                        alertTitle = ok ? "已开启下厨提醒" : "未获得通知权限"
                                        alertMessage = ok ? "后续将根据你的菜谱库在合适时段轻提醒。" : "你也可以随时在 iPhone「设置 → Cooky → 通知」中开启。"
                                        showAlert = true
                                    }
                                }
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                        }
                    }
                    .padding(.vertical, 3)
                }

                // 2. 分场景开关
                Section(header: Text("提醒场景")) {
                    Toggle(isOn: $notificationManager.weekdayDinnerEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("工作日晚餐灵感")
                                .font(.system(size: 15))
                            Text("周二 / 周四推荐 25 分钟内快手菜")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    .tint(.black)

                    if notificationManager.weekdayDinnerEnabled {
                        DatePicker(
                            "提醒时间",
                            selection: weekdayTimeBinding,
                            displayedComponents: .hourAndMinute
                        )
                        .font(.system(size: 14.5))
                    }

                    Toggle(isOn: $notificationManager.weekendKitchenEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("周末厨房营业")
                                .font(.system(size: 15))
                            Text("周六 09:45 推荐一道周末招牌硬菜")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    .tint(.black)

                    Toggle(isOn: $notificationManager.pendingWakeupEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("收藏防「吃灰」唤醒")
                                .font(.system(size: 15))
                            Text("导入 3 天后提醒尝试待入库或未做菜谱")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    .tint(.black)

                    Toggle(isOn: $notificationManager.monthlyRecapEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("下厨月度复盘")
                                .font(.system(size: 15))
                            Text("每月 1 号 10:00 生成你的私厨月历回顾")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    .tint(.black)
                }

                // 3. 测试体验
                Section(footer: Text("点击后 5 秒将弹出一条真实的菜谱提醒横幅，点击通知可直接跳入对应菜谱并上报中台打开率与转化率。")) {
                    Button(action: {
                        Task {
                            let ok = await notificationManager.scheduleTestNotification()
                            alertTitle = ok ? "测试提醒已安排" : "请先开启通知权限"
                            alertMessage = ok ? "5 秒后将收到一条菜谱提醒，你可以点开体验直达菜谱效果。" : "请在上方开启通知权限后再试。"
                            showAlert = true
                        }
                    }) {
                        HStack {
                            Image(systemName: "paperplane.circle.fill")
                                .foregroundColor(.primary)
                            Text("发送一条测试提醒（5 秒后）")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.primary)
                        }
                    }
                }
            }
            .navigationTitle("下厨提醒设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .onAppear {
                Task { await notificationManager.refreshAuthorizationStatus() }
            }
            .alert(alertTitle, isPresented: $showAlert) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
        }
    }
}
