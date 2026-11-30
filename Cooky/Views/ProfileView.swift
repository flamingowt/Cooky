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

public struct ProfileView: View {
    public let onDismiss: () -> Void
    @ObservedObject private var dataManager = RecipeDataManager.shared

    @State private var showTrashCan: Bool = false
    @State private var showFeedbackSheet: Bool = false
    @State private var selectedDetailTitle: String? = nil
    @State private var activeSafariURL: SafariURLItem? = nil
    @State private var isCheckingUpdate: Bool = false
    @State private var updateAlert: UpdateCheckAlert? = nil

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
                        // 分组 1：服务与支持
                        settingsGroup(title: "服务与支持") {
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
                                if dataManager.isVIP {
                                    dataManager.showToast("已恢复私厨 VIP 尊享身份")
                                } else {
                                    dataManager.showToast("暂未查询到历史订阅记录")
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

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        for (idx, image) in attachedImages.prefix(maxImageCount).enumerated() {
            let resized = resizeForUpload(image, maxDimension: 1600)
            guard let jpegData = resized.jpegData(compressionQuality: 0.78) else { continue }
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
                        "category": selectedCategory,
                        "image_count": attachedImages.count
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

    private func resizeForUpload(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let maxSide = max(size.width, size.height)
        guard maxSide > maxDimension else { return image }
        let scale = maxDimension / maxSide
        let targetSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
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
