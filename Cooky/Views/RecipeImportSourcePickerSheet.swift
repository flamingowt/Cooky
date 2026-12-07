import SwiftUI
import Photos
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

/// 极简三路径菜谱输入面板（相机、相册、链接等高三分，统一虚线框与视觉观感）
public struct RecipeImportSourcePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var workflowManager = RecipeAIWorkflowManager.shared
    @ObservedObject private var cloudSync = CookyCloudSyncManager.shared
    @ObservedObject private var dataManager = RecipeDataManager.shared
    
    // 链接导入状态
    @State private var linkText: String = ""
    @State private var isEditingLink: Bool = false
    @FocusState private var isLinkEditorFocused: Bool
    @State private var invalidLinkAlertMessage: String? = nil
    
    // 相机与相册状态
    @State private var showCamera: Bool = false
    @State private var selectedPhotosItems: [PhotosPickerItem] = []
    
    // 三分统一卡片高度
    private let cardHeight: CGFloat = 116
    public let startWithLinkEditor: Bool
    public let prefilledLinkText: String?
    public let autoDetectedClipboardURL: Bool
    
    public init(
        startWithLinkEditor: Bool = false,
        prefilledLinkText: String? = nil,
        autoDetectedClipboardURL: Bool = false
    ) {
        self.startWithLinkEditor = startWithLinkEditor
        self.prefilledLinkText = prefilledLinkText
        self.autoDetectedClipboardURL = autoDetectedClipboardURL
        self._isEditingLink = State(initialValue: startWithLinkEditor)
        self._linkText = State(initialValue: prefilledLinkText ?? "")
    }
    
    public var body: some View {
        ZStack(alignment: .top) {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()
            
            VStack(spacing: 12) {
                if !cloudSync.isGuestMode {
                    let totalLeft = cloudSync.totalRemainingParseCount
                    let monthlyLeft = cloudSync.monthlyRemainingCount
                    let allowance = cloudSync.currentMonthlyAllowance
                    let topUpLeft = cloudSync.topUpRemainingCount
                    let quotaPrimaryLine: String = {
                        if totalLeft == 0 {
                            return cloudSync.quotaExhaustedMessage
                        }
                        if !dataManager.isVIP {
                            return "免费版 · 本月剩余 \(monthlyLeft) 次"
                        }
                        return "\(cloudSync.vipTier.displayName) · 本月剩余 \(monthlyLeft)/\(allowance) 次"
                    }()
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(totalLeft > 0 ? Color(red: 0.36, green: 0.31, blue: 0.25) : Color(red: 0.46, green: 0.43, blue: 0.40))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quotaPrimaryLine)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(totalLeft > 0 ? Color(red: 0.26, green: 0.24, blue: 0.21) : Color(red: 0.46, green: 0.43, blue: 0.40))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            if totalLeft > 0 && topUpLeft > 0 {
                                Text("加量包剩余 \(topUpLeft) 次")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(Color(red: 0.48, green: 0.43, blue: 0.37))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Button(dataManager.isVIP ? "补充额度" : "开通 VIP") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                NotificationCenter.default.post(name: CookyCloudSyncManager.requestVIPNotification, object: nil)
                            }
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(Color(red: 0.10, green: 0.10, blue: 0.10)))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(totalLeft > 0 ? Color(red: 0.96, green: 0.95, blue: 0.93) : Color(red: 0.95, green: 0.94, blue: 0.92))
                    )
                }

                if !startWithLinkEditor && !isEditingLink {
                    // 1. 相机拍摄卡片（虚线圈，三分等高）
                    cameraDashedCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    
                    // 2. 相册导入卡片（虚线圈，三分等高）
                    photosPickerDashedCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                
                // 3. 链接导入卡片（未展开时三分等高；点击后隐藏前两项并放大为可编辑区域）
                linkImportDashedCard
                
                if !isEditingLink {
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, isEditingLink ? 16 : 0)
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraCaptureView(
                onCaptureImage: { image in
                    AnalyticsManager.shared.track(eventName: "import_submit", properties: ["kind": "images", "source_tag": "相机拍照", "image_count": 1])
                    dismiss()
                    Task {
                        await workflowManager.processImages(images: [image], sourceTag: "相机拍照")
                    }
                },
                onCaptureVideo: { videoURL in
                    AnalyticsManager.shared.track(eventName: "import_submit", properties: ["kind": "video", "source_tag": "相机录像"])
                    dismiss()
                    Task {
                        await workflowManager.processVideo(url: videoURL, sourceTag: "相机录像")
                    }
                }
            )
            .ignoresSafeArea()
        }
        .onChange(of: selectedPhotosItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            Task {
                // 优先检查是否包含视频（是视频走视频工作流，是照片走照片工作流）
                for item in newItems {
                    let isVideoType = item.supportedContentTypes.contains(where: {
                        $0.conforms(to: .movie) || $0.conforms(to: .video) || $0.conforms(to: .quickTimeMovie) || $0.conforms(to: .mpeg4Movie)
                    })
                    
                    if isVideoType {
                        if let movie = try? await item.loadTransferable(type: VideoTransferable.self) {
                            AnalyticsManager.shared.track(eventName: "import_submit", properties: ["kind": "video", "source_tag": "相册视频"])
                            dismiss()
                            await workflowManager.processVideo(url: movie.url, sourceTag: "相册视频")
                            return
                        }
                    }
                }
                
                var loadedImages: [UIImage] = []
                for item in newItems {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let img = PhotoStitchProcessor.downsampledImage(from: data, maxPixelSize: 1600) {
                        loadedImages.append(img)
                    }
                }
                
                if !loadedImages.isEmpty {
                    AnalyticsManager.shared.track(eventName: "import_submit", properties: ["kind": "images", "source_tag": "相册照片", "image_count": loadedImages.count])
                    dismiss()
                    await workflowManager.processImages(images: loadedImages, sourceTag: "相册照片")
                }
            }
        }
        .alert(
            "非有效链接",
            isPresented: Binding(
                get: { invalidLinkAlertMessage != nil },
                set: { if !$0 { invalidLinkAlertMessage = nil } }
            )
        ) {
            Button("我知道了", role: .cancel) {
                invalidLinkAlertMessage = nil
            }
        } message: {
            Text(invalidLinkAlertMessage ?? "")
        }
        .onAppear {
            if startWithLinkEditor {
                let hasPrefilled = !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if !isEditingLink {
                    enterLinkEditMode()
                } else if !hasPrefilled {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        isLinkEditorFocused = true
                    }
                }
            }
        }
    }
    
    // MARK: - 1. 相机拍摄卡片（虚线圈，三分等高）
    private var cameraDashedCard: some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            requestCameraAndLaunch()
        }) {
            ZStack {
                // 统一虚线边框背景
                dashedCardBackground
                
                // 中心圆形图标
                ZStack {
                    Circle()
                        .fill(Color(uiColor: .secondarySystemBackground).opacity(0.85))
                        .frame(width: 52, height: 52)
                    
                    Image(systemName: "camera.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(.primary)
                }
            }
            .frame(height: cardHeight)
        }
        .buttonStyle(ScaleCardButtonStyle())
    }
    
    // MARK: - 2. 相册导入卡片（虚线圈，三分等高）
    private var photosPickerDashedCard: some View {
        PhotosPicker(
            selection: $selectedPhotosItems,
            maxSelectionCount: 20,
            matching: .any(of: [.images, .videos])
        ) {
            ZStack {
                // 统一虚线边框背景
                dashedCardBackground
                
                // 中心圆形图标
                ZStack {
                    Circle()
                        .fill(Color(uiColor: .secondarySystemBackground).opacity(0.85))
                        .frame(width: 52, height: 52)
                    
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(.primary)
                }
            }
            .frame(height: cardHeight)
        }
        .buttonStyle(ScaleCardButtonStyle())
    }
    
    // MARK: - 3. 链接导入卡片（虚线圈；点击后隐藏拍照与相册并放大为可编辑区）
    private var linkImportDashedCard: some View {
        ZStack {
            // 统一虚线边框背景
            dashedCardBackground
            
            if !isEditingLink {
                // 空状态：居中圆形链接图标，与前两个卡片观感完全一致
                Button(action: {
                    enterLinkEditMode()
                }) {
                    ZStack {
                        Circle()
                            .fill(Color(red: 0.89, green: 0.95, blue: 1.0))
                            .frame(width: 52, height: 52)
                        
                        Image(systemName: "link.badge.plus")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundColor(Color(red: 0.0, green: 0.48, blue: 1.0))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ScaleCardButtonStyle())
            } else {
                // 展开编辑状态：大尺寸可编辑文本区 + 原生无弹窗 PasteButton + 返回按钮 + 开始解析按钮
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "link")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color(red: 0.0, green: 0.48, blue: 1.0))
                        
                        Text(
                            autoDetectedClipboardURL && linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "检测到剪贴板链接"
                                : "粘贴或编辑菜谱链接"
                        )
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.primary)
                        
                        Spacer()
                        
                        Button(action: {
                            exitLinkEditMode()
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                        }
                    }
                    
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemBackground).opacity(0.75))
                        
                        TextEditor(text: $linkText)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundColor(.primary)
                            .scrollContentBackground(.hidden)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .focused($isLinkEditorFocused)
                        
                        if linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("请粘贴小红书 / 抖音 / B站分享链接或完整文案，支持直接编辑修改...")
                                .font(.system(size: 13.5))
                                .foregroundColor(Color(uiColor: .placeholderText))
                                .padding(.horizontal, 15)
                                .padding(.vertical, 16)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    
                    let isLinkEmpty = linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button(action: {
                        startParsingLink()
                    }) {
                        Text("开始解析")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color.black.opacity(isLinkEmpty ? 0.28 : 1.0))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: Color.black.opacity(isLinkEmpty ? 0.0 : 0.15), radius: 4, y: 2)
                    }
                    .disabled(isLinkEmpty)
                }
                .padding(16)
            }
        }
        .frame(maxHeight: isEditingLink ? .infinity : cardHeight)
        .frame(height: isEditingLink ? nil : cardHeight)
    }
    
    // MARK: - 通用统一虚线边框背景
    private var dashedCardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(
                style: StrokeStyle(lineWidth: 1.6, dash: [7, 5])
            )
            .foregroundColor(Color(uiColor: .separator).opacity(0.8))
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(uiColor: .systemBackground))
            )
    }
    
    // MARK: - Actions
    private func enterLinkEditMode() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.85)) {
            isEditingLink = true
        }
        if linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isLinkEditorFocused = true
            }
        }
    }
    
    private func exitLinkEditMode() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        isLinkEditorFocused = false
        if startWithLinkEditor {
            dismiss()
            return
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
            linkText = ""
            isEditingLink = false
        }
    }
    
    private func handlePastedProviders(_ providers: [NSItemProvider], autoParse: Bool) {
        guard let provider = providers.first else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        let applyPastedText: (String) -> Void = { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self.linkText = trimmed
                }
                if autoParse && RecipeAIWorkflowManager.extractFirstValidWebURL(from: trimmed) != nil {
                    self.startParsingLink()
                }
            }
        }

        if provider.canLoadObject(ofClass: NSString.self) {
            _ = provider.loadObject(ofClass: NSString.self) { item, _ in
                if let text = item as? String {
                    applyPastedText(text)
                }
            }
        } else if provider.canLoadObject(ofClass: NSURL.self) {
            _ = provider.loadObject(ofClass: NSURL.self) { item, _ in
                if let url = item as? URL {
                    applyPastedText(url.absoluteString)
                }
            }
        }
    }
    
    private func startParsingLink() {
        let urlToProcess = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RecipeAIWorkflowManager.extractFirstValidWebURL(from: urlToProcess) != nil else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            AnalyticsManager.shared.track(eventName: "parse_not_link", properties: [
                "kind": "link",
                "source_tag": "链接导入",
                "input_length": urlToProcess.count,
                "error": "not_a_valid_link"
            ])
            invalidLinkAlertMessage = "当前输入的内容不是有效网页链接，请粘贴小红书、抖音、B站或下厨房等平台的分享链接。"
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        AnalyticsManager.shared.track(eventName: "import_submit", properties: [
            "kind": "link",
            "source_tag": "链接导入",
            "link_domain": AnalyticsManager.extractDomain(from: urlToProcess)
        ])
        dismiss()
        Task {
            await workflowManager.processLink(urlString: urlToProcess)
        }
    }
    
    private func requestCameraAndLaunch() {
        let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
        switch authStatus {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        self.showCamera = true
                    }
                }
            }
        case .authorized:
            self.showCamera = true
        case .denied, .restricted:
            print("⚠️ [Camera] Camera access denied or restricted")
        @unknown default:
            break
        }
    }
}

// MARK: - Safe Camera Controller
struct CameraCaptureView: UIViewControllerRepresentable {
    let onCaptureImage: (UIImage) -> Void
    let onCaptureVideo: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
            picker.mediaTypes = ["public.image", "public.movie"]
            picker.videoQuality = .typeHigh
        } else {
            picker.sourceType = .photoLibrary
        }
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraCaptureView
        init(_ parent: CameraCaptureView) { self.parent = parent }
        
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let videoURL = info[.mediaURL] as? URL {
                parent.onCaptureVideo(videoURL)
            } else if let img = info[.originalImage] as? UIImage {
                if picker.sourceType == .camera {
                    CameraCaptureView.savePhotoToLibrary(img)
                }
                parent.onCaptureImage(img)
            }
            parent.dismiss()
        }
        
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
    
    static func savePhotoToLibrary(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }, completionHandler: nil)
        }
    }
}

// MARK: - Video Transferable Helper
struct VideoTransferable: Transferable {
    let url: URL
    
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copyURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            try FileManager.default.copyItem(at: received.file, to: copyURL)
            return VideoTransferable(url: copyURL)
        }
    }
}

// MARK: - 剪贴板链接浮层卡片（Apple Fluid Sheet 风格，适配小红书 / 抖音 / B站 / 下厨房等全平台）
/// 检测到剪贴板分享链接切回 App 时展示的底部悬浮玻璃卡片，支持 1:1 拖拽跟手与速度惯性关闭
public struct ClipboardLinkEnvelopeOverlay: View {
    public let rawText: String
    public let onConfirmParse: () -> Void
    public let onEditLink: () -> Void
    public let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared: Bool = false
    @State private var dragOffsetY: CGFloat = 0

    private struct PlatformMeta {
        let name: String
        let icon: String
        let tint: Color
        let headline: String
    }

    private var extractedURL: String {
        if let range = rawText.range(of: #"https?://[^\s]+"#, options: .regularExpression) {
            return String(rawText[range])
                .trimmingCharacters(in: CharacterSet(charactersIn: "，。！？、）】」》\"'"))
        }
        return rawText
    }

    private var displaySnippet: String {
        var cleaned = rawText
            .replacingOccurrences(of: #"https?://[^\s]+"#, with: "", options: .regularExpression)
        let boilerplatePatterns = [
            #"复制本条信息，打开【小红书】App查看精彩内容！"#,
            #"复制此链接，打开Dou音搜索，直接观看视频！"#,
            #"复制打开抖音，看看.*?的作品"#,
            #"打开抖音搜索，直接观看视频"#,
            #"长按复制此条消息.*?打开抖音"#,
            #"打开哔哩哔哩.*?观看"#,
            #"【下厨房】"#,
            #"，快来看吧！"#,
            #"[0-9]+\.[0-9]+\s+[a-zA-Z/@#]{3,}\s+"#
        ]
        for pattern in boilerplatePatterns {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        cleaned = cleaned
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            return cleaned
        }
        return "已识别剪贴板中的菜谱分享链接，点击即可自动提取食材配比与制作步骤。"
    }

    private var compactURLHost: String {
        if let url = URL(string: extractedURL), let host = url.host {
            let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let path = url.path
            if path.isEmpty || path == "/" {
                return cleanHost
            }
            return path.count > 18 ? "\(cleanHost)\(path.prefix(16))…" : "\(cleanHost)\(path)"
        }
        return String(extractedURL.prefix(34))
    }

    private var platform: PlatformMeta {
        let lower = rawText.lowercased()
        if lower.contains("xhslink.com") || lower.contains("xiaohongshu.com") || rawText.contains("小红书") {
            return PlatformMeta(
                name: "小红书",
                icon: "book.pages.fill",
                tint: Color(red: 0.98, green: 0.20, blue: 0.30),
                headline: "发现小红书菜谱"
            )
        } else if lower.contains("v.douyin.com") || lower.contains("douyin.com") || lower.contains("iesdouyin.com") || rawText.contains("抖音") || lower.contains("dou音") {
            return PlatformMeta(
                name: "抖音",
                icon: "play.rectangle.fill",
                tint: Color(red: 0.11, green: 0.12, blue: 0.16),
                headline: "发现抖音美食视频"
            )
        } else if lower.contains("bilibili.com") || lower.contains("b23.tv") || lower.contains("bili2233.cn") || rawText.contains("哔哩哔哩") || rawText.contains("B站") || rawText.contains("b站") {
            return PlatformMeta(
                name: "B 站",
                icon: "tv.fill",
                tint: Color(red: 0.98, green: 0.45, blue: 0.60),
                headline: "发现 B 站烹饪视频"
            )
        } else if lower.contains("xiachufang.com") || rawText.contains("下厨房") {
            return PlatformMeta(
                name: "下厨房",
                icon: "flame.fill",
                tint: Color(red: 0.90, green: 0.35, blue: 0.21),
                headline: "发现下厨房菜谱"
            )
        } else if lower.contains("douguo.com") || rawText.contains("豆果") {
            return PlatformMeta(
                name: "豆果美食",
                icon: "fork.knife",
                tint: Color(red: 0.96, green: 0.60, blue: 0.14),
                headline: "发现豆果菜谱"
            )
        } else if lower.contains("kuaishou.com") || lower.contains("chenzhongtech.com") || rawText.contains("快手") {
            return PlatformMeta(
                name: "快手",
                icon: "video.fill",
                tint: Color(red: 0.98, green: 0.32, blue: 0.12),
                headline: "发现快手美食视频"
            )
        } else if lower.contains("mp.weixin.qq.com") {
            return PlatformMeta(
                name: "微信文章",
                icon: "doc.richtext.fill",
                tint: Color(red: 0.05, green: 0.72, blue: 0.38),
                headline: "发现公众号菜谱"
            )
        } else if lower.contains("meishij.net") || lower.contains("meishichina.com") {
            return PlatformMeta(
                name: "美食菜谱",
                icon: "takeoutbag.and.cup.and.straw.fill",
                tint: Color(red: 0.88, green: 0.36, blue: 0.22),
                headline: "发现网页菜谱"
            )
        } else if lower.contains("youtube.com") || lower.contains("youtu.be") {
            return PlatformMeta(
                name: "YouTube",
                icon: "play.fill",
                tint: Color(red: 0.92, green: 0.15, blue: 0.15),
                headline: "发现 YouTube 烹饪视频"
            )
        }
        return PlatformMeta(
            name: "分享链接",
            icon: "link",
            tint: Color(red: 0.88, green: 0.31, blue: 0.16),
            headline: "发现剪贴板菜谱链接"
        )
    }

    private var scrimOpacity: Double {
        guard appeared else { return 0 }
        let progress = max(0.0, min(1.0, 1.0 - Double(max(0, dragOffsetY) / 260.0)))
        return 0.28 * progress
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            // 1. 柔和背景压暗遮罩（随手势拖拽实时联动透明度）
            Color.black.opacity(scrimOpacity)
                .ignoresSafeArea()
                .onTapGesture {
                    dismissWithAnimation()
                }

            // 2. Apple 风格底部悬浮玻璃卡片（与首页极简卡片体系完全一致）
            VStack(spacing: 0) {
                // 顶部极简拖拽条
                Capsule()
                    .fill(Color(uiColor: .tertiaryLabel).opacity(0.45))
                    .frame(width: 36, height: 4.5)
                    .padding(.top, 10)
                    .padding(.bottom, 14)

                VStack(alignment: .leading, spacing: 16) {
                    // 头部：平台图标 + 识别标题 + 关闭按钮
                    HStack(alignment: .center, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(platform.tint)
                                .frame(width: 42, height: 42)
                                .shadow(color: platform.tint.opacity(0.28), radius: 8, x: 0, y: 4)

                            Image(systemName: platform.icon)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(.white)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(platform.headline)
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundColor(.primary)
                                    .tracking(-0.3)

                                Text(platform.name)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(platform.tint)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(platform.tint.opacity(0.12))
                                    .clipShape(Capsule())
                            }

                            Text("一键提取食材与做法，存入私房菜谱")
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dismissWithAnimation()
                        }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                                .frame(width: 30, height: 30)
                                .background(Color(uiColor: .tertiarySystemFill))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    // 链接内容摘要预览框
                    VStack(alignment: .leading, spacing: 8) {
                        Text(displaySnippet)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .lineSpacing(3)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 5) {
                            Image(systemName: "link")
                                .font(.system(size: 11, weight: .semibold))
                            Text(compactURLHost)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                        }
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.primary.opacity(0.05), lineWidth: 0.6)
                    )

                    // 底部主次操作按钮（与 Cooky 极简黑白胶囊风格统一）
                    HStack(spacing: 10) {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onEditLink()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text("编辑")
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            .foregroundColor(.primary)
                            .frame(width: 96, height: 50)
                            .background(Color(uiColor: .secondarySystemFill))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(SpringyBadgeButtonStyle())

                        Button(action: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            onConfirmParse()
                        }) {
                            HStack(spacing: 7) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 14.5, weight: .semibold))
                                Text("智能解析并入库")
                                    .font(.system(size: 15.5, weight: .bold))
                            }
                            .foregroundColor(Color(uiColor: .systemBackground))
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Color.primary)
                            .clipShape(Capsule())
                            .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 5)
                        }
                        .buttonStyle(SpringyBadgeButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .background(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(Color(uiColor: .systemBackground))
                    .shadow(color: Color.black.opacity(0.16), radius: 32, x: 0, y: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .stroke(Color.primary.opacity(0.07), lineWidth: 0.7)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .offset(y: (appeared ? 0 : 340) + dragOffsetY)
            .opacity(appeared ? 1.0 : 0.0)
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        let dy = value.translation.height
                        if dy < 0 {
                            // 向上拉动时应用 Apple 物理橡皮筋阻尼（rubber-banding）
                            let absDy = abs(dy)
                            dragOffsetY = -((absDy * 140 * 0.45) / (140 + 0.45 * absDy))
                        } else {
                            // 向下拉动 1:1 紧贴手指
                            dragOffsetY = dy
                        }
                    }
                    .onEnded { value in
                        let dy = value.translation.height
                        let predicted = value.predictedEndTranslation.height
                        if dy > 78 || predicted > 140 {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dismissWithAnimation()
                        } else {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                                dragOffsetY = 0
                            }
                        }
                    }
            )
        }
        .onAppear {
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.2)) {
                    appeared = true
                }
            } else {
                // Critically damped Apple sheet spring: 顺滑无多余弹跳
                withAnimation(.spring(response: 0.38, dampingFraction: 0.92)) {
                    appeared = true
                }
            }
        }
    }

    private func dismissWithAnimation() {
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.18)) {
                appeared = false
            }
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.95)) {
                appeared = false
                dragOffsetY = 0
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            onDismiss()
        }
    }
}
