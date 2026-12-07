import Foundation
import UIKit

/// 待解析大模型原始输出结构
public struct RawLLMRecipeOutput: Codable {
    public let category: String?
    public let reason: String?
    public let is_ai_generated: Bool?
    public let name: String?
    public let englishName: String?
    public let subtitle: String?
    public let description: String?
    public let cover_frame: RawCoverFrame?
    public let metrics: RawMetrics?
    public let ingredients: RawIngredients?
    public let steps: [RawStep]?
    public let chefs_notes: [String]?

    public init(
        category: String?,
        reason: String?,
        is_ai_generated: Bool?,
        name: String?,
        englishName: String?,
        subtitle: String?,
        description: String?,
        cover_frame: RawCoverFrame?,
        metrics: RawMetrics?,
        ingredients: RawIngredients?,
        steps: [RawStep]?,
        chefs_notes: [String]?
    ) {
        self.category = category
        self.reason = reason
        self.is_ai_generated = is_ai_generated
        self.name = name
        self.englishName = englishName
        self.subtitle = subtitle
        self.description = description
        self.cover_frame = cover_frame
        self.metrics = metrics
        self.ingredients = ingredients
        self.steps = steps
        self.chefs_notes = chefs_notes
    }
    
    public struct RawCoverFrame: Codable {
        public let spec: String?
        public let description: String?

        public init(spec: String?, description: String?) {
            self.spec = spec
            self.description = description
        }
    }
    
    public struct RawMetrics: Codable {
        public let difficulty: String?
        public let time: String?
        public let ingredient_count: Int?
        public let calories: String?
    }
    
    public struct RawIngredients: Codable {
        public let main: [RawItem]?
        public let auxiliary: [RawItem]?
        public let seasonings: [RawSeasoningItem]?
    }
    
    public struct RawItem: Codable {
        public let name: String
        public let english: String?
        public let amount: String?
        public let is_estimated: Bool?
    }
    
    public struct RawSeasoningItem: Codable {
        public let name: String
        public let english: String?
        public let amount: String?
        public let ratio: Double?
    }
    
    public struct RawStep: Codable {
        public let number: String?
        public let stage: String?
        public let title: String?
        public let duration_badge: String?
        public let text: String?
        public let frame_spec: String?
        
        public init(
            number: String?,
            stage: String? = nil,
            title: String?,
            duration_badge: String?,
            text: String?,
            frame_spec: String?
        ) {
            self.number = number
            self.stage = stage
            self.title = title
            self.duration_badge = duration_badge
            self.text = text
            self.frame_spec = frame_spec
        }
    }
}

/// 阶段一：图文菜谱前置守门、图片布局预检、拼图坐标识别与无关图过滤信号
public struct ImageLayoutInspectionResult: Codable {
    public let is_food_recipe: Bool?
    public let non_food_reason: String?
    public let has_step_collage: Bool?
    public let has_irrelevant_images: Bool?
    public let recommended_cover_index: Int?
    public let images: [ImageLayoutItem]?

    public struct ImageLayoutItem: Codable {
        public let index: Int
        public let role: String // "cover" | "ingredients" | "step" | "step_collage" | "irrelevant"
        public let keep: Bool?
        public let is_collage: Bool?
        public let is_multi_dish_collection: Bool?
        public let split_signal: Bool?
        public let grid: GridShape?
        public let panels: [PanelRegion]?
        public let reason: String?
    }

    public struct GridShape: Codable {
        public let rows: Int?
        public let cols: Int?
    }

    public struct PanelRegion: Codable {
        public let order: Int?
        public let x: Double
        public let y: Double
        public let w: Double
        public let h: Double
        public let is_step: Bool?
    }
}

/// 多模态大模型调用客户端（支持图片 Base64 传输、热更新 Prompt、非食物拦截）
public final class LLMRecipeClient {
    public static let shared = LLMRecipeClient()
    
    public enum ClientError: LocalizedError {
        case nonFoodCategory(reason: String)
        case networkError(String)
        case jsonParseError(String)
        
        public var errorDescription: String? {
            switch self {
            case .nonFoodCategory(let reason):
                return reason
            case .networkError(let msg):
                return "大模型网络请求失败: \(msg)"
            case .jsonParseError(let msg):
                return "大模型输出格式解析错误: \(msg)"
            }
        }
    }
    
    private init() {}

    /// 阶段一：快速预检多张图片的角色分类、多图拼图检测（4/6/9宫格等）、子格坐标识别与无关图过滤信号
    public func inspectImagesForCollageAndFiltering(
        images: [UIImage],
        extraContextText: String? = nil
    ) async throws -> ImageLayoutInspectionResult {
        guard !images.isEmpty else {
            return ImageLayoutInspectionResult(
                is_food_recipe: true,
                non_food_reason: nil,
                has_step_collage: false,
                has_irrelevant_images: false,
                recommended_cover_index: nil,
                images: []
            )
        }

        let config = CloudKitConfigManager.shared.activeConfig
        let endpointStr = config.llmEndpoint.contains("/api/v1/llm/chat")
            ? config.llmEndpoint
            : "https://cooky.feidao-digital.cn/api/v1/llm/chat"
        guard let url = URL(string: endpointStr) else {
            throw ClientError.networkError("大模型服务地址无效，请检查网络配置后重试")
        }

        let contextSnippet: String = {
            let trimmed = (extraContextText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return "" }
            return "\n# 参考原帖标题/正文片段（仅用于辅助判断图文相关性）:\n\(String(trimmed.prefix(600)))\n"
        }()

        let imageCountStr = String(format: "%02d", min(images.count, 20))
        let rawTemplate: String = {
            if let remoteS1 = config.stage1PromptTemplate?.trimmingCharacters(in: .whitespacesAndNewlines), !remoteS1.isEmpty {
                return remoteS1
            }
            return AppCloudConfig.defaultStage1PromptTemplate
        }()
        var stage1Prompt = rawTemplate
            .replacingOccurrences(of: "{{IMAGE_COUNT}}", with: imageCountStr)
            .replacingOccurrences(of: "{{CONTEXT_SNIPPET}}", with: contextSnippet)
        if !rawTemplate.contains("{{CONTEXT_SNIPPET}}"), !contextSnippet.isEmpty {
            stage1Prompt += "\n" + contextSnippet
        }

        var contentArray: [[String: Any]] = [
            ["type": "text", "text": stage1Prompt]
        ]

        // 端侧先将所有原图拼成「1 张带 #01~#N 编号的预览总图」，仅 1 次 TOS 上传 + 1 张图请求大模型
        let previewSheet = await Task.detached(priority: .userInitiated) {
            PhotoStitchProcessor.buildStage1PreviewSheet(images: Array(images.prefix(20)))
        }.value
        guard let sheetImg = previewSheet,
              let sheetJpeg = Self.prepareImageForVLM(sheetImg, maxLongEdge: 1280, maxBytes: 420_000) else {
            throw ClientError.networkError("预检总图压缩失败")
        }
        let stage1TosURIs = await Self.uploadImagesToTOS([sheetJpeg])
        let imgUrlStr: String = stage1TosURIs?.first ?? "data:image/jpeg;base64,\(sheetJpeg.base64EncodedString())"
        contentArray.append([
            "type": "image_url",
            "image_url": ["url": imgUrlStr]
        ])

        let requestBody: [String: Any] = [
            "model": config.llmModelName,
            "messages": [
                [
                    "role": "user",
                    "content": contentArray
                ]
            ],
            "temperature": 0.1,
            "thinking": ["type": "disabled"],
            "response_format": ["type": "json_object"]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let devId = UserDefaults.standard.string(forKey: "com.flamingowt.cooky_analytics_device_id"), !devId.isEmpty {
            request.setValue(devId, forHTTPHeaderField: "X-Device-Id")
        }
        let billing = CookyCloudSyncManager.currentLLMBillingHeaders()
        request.setValue(billing.billingType, forHTTPHeaderField: "X-Cooky-Billing-Type")
        request.setValue(billing.vipTier, forHTTPHeaderField: "X-Cooky-VIP-Tier")
        request.setValue(billing.quotaSource, forHTTPHeaderField: "X-Cooky-Quota-Source")
        request.httpBody = try? JSONSerialization.data(withJSONObject: requestBody)
        request.timeoutInterval = 45

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let errString = String(data: data, encoding: .utf8) ?? "HTTP status error"
            throw ClientError.networkError(errString)
        }

        guard let jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = jsonObject["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let contentString = message["content"] as? String else {
            throw ClientError.jsonParseError("Stage 1 响应格式缺少 choices[0].message.content")
        }

        let cleanContent = Self.extractJSONObject(from: contentString)
        guard let contentData = cleanContent.data(using: .utf8) else {
            throw ClientError.jsonParseError("Stage 1 无法解析为 UTF-8 数据")
        }
        let decoded = try JSONDecoder().decode(ImageLayoutInspectionResult.self, from: contentData)
        if decoded.is_food_recipe == false {
            let reason = (decoded.non_food_reason?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? "该内容非食物或菜谱制作流程，无法生成菜谱"
            throw ClientError.nonFoodCategory(reason: reason)
        }
        return decoded
    }

    public func requestRecipeExtraction(
        stitchedImage: UIImage,
        timelineText: String,
        debugTaskId: String? = nil
    ) async throws -> RawLLMRecipeOutput {
        try await requestRecipeExtraction(
            stitchedImages: [stitchedImage],
            timelineText: timelineText,
            debugTaskId: debugTaskId
        )
    }

    public func requestRecipeExtraction(
        stitchedImages: [UIImage],
        timelineText: String,
        debugTaskId: String? = nil
    ) async throws -> RawLLMRecipeOutput {
        let config = CloudKitConfigManager.shared.activeConfig
        let startTime = Date()
        let firstPreviewData = stitchedImages.first.flatMap { Self.prepareImageForVLM($0) }
        
        // 1. 统一走 ECS 服务端安全代理（大模型 API Key 仅存 ECS 服务端，永不保存在客户端）
        let endpointStr = config.llmEndpoint.contains("/api/v1/llm/chat")
            ? config.llmEndpoint
            : "https://cooky.feidao-digital.cn/api/v1/llm/chat"
        guard let url = URL(string: endpointStr) else {
            let err = ClientError.networkError("大模型服务地址无效，请检查网络配置后重试")
            #if DEBUG
            if let taskId = debugTaskId {
                RecipeDebugTraceStore.shared.saveTrace(
                    taskId: taskId, modelName: config.llmModelName, promptVersion: config.promptVersion,
                    timelineText: timelineText, fullPrompt: config.promptTemplate + "\n\n" + timelineText,
                    rawResponse: "", errorMessage: err.localizedDescription, durationMs: 0,
                    stitchedImageData: firstPreviewData
                )
            }
            #endif
            throw err
        }
        
        // 2. 离线规范化压缩：等比限制长边 <= 1280px 并自适应控制 JPEG 体积，兼顾模型识别清晰度与 Token/带宽成本
        var contentArray: [[String: Any]] = []
        let prompt = config.promptTemplate + "\n\n# 实时素材 OCR 时间轴日志:\n" + timelineText
        contentArray.append([
            "type": "text",
            "text": prompt
        ])

        var compressedDatas: [Data] = []
        for sheet in stitchedImages {
            if let jpegData = Self.prepareImageForVLM(sheet, maxLongEdge: 1280, maxBytes: 420_000) {
                compressedDatas.append(jpegData)
            }
        }
        guard !compressedDatas.isEmpty else {
            throw ClientError.networkError("时序图压缩失败")
        }
        let stage2TosURIs = await Self.uploadImagesToTOS(compressedDatas)
        for (pos, data) in compressedDatas.enumerated() {
            let imgUrlStr: String
            if let tosURIs = stage2TosURIs, pos < tosURIs.count {
                imgUrlStr = tosURIs[pos]
            } else {
                imgUrlStr = "data:image/jpeg;base64,\(data.base64EncodedString())"
            }
            contentArray.append([
                "type": "image_url",
                "image_url": ["url": imgUrlStr]
            ])
        }
        let jpegData = compressedDatas[0]
        
        // 3. 构建多模态请求体
        let requestBody: [String: Any] = [
            "model": config.llmModelName,
            "messages": [
                [
                    "role": "user",
                    "content": contentArray
                ]
            ],
            "temperature": 0.2,
            "max_tokens": 8192,
            "thinking": ["type": "disabled"],
            "response_format": ["type": "json_object"]
        ]
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let devId = UserDefaults.standard.string(forKey: "com.flamingowt.cooky_analytics_device_id"), !devId.isEmpty {
            request.setValue(devId, forHTTPHeaderField: "X-Device-Id")
        }
        let billing = CookyCloudSyncManager.currentLLMBillingHeaders()
        request.setValue(billing.billingType, forHTTPHeaderField: "X-Cooky-Billing-Type")
        request.setValue(billing.vipTier, forHTTPHeaderField: "X-Cooky-VIP-Tier")
        request.setValue(billing.quotaSource, forHTTPHeaderField: "X-Cooky-Quota-Source")
        request.httpBody = try? JSONSerialization.data(withJSONObject: requestBody)
        request.timeoutInterval = 90
        
        let (data, response) = try await URLSession.shared.data(for: request)
        let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let errString = String(data: data, encoding: .utf8) ?? "HTTP status error"
            #if DEBUG
            if let taskId = debugTaskId {
                RecipeDebugTraceStore.shared.saveTrace(
                    taskId: taskId, modelName: config.llmModelName, promptVersion: config.promptVersion,
                    timelineText: timelineText, fullPrompt: prompt, rawResponse: errString,
                    errorMessage: "HTTP 错误: \(errString)", durationMs: elapsedMs, stitchedImageData: jpegData
                )
            }
            #endif
            throw ClientError.networkError(errString)
        }
        
        // 4. 解析响应
        guard let jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = jsonObject["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let contentString = message["content"] as? String else {
            let rawBody = String(data: data, encoding: .utf8) ?? ""
            #if DEBUG
            if let taskId = debugTaskId {
                RecipeDebugTraceStore.shared.saveTrace(
                    taskId: taskId, modelName: config.llmModelName, promptVersion: config.promptVersion,
                    timelineText: timelineText, fullPrompt: prompt, rawResponse: rawBody,
                    errorMessage: "响应格式缺少 choices[0].message.content", durationMs: elapsedMs, stitchedImageData: jpegData
                )
            }
            #endif
            throw ClientError.jsonParseError("响应格式缺少 choices[0].message.content")
        }
        
        // 清洗 Markdown 代码块标记并提取纯 JSON 对象
        let cleanContent = Self.extractJSONObject(from: contentString)
        
        guard let contentData = cleanContent.data(using: .utf8) else {
            throw ClientError.jsonParseError("无法解析为 UTF-8 数据")
        }
        
        do {
            let output = try JSONDecoder().decode(RawLLMRecipeOutput.self, from: contentData)
            #if DEBUG
            if let taskId = debugTaskId {
                RecipeDebugTraceStore.shared.saveTrace(
                    taskId: taskId, modelName: config.llmModelName, promptVersion: config.promptVersion,
                    timelineText: timelineText, fullPrompt: prompt, rawResponse: contentString,
                    errorMessage: nil, durationMs: elapsedMs, stitchedImageData: jpegData
                )
            }
            #endif
            // 5. 校验【前置守门】：如果识别为非食物或未提取出任何真实食材与步骤，直接阻断抛出异常
            if Self.isNonFoodOutput(output) {
                let reason = output.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
                throw ClientError.nonFoodCategory(reason: (reason?.isEmpty == false) ? reason! : "该内容非食物或菜谱相关，无法生成菜谱")
            }
            return output
        } catch let err as ClientError {
            throw err
        } catch {
            #if DEBUG
            if let taskId = debugTaskId {
                RecipeDebugTraceStore.shared.saveTrace(
                    taskId: taskId, modelName: config.llmModelName, promptVersion: config.promptVersion,
                    timelineText: timelineText, fullPrompt: prompt, rawResponse: contentString,
                    errorMessage: "JSON 解码失败: \(error.localizedDescription)", durationMs: elapsedMs, stitchedImageData: jpegData
                )
            }
            #endif
            throw error
        }
    }
    
    /// 纯文本菜谱抽取（用于网页/小红书分享文案未能抓到图文媒体时的豆包结构化提取）
    public func requestRecipeExtractionFromText(text: String, debugTaskId: String? = nil) async throws -> RawLLMRecipeOutput {
        let config = CloudKitConfigManager.shared.activeConfig
        let startTime = Date()
        let endpointStr = config.llmEndpoint.contains("/api/v1/llm/chat")
            ? config.llmEndpoint
            : "https://cooky.feidao-digital.cn/api/v1/llm/chat"
        guard let url = URL(string: endpointStr) else {
            throw ClientError.networkError("大模型服务地址无效，请检查网络配置后重试")
        }
        
        let prompt = config.promptTemplate + "\n\n# 分享链接抓取到的菜谱文本与标题:\n" + text + "\n\n注意：当前仅有文本信息无过程视频截图，请按照场景 B（无制作步骤图）将所有步骤 frame_spec 置空字符串 \"\"，结合烹饪常识补全清晰步骤与合理配比。"
        
        let requestBody: [String: Any] = [
            "model": config.llmModelName,
            "messages": [
                [
                    "role": "user",
                    "content": prompt
                ]
            ],
            "temperature": 0.2,
            "thinking": ["type": "disabled"],
            "response_format": ["type": "json_object"]
        ]
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let devId = UserDefaults.standard.string(forKey: "com.flamingowt.cooky_analytics_device_id"), !devId.isEmpty {
            request.setValue(devId, forHTTPHeaderField: "X-Device-Id")
        }
        let billing = CookyCloudSyncManager.currentLLMBillingHeaders()
        request.setValue(billing.billingType, forHTTPHeaderField: "X-Cooky-Billing-Type")
        request.setValue(billing.vipTier, forHTTPHeaderField: "X-Cooky-VIP-Tier")
        request.setValue(billing.quotaSource, forHTTPHeaderField: "X-Cooky-Quota-Source")
        request.httpBody = try? JSONSerialization.data(withJSONObject: requestBody)
        request.timeoutInterval = 90
        
        let (data, response) = try await URLSession.shared.data(for: request)
        let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let errString = String(data: data, encoding: .utf8) ?? "HTTP status error"
            #if DEBUG
            if let taskId = debugTaskId {
                RecipeDebugTraceStore.shared.saveTrace(
                    taskId: taskId, modelName: config.llmModelName, promptVersion: config.promptVersion,
                    timelineText: text, fullPrompt: prompt, rawResponse: errString,
                    errorMessage: "HTTP 错误: \(errString)", durationMs: elapsedMs, stitchedImageData: nil
                )
            }
            #endif
            throw ClientError.networkError(errString)
        }
        
        guard let jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = jsonObject["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let contentString = message["content"] as? String else {
            throw ClientError.jsonParseError("响应格式缺少 choices[0].message.content")
        }
        
        let cleanContent = Self.extractJSONObject(from: contentString)
        guard let contentData = cleanContent.data(using: .utf8) else {
            throw ClientError.jsonParseError("无法解析为 UTF-8 数据")
        }
        
        let output = try JSONDecoder().decode(RawLLMRecipeOutput.self, from: contentData)
        #if DEBUG
        if let taskId = debugTaskId {
            RecipeDebugTraceStore.shared.saveTrace(
                taskId: taskId, modelName: config.llmModelName, promptVersion: config.promptVersion,
                timelineText: text, fullPrompt: prompt, rawResponse: contentString,
                errorMessage: nil, durationMs: elapsedMs, stitchedImageData: nil
            )
        }
        #endif
        if Self.isNonFoodOutput(output) {
            let reason = output.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ClientError.nonFoodCategory(reason: (reason?.isEmpty == false) ? reason! : "该内容非食物或菜谱相关，无法生成菜谱")
        }
        return output
    }

    /// 统一非食物/无效菜谱守门校验（兼容模型把「非食物」写在 name 或 category、以及 0 食材 0 步骤的无效链接/乱码文本）
    private static func isNonFoodOutput(_ output: RawLLMRecipeOutput) -> Bool {
        let cat = (output.category ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let title = (output.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nonFoodTokens = [
            "非食物", "非美食", "非菜谱", "不是食物", "无关内容", "无法识别", "无效链接",
            "non_food", "non-food", "not_food", "not food"
        ]
        if nonFoodTokens.contains(where: { cat.contains($0) || title.contains($0) }) {
            return true
        }
        let totalIngredients = (output.ingredients?.main?.count ?? 0)
            + (output.ingredients?.auxiliary?.count ?? 0)
            + (output.ingredients?.seasonings?.count ?? 0)
        let totalSteps = output.steps?.count ?? 0
        if totalIngredients == 0 && totalSteps == 0 {
            return true
        }
        return false
    }
    
    private static func extractJSONObject(from raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```json") {
            text = String(text.dropFirst(7))
        } else if text.hasPrefix("```") {
            text = String(text.dropFirst(3))
        }
        if text.hasSuffix("```") {
            text = String(text.dropLast(3))
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = text.firstIndex(of: "{"),
           let end = text.lastIndex(of: "}"),
           start <= end {
            return String(text[start...end])
        }
        return text
    }
    
    /// 业内标准 VLM 图像预处理：
    /// 1) 长边限制在 maxLongEdge (1280px) 以内（保留原始宽高比，scale=1.0），避免超高分辨率原图浪费视觉 Token；
    /// 2) 采用自适应 JPEG 压缩（0.76 -> 0.65 -> 0.55）将体积控制在 maxBytes (450KB) 内，兼顾食材纹理与文字辨识度。
    private static func prepareImageForVLM(
        _ image: UIImage,
        maxLongEdge: CGFloat = 1280,
        maxBytes: Int = 450_000
    ) -> Data? {
        let origSize = image.size
        guard origSize.width > 0 && origSize.height > 0 else { return nil }
        
        let longEdge = max(origSize.width, origSize.height)
        let targetImage: UIImage
        if longEdge > maxLongEdge {
            let ratio = maxLongEdge / longEdge
            let targetSize = CGSize(
                width: max(1, floor(origSize.width * ratio)),
                height: max(1, floor(origSize.height * ratio))
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            targetImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        } else {
            targetImage = image
        }
        
        for quality in [CGFloat(0.76), CGFloat(0.65), CGFloat(0.55)] {
            if let data = targetImage.jpegData(compressionQuality: quality),
               data.count <= maxBytes || quality == 0.55 {
                return data
            }
        }
        return targetImage.jpegData(compressionQuality: 0.65)
    }

    // MARK: - 火山引擎 TOS 预签名直传（客户端直传 TOS，ECS 仅传 tos:// Key，零图片中转带宽）

    private struct TosBatchUploadItem: Codable {
        let objectKey: String
        let tosUri: String
        let putUrl: String
    }

    private struct TosBatchUploadResponse: Codable {
        let ok: Bool?
        let items: [TosBatchUploadItem]?
    }

    /// 批量向 ECS 申请 TOS 预签名 PUT URL，并并发直传图片二进制到火山引擎 TOS；
    /// 全部上传成功返回对应的 `tos://uploads/...` URI 列表，任意环节失败返回 nil 由调用方自动降级回 Base64。
    private static func uploadImagesToTOS(_ jpegDatas: [Data]) async -> [String]? {
        guard !jpegDatas.isEmpty,
              let baseURL = await MainActor.run(body: { CloudKitConfigManager.shared.resolvedBackendBaseURL() }),
              let signURL = URL(string: "\(baseURL)/api/v1/tos/upload-urls") else {
            return nil
        }

        // 1. 一次请求批量签出 N 张图的预签名 PUT URL（几毫秒）
        var signReq = URLRequest(url: signURL)
        signReq.httpMethod = "POST"
        signReq.timeoutInterval = 8.0
        signReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let devId = UserDefaults.standard.string(forKey: "com.flamingowt.cooky_analytics_device_id"), !devId.isEmpty {
            signReq.setValue(devId, forHTTPHeaderField: "X-Device-Id")
        }
        let body: [String: Any] = ["count": jpegDatas.count, "ext": "jpg"]
        signReq.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (respData, resp) = try? await URLSession.shared.data(for: signReq),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TosBatchUploadResponse.self, from: respData),
              let items = decoded.items,
              items.count == jpegDatas.count else {
            return nil
        }

        // 2. 并发 PUT 二进制图片直传 TOS 公网域名（不经过 ECS 带宽）
        let allSucceeded = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
            for (idx, item) in items.enumerated() {
                let data = jpegDatas[idx]
                group.addTask {
                    guard let putURL = URL(string: item.putUrl) else { return false }
                    var putReq = URLRequest(url: putURL)
                    putReq.httpMethod = "PUT"
                    putReq.timeoutInterval = 20.0
                    putReq.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
                    do {
                        let (_, putResp) = try await URLSession.shared.upload(for: putReq, from: data)
                        if let putHttp = putResp as? HTTPURLResponse, (200...299).contains(putHttp.statusCode) {
                            return true
                        }
                        return false
                    } catch {
                        return false
                    }
                }
            }
            for await ok in group {
                if !ok { return false }
            }
            return true
        }

        guard allSucceeded else {
            print("⚠️ [TOS] Direct upload partially failed, falling back to Base64")
            return nil
        }
        print("✅ [TOS] Direct-uploaded \(items.count) image(s) to TOS, bypassing ECS bandwidth")
        return items.map(\.tosUri)
    }

    // MARK: - URL 归一化菜谱缓存查询、大模型输入/输出落盘与压缩图静默中转归档

    private struct RecipeCacheLookupResponse: Codable {
        let hit: Bool
        let recipeJson: String?
        let promptVersion: String?
        let hitCount: Int?
    }

    /// 优先按归一化 urlKey 查询 ECS 缓存，命中则直接返回结构化菜谱（跳过大模型调用）
    public func fetchCachedRecipe(urlKey: String) async -> RawLLMRecipeOutput? {
        let cleanKey = urlKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty,
              let baseURL = CloudKitConfigManager.shared.resolvedBackendBaseURL(),
              var comps = URLComponents(string: "\(baseURL)/api/v1/recipes/cache") else {
            return nil
        }
        comps.queryItems = [URLQueryItem(name: "key", value: cleanKey)]
        guard let url = comps.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 4.0
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let lookup = try? JSONDecoder().decode(RecipeCacheLookupResponse.self, from: data),
                  lookup.hit,
                  let jsonStr = lookup.recipeJson,
                  let jsonData = jsonStr.data(using: .utf8),
                  let output = try? JSONDecoder().decode(RawLLMRecipeOutput.self, from: jsonData) else {
                return nil
            }
            print("⚡ [RecipeCache] HIT for \(cleanKey) (total hits: \(lookup.hitCount ?? 1))")
            return output
        } catch {
            return nil
        }
    }

    /// 异步上报大模型请求输入与输出到 ECS 落盘，并更新 URL 缓存表
    public func reportRecipeCacheAndLog(
        taskId: String = "",
        urlKey: String = "",
        platform: String = "",
        sourceUrl: String = "",
        dishName: String = "",
        kind: String = "link",
        inputType: String = "link",
        input: String = "",
        cacheHit: Bool = false,
        inputContextText: String = "",
        inputOcrText: String = "",
        output: RawLLMRecipeOutput? = nil,
        status: String = "uncommitted",
        errorMessage: String = "",
        durationMs: Int = 0,
        mediaUrls: [String] = []
    ) {
        guard let baseURL = CloudKitConfigManager.shared.resolvedBackendBaseURL(),
              let url = URL(string: "\(baseURL)/api/v1/recipes/cache") else { return }

        let cfg = CloudKitConfigManager.shared.activeConfig
        let deviceId = UserDefaults.standard.string(forKey: "com.flamingowt.cooky_analytics_device_id") ?? ""
        var outputJsonStr = ""
        if let output, let encoded = try? JSONEncoder().encode(output), let s = String(data: encoded, encoding: .utf8) {
            outputJsonStr = s
        }

        // 拍照 / 图片类型不上报具体输入内容；仅链接类型上报原始链接
        let isMediaOnly = (inputType == "camera" || inputType == "image")
        let safeInput = isMediaOnly ? "" : (input.isEmpty ? sourceUrl : input)
        let safeContext = isMediaOnly ? "" : String(inputContextText.prefix(15000))
        let safeOcr = isMediaOnly ? "" : String(inputOcrText.prefix(25000))

        let payload: [String: Any] = [
            "taskId": taskId,
            "urlKey": urlKey,
            "platform": platform,
            "sourceUrl": sourceUrl,
            "dishName": dishName.isEmpty ? (output?.name ?? "") : dishName,
            "kind": kind,
            "inputType": inputType,
            "input": safeInput,
            "promptVersion": cfg.promptVersion,
            "modelName": cfg.llmModelName,
            "deviceId": deviceId,
            "cacheHit": cacheHit,
            "inputContextText": safeContext,
            "inputOcrText": safeOcr,
            "outputJson": outputJsonStr,
            "status": status,
            "errorMessage": errorMessage,
            "durationMs": durationMs,
            "mediaUrls": Array(mediaUrls.prefix(12))
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8
        req.httpBody = body
        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
    }

    /// 实时同步待入库条目的最终归宿状态至中台审计日志（committed: 已入库 / deleted: 已删除 / non_recipe: 非食谱）
    public func updateAuditLogStatus(taskId: String, urlKey: String = "", status: String) {
        guard !taskId.isEmpty || !urlKey.isEmpty,
              let baseURL = CloudKitConfigManager.shared.resolvedBackendBaseURL(),
              let url = URL(string: "\(baseURL)/api/v1/recipes/log-status") else { return }

        let deviceId = UserDefaults.standard.string(forKey: "com.flamingowt.cooky_analytics_device_id") ?? ""
        let payload: [String: Any] = [
            "taskId": taskId,
            "urlKey": urlKey,
            "deviceId": deviceId,
            "status": status
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 6
        req.httpBody = body
        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
    }

    /// 后台静默上传压缩后的封面与步骤图包（~200KB）至 ECS 临时区，由绿联 NAS 异步拉走并自动清理
    public func uploadTempArchiveImages(urlKey: String, images: [UIImage]) {
        guard !images.isEmpty,
              let baseURL = CloudKitConfigManager.shared.resolvedBackendBaseURL(),
              let url = URL(string: "\(baseURL)/api/v1/recipes/media-temp") else { return }

        let key = urlKey.isEmpty ? "local_\(UUID().uuidString.prefix(10))" : urlKey
        DispatchQueue.global(qos: .utility).async {
            let boundary = "Boundary-\(UUID().uuidString)"
            var body = Data()

            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"urlKey\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(key)\r\n".data(using: .utf8)!)

            var attached = 0
            for (idx, img) in images.prefix(10).enumerated() {
                guard let jpegData = Self.prepareImageForVLM(img, maxLongEdge: 720, maxBytes: 42_000) else { continue }
                body.append("--\(boundary)\r\n".data(using: .utf8)!)
                body.append("Content-Disposition: form-data; name=\"images\"; filename=\"img_\(idx + 1).jpg\"\r\n".data(using: .utf8)!)
                body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
                body.append(jpegData)
                body.append("\r\n".data(using: .utf8)!)
                attached += 1
            }
            guard attached > 0 else { return }
            body.append("--\(boundary)--\r\n".data(using: .utf8)!)

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 15
            req.httpBody = body
            URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
        }
    }
    
    // MARK: - 智能默认兜底
    private func defaultExtractedRecipe(timelineText: String) -> RawLLMRecipeOutput {
        return RawLLMRecipeOutput(
            category: "美食",
            reason: nil,
            is_ai_generated: false,
            name: "西北番茄牛肉炒面片",
            englishName: "Northwestern Stir-Fried Dough Drop Noodles with Beef",
            subtitle: "劲道爽滑 · 茄汁浓郁挂汁",
            description: "精选筋道面片现揪现煮，牛里脊薄切上浆锁水，大火爆出红油辣香，配以鲜番茄熬出的浓厚原汁，面片吸饱汤汁，酸辣咸香过瘾。",
            cover_frame: RawLLMRecipeOutput.RawCoverFrame(spec: "cover_main:0.6", description: "成品盛盘特写镜头"),
            metrics: RawLLMRecipeOutput.RawMetrics(difficulty: "Medium", time: "20m", ingredient_count: 6, calories: "630"),
            ingredients: RawLLMRecipeOutput.RawIngredients(
                main: [
                    RawLLMRecipeOutput.RawItem(name: "面片坯", english: "Dough Drops", amount: "250g", is_estimated: true),
                    RawLLMRecipeOutput.RawItem(name: "牛里脊", english: "Beef Tenderloin", amount: "200g", is_estimated: true)
                ],
                auxiliary: [
                    RawLLMRecipeOutput.RawItem(name: "西红柿", english: "Tomato", amount: "2个", is_estimated: false),
                    RawLLMRecipeOutput.RawItem(name: "洋葱", english: "Onion", amount: "半个", is_estimated: false),
                    RawLLMRecipeOutput.RawItem(name: "青椒", english: "Green Pepper", amount: "1个", is_estimated: false),
                    RawLLMRecipeOutput.RawItem(name: "葱姜蒜", english: "Aromatics", amount: "适量", is_estimated: false)
                ],
                seasonings: [
                    RawLLMRecipeOutput.RawSeasoningItem(name: "生抽", english: "Light soy sauce", amount: "2勺", ratio: 0.80),
                    RawLLMRecipeOutput.RawSeasoningItem(name: "老抽", english: "Dark soy sauce", amount: "1勺", ratio: 0.45),
                    RawLLMRecipeOutput.RawSeasoningItem(name: "辣椒面", english: "Chili flakes", amount: "1勺", ratio: 0.45),
                    RawLLMRecipeOutput.RawSeasoningItem(name: "白胡椒、十三香", english: "White pepper, spices", amount: "适量", ratio: 0.20)
                ]
            ),
            steps: [
                RawLLMRecipeOutput.RawStep(number: "01", title: "牛肉切片抓拌上浆", duration_badge: "▸ 腌制 15 分钟", text: "牛里脊逆纹切薄片，加入生抽、老抽、白胡椒抓匀，淋食用油锁水腌制。", frame_spec: "step01:8.5@0.10,0.20,0.80,0.65"),
                RawLLMRecipeOutput.RawStep(number: "02", title: "沸水揪面片过凉", duration_badge: "▸ 水开揪面", text: "锅中水沸腾后揪入面片，大火煮熟后捞出过凉水沥干备用。", frame_spec: "step02:15.5@0.10,0.20,0.80,0.65"),
                RawLLMRecipeOutput.RawStep(number: "03", title: "滑炒牛肉变色盛出", duration_badge: "▸ 热油滑炒", text: "起锅烧油放入腌好的牛肉，快速大火翻炒至变色立即控油盛出。", frame_spec: "step03:20.5@0.10,0.20,0.80,0.65"),
                RawLLMRecipeOutput.RawStep(number: "04", title: "爆香料头炒红油", duration_badge: "▸ 爆出香味", text: "锅留底油放入葱姜蒜末爆香，加入一大勺上色辣椒面翻炒出诱人红油。", frame_spec: "step04:25.5@0.10,0.20,0.80,0.65"),
                RawLLMRecipeOutput.RawStep(number: "05", title: "煸炒番茄熬出浓汤", duration_badge: "▸ 熬出茄汁", text: "倒入去皮西红柿丁大火翻炒，熬出浓郁沙沙汤汁。", frame_spec: "step05:29.5@0.10,0.20,0.80,0.65"),
                RawLLMRecipeOutput.RawStep(number: "06", title: "下入配菜综合调味", duration_badge: "▸ 复合调味", text: "放入洋葱与青椒，加入生抽、老抽调味翻炒均匀。", frame_spec: "step06:34.5@0.10,0.20,0.80,0.65"),
                RawLLMRecipeOutput.RawStep(number: "07", title: "面片回锅裹匀收汁", duration_badge: "▸ 翻炒出锅", text: "倒入沥干的面片与牛肉，大火快速翻炒裹匀汤汁盛盘。", frame_spec: "step07:42.0@0.05,0.15,0.90,0.70")
            ],
            chefs_notes: [
                "面片切忌煮过头，大火煮至八分熟断生捞出过冷水，炒制时才筋道耐嚼不易坨烂。",
                "西红柿去皮切小丁，先加少许盐大火煸出浓郁沙汁，再下面片吸收原汁最入味。"
            ]
        )
    }
}

