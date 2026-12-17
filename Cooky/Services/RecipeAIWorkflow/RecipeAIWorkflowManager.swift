import Foundation
import UIKit
import AVFoundation
import SwiftUI

/// 菜谱 AI 工作流调度主引擎（单例，负责三路径输入统一调度、端侧算力采样、模型交互与结果入队）
@MainActor
public final class RecipeAIWorkflowManager: ObservableObject {
    public static let shared = RecipeAIWorkflowManager()
    
    public struct LinkErrorAlert: Identifiable, Equatable {
        public let id = UUID()
        public let title: String
        public let message: String
    }

    @Published public var isProcessing: Bool = false
    @Published public var showParsingOverlay: Bool = false
    @Published public var activeTaskId: String? = nil
    @Published public var statusMessage: String = ""
    @Published public var errorMessage: String? = nil
    @Published public var linkErrorAlert: LinkErrorAlert? = nil
    @Published public var lastCreatedPendingItem: PendingRecipeItem? = nil
    @Published public var retryingItemIds: Set<String> = []

    public func presentLinkErrorAlert(title: String, message: String) {
        self.errorMessage = message
        self.linkErrorAlert = LinkErrorAlert(title: title, message: message)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
    
    /// 用户主动触发「重新识别」的任务 ID 集合：本次执行跳过云端 URL 缓存，强制重新调用 AI 解析并覆盖缓存
    private var bypassCacheTaskIds: Set<String> = []
    private var refundedQuotaTaskIds: Set<String> = []
    private var previousStatusBeforeReprocess: [String: (status: PendingTaskStatus, errorReason: String?)] = [:]
    private var queueWorkerTask: Task<Void, Never>? = nil
    private var currentItemTask: Task<Void, Never>? = nil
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
            
            var processedCount = 0
            while let nextItem = PendingRecipeQueueManager.shared.nextQueuedItem() {
                // 队列连续任务自动间隔 1.2~2.0 秒再开始，避免短时间密集抓取小红书与请求大模型触发限流
                if processedCount > 0 {
                    let gapSeconds = Double.random(in: 1.2...2.0)
                    try? await Task.sleep(nanoseconds: UInt64(gapSeconds * 1_000_000_000))
                    if PendingRecipeQueueManager.shared.isCancelled(id: nextItem.id) {
                        continue
                    }
                }
                processedCount += 1

                self.beginBackgroundTaskIfNeeded()
                self.isProcessing = true
                if !self.showParsingOverlay {
                    self.showParsingOverlay = true
                }
                self.activeTaskId = nextItem.id
                self.errorMessage = nil
                self.retryingItemIds.insert(nextItem.id)
                PendingRecipeQueueManager.shared.updateItemStatus(id: nextItem.id, status: .processing)
                
                let itemTask = Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    await self.executeQueuedItem(nextItem)
                }
                self.currentItemTask = itemTask
                await itemTask.value
                self.currentItemTask = nil
                
                self.retryingItemIds.remove(nextItem.id)
                self.endBackgroundTaskIfNeeded()
            }
        }
    }
    
    /// 仅取消待入库队列中尚未开始解析的排队任务（正在解析中的任务不允许取消），取消后复原卡片而不是删掉
    public func cancelPendingItem(id: String) {
        guard let target = PendingRecipeQueueManager.shared.pendingItems.first(where: { $0.id == id }),
              target.status == .queued else {
            return
        }
        retryingItemIds.remove(id)
        if let prev = previousStatusBeforeReprocess.removeValue(forKey: id) {
            bypassCacheTaskIds.remove(id)
            PendingRecipeQueueManager.shared.updateItemStatus(
                id: id,
                status: prev.status,
                errorReason: prev.errorReason
            )
            RecipeDataManager.shared.showToast("已取消排队并恢复原菜谱")
        } else {
            let shouldRefundQuota = !bypassCacheTaskIds.contains(id) && !refundedQuotaTaskIds.contains(id)
            bypassCacheTaskIds.remove(id)
            if shouldRefundQuota {
                CookyCloudSyncManager.shared.refundParseQuotaIfNeeded()
                refundedQuotaTaskIds.insert(id)
            }
            PendingRecipeQueueManager.shared.updateItemStatus(
                id: id,
                status: .failed,
                errorReason: "已取消排队，本次未扣除解析次数，可点击「重新识别」继续"
            )
            RecipeDataManager.shared.showToast("已取消排队，未扣除解析次数")
        }
        if !PendingRecipeQueueManager.shared.hasActiveTasks {
            isProcessing = false
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                showParsingOverlay = false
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
            self.bypassCacheTaskIds.remove(item.id)
            self.previousStatusBeforeReprocess.removeValue(forKey: item.id)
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
                    handleExtractionFailure(error, taskId: item.id)
                }
            } else {
                PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .failed, errorReason: "文本内容为空")
            }
        }
    }
    
    private func isTimeoutError(_ error: Error) -> Bool {
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return true
        }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorTimedOut {
            return true
        }
        let desc = error.localizedDescription.lowercased()
        return desc.contains("超时")
            || desc.contains("timed out")
            || desc.contains("timeout")
            || desc.contains("http 504")
            || desc.contains("http 408")
    }
    
    private func handleExtractionFailure(_ error: Error, taskId: String) {
        if PendingRecipeQueueManager.shared.isCancelled(id: taskId) {
            return
        }
        // 任何解析失败均自动退回本次额度，并统一展示简洁友好文案（不暴露底层网络/模型报错细节）
        if !refundedQuotaTaskIds.contains(taskId) {
            CookyCloudSyncManager.shared.refundParseQuotaIfNeeded()
            refundedQuotaTaskIds.insert(taskId)
        }
        print("⚠️ [Workflow] Extraction failed (taskId=\(taskId)): \(error.localizedDescription)")
        let msg = "解析失败，本次不扣次数，请重新解析"
        self.errorMessage = msg
        PendingRecipeQueueManager.shared.updateItemStatus(id: taskId, status: .failed, errorReason: msg)
        RecipeDataManager.shared.showToast("❌ \(msg)")
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
    
    // MARK: - Reprocess Pending Item (待入库「重新识别」入口，走同一串行队列，强制跳过 URL 缓存)
    public func reprocessPendingItem(_ item: PendingRecipeItem) async {
        guard !item.isPendingOrActive else {
            showParsingOverlay = true
            return
        }
        if refundedQuotaTaskIds.contains(item.id) {
            switch CookyCloudSyncManager.shared.tryConsumeParseQuota() {
            case .allowed:
                refundedQuotaTaskIds.remove(item.id)
            case .guestLoginRequired:
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    NotificationCenter.default.post(name: CookyCloudSyncManager.requestSignInNotification, object: nil)
                }
                return
            case .freeQuotaExhausted:
                RecipeDataManager.shared.showToast(CookyCloudSyncManager.shared.quotaExhaustedMessage)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    NotificationCenter.default.post(name: CookyCloudSyncManager.requestVIPNotification, object: nil)
                }
                return
            }
        }
        previousStatusBeforeReprocess[item.id] = (item.status, item.errorReason)
        bypassCacheTaskIds.insert(item.id)
        PendingRecipeQueueManager.shared.updateItemStatus(id: item.id, status: .queued, errorReason: nil)
        PendingRecipeQueueManager.shared.moveToTop(id: item.id)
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
        // 前置硬拦截：视频时长超过 5 分钟直接提示并终止，不扣次数、不走大模型
        if let durationSec = await Self.loadVideoDurationSeconds(url: url), durationSec > 300.0 {
            presentLinkErrorAlert(
                title: "视频时长超限",
                message: "视频时长超过 5 分钟，暂无法处理。"
            )
            return
        }
        switch CookyCloudSyncManager.shared.tryConsumeParseQuota() {
        case .allowed:
            break
        case .guestLoginRequired:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                NotificationCenter.default.post(name: CookyCloudSyncManager.requestSignInNotification, object: nil)
            }
            return
        case .freeQuotaExhausted:
            RecipeDataManager.shared.showToast(CookyCloudSyncManager.shared.quotaExhaustedMessage)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                NotificationCenter.default.post(name: CookyCloudSyncManager.requestVIPNotification, object: nil)
            }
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
        // 前置硬拦截：小红书/抖音/本地视频时长超过 5 分钟直接退回次数并终止，绝不走大模型
        if let durationSec = await Self.loadVideoDurationSeconds(url: url), durationSec > 300.0 {
            if !refundedQuotaTaskIds.contains(replacingItemId) {
                CookyCloudSyncManager.shared.refundParseQuotaIfNeeded()
                refundedQuotaTaskIds.insert(replacingItemId)
            }
            PendingRecipeQueueManager.shared.remove(byId: replacingItemId)
            presentLinkErrorAlert(
                title: "视频时长超限",
                message: "视频时长超过 5 分钟，暂无法处理。"
            )
            return
        }
        let payload = retryPayloadOverride ?? PendingRetryStorage.saveVideo(from: url).map {
            PendingRetryPayload(kind: .video, videoFileName: $0, sourceTag: sourceTag)
        }
        
        do {
            let rawOutput: RawLLMRecipeOutput
            var usedCache = false
            var ocrTimelineForLog = ""

            let bypassCache = bypassCacheTaskIds.contains(replacingItemId)
            // 0. 若有归一化链接 Key 且非用户手动「重新识别」，先查 ECS 缓存（命中则跳过全量抽帧 OCR 与大模型）
            if !bypassCache,
               let key = cacheMeta?.urlKey, !key.isEmpty,
               let cached = await LLMRecipeClient.shared.fetchCachedRecipe(urlKey: key) {
                statusMessage = "正在解析菜谱..."
                rawOutput = cached
                usedCache = true
                // 命中全局云端缓存时，保留自然流畅的解析动效时长（约 4.5~6.5 秒），避免瞬间闪现完成
                let minDwell = Double.random(in: 4.5...6.5)
                let elapsed = Date().timeIntervalSince(startTs)
                if elapsed < minDwell {
                    try? await Task.sleep(nanoseconds: UInt64((minDwell - elapsed) * 1_000_000_000))
                }
            } else {
                if bypassCache {
                    print("🔄 [Workflow] 视频重新识别：跳过云端 URL 缓存，强制重新解析 (\(cacheMeta?.urlKey ?? replacingItemId))")
                }
                statusMessage = bypassCache
                    ? "🔄 正在跳过旧缓存，重新对视频进行采样与 AI 解析..."
                    : "🚀 正在调用本地算力 (AVFoundation & Vision) 对视频进行采样..."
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
            let resolvedInputType = (cacheMeta != nil || sourceTag.contains("链接")) ? "link" : "video"
            LLMRecipeClient.shared.reportRecipeCacheAndLog(
                taskId: pendingItem.id,
                urlKey: cacheMeta?.urlKey ?? "",
                platform: cacheMeta?.platform ?? "",
                sourceUrl: cacheMeta?.sourceURL ?? "",
                dishName: rawOutput.name ?? "",
                kind: cacheMeta != nil ? "link" : "video",
                inputType: resolvedInputType,
                input: resolvedInputType == "link" ? (cacheMeta?.sourceURL ?? "") : "",
                cacheHit: usedCache,
                inputContextText: extraContextText ?? "",
                inputOcrText: ocrTimelineForLog,
                output: rawOutput,
                status: "uncommitted",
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
            let nonFoodInputType = (cacheMeta != nil || sourceTag.contains("链接")) ? "link" : "video"
            LLMRecipeClient.shared.reportRecipeCacheAndLog(
                taskId: nonFoodItem.id,
                urlKey: cacheMeta?.urlKey ?? "",
                platform: cacheMeta?.platform ?? "",
                sourceUrl: cacheMeta?.sourceURL ?? "",
                dishName: "非食物",
                kind: cacheMeta != nil ? "link" : "video",
                inputType: nonFoodInputType,
                input: nonFoodInputType == "link" ? (cacheMeta?.sourceURL ?? "") : "",
                status: "non_recipe",
                errorMessage: reason,
                durationMs: Int(Date().timeIntervalSince(startTs) * 1000)
            )
            self.errorMessage = reason
            self.statusMessage = "⚠️ \(reason)"
            RecipeDataManager.shared.showToast("⚠️ 非食物内容：\(reason)")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        } catch {
            print("❌ [RecipeAIWorkflowManager] Video processing failed: \(error)")
            handleExtractionFailure(error, taskId: replacingItemId)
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
        if images.count > 20 {
            presentLinkErrorAlert(
                title: "图片数量超限",
                message: "图片数量超过 20 张，暂无法处理。"
            )
            return
        }
        if let replacingItemId {
            await runImagesExtraction(images: images, sourceTag: sourceTag, extraContextText: extraContextText, replacingItemId: replacingItemId, retryPayloadOverride: retryPayloadOverride)
            return
        }
        switch CookyCloudSyncManager.shared.tryConsumeParseQuota() {
        case .allowed:
            break
        case .guestLoginRequired:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                NotificationCenter.default.post(name: CookyCloudSyncManager.requestSignInNotification, object: nil)
            }
            return
        case .freeQuotaExhausted:
            RecipeDataManager.shared.showToast(CookyCloudSyncManager.shared.quotaExhaustedMessage)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                NotificationCenter.default.post(name: CookyCloudSyncManager.requestVIPNotification, object: nil)
            }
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
        if images.count > 20 {
            if !refundedQuotaTaskIds.contains(replacingItemId) {
                CookyCloudSyncManager.shared.refundParseQuotaIfNeeded()
                refundedQuotaTaskIds.insert(replacingItemId)
            }
            PendingRecipeQueueManager.shared.remove(byId: replacingItemId)
            presentLinkErrorAlert(
                title: "图片数量超限",
                message: "图片数量超过 20 张，暂无法处理。"
            )
            return
        }
        let startTs = Date()
        
        let payload = retryPayloadOverride ?? PendingRetryPayload(
            kind: .images,
            imageFileNames: PendingRetryStorage.saveImages(images),
            extraContextText: extraContextText,
            sourceTag: sourceTag
        )
        
        do {
            var rawOutput: RawLLMRecipeOutput
            var usedCache = false
            var ocrTextForLog = ""
            var excludedSourceIndices: Set<Int> = []

            let bypassCache = bypassCacheTaskIds.contains(replacingItemId)
            // 0. 若有归一化链接 Key 且非用户手动「重新识别」，先查 ECS 缓存（命中则跳过拼图 OCR 与大模型）
            if !bypassCache,
               let key = cacheMeta?.urlKey, !key.isEmpty,
               let cached = await LLMRecipeClient.shared.fetchCachedRecipe(urlKey: key) {
                statusMessage = "正在解析菜谱..."
                rawOutput = cached
                usedCache = true
                // 命中全局云端缓存时，保留自然流畅的解析动效时长（约 4.5~6.5 秒），避免瞬间闪现完成
                let minDwell = Double.random(in: 4.5...6.5)
                let elapsed = Date().timeIntervalSince(startTs)
                if elapsed < minDwell {
                    try? await Task.sleep(nanoseconds: UInt64((minDwell - elapsed) * 1_000_000_000))
                }
            } else {
                if bypassCache {
                    print("🔄 [Workflow] 图文重新识别：跳过云端 URL 缓存，强制重新解析 (\(cacheMeta?.urlKey ?? replacingItemId))")
                }
                statusMessage = bypassCache
                    ? "🔄 正在跳过旧缓存，检测拼图布局并筛选有效步骤图（共 \(images.count) 张）..."
                    : "🔍 正在检测拼图布局并筛选有效步骤图（共 \(images.count) 张）..."

                // 1a. 阶段一预检：单张图文（拍照/相册单选/单图链接）直接走 1 次大模型请求（内含非食品守门 + 最终食谱解析），不发起二次请求；多图（>=2 张）先做阶段一版面分析与切分
                var layoutReport: CollageApplyReport? = nil
                let shouldRunStage1 = images.count > 1
                if shouldRunStage1 {
                    do {
                        let layoutSignal = try await LLMRecipeClient.shared.inspectImagesForCollageAndFiltering(
                            images: images,
                            extraContextText: extraContextText
                        )
                        let report = await Task.detached(priority: .userInitiated) {
                            PhotoStitchProcessor.applyLayoutSignal(originalImages: images, signal: layoutSignal)
                        }.value
                        layoutReport = report
                        excludedSourceIndices = Set(report.removedImageIndices)
                    } catch let clientErr as LLMRecipeClient.ClientError {
                        if case .nonFoodCategory = clientErr {
                            throw clientErr
                        }
                        print("⚠️ [Workflow] Stage 1 collage/filter inspection skipped (fallback to raw images): \(clientErr.localizedDescription)")
                    } catch {
                        print("⚠️ [Workflow] Stage 1 collage/filter inspection skipped (fallback to raw images): \(error.localizedDescription)")
                    }
                }

                let processedPhotos: [ProcessedRecipePhoto] = layoutReport?.photos ?? images.enumerated().map { idx, img in
                    let oneBased = idx + 1
                    return ProcessedRecipePhoto(
                        image: img,
                        specId: String(format: "img_%02d", oneBased),
                        badgeLabel: String(format: "#%02d 图", oneBased),
                        sourceImageIndex: oneBased,
                        normalizedCropRect: nil,
                        role: "step"
                    )
                }

                if let report = layoutReport,
                   (!report.splitSourceIndices.isEmpty || !report.removedImageIndices.isEmpty) {
                    statusMessage = "✂️ 已切分步骤拼图并过滤无关图，正在进行高清识别（共 \(processedPhotos.count) 张）..."
                } else {
                    statusMessage = "🖼️ 正在进行端侧图片拼接与文字识别（共 \(processedPhotos.count) 张）..."
                }

                // 1b. 端侧分片拼图与空间排序 OCR（后台线程）
                let stitchResult = try await Task.detached(priority: .userInitiated) {
                    try PhotoStitchProcessor.process(photos: processedPhotos)
                }.value
                ocrTextForLog = stitchResult.ocrText

                var contextBlocks: [String] = []
                if let extra = extraContextText?.trimmingCharacters(in: .whitespacesAndNewlines), !extra.isEmpty {
                    contextBlocks.append("""
                    # 原帖标题与正文文案（请重点分析其中是否包含配料、用量与制作过程）:
                    \(extra)
                    """)
                }
                if let report = layoutReport, !report.summaryLog.isEmpty {
                    var coverHint = ""
                    if let recCover = report.recommendedCoverIndex,
                       !report.removedImageIndices.contains(recCover) {
                        coverHint = "\n- 封面图推荐优先使用 `cover_main:img_\(String(format: "%02d", recCover))`。"
                    }
                    contextBlocks.append("""
                    # 图片预检与拼图切分说明:
                    \(report.summaryLog)
                    - 下方画面已将步骤拼图切分为高清单格并按顺序编号为 `#XX-Y 图`（对应 `frame_spec` 编号 `img_XX_Y`，例如 `step01:img_04_1`、`step02:img_04_2`），无关图已预先过滤。
                    - 请直接为每个真实步骤匹配最对应的子图/单图编号，严禁多个步骤复用未切分的同一张拼图编号。\(coverHint)
                    """)
                }
                contextBlocks.append("""
                # 图片逐格 OCR 提取文本:
                \(stitchResult.ocrText)
                """)
                let timelineWithContext = contextBlocks.joined(separator: "\n\n")

                statusMessage = "🤖 正在分析画面食材与烹饪步骤..."
                #if DEBUG
                RecipeDebugTraceStore.shared.setSourceTag(replacingItemId, sourceTag: sourceTag)
                #endif
                // 2. 阶段二大模型结构化提取
                let stage2Output = try await LLMRecipeClient.shared.requestRecipeExtraction(
                    stitchedImages: stitchResult.stitchedImages,
                    timelineText: timelineWithContext,
                    debugTaskId: replacingItemId
                )
                // 3. 将 img_XX_Y 子图编号归一化还原为标准 img_XX@x,y,w,h，100% 兼容 ECS 缓存与现有客户端
                rawOutput = canonicalizeCollageFrameSpecs(
                    stage2Output,
                    photos: processedPhotos,
                    recommendedCoverIndex: layoutReport?.recommendedCoverIndex
                )
            }
            
            statusMessage = "✨ 正在规整菜谱与配比..."
            // 4. 构建待入库对象
            let pendingItem = buildPendingItemFromPhotos(
                from: rawOutput,
                images: images,
                sourceTag: sourceTag,
                retryPayload: payload,
                existingId: replacingItemId,
                excludedSourceIndices: excludedSourceIndices
            )

            // 异步落盘日志、更新缓存，并在首次解析时静默上传压缩封面/步骤图供 NAS 归档
            let elapsedMs = Int(Date().timeIntervalSince(startTs) * 1000)
            let resolvedInputType: String = {
                if cacheMeta != nil || sourceTag.contains("链接") { return "link" }
                if sourceTag.contains("拍照") { return "camera" }
                return "image"
            }()
            LLMRecipeClient.shared.reportRecipeCacheAndLog(
                taskId: pendingItem.id,
                urlKey: cacheMeta?.urlKey ?? "",
                platform: cacheMeta?.platform ?? "",
                sourceUrl: cacheMeta?.sourceURL ?? "",
                dishName: rawOutput.name ?? "",
                kind: cacheMeta != nil ? "link" : "images",
                inputType: resolvedInputType,
                input: resolvedInputType == "link" ? (cacheMeta?.sourceURL ?? "") : "",
                cacheHit: usedCache,
                inputContextText: resolvedInputType == "link" ? (extraContextText ?? "") : "",
                inputOcrText: resolvedInputType == "link" ? ocrTextForLog : "",
                output: rawOutput,
                status: "uncommitted",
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
            let nonFoodInputType: String = {
                if cacheMeta != nil || sourceTag.contains("链接") { return "link" }
                if sourceTag.contains("拍照") { return "camera" }
                return "image"
            }()
            LLMRecipeClient.shared.reportRecipeCacheAndLog(
                taskId: nonFoodItem.id,
                urlKey: cacheMeta?.urlKey ?? "",
                platform: cacheMeta?.platform ?? "",
                sourceUrl: cacheMeta?.sourceURL ?? "",
                dishName: "非食物",
                kind: cacheMeta != nil ? "link" : "images",
                inputType: nonFoodInputType,
                input: nonFoodInputType == "link" ? (cacheMeta?.sourceURL ?? "") : "",
                status: "non_recipe",
                errorMessage: reason,
                durationMs: Int(Date().timeIntervalSince(startTs) * 1000)
            )
            self.errorMessage = reason
            self.statusMessage = "⚠️ \(reason)"
            RecipeDataManager.shared.showToast("⚠️ 非食物内容：\(reason)")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        } catch {
            print("❌ [RecipeAIWorkflowManager] Images processing failed: \(error)")
            handleExtractionFailure(error, taskId: replacingItemId)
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
            presentLinkErrorAlert(title: "非有效链接", message: "请输入有效的菜谱分享链接（如小红书、抖音、B站、下厨房等）")
            return
        }

        // 前置拦截：输入不是有效网页链接时，绝不消耗额度、绝不请求大模型，直接弹窗提示并上报 parse_not_link
        guard Self.extractFirstValidWebURL(from: trimmedInput) != nil else {
            AnalyticsManager.shared.track(eventName: "parse_not_link", properties: [
                "kind": "link",
                "source_tag": "链接解析",
                "input_length": trimmedInput.count,
                "error": "not_a_valid_link"
            ])
            if let replacingItemId {
                PendingRecipeQueueManager.shared.remove(byId: replacingItemId)
            }
            presentLinkErrorAlert(
                title: "非有效链接",
                message: "当前输入的内容不是有效网页链接，请粘贴小红书、抖音、B站或下厨房等平台的分享链接。"
            )
            return
        }
        
        if let replacingItemId {
            await runLinkExtraction(urlString: trimmedInput, replacingItemId: replacingItemId, retryPayloadOverride: retryPayloadOverride)
            return
        }
        switch CookyCloudSyncManager.shared.tryConsumeParseQuota() {
        case .allowed:
            break
        case .guestLoginRequired:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                NotificationCenter.default.post(name: CookyCloudSyncManager.requestSignInNotification, object: nil)
            }
            return
        case .freeQuotaExhausted:
            RecipeDataManager.shared.showToast(CookyCloudSyncManager.shared.quotaExhaustedMessage)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                NotificationCenter.default.post(name: CookyCloudSyncManager.requestVIPNotification, object: nil)
            }
            return
        }
        
        let payload = retryPayloadOverride ?? PendingRetryPayload(
            kind: .link,
            textInput: trimmedInput,
            sourceTag: "链接解析"
        )
        let placeholder = makeQueuedPendingItem(
            title: "链接菜谱解析中...",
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
        
        if let rawURL = Self.extractFirstValidWebURL(from: trimmedInput) {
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
                    let permanentLink = OriginalRecipeLinkButton.canonicalPermanentURLString(from: meta.sourceURL)
                    let resolvedPayload = PendingRetryPayload(
                        kind: linkPayload.kind,
                        textInput: linkPayload.textInput,
                        imageFileNames: linkPayload.imageFileNames,
                        videoFileName: linkPayload.videoFileName,
                        extraContextText: linkPayload.extraContextText,
                        sourceTag: linkPayload.sourceTag,
                        resolvedSourceURL: permanentLink.isEmpty ? nil : permanentLink
                    )
                    await runVideoExtraction(url: localURL, sourceTag: "链接解析", extraContextText: combinedContext, cacheMeta: meta, replacingItemId: replacingItemId, retryPayloadOverride: resolvedPayload)
                    return
                case .images(let images, let contextText, let meta):
                    MonitorManager.shared.reportPerf(source: "link_fetch", target: meta.platform.isEmpty ? initialPlatform : meta.platform, success: true, durationMs: linkMs)
                    let combinedContext = [stripURLs(from: trimmedInput), contextText]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .joined(separator: "\n")
                    let permanentLink = OriginalRecipeLinkButton.canonicalPermanentURLString(from: meta.sourceURL)
                    let resolvedPayload = PendingRetryPayload(
                        kind: linkPayload.kind,
                        textInput: linkPayload.textInput,
                        imageFileNames: linkPayload.imageFileNames,
                        videoFileName: linkPayload.videoFileName,
                        extraContextText: linkPayload.extraContextText,
                        sourceTag: linkPayload.sourceTag,
                        resolvedSourceURL: permanentLink.isEmpty ? nil : permanentLink
                    )
                    await runImagesExtraction(images: images, sourceTag: "链接解析", extraContextText: combinedContext, cacheMeta: meta, replacingItemId: replacingItemId, retryPayloadOverride: resolvedPayload)
                    return
                case .webContent(let extractedText, let coverImage, let meta):
                    MonitorManager.shared.reportPerf(source: "link_fetch", target: meta.platform.isEmpty ? initialPlatform : meta.platform, success: true, durationMs: linkMs)
                    let combinedText = [trimmedInput, extractedText]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .joined(separator: "\n")
                    let permanentLink = OriginalRecipeLinkButton.canonicalPermanentURLString(from: meta.sourceURL)
                    let resolvedPayload = PendingRetryPayload(
                        kind: linkPayload.kind,
                        textInput: linkPayload.textInput,
                        imageFileNames: linkPayload.imageFileNames,
                        videoFileName: linkPayload.videoFileName,
                        extraContextText: linkPayload.extraContextText,
                        sourceTag: linkPayload.sourceTag,
                        resolvedSourceURL: permanentLink.isEmpty ? nil : permanentLink
                    )
                    do {
                        try await processTextRecipe(text: combinedText, coverImage: coverImage, sourceTag: "链接解析", replacingItemId: replacingItemId, retryPayloadOverride: resolvedPayload)
                    } catch {
                        handleExtractionFailure(error, taskId: replacingItemId)
                    }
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
                print("⚠️ [RecipeAIWorkflowManager] Link unreachable, skipping LLM: \(error)")
                // 链接无法打开/失效：绝不回退请求大模型，退回本次额度、移除临时占位、弹窗提示并上报 parse_link_unreachable
                AnalyticsManager.shared.track(eventName: "parse_link_unreachable", properties: [
                    "kind": "link",
                    "source_tag": "链接解析",
                    "link_domain": targetURL.host ?? "",
                    "platform": initialPlatform,
                    "error_code": errCode,
                    "error": errDesc,
                    "duration_ms": linkMs
                ])
                CookyCloudSyncManager.shared.refundParseQuotaIfNeeded()
                PendingRecipeQueueManager.shared.remove(byId: replacingItemId)
                if (error as NSError).code == 4131 {
                    presentLinkErrorAlert(
                        title: "图片数量超限",
                        message: "图片数量超过 20 张，暂无法处理。"
                    )
                } else {
                    presentLinkErrorAlert(
                        title: "链接无法打开",
                        message: "当前链接无法访问或已失效，请检查链接是否正确后重试。"
                    )
                }
                return
            }
        } else {
            // 兜底拦截：非有效链接绝不请求大模型
            AnalyticsManager.shared.track(eventName: "parse_not_link", properties: [
                "kind": "link",
                "source_tag": "链接解析",
                "input_length": trimmedInput.count,
                "error": "not_a_valid_link"
            ])
            CookyCloudSyncManager.shared.refundParseQuotaIfNeeded()
            PendingRecipeQueueManager.shared.remove(byId: replacingItemId)
            presentLinkErrorAlert(
                title: "非有效链接",
                message: "当前输入的内容不是有效网页链接，请粘贴小红书、抖音、B站或下厨房等平台的分享链接。"
            )
            return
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
            let extractedUrl = Self.extractFirstValidWebURL(from: text)
            let canonical = extractedUrl.map { LinkParsingEngine.canonicalCacheKey(for: $0) }
            LLMRecipeClient.shared.reportRecipeCacheAndLog(
                taskId: nonFoodItem.id,
                urlKey: canonical?.key ?? "",
                platform: canonical?.platform ?? "",
                sourceUrl: extractedUrl?.absoluteString ?? "",
                dishName: "非食物",
                kind: "link",
                inputType: "link",
                input: extractedUrl?.absoluteString ?? "",
                status: "non_recipe",
                errorMessage: reason,
                durationMs: 0
            )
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
            englishTitle: "",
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
    
    private static func loadVideoDurationSeconds(url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let sec = CMTimeGetSeconds(duration)
        return (sec.isFinite && sec > 0) ? sec : nil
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
        let rawSteps = Array((raw.steps ?? []).prefix(30))
        let stepSpecs = rawSteps.map { $0.frame_spec }
        
        // 在后台线程执行视频帧解码（保留完整原始画面与比例，不做 ROI 裁切），并限制 maximumSize 防止 4K 视频爆内存
        let (coverData, stepImageDatas): (Data?, [Data?]) = await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)
            generator.maximumSize = CGSize(width: 1200, height: 1200)
            
            func extractVideoFrame(spec: String?, fallbackSec: Double?) -> Data? {
                return autoreleasepool {
                    var targetSec: Double? = fallbackSec
                    
                    if let spec = spec?.trimmingCharacters(in: .whitespacesAndNewlines), !spec.isEmpty {
                        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
                        let timeAndROI = (parts.count >= 2 ? parts[1] : parts[0]).split(separator: "@", maxSplits: 1).map(String.init)
                        if let parsedSec = Double(timeAndROI[0].trimmingCharacters(in: .whitespaces)) {
                            targetSec = parsedSec
                        }
                    }
                    
                    guard let sec = targetSec, sec >= 0 else { return nil }
                    let time = CMTime(seconds: sec, preferredTimescale: 600)
                    guard let cgImg = try? generator.copyCGImage(at: time, actualTime: nil) else {
                        return nil
                    }
                    return UIImage(cgImage: cgImg).jpegData(compressionQuality: 0.78)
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
        existingId: String? = nil,
        excludedSourceIndices: Set<Int> = []
    ) -> PendingRecipeItem {
        let validZeroBasedIndices = (0..<images.count).filter { !excludedSourceIndices.contains($0 + 1) }
        let coverFallback = validZeroBasedIndices.first ?? 0
        let coverData = extractPhotoData(spec: raw.cover_frame?.spec, images: images, fallbackIndex: coverFallback)
        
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
        let rawSteps = Array((raw.steps ?? []).prefix(30))
        let stepFallbackPool = validZeroBasedIndices.dropFirst()
        let isSingleCapturedPhoto = (images.count == 1 && sourceTag.contains("拍照"))
        for (idx, st) in rawSteps.enumerated() {
            // 用户拍摄的单张照片（或单张非拼图照片）：步骤不配图，避免把成品封面图重复贴到每一步和「开始制作」里
            let hasSubGridROI = (st.frame_spec?.contains("@") ?? false)
            let suppressStepImage = isSingleCapturedPhoto || (images.count == 1 && !hasSubGridROI)
            // 仅当模型未提供 frame_spec（nil）时才按有效图顺序兜底；模型显式留空 "" 时保持留空，避免张冠李戴
            let fallbackIdx: Int? = {
                guard !suppressStepImage, st.frame_spec == nil else { return nil }
                guard images.count > 1, idx < stepFallbackPool.count else { return nil }
                return stepFallbackPool[stepFallbackPool.index(stepFallbackPool.startIndex, offsetBy: idx)]
            }()
            let stepData: Data? = suppressStepImage ? nil : extractPhotoData(spec: st.frame_spec, images: images, fallbackIndex: fallbackIdx)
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
    
    /// 将 Stage 2 输出的拼图子图引用（如 `img_04_1` / `#04-1`）归一化为标准 `img_04@x,y,w,h` 以兼容缓存与老版本客户端
    private func canonicalizeCollageFrameSpecs(
        _ output: RawLLMRecipeOutput,
        photos: [ProcessedRecipePhoto],
        recommendedCoverIndex: Int?
    ) -> RawLLMRecipeOutput {
        var lookup: [String: ProcessedRecipePhoto] = [:]
        for p in photos {
            lookup[p.specId.lowercased()] = p
        }

        func rewriteSpec(_ spec: String?, defaultPrefix: String) -> String? {
            guard let rawSpec = spec?.trimmingCharacters(in: .whitespacesAndNewlines), !rawSpec.isEmpty else {
                return spec
            }
            let mainAndROI = rawSpec.split(separator: "@", maxSplits: 1).map(String.init)
            let beforeAt = mainAndROI[0]
            let colonParts = beforeAt.split(separator: ":", maxSplits: 1).map(String.init)
            let prefix = colonParts.count == 2 ? colonParts[0] : defaultPrefix
            let core = colonParts.count == 2 ? colonParts[1] : colonParts[0]

            var matchedPhoto: ProcessedRecipePhoto? = nil
            if let range = core.range(of: #"img_(\d+)_(\d+)"#, options: .regularExpression) {
                let token = String(core[range])
                let nums = token.replacingOccurrences(of: "img_", with: "").split(separator: "_").compactMap { Int($0) }
                if nums.count == 2 {
                    let key = String(format: "img_%02d_%d", nums[0], nums[1])
                    matchedPhoto = lookup[key]
                }
            } else if let range = core.range(of: #"#(\d+)-(\d+)"#, options: .regularExpression) {
                let token = String(core[range]).dropFirst()
                let nums = token.split(separator: "-").compactMap { Int($0) }
                if nums.count == 2 {
                    let key = String(format: "img_%02d_%d", nums[0], nums[1])
                    matchedPhoto = lookup[key]
                }
            }

            guard let photo = matchedPhoto, let outer = photo.normalizedCropRect else {
                // 未经 Stage 1 切分的整图（封面、合集卡、不对称拼图等）一律剥离模型可能自行编造或截断的 @x,y,w,h 坐标，保留完整原图
                if let range = core.range(of: #"img_(\d+)"#, options: .regularExpression),
                   let idx = Int(core[range].replacingOccurrences(of: "img_", with: "")), idx >= 1 {
                    return String(format: "%@:img_%02d", prefix, idx)
                }
                return beforeAt
            }

            var finalRect = outer
            if mainAndROI.count == 2 {
                let parts = mainAndROI[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if parts.count == 4 {
                    let ix = max(0.0, min(1.0, parts[0]))
                    let iy = max(0.0, min(1.0, parts[1]))
                    let iw = max(0.05, min(1.0 - ix, parts[2]))
                    let ih = max(0.05, min(1.0 - iy, parts[3]))
                    finalRect = CGRect(
                        x: outer.origin.x + ix * outer.size.width,
                        y: outer.origin.y + iy * outer.size.height,
                        width: iw * outer.size.width,
                        height: ih * outer.size.height
                    )
                }
            }
            return String(
                format: "%@:img_%02d@%.4f,%.4f,%.4f,%.4f",
                prefix,
                photo.sourceImageIndex,
                finalRect.origin.x,
                finalRect.origin.y,
                finalRect.size.width,
                finalRect.size.height
            )
        }

        let canonicalCover: RawLLMRecipeOutput.RawCoverFrame? = {
            let curSpec = output.cover_frame?.spec?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !curSpec.isEmpty {
                let rewritten = rewriteSpec(curSpec, defaultPrefix: "cover_main")
                return RawLLMRecipeOutput.RawCoverFrame(spec: rewritten, description: output.cover_frame?.description)
            }
            if let recIdx = recommendedCoverIndex, recIdx >= 1 {
                let spec = String(format: "cover_main:img_%02d", recIdx)
                return RawLLMRecipeOutput.RawCoverFrame(spec: spec, description: output.cover_frame?.description)
            }
            return output.cover_frame
        }()

        let canonicalSteps = output.steps?.enumerated().map { idx, st in
            let fallbackPrefix = String(format: "step%02d", idx + 1)
            return RawLLMRecipeOutput.RawStep(
                number: st.number,
                stage: st.stage,
                title: st.title,
                duration_badge: st.duration_badge,
                text: st.text,
                frame_spec: rewriteSpec(st.frame_spec, defaultPrefix: fallbackPrefix)
            )
        }

        return RawLLMRecipeOutput(
            category: output.category,
            reason: output.reason,
            is_ai_generated: output.is_ai_generated,
            name: output.name,
            englishName: output.englishName,
            subtitle: output.subtitle,
            description: output.description,
            cover_frame: canonicalCover,
            metrics: output.metrics,
            ingredients: output.ingredients,
            steps: canonicalSteps,
            chefs_notes: output.chefs_notes
        )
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
        
        if let roi = roiRect {
            let upright = PhotoStitchProcessor.normalizeUpImage(target)
            if let cg = upright.cgImage {
                let pxRect = CGRect(
                    x: roi.origin.x * CGFloat(cg.width),
                    y: roi.origin.y * CGFloat(cg.height),
                    width: roi.size.width * CGFloat(cg.width),
                    height: roi.size.height * CGFloat(cg.height)
                ).integral.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
                if pxRect.width >= 1, pxRect.height >= 1, let cropped = cg.cropping(to: pxRect) {
                    let croppedImg = UIImage(cgImage: cropped, scale: 1.0, orientation: .up)
                    return RecipeDataManager.compressedJPEGData(from: croppedImg, maxLongEdge: 1200, quality: 0.78)
                }
            }
        }
        return RecipeDataManager.compressedJPEGData(from: target, maxLongEdge: 1200, quality: 0.78)
    }
    
    /// 严格提取文本中第一个有效网页 URL（仅允许 http/https 且包含合法域名，排除 mailto、纯文本或畸形地址）
    public static func extractFirstValidWebURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let matches = detector.matches(in: trimmed, options: [], range: NSRange(location: 0, length: trimmed.utf16.count))
        for match in matches {
            guard let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host?.lowercased(),
                  !host.isEmpty,
                  host.contains("."),
                  !host.hasPrefix("."),
                  !host.hasSuffix(".") else {
                continue
            }
            let parts = host.split(separator: ".")
            guard parts.count >= 2,
                  let tld = parts.last,
                  tld.count >= 2,
                  tld.allSatisfy({ $0.isASCII && $0.isLetter }) else {
                continue
            }
            return url
        }
        return nil
    }

    private func extractFirstURL(from text: String) -> URL? {
        Self.extractFirstValidWebURL(from: text)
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
