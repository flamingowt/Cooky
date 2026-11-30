import Foundation
import UIKit
import AVFoundation
import SwiftUI

/// 菜谱 AI 工作流调度主引擎（单例，负责三路径输入统一调度、端侧算力采样、模型交互与结果入队）
@MainActor
public final class RecipeAIWorkflowManager: ObservableObject {
    public static let shared = RecipeAIWorkflowManager()
    
    @Published public var isProcessing: Bool = false
    @Published public var showParsingOverlay: Bool = false
    @Published public var activeTaskId: String? = nil
    @Published public var statusMessage: String = ""
    @Published public var errorMessage: String? = nil
    @Published public var lastCreatedPendingItem: PendingRecipeItem? = nil
    @Published public var retryingItemIds: Set<String> = []
    
    private var queueWorkerTask: Task<Void, Never>? = nil
    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    
    private init() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.ensureQueueWorkerRunning()
        }
    }
    
    // MARK: - Serial Background Queue Worker
    public func ensureQueueWorkerRunning() {
        guard queueWorkerTask == nil else { return }
        guard PendingRecipeQueueManager.shared.nextQueuedItem() != nil else { return }
        
        queueWorkerTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer {
                self.queueWorkerTask = nil
                self.isProcessing = false
                self.activeTaskId = nil
                self.endBackgroundTaskIfNeeded()
                if !PendingRecipeQueueManager.shared.hasActiveTasks {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        self.showParsingOverlay = false
                    }
                }
            }
            
            while let nextItem = PendingRecipeQueueManager.shared.nextQueuedItem() {
                self.beginBackgroundTaskIfNeeded()
                self.isProcessing = true
                if !self.showParsingOverlay {
                    self.showParsingOverlay = true
                }
                self.activeTaskId = nextItem.id
                self.errorMessage = nil
                self.retryingItemIds.insert(nextItem.id)
                PendingRecipeQueueManager.shared.updateItemStatus(id: nextItem.id, status: .processing)
                
                await self.executeQueuedItem(nextItem)
                
                self.retryingItemIds.remove(nextItem.id)
                self.endBackgroundTaskIfNeeded()
            }
        }
    }
    
    private func beginBackgroundTaskIfNeeded() {
        guard bgTaskId == .invalid else { return }
        bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "CookyRecipeParsing") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundTaskIfNeeded()
            }
        }
    }
    
    private func endBackgroundTaskIfNeeded() {
        guard bgTaskId != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTaskId)
        bgTaskId = .invalid
    }
    
    private func executeQueuedItem(_ item: PendingRecipeItem) async {
        let parseStart = Date()
        let kindStr = item.retryPayload?.kind.rawValue ?? "text"
        AnalyticsManager.shared.track(eventName: "parse_start", properties: [
            "kind": kindStr,
            "source_tag": item.sourceTag
        ])
        defer {
            let durationMs = Int(Date().timeIntervalSince(parseStart) * 1000)
            let updated = PendingRecipeQueueManager.shared.pendingItems.first(where: { $0.id == item.id })
            let statusStr = updated?.status.rawValue ?? "failed"
            let success = (updated?.status == .completed)
            let linkDomain = (kindStr == "link") ? AnalyticsManager.extractDomain(from: item.retryPayload?.textInput ?? "") : ""
            AnalyticsManager.shared.track(eventName: "parse_result", properties: [
                "kind": kindStr,
                "source_tag": item.sourceTag,
                "link_domain": linkDomain,
                "status": statusStr,
                "success": success,
                "duration_ms": durationMs,
                "error": updated?.errorReason ?? ""
            ])
            if updated?.status == .nonFood {
                AnalyticsManager.shared.track(eventName: "parse_non_food", properties: [
                    "kind": kindStr,
                    "source_tag": item.sourceTag,
                    "link_domain": linkDomain,
                    "duration_ms": durationMs
                ])
            }
        }

        guard let payload = item.retryPayload else {
            let fallbackText = [item.title, item.subtitle, item.descriptionText]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0 != "非食物内容" && !$0.contains("解析中") }
                .joined(separator: "\n")
            guard !fallbackText.isEmpty else {
                PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .failed, errorReason: "缺少原始素材，请重新导入")
                return
            }
            do {
                try await processTextRecipe(
                    text: fallbackText,
                    coverImage: item.coverImageData.flatMap { UIImage(data: $0) },
                    sourceTag: item.sourceTag,
                    replacingItemId: item.id,
                    retryPayloadOverride: nil
                )
            } catch {
                PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .failed, errorReason: error.localizedDescription)
            }
            return
        }
        
        switch payload.kind {
        case .link:
            if let text = payload.textInput {
                await runLinkExtraction(urlString: text, replacingItemId: item.id, retryPayloadOverride: payload)
            } else {
                PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .failed, errorReason: "链接内容为空")
            }
        case .video:
            if let videoName = payload.videoFileName,
               let videoURL = PendingRetryStorage.videoURL(fileName: videoName) {
                await runVideoExtraction(url: videoURL, sourceTag: payload.sourceTag, replacingItemId: item.id, retryPayloadOverride: payload)
            } else {
                PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .failed, errorReason: "本地视频缓存已清理，请重新导入")
            }
        case .images:
            if let names = payload.imageFileNames {
                let imgs = PendingRetryStorage.loadImages(fileNames: names)
                if !imgs.isEmpty {
                    await runImagesExtraction(
                        images: imgs,
                        sourceTag: payload.sourceTag,
                        extraContextText: payload.extraContextText,
                        replacingItemId: item.id,
                        retryPayloadOverride: payload
                    )
                    return
                }
            }
            PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .failed, errorReason: "本地图片缓存已清理，请重新导入")
        case .text:
            if let text = payload.textInput {
                do {
                    try await processTextRecipe(
                        text: text,
                        coverImage: item.coverImageData.flatMap { UIImage(data: $0) },
                        sourceTag: payload.sourceTag,
                        replacingItemId: item.id,
                        retryPayloadOverride: payload
                    )
                } catch {
                    PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .failed, errorReason: error.localizedDescription)
                }
            } else {
                PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .failed, errorReason: "文本内容为空")
            }
        }
    }
    
    // MARK: - Reprocess Pending Item (待入库「重新识别」入口，走同一串行队列)
    public func reprocessPendingItem(_ item: PendingRecipeItem) async {
        guard !item.isPendingOrActive else {
            showParsingOverlay = true
            return
        }
        PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .queued, errorReason: nil)
        ensureQueueWorkerRunning()
    }
    
    // MARK: - Path 1: 视频处理 (立即入队并串行执行)
    public func processVideo(
        url: URL,
        sourceTag: String = "本地视频",
        replacingItemId: String? = nil,
        retryPayloadOverride: PendingRetryPayload? = nil
    ) async {
        if let replacingItemId {
            await runVideoExtraction(url: url, sourceTag: sourceTag, replacingItemId: replacingItemId, retryPayloadOverride: retryPayloadOverride)
            return
        }
        let payload = retryPayloadOverride ?? PendingRetryStorage.saveVideo(from: url).map {
            PendingRetryPayload(kind: .video, videoFileName: $0, sourceTag: sourceTag)
        }
        let thumbData = await extractFirstVideoFrameData(videoURL: url)
        let placeholder = makeQueuedPendingItem(
            title: "视频菜谱解析中...",
            subtitle: "正在排队等待解析",
            coverImageData: thumbData,
            sourceTag: sourceTag,
            retryPayload: payload
        )
        PendingRecipeQueueManager.shared.enqueue(placeholder)
        withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
            showParsingOverlay = true
        }
        ensureQueueWorkerRunning()
    }
    
    private func runVideoExtraction(
        url: URL,
        sourceTag: String,
        extraContextText: String? = nil,
        cacheMeta: LinkInspectionMeta? = nil,
        replacingItemId: String,
        retryPayloadOverride: PendingRetryPayload?
    ) async {
        let startTs = Date()
        let payload = retryPayloadOverride ?? PendingRetryStorage.saveVideo(from: url).map {
            PendingRetryPayload(kind: .video, videoFileName: $0, sourceTag: sourceTag)
        }
        
        do {
            let rawOutput: RawLLMRecipeOutput
            var usedCache = false
            var ocrTimelineForLog = ""

            // 0. 若有归一化链接 Key，先查 ECS 缓存（命中则跳过全量抽帧 OCR 与大模型）
            if let key = cacheMeta?.urlKey, !key.isEmpty,
               let cached = await LLMRecipeClient.shared.fetchCachedRecipe(urlKey: key) {
                statusMessage = "⚡ 命中云端菜谱缓存，正在秒速截取关键帧..."
                rawOutput = cached
                usedCache = true
            } else {
                statusMessage = "🚀 正在调用本地算力 (AVFoundation & Vision) 对视频进行采样..."
                let sampleStart = Date()
                // 1. 端侧抽帧、打时间戳、5x10 时序大图拼接与逐秒 OCR
                let sampleResult = try await VideoSamplingProcessor.process(videoURL: url)
                MonitorManager.shared.reportPerf(
                    source: "video_sample",
                    target: cacheMeta?.platform ?? "local_video",
                    success: true,
                    durationMs: Int(Date().timeIntervalSince(sampleStart) * 1000)
                )
                ocrTimelineForLog = sampleResult.timelineText

                var combinedTimeline = sampleResult.timelineText
                if let extra = extraContextText?.trimmingCharacters(in: .whitespacesAndNewlines), !extra.isEmpty {
                    combinedTimeline = """
                    # 原帖标题与正文文案（请重点分析其中是否包含配料、用量与制作过程）:
                    \(extra)

                    # 视频逐秒 OCR 字幕与画面时间轴:
                    \(sampleResult.timelineText)
                    """
                }

                statusMessage = "🤖 正在提交时序大图与正文文案至大模型进行结构化抽取..."
                #if DEBUG
                RecipeDebugTraceStore.shared.setSourceTag(replacingItemId, sourceTag: sourceTag)
                #endif
                // 2. 请求大模型
                let llmStart = Date()
                do {
                    rawOutput = try await LLMRecipeClient.shared.requestRecipeExtraction(
                        stitchedImage: sampleResult.contactSheetImage,
                        timelineText: combinedTimeline,
                        debugTaskId: replacingItemId
                    )
                    MonitorManager.shared.reportPerf(
                        source: "llm_request",
                        target: CloudKitConfigManager.shared.activeConfig.llmModelName,
                        success: true,
                        durationMs: Int(Date().timeIntervalSince(llmStart) * 1000)
                    )
                } catch {
                    let llmMs = Int(Date().timeIntervalSince(llmStart) * 1000)
                    MonitorManager.shared.reportPerf(
                        source: "llm_request",
                        target: CloudKitConfigManager.shared.activeConfig.llmModelName,
                        statusCode: 500,
                        success: false,
                        durationMs: llmMs
                    )
                    MonitorManager.shared.reportError(
                        category: "llm_error",
                        platform: cacheMeta?.platform ?? "video",
                        errorCode: "LLM_FAIL",
                        message: error.localizedDescription,
                        detail: "sourceTag=\(sourceTag), urlKey=\(cacheMeta?.urlKey ?? "")",
                        durationMs: llmMs
                    )
                    throw error
                }
            }
            
            statusMessage = "📸 正在根据关键帧规范精准提取步骤配图..."
            // 3. 端侧精准截取关键帧与封面
            let pendingItem = try await buildPendingItem(
                from: rawOutput,
                videoURL: url,
                sourceTag: sourceTag,
                retryPayload: payload,
                existingId: replacingItemId
            )

            // 异步落盘日志、更新缓存，并在首次解析时静默上传压缩封面/步骤图供 NAS 归档
            let elapsedMs = Int(Date().timeIntervalSince(startTs) * 1000)
            LLMRecipeClient.shared.reportRecipeCacheAndLog(
                urlKey: cacheMeta?.urlKey ?? "",
                platform: cacheMeta?.platform ?? "",
                sourceUrl: cacheMeta?.sourceURL ?? "",
                dishName: rawOutput.name ?? "",
                kind: cacheMeta != nil ? "link" : "video",
                cacheHit: usedCache,
                inputContextText: extraContextText ?? "",
                inputOcrText: ocrTimelineForLog,
                output: rawOutput,
                status: "completed",
                durationMs: elapsedMs,
                mediaUrls: cacheMeta?.mediaURLs ?? []
            )
            if !usedCache {
                var archiveImgs: [UIImage] = []
                if let d = pendingItem.coverImageData, let img = UIImage(data: d) { archiveImgs.append(img) }
                for step in pendingItem.steps {
                    if let d = step.stepImageData, let img = UIImage(data: d) { archiveImgs.append(img) }
                }
                LLMRecipeClient.shared.uploadTempArchiveImages(urlKey: cacheMeta?.urlKey ?? "", images: archiveImgs)
            }
            
            // 4. 替换队列中对应条目为完成状态
            enqueueOrReplace(pendingItem, replacingItemId: replacingItemId)
            self.lastCreatedPendingItem = pendingItem
            
            statusMessage = usedCache ? "⚡ 命中缓存，菜谱已秒速入列！" : "✅ 菜谱提取成功！已加入待入库队列"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch let LLMRecipeClient.ClientError.nonFoodCategory(reason) {
            let thumbData = await extractFirstVideoFrameData(videoURL: url)
            let nonFoodItem = makeNonFoodPendingItem(
                reason: reason,
                coverImageData: thumbData,
                sourceTag: sourceTag,
                retryPayload: payload,
                existingId: replacingItemId
            )
            enqueueOrReplace(nonFoodItem, replacingItemId: replacingItemId)
            self.errorMessage = reason
            self.statusMessage = "⚠️ \(reason)"
            RecipeDataManager.shared.showToast("⚠️ 非食物内容：\(reason)")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        } catch {
            print("❌ [RecipeAIWorkflowManager] Video processing failed: \(error)")
            self.errorMessage = error.localizedDescription
            PendingRecipeQueueManager.shared.updateItemStatus(id: replacingItemId, status: .failed, errorReason: error.localizedDescription)
            RecipeDataManager.shared.showToast("❌ \(error.localizedDescription)")
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
    
    // MARK: - Path 2: 图片处理 (立即入队并串行执行)
    public func processImages(
        images: [UIImage],
        sourceTag: String = "相册导入",
        extraContextText: String? = nil,
        replacingItemId: String? = nil,
        retryPayloadOverride: PendingRetryPayload? = nil
    ) async {
        guard !images.isEmpty else { return }
        if let replacingItemId {
            await runImagesExtraction(images: images, sourceTag: sourceTag, extraContextText: extraContextText, replacingItemId: replacingItemId, retryPayloadOverride: retryPayloadOverride)
            return
        }
        let payload = retryPayloadOverride ?? PendingRetryPayload(
            kind: .images,
            imageFileNames: PendingRetryStorage.saveImages(images),
            extraContextText: extraContextText,
            sourceTag: sourceTag
        )
        let thumbData = images.first?.jpegData(compressionQuality: 0.72)
        let placeholder = makeQueuedPendingItem(
            title: "图文菜谱解析中...",
            subtitle: "共 \(images.count) 张图片 · 正在排队解析",
            coverImageData: thumbData,
            sourceTag: sourceTag,
            retryPayload: payload
        )
        PendingRecipeQueueManager.shared.enqueue(placeholder)
        withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
            showParsingOverlay = true
        }
        ensureQueueWorkerRunning()
    }
    
    private func runImagesExtraction(
        images: [UIImage],
        sourceTag: String,
        extraContextText: String?,
        cacheMeta: LinkInspectionMeta? = nil,
        replacingItemId: String,
        retryPayloadOverride: PendingRetryPayload?
    ) async {
        guard !images.isEmpty else { return }
        let startTs = Date()
        
        let payload = retryPayloadOverride ?? PendingRetryPayload(
            kind: .images,
            imageFileNames: PendingRetryStorage.saveImages(images),
            extraContextText: extraContextText,
            sourceTag: sourceTag
        )
        
        do {
            let rawOutput: RawLLMRecipeOutput
            var usedCache = false
            var ocrTextForLog = ""

            // 0. 若有归一化链接 Key，先查 ECS 缓存（命中则跳过拼图 OCR 与大模型）
            if let key = cacheMeta?.urlKey, !key.isEmpty,
               let cached = await LLMRecipeClient.shared.fetchCachedRecipe(urlKey: key) {
                statusMessage = "⚡ 命中云端菜谱缓存，正在秒速整理配图..."
                rawOutput = cached
                usedCache = true
            } else {
                statusMessage = "🖼️ 正在进行端侧图片拼接与文字识别（共 \(images.count) 张）..."
                // 1. 端侧网格拼图与 OCR（后台线程）
                let stitchResult = try await Task.detached(priority: .userInitiated) {
                    try PhotoStitchProcessor.process(images: images)
                }.value
                ocrTextForLog = stitchResult.ocrText

                var timelineWithContext = stitchResult.ocrText
                if let extra = extraContextText?.trimmingCharacters(in: .whitespacesAndNewlines), !extra.isEmpty {
                    timelineWithContext = """
                    # 原帖标题与正文文案（请重点分析其中是否包含配料、用量与制作过程）:
                    \(extra)

                    # 图片 OCR 提取文本:
                    \(stitchResult.ocrText)
                    """
                }

                statusMessage = "🤖 正在分析画面食材与烹饪步骤..."
                #if DEBUG
                RecipeDebugTraceStore.shared.setSourceTag(replacingItemId, sourceTag: sourceTag)
                #endif
                // 2. 大模型结构化提取
                rawOutput = try await LLMRecipeClient.shared.requestRecipeExtraction(
                    stitchedImage: stitchResult.stitchedImage,
                    timelineText: timelineWithContext,
                    debugTaskId: replacingItemId
                )
            }
            
            statusMessage = "✨ 正在规整菜谱与配比..."
            // 3. 构建待入库对象
            let pendingItem = buildPendingItemFromPhotos(
                from: rawOutput,
                images: images,
                sourceTag: sourceTag,
                retryPayload: payload,
                existingId: replacingItemId
            )

            // 异步落盘日志、更新缓存，并在首次解析时静默上传压缩封面/步骤图供 NAS 归档
            let elapsedMs = Int(Date().timeIntervalSince(startTs) * 1000)
            LLMRecipeClient.shared.reportRecipeCacheAndLog(
                urlKey: cacheMeta?.urlKey ?? "",
                platform: cacheMeta?.platform ?? "",
                sourceUrl: cacheMeta?.sourceURL ?? "",
                dishName: rawOutput.name ?? "",
                kind: cacheMeta != nil ? "link" : "images",
                cacheHit: usedCache,
                inputContextText: extraContextText ?? "",
                inputOcrText: ocrTextForLog,
                output: rawOutput,
                status: "completed",
                durationMs: elapsedMs,
                mediaUrls: cacheMeta?.mediaURLs ?? []
            )
            if !usedCache {
                var archiveImgs: [UIImage] = []
                if let d = pendingItem.coverImageData, let img = UIImage(data: d) { archiveImgs.append(img) }
                for step in pendingItem.steps {
                    if let d = step.stepImageData, let img = UIImage(data: d) { archiveImgs.append(img) }
                }
                LLMRecipeClient.shared.uploadTempArchiveImages(urlKey: cacheMeta?.urlKey ?? "", images: archiveImgs)
            }
            
            // 4. 替换队列中对应条目为完成状态
            enqueueOrReplace(pendingItem, replacingItemId: replacingItemId)
            self.lastCreatedPendingItem = pendingItem
            
            statusMessage = "✅ 菜谱提取成功！已加入待入库队列"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch let LLMRecipeClient.ClientError.nonFoodCategory(reason) {
            let thumbData = images.first?.jpegData(compressionQuality: 0.75)
            let nonFoodItem = makeNonFoodPendingItem(
                reason: reason,
                coverImageData: thumbData,
                sourceTag: sourceTag,
                retryPayload: payload,
                existingId: replacingItemId
            )
            enqueueOrReplace(nonFoodItem, replacingItemId: replacingItemId)
            self.errorMessage = reason
            self.statusMessage = "⚠️ \(reason)"
            RecipeDataManager.shared.showToast("⚠️ 非食物内容：\(reason)")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        } catch {
            print("❌ [RecipeAIWorkflowManager] Images processing failed: \(error)")
            self.errorMessage = error.localizedDescription
            PendingRecipeQueueManager.shared.updateItemStatus(id: replacingItemId, status: .failed, errorReason: error.localizedDescription)
            RecipeDataManager.shared.showToast("❌ \(error.localizedDescription)")
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
    
    // MARK: - Path 3: 粘贴链接处理 (立即入队并串行执行)
    public func processLink(
        urlString: String,
        replacingItemId: String? = nil,
        retryPayloadOverride: PendingRetryPayload? = nil
    ) async {
        let trimmedInput = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            self.errorMessage = "请输入有效的分享链接或菜谱文案"
            RecipeDataManager.shared.showToast("❌ \(self.errorMessage!)")
            return
        }
        
        if let replacingItemId {
            await runLinkExtraction(urlString: trimmedInput, replacingItemId: replacingItemId, retryPayloadOverride: retryPayloadOverride)
            return
        }
        
        let isURL = extractFirstURL(from: trimmedInput) != nil
        let payload = retryPayloadOverride ?? PendingRetryPayload(
            kind: isURL ? .link : .text,
            textInput: trimmedInput,
            sourceTag: isURL ? "链接解析" : "文本导入"
        )
        let placeholder = makeQueuedPendingItem(
            title: isURL ? "链接菜谱解析中..." : "文本菜谱解析中...",
            subtitle: trimmedInput,
            coverImageData: nil,
            sourceTag: payload.sourceTag,
            retryPayload: payload
        )
        PendingRecipeQueueManager.shared.enqueue(placeholder)
        withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
            showParsingOverlay = true
        }
        ensureQueueWorkerRunning()
    }
    
    private func runLinkExtraction(
        urlString: String,
        replacingItemId: String,
        retryPayloadOverride: PendingRetryPayload?
    ) async {
        statusMessage = "🔗 正在解析分享链接..."
        let trimmedInput = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let linkPayload = retryPayloadOverride ?? PendingRetryPayload(
            kind: .link,
            textInput: trimmedInput,
            sourceTag: "链接解析"
        )
        
        if let rawURL = extractFirstURL(from: trimmedInput) {
            let targetURL = upgradeToHTTPSIfNeeded(rawURL)
            let linkStart = Date()
            let initialPlatform = LinkParsingEngine.canonicalCacheKey(for: targetURL).platform
            do {
                let result = try await LinkParsingEngine.shared.fetchAndInspectLink(targetURL)
                let linkMs = Int(Date().timeIntervalSince(linkStart) * 1000)
                switch result {
                case .video(let localURL, let contextText, let meta):
                    MonitorManager.shared.reportPerf(source: "link_fetch", target: meta.platform.isEmpty ? initialPlatform : meta.platform, success: true, durationMs: linkMs)
                    let combinedContext = [stripURLs(from: trimmedInput), contextText]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .joined(separator: "\n")
                    await runVideoExtraction(url: localURL, sourceTag: "链接解析", extraContextText: combinedContext, cacheMeta: meta, replacingItemId: replacingItemId, retryPayloadOverride: linkPayload)
                    return
                case .images(let images, let contextText, let meta):
                    MonitorManager.shared.reportPerf(source: "link_fetch", target: meta.platform.isEmpty ? initialPlatform : meta.platform, success: true, durationMs: linkMs)
                    let combinedContext = [stripURLs(from: trimmedInput), contextText]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .joined(separator: "\n")
                    await runImagesExtraction(images: images, sourceTag: "链接解析", extraContextText: combinedContext, cacheMeta: meta, replacingItemId: replacingItemId, retryPayloadOverride: linkPayload)
                    return
                case .webContent(let extractedText, let coverImage, let meta):
                    MonitorManager.shared.reportPerf(source: "link_fetch", target: meta.platform.isEmpty ? initialPlatform : meta.platform, success: true, durationMs: linkMs)
                    let combinedText = [trimmedInput, extractedText]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .joined(separator: "\n")
                    try await processTextRecipe(text: combinedText, coverImage: coverImage, sourceTag: "链接解析", replacingItemId: replacingItemId, retryPayloadOverride: linkPayload)
                    return
                }
            } catch {
                let linkMs = Int(Date().timeIntervalSince(linkStart) * 1000)
                let errDesc = error.localizedDescription
                let errCode = errDesc.contains("反爬") || errDesc.contains("登录") ? "anti_bot" : (errDesc.contains("超时") ? "timeout" : "fetch_failed")
                MonitorManager.shared.reportPerf(source: "link_fetch", target: initialPlatform, statusCode: 502, success: false, durationMs: linkMs)
                MonitorManager.shared.reportError(
                    category: "link_fetch",
                    platform: initialPlatform,
                    errorCode: errCode,
                    message: errDesc,
                    detail: "url=\(targetURL.host ?? "")",
                    durationMs: linkMs
                )
                print("⚠️ [RecipeAIWorkflowManager] Link fetch error: \(error)")
                let nonURLText = stripURLs(from: trimmedInput)
                if nonURLText.count >= 4 {
                    do {
                        try await processTextRecipe(text: trimmedInput, coverImage: nil, sourceTag: "链接解析", replacingItemId: replacingItemId, retryPayloadOverride: linkPayload)
                        return
                    } catch let llmErr {
                        self.errorMessage = llmErr.localizedDescription
                        PendingRecipeQueueManager.shared.updateItemStatus(id: replacingItemId, status: .failed, errorReason: llmErr.localizedDescription)
                        RecipeDataManager.shared.showToast("❌ \(llmErr.localizedDescription)")
                        UINotificationFeedbackGenerator().notificationOccurred(.error)
                        return
                    }
                }
                self.errorMessage = "链接解析失败：\(error.localizedDescription)"
                PendingRecipeQueueManager.shared.updateItemStatus(id: replacingItemId, status: .failed, errorReason: self.errorMessage)
                RecipeDataManager.shared.showToast("❌ \(self.errorMessage!)")
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return
            }
        } else {
            let textPayload = retryPayloadOverride ?? PendingRetryPayload(kind: .text, textInput: trimmedInput, sourceTag: "文本导入")
            do {
                try await processTextRecipe(text: trimmedInput, coverImage: nil, sourceTag: "文本导入", replacingItemId: replacingItemId, retryPayloadOverride: textPayload)
            } catch {
                self.errorMessage = error.localizedDescription
                PendingRecipeQueueManager.shared.updateItemStatus(id: replacingItemId, status: .failed, errorReason: error.localizedDescription)
                RecipeDataManager.shared.showToast("❌ \(error.localizedDescription)")
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }
    
    private func processTextRecipe(
        text: String,
        coverImage: UIImage?,
        sourceTag: String,
        replacingItemId: String? = nil,
        retryPayloadOverride: PendingRetryPayload? = nil
    ) async throws {
        statusMessage = "🤖 正在通过豆包大模型整理菜谱步骤与配料..."
        let payload = retryPayloadOverride ?? PendingRetryPayload(kind: .text, textInput: text, sourceTag: sourceTag)
        do {
            #if DEBUG
            if let tid = replacingItemId {
                RecipeDebugTraceStore.shared.setSourceTag(tid, sourceTag: sourceTag)
            }
            #endif
            let raw = try await LLMRecipeClient.shared.requestRecipeExtractionFromText(text: text, debugTaskId: replacingItemId)
            let imgs = coverImage.map { [$0] } ?? []
            let pendingItem = buildPendingItemFromPhotos(
                from: raw,
                images: imgs,
                sourceTag: sourceTag,
                retryPayload: payload,
                existingId: replacingItemId
            )
            enqueueOrReplace(pendingItem, replacingItemId: replacingItemId)
            self.lastCreatedPendingItem = pendingItem
            self.statusMessage = "✅ 菜谱提取成功！已加入待入库队列"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch let LLMRecipeClient.ClientError.nonFoodCategory(reason) {
            let thumbData = coverImage?.jpegData(compressionQuality: 0.75)
            let nonFoodItem = makeNonFoodPendingItem(
                reason: reason,
                coverImageData: thumbData,
                sourceTag: sourceTag,
                retryPayload: payload,
                existingId: replacingItemId
            )
            enqueueOrReplace(nonFoodItem, replacingItemId: replacingItemId)
            self.errorMessage = reason
            self.statusMessage = "⚠️ \(reason)"
            RecipeDataManager.shared.showToast("⚠️ 非食物内容：\(reason)")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
    
    private func makeQueuedPendingItem(
        title: String,
        subtitle: String,
        coverImageData: Data?,
        sourceTag: String,
        retryPayload: PendingRetryPayload?
    ) -> PendingRecipeItem {
        PendingRecipeItem(
            title: title,
            englishTitle: "Parsing Recipe...",
            subtitle: subtitle,
            descriptionText: subtitle,
            cookingTime: "--",
            calories: "--",
            difficulty: "AI 解析",
            ingredientCount: 0,
            coverImageData: coverImageData,
            mainIngredients: [],
            auxiliaryIngredients: [],
            seasonings: [],
            steps: [],
            chefNotes: [],
            sourceTag: sourceTag,
            retryPayload: retryPayload,
            status: .queued
        )
    }
    
    private func enqueueOrReplace(_ item: PendingRecipeItem, replacingItemId: String?) {
        if let targetId = replacingItemId {
            PendingRecipeQueueManager.shared.replaceItem(id: targetId, with: item)
        } else {
            PendingRecipeQueueManager.shared.enqueue(item)
        }
    }
    
    private func makeNonFoodPendingItem(
        reason: String,
        coverImageData: Data?,
        sourceTag: String,
        retryPayload: PendingRetryPayload?,
        existingId: String?
    ) -> PendingRecipeItem {
        PendingRecipeItem(
            id: existingId ?? UUID().uuidString,
            title: "非食物内容",
            englishTitle: "Non-Food Content",
            subtitle: reason,
            descriptionText: reason,
            cookingTime: "--",
            calories: "--",
            difficulty: "--",
            ingredientCount: 0,
            coverImageData: coverImageData,
            mainIngredients: [],
            auxiliaryIngredients: [],
            seasonings: [],
            steps: [],
            chefNotes: [],
            sourceTag: sourceTag,
            isNotFood: true,
            errorReason: reason,
            retryPayload: retryPayload
        )
    }
    
    private func extractFirstVideoFrameData(videoURL: URL) async -> Data? {
        await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 640)
            guard let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
            return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.72)
        }.value
    }
    
    // MARK: - Private Helpers
    private func buildPendingItem(
        from raw: RawLLMRecipeOutput,
        videoURL: URL,
        sourceTag: String,
        retryPayload: PendingRetryPayload? = nil,
        existingId: String? = nil
    ) async throws -> PendingRecipeItem {
        let coverSpec = raw.cover_frame?.spec
        let rawSteps = Array((raw.steps ?? []).prefix(15))
        let stepSpecs = rawSteps.map { $0.frame_spec }
        
        // 在后台线程执行视频帧解码与 ROI 裁剪，并限制 maximumSize 防止 4K 视频爆内存
        let (coverData, stepImageDatas): (Data?, [Data?]) = await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)
            generator.maximumSize = CGSize(width: 1280, height: 1280)
            
            func extractVideoFrame(spec: String?, fallbackSec: Double?) -> Data? {
                return autoreleasepool {
                    var targetSec: Double? = fallbackSec
                    var roiCoords: [Double]? = nil
                    
                    if let spec = spec?.trimmingCharacters(in: .whitespacesAndNewlines), !spec.isEmpty {
                        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
                        let timeAndROI = (parts.count >= 2 ? parts[1] : parts[0]).split(separator: "@", maxSplits: 1).map(String.init)
                        if let parsedSec = Double(timeAndROI[0].trimmingCharacters(in: .whitespaces)) {
                            targetSec = parsedSec
                        }
                        if timeAndROI.count == 2 {
                            let coords = timeAndROI[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                            if coords.count == 4 {
                                roiCoords = coords
                            }
                        }
                    }
                    
                    guard let sec = targetSec, sec >= 0 else { return nil }
                    let time = CMTime(seconds: sec, preferredTimescale: 600)
                    guard var cgImg = try? generator.copyCGImage(at: time, actualTime: nil) else {
                        return nil
                    }
                    
                    if let coords = roiCoords {
                        let w = CGFloat(cgImg.width)
                        let h = CGFloat(cgImg.height)
                        let pixelRect = CGRect(
                            x: max(0, min(w - 1, coords[0] * w)),
                            y: max(0, min(h - 1, coords[1] * h)),
                            width: max(1, min(w, coords[2] * w)),
                            height: max(1, min(h, coords[3] * h))
                        ).integral
                        if let cropped = cgImg.cropping(to: pixelRect) {
                            cgImg = cropped
                        }
                    }
                    return UIImage(cgImage: cgImg).jpegData(compressionQuality: 0.85)
                }
            }
            
            let cover = extractVideoFrame(spec: coverSpec, fallbackSec: 0.6)
            let steps = stepSpecs.map { extractVideoFrame(spec: $0, fallbackSec: nil) }
            return (cover, steps)
        }.value
        
        // 2. 映射主辅料
        let mainList = (raw.ingredients?.main ?? []).map { item in
            PendingRecipeItem.RecipeIngredientItem(
                name: item.name,
                english: item.english ?? "Main Cut",
                amount: item.amount ?? "200g",
                isEstimated: item.is_estimated ?? false
            )
        }
        
        let auxList = (raw.ingredients?.auxiliary ?? []).map { item in
            PendingRecipeItem.RecipeIngredientItem(
                name: item.name,
                english: item.english ?? "Side",
                amount: item.amount ?? "适量",
                isEstimated: item.is_estimated ?? false
            )
        }
        
        // 3. 映射调料
        let seasoningsList = (raw.ingredients?.seasonings ?? []).map { item in
            PendingRecipeItem.RecipeSeasoningItem(
                name: item.name,
                english: item.english ?? "Seasoning",
                amount: item.amount ?? "1勺",
                ratio: item.ratio ?? 0.45
            )
        }
        
        // 4. 组装步骤
        var stepItems: [PendingRecipeItem.RecipeStepItem] = []
        for (idx, st) in rawSteps.enumerated() {
            let stepImgData = idx < stepImageDatas.count ? stepImageDatas[idx] : nil
            stepItems.append(PendingRecipeItem.RecipeStepItem(
                number: st.number ?? String(format: "%02d", idx + 1),
                stage: st.stage,
                title: st.title ?? "步骤 \(idx + 1)",
                durationBadge: st.duration_badge ?? "▸ 制作工序",
                text: st.text ?? "",
                stepImageData: stepImgData
            ))
        }
        if stepItems.isEmpty {
            stepItems = fallbackSteps(for: raw.name ?? "这道菜", mainIngredients: mainList)
        }
        
        let hasAnyFrameSpec = rawSteps.contains { !($0.frame_spec ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let resolvedIsAIGenerated = raw.is_ai_generated ?? (!hasAnyFrameSpec && (mainList.isEmpty || mainList.allSatisfy { $0.isEstimated }))
        let ingredientCount = mainList.count + auxList.count
        
        return PendingRecipeItem(
            id: existingId ?? UUID().uuidString,
            title: raw.name ?? "精选美味",
            englishTitle: raw.englishName ?? "Gourmet Dish",
            subtitle: raw.subtitle ?? "原汁原味 · 经典可口",
            descriptionText: raw.description ?? "精挑细选的食材搭配，制作流程科学考究。",
            cookingTime: raw.metrics?.time ?? "20m",
            calories: raw.metrics?.calories ?? "630",
            difficulty: raw.metrics?.difficulty ?? "Medium",
            ingredientCount: ingredientCount,
            coverImageData: coverData,
            mainIngredients: mainList,
            auxiliaryIngredients: auxList,
            seasonings: seasoningsList,
            steps: stepItems,
            chefNotes: raw.chefs_notes ?? ["注意火候控制，出锅前翻炒均匀更入味。"],
            sourceTag: sourceTag,
            retryPayload: retryPayload,
            isAIGenerated: resolvedIsAIGenerated
        )
    }
    
    private func buildPendingItemFromPhotos(
        from raw: RawLLMRecipeOutput,
        images: [UIImage],
        sourceTag: String,
        retryPayload: PendingRetryPayload? = nil,
        existingId: String? = nil
    ) -> PendingRecipeItem {
        let coverData = extractPhotoData(spec: raw.cover_frame?.spec, images: images, fallbackIndex: 0)
        
        let mainList = (raw.ingredients?.main ?? []).map { item in
            PendingRecipeItem.RecipeIngredientItem(
                name: item.name,
                english: item.english ?? "Main Cut",
                amount: item.amount ?? "200g",
                isEstimated: item.is_estimated ?? true
            )
        }
        
        let auxList = (raw.ingredients?.auxiliary ?? []).map { item in
            PendingRecipeItem.RecipeIngredientItem(
                name: item.name,
                english: item.english ?? "Side",
                amount: item.amount ?? "适量",
                isEstimated: item.is_estimated ?? true
            )
        }
        
        let seasoningsList = (raw.ingredients?.seasonings ?? []).map { item in
            PendingRecipeItem.RecipeSeasoningItem(
                name: item.name,
                english: item.english ?? "Seasoning",
                amount: item.amount ?? "1勺",
                ratio: item.ratio ?? 0.45
            )
        }
        
        var stepItems: [PendingRecipeItem.RecipeStepItem] = []
        let rawSteps = Array((raw.steps ?? []).prefix(15))
        for (idx, st) in rawSteps.enumerated() {
            let fallbackIdx: Int? = (images.count > 1 && idx + 1 < images.count) ? (idx + 1) : nil
            let stepData = extractPhotoData(spec: st.frame_spec, images: images, fallbackIndex: fallbackIdx)
            stepItems.append(PendingRecipeItem.RecipeStepItem(
                number: st.number ?? String(format: "%02d", idx + 1),
                stage: st.stage,
                title: st.title ?? "步骤 \(idx + 1)",
                durationBadge: st.duration_badge ?? "▸ 制作工序",
                text: st.text ?? "",
                stepImageData: stepData
            ))
        }
        if stepItems.isEmpty {
            stepItems = fallbackSteps(for: raw.name ?? "这道菜", mainIngredients: mainList)
        }
        
        let hasAnyFrameSpec = rawSteps.contains { !($0.frame_spec ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let resolvedIsAIGenerated = raw.is_ai_generated ?? (!hasAnyFrameSpec && (mainList.isEmpty || mainList.allSatisfy { $0.isEstimated }))
        let ingredientCount = mainList.count + auxList.count
        
        return PendingRecipeItem(
            id: existingId ?? UUID().uuidString,
            title: raw.name ?? "精选菜谱",
            englishTitle: raw.englishName ?? "Gourmet Dish",
            subtitle: raw.subtitle ?? "色香味俱佳",
            descriptionText: raw.description ?? "精细食材搭配，地道风味传承。",
            cookingTime: raw.metrics?.time ?? "20m",
            calories: raw.metrics?.calories ?? "630",
            difficulty: raw.metrics?.difficulty ?? "Medium",
            ingredientCount: ingredientCount,
            coverImageData: coverData,
            mainIngredients: mainList,
            auxiliaryIngredients: auxList,
            seasonings: seasoningsList,
            steps: stepItems,
            chefNotes: raw.chefs_notes ?? ["掌握好调料下锅顺序，口感更佳。"],
            sourceTag: sourceTag,
            retryPayload: retryPayload,
            isAIGenerated: resolvedIsAIGenerated
        )
    }
    
    private func fallbackSteps(for dishName: String, mainIngredients: [PendingRecipeItem.RecipeIngredientItem]) -> [PendingRecipeItem.RecipeStepItem] {
        let firstMain = mainIngredients.first?.name ?? "主料"
        return [
            PendingRecipeItem.RecipeStepItem(
                number: "01",
                title: "准备与处理食材",
                durationBadge: "▸ 备菜约 5 分钟",
                text: "将\(firstMain)与所需配菜清洗改刀备好，调料按比例提前分装备用。",
                stepImageData: nil
            ),
            PendingRecipeItem.RecipeStepItem(
                number: "02",
                title: "下锅烹制入味",
                durationBadge: "▸ 烹饪约 10 分钟",
                text: "热锅下油，依次放入食材与调味料翻炒或焖煮至熟透入味。",
                stepImageData: nil
            ),
            PendingRecipeItem.RecipeStepItem(
                number: "03",
                title: "收汁装盘出锅",
                durationBadge: "▸ 装盘完成",
                text: "大火收浓汤汁后盛出装盘，即可享用这道「\(dishName)」。",
                stepImageData: nil
            )
        ]
    }
    
    private func extractPhotoData(spec: String?, images: [UIImage], fallbackIndex: Int?) -> Data? {
        guard !images.isEmpty else { return nil }
        var chosenImage: UIImage? = nil
        var roiRect: CGRect? = nil
        
        if let spec = spec?.trimmingCharacters(in: .whitespacesAndNewlines), !spec.isEmpty {
            let mainAndROI = spec.split(separator: "@", maxSplits: 1).map(String.init)
            let specCore = mainAndROI[0]
            if let range = specCore.range(of: #"img_(\d+)"#, options: .regularExpression) {
                let digits = specCore[range].replacingOccurrences(of: "img_", with: "")
                if let oneBased = Int(digits), oneBased >= 1, oneBased <= images.count {
                    chosenImage = images[oneBased - 1]
                }
            }
            if mainAndROI.count == 2 {
                let parts = mainAndROI[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if parts.count == 4 {
                    let x = max(0, min(1, parts[0]))
                    let y = max(0, min(1, parts[1]))
                    let w = max(0.05, min(1 - x, parts[2]))
                    let h = max(0.05, min(1 - y, parts[3]))
                    roiRect = CGRect(x: x, y: y, width: w, height: h)
                }
            }
        }
        
        if chosenImage == nil, let fb = fallbackIndex, fb >= 0, fb < images.count {
            chosenImage = images[fb]
        }
        guard let target = chosenImage else { return nil }
        
        if let roi = roiRect, let cg = target.cgImage {
            let pxRect = CGRect(
                x: roi.origin.x * CGFloat(cg.width),
                y: roi.origin.y * CGFloat(cg.height),
                width: roi.size.width * CGFloat(cg.width),
                height: roi.size.height * CGFloat(cg.height)
            ).integral
            if let cropped = cg.cropping(to: pxRect) {
                return UIImage(cgImage: cropped, scale: target.scale, orientation: target.imageOrientation).jpegData(compressionQuality: 0.85)
            }
        }
        return target.jpegData(compressionQuality: 0.85)
    }
    
    private func extractFirstURL(from text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector?.matches(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count))
        return matches?.first?.url
    }
    
    private func upgradeToHTTPSIfNeeded(_ url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.scheme?.lowercased() == "http" else {
            return url
        }
        comps.scheme = "https"
        return comps.url ?? url
    }
    
    private func stripURLs(from text: String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let nsRange = NSRange(location: 0, length: text.utf16.count)
        let stripped = detector.stringByReplacingMatches(in: text, options: [], range: nsRange, withTemplate: "")
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
}
