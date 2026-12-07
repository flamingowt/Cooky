import Foundation
import UIKit
import Vision
import ImageIO

/// 经过预检/切分后的待识别图片单元（整图或从步骤拼图切出的单格画面）
public struct ProcessedRecipePhoto {
    public let image: UIImage
    public let specId: String              // 例如 "img_01" 或 "img_04_1"
    public let badgeLabel: String          // 例如 "#01 图" 或 "#04-1 图"
    public let sourceImageIndex: Int       // 1-based 原图索引
    public let normalizedCropRect: CGRect? // 整图为 nil；切分格为原图归一化坐标 (0...1, 左上角原点)
    public let role: String                // "cover" | "ingredients" | "step" | "step_panel"

    public init(
        image: UIImage,
        specId: String,
        badgeLabel: String,
        sourceImageIndex: Int,
        normalizedCropRect: CGRect?,
        role: String
    ) {
        self.image = image
        self.specId = specId
        self.badgeLabel = badgeLabel
        self.sourceImageIndex = sourceImageIndex
        self.normalizedCropRect = normalizedCropRect
        self.role = role
    }
}

/// 阶段一拼图切分与无关图过滤结果报告
public struct CollageApplyReport {
    public let photos: [ProcessedRecipePhoto]
    public let removedImageIndices: [Int]
    public let splitSourceIndices: [Int]
    public let recommendedCoverIndex: Int?
    public let summaryLog: String
}

/// 多图/图文端侧拼接处理器（苹果原生 Vision + UIKit 硬件加速）
public final class PhotoStitchProcessor {
    public struct Result {
        public let stitchedImage: UIImage
        public let stitchedImages: [UIImage]
        public let ocrText: String
        public let imagesCount: Int

        public init(
            stitchedImage: UIImage,
            stitchedImages: [UIImage],
            ocrText: String,
            imagesCount: Int
        ) {
            self.stitchedImage = stitchedImage
            self.stitchedImages = stitchedImages
            self.ocrText = ocrText
            self.imagesCount = imagesCount
        }
    }

    /// 硬件级 ImageIO 降采样解码：在多选 20 张高分辨率相册图时将峰值内存从 ~300MB 降至 ~40MB，防老机型 OOM
    public static func downsampledImage(from data: Data, maxPixelSize: CGFloat = 1600) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: data)
    }

    /// 归一化图像方向为 `.up`，保证 `cgImage` 像素坐标系与视觉展示方向完全一致
    public static func normalizeUpImage(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up, image.cgImage != nil {
            return image
        }
        let size = image.size
        guard size.width > 0 && size.height > 0 else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 根据阶段一大模型输出的布局信号：删除无关图、精准切分步骤拼图、保留封面与步骤图
    public static func applyLayoutSignal(
        originalImages: [UIImage],
        signal: ImageLayoutInspectionResult
    ) -> CollageApplyReport {
        guard !originalImages.isEmpty else {
            return CollageApplyReport(
                photos: [],
                removedImageIndices: [],
                splitSourceIndices: [],
                recommendedCoverIndex: signal.recommended_cover_index,
                summaryLog: ""
            )
        }

        var itemMap: [Int: ImageLayoutInspectionResult.ImageLayoutItem] = [:]
        for item in (signal.images ?? []) {
            itemMap[item.index] = item
        }

        var outputPhotos: [ProcessedRecipePhoto] = []
        var removedIndices: [Int] = []
        var splitIndices: [Int] = []
        var logLines: [String] = []

        for (idx, rawImg) in originalImages.enumerated() {
            let oneBased = idx + 1
            let item = itemMap[oneBased]
            let rawRole = (item?.role ?? "step").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            // 1. 无关图直接过滤删除
            if rawRole == "irrelevant" || item?.keep == false {
                removedIndices.append(oneBased)
                let reason = (item?.reason ?? "非制作步骤/无关配图")
                logLines.append(String(format: "- 原图 #%02d (img_%02d) 判定为无关图已移除：%@", oneBased, oneBased, reason))
                continue
            }

            // 2. 步骤拼图：仅对「规则等分网格」(rows×cols >= 2) 执行切分；
            //    封面图、多种食品合集教学、以及不对称/异形混排拼图（如左2右3）一律保留完整原图不切分
            let gridRows = item?.grid?.rows ?? 0
            let gridCols = item?.grid?.cols ?? 0
            let hasRegularGrid = gridRows >= 1 && gridCols >= 1 && (gridRows * gridCols >= 2)
            let isCoverOrMultiDish = (rawRole == "cover") || (item?.is_multi_dish_collection == true)
            let shouldSplit = !isCoverOrMultiDish
                && (item?.split_signal == true)
                && (rawRole == "step_collage" || item?.is_collage == true)
                && hasRegularGrid
            if shouldSplit {
                let uprightImg = normalizeUpImage(rawImg)
                if let cgImg = uprightImg.cgImage {
                    let cells = resolvePanelsToCrop(cgImage: cgImg, item: item)
                    if !cells.isEmpty {
                        splitIndices.append(oneBased)
                        var subIds: [String] = []
                        for (panelIdx, cellRect) in cells.enumerated() {
                            let pxRect = CGRect(
                                x: cellRect.origin.x * CGFloat(cgImg.width),
                                y: cellRect.origin.y * CGFloat(cgImg.height),
                                width: cellRect.size.width * CGFloat(cgImg.width),
                                height: cellRect.size.height * CGFloat(cgImg.height)
                            ).integral.intersection(CGRect(x: 0, y: 0, width: cgImg.width, height: cgImg.height))

                            guard pxRect.width >= 16, pxRect.height >= 16,
                                  let croppedCG = cgImg.cropping(to: pxRect) else {
                                continue
                            }
                            let subNum = panelIdx + 1
                            let specId = String(format: "img_%02d_%d", oneBased, subNum)
                            let badge = String(format: "#%02d-%d 图", oneBased, subNum)
                            let subImg = UIImage(cgImage: croppedCG, scale: 1.0, orientation: .up)
                            outputPhotos.append(ProcessedRecipePhoto(
                                image: subImg,
                                specId: specId,
                                badgeLabel: badge,
                                sourceImageIndex: oneBased,
                                normalizedCropRect: cellRect,
                                role: "step_panel"
                            ))
                            subIds.append(specId)
                        }
                        if !subIds.isEmpty {
                            let gridDesc: String
                            if let r = item?.grid?.rows, let c = item?.grid?.cols, r > 0, c > 0 {
                                gridDesc = "\(r)×\(c) 网格"
                            } else {
                                gridDesc = "多图拼接"
                            }
                            logLines.append(String(format: "- 原图 #%02d (img_%02d) 为【步骤拼图（%@）】，已按阅读顺序切分为 %d 张高清步骤子图：%@", oneBased, oneBased, gridDesc, subIds.count, subIds.joined(separator: ", ")))
                            continue
                        }
                    }
                }
            }

            // 3. 常规单图（封面 / 配料卡 / 单步图，或切分回退）
            let normalizedRole: String = {
                switch rawRole {
                case "cover", "ingredients", "step": return rawRole
                default: return "step"
                }
            }()
            outputPhotos.append(ProcessedRecipePhoto(
                image: rawImg,
                specId: String(format: "img_%02d", oneBased),
                badgeLabel: String(format: "#%02d 图", oneBased),
                sourceImageIndex: oneBased,
                normalizedCropRect: nil,
                role: normalizedRole
            ))
        }

        // 4. 若已有明确步骤图/子图且存在多张冗余纯封面摆拍图，仅保留主封面图以集中算力识别步骤
        let hasSteps = outputPhotos.contains { $0.role == "step" || $0.role == "step_panel" }
        let coverPhotos = outputPhotos.filter { $0.role == "cover" }
        if hasSteps && coverPhotos.count > 1 {
            let preferredCoverIdx: Int = {
                if let rec = signal.recommended_cover_index,
                   coverPhotos.contains(where: { $0.sourceImageIndex == rec }) {
                    return rec
                }
                return coverPhotos[0].sourceImageIndex
            }()
            outputPhotos.removeAll { photo in
                if photo.role == "cover" && photo.sourceImageIndex != preferredCoverIdx {
                    removedIndices.append(photo.sourceImageIndex)
                    logLines.append(String(format: "- 原图 #%02d 为冗余成品摆拍图，已保留 #%02d 为主封面并精简输入", photo.sourceImageIndex, preferredCoverIdx))
                    return true
                }
                return false
            }
        }

        // 5. 安全兜底：若误判导致所有图片都被删除，则全量保留原图交由 Stage 2 守门处理
        if outputPhotos.isEmpty {
            outputPhotos = originalImages.enumerated().map { idx, img in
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
            removedIndices.removeAll()
            splitIndices.removeAll()
            logLines = ["- 预检全部图片均被标记过滤，已自动触发兜底保留全部原图进行识别。"]
        }

        return CollageApplyReport(
            photos: outputPhotos,
            removedImageIndices: Array(Set(removedIndices)).sorted(),
            splitSourceIndices: splitIndices,
            recommendedCoverIndex: signal.recommended_cover_index,
            summaryLog: logLines.joined(separator: "\n")
        )
    }

    /// 结合大模型 `grid` + `panels` 坐标与图像边缘梯度/纯色缝隙检测，算出精确切分矩形
    private static func resolvePanelsToCrop(
        cgImage: CGImage,
        item: ImageLayoutInspectionResult.ImageLayoutItem?
    ) -> [CGRect] {
        let allPanels = item?.panels ?? []
        let validPanels = allPanels.compactMap { panel -> (order: Int, rect: CGRect, isStep: Bool)? in
            let x = max(0.0, min(0.95, panel.x))
            let y = max(0.0, min(0.95, panel.y))
            let w = max(0.0, min(1.0 - x, panel.w))
            let h = max(0.0, min(1.0 - y, panel.h))
            guard w >= 0.10, h >= 0.10 else { return nil }
            return (panel.order ?? Int.max, CGRect(x: x, y: y, width: w, height: h), panel.is_step ?? true)
        }

        if let grid = item?.grid,
           let rows = grid.rows, let cols = grid.cols,
           rows >= 1, cols >= 1, rows * cols >= 2, rows * cols <= 12 {
            let matchesRegularGrid: Bool = {
                if validPanels.isEmpty { return true }
                guard allPanels.count == rows * cols else { return false }
                let expW = 1.0 / Double(cols)
                let expH = 1.0 / Double(rows)
                for (i, p) in allPanels.enumerated() {
                    let r = i / cols
                    let c = i % cols
                    let expX = Double(c) * expW
                    let expY = Double(r) * expH
                    if abs(p.x - expX) > 0.09 || abs(p.y - expY) > 0.09 || abs(p.w - expW) > 0.12 || abs(p.h - expH) > 0.12 {
                        return false
                    }
                }
                return true
            }()

            if matchesRegularGrid {
                let gridRects = refineGridSeamLines(in: cgImage, rows: rows, cols: cols)
                var filtered: [CGRect] = []
                for (i, rect) in gridRects.enumerated() {
                    if i < allPanels.count && (allPanels[i].is_step == false) {
                        continue
                    }
                    filtered.append(rect)
                }
                if !filtered.isEmpty {
                    return filtered
                }
            }
        }

        // 不规则拼图：直接使用阶段一返回的步骤子格坐标并按阅读顺序排列
        let stepOnly = validPanels.filter { $0.isStep }
        let sorted = stepOnly.sorted { a, b in
            if a.order != b.order { return a.order < b.order }
            if abs(a.rect.midY - b.rect.midY) > 0.08 {
                return a.rect.midY < b.rect.midY
            }
            return a.rect.minX < b.rect.minX
        }
        return sorted.map { $0.rect }
    }

    /// 针对规则网格（含白边拼图与 0px 无缝拼图），在等分线 ±4% 窗口内用灰度跨缝梯度与行/列方差吸附到真实接缝线
    private static func refineGridSeamLines(in cgImage: CGImage, rows: Int, cols: Int) -> [CGRect] {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW >= 32, srcH >= 32 else {
            return uniformGridRects(rows: rows, cols: cols)
        }

        let maxDim: CGFloat = 480.0
        let scale = min(1.0, maxDim / CGFloat(max(srcW, srcH)))
        let bufW = max(24, Int(round(CGFloat(srcW) * scale)))
        let bufH = max(24, Int(round(CGFloat(srcH) * scale)))

        var gray = [UInt8](repeating: 0, count: bufW * bufH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &gray,
            width: bufW,
            height: bufH,
            bitsPerComponent: 8,
            bytesPerRow: bufW,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return uniformGridRects(rows: rows, cols: cols)
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: bufW, height: bufH))

        func findVerticalSplit(expectedNorm: Double) -> Double {
            let expectedX = Int(round(expectedNorm * Double(bufW)))
            let radius = max(3, Int(round(0.04 * Double(bufW))))
            let minX = max(2, expectedX - radius)
            let maxX = min(bufW - 3, expectedX + radius)
            guard minX <= maxX else { return expectedNorm }

            var scores = [(x: Int, score: Double, isSolidBorder: Bool)]()
            for x in minX...maxX {
                var diffSum = 0.0
                var valSum = 0.0
                var valSqSum = 0.0
                for y in 0..<bufH {
                    let rowOffset = y * bufW
                    let cur = Double(gray[rowOffset + x])
                    let prev = Double(gray[rowOffset + x - 1])
                    diffSum += abs(cur - prev)
                    valSum += cur
                    valSqSum += cur * cur
                }
                let n = Double(bufH)
                let meanDiff = diffSum / n
                let meanVal = valSum / n
                let stdDev = sqrt(max(0.0, valSqSum / n - meanVal * meanVal))
                let isSolid = stdDev < 6.0 && (meanVal > 240.0 || meanVal < 18.0)
                let borderBonus = isSolid ? 28.0 : max(0.0, (12.0 - stdDev)) * 1.2
                scores.append((x, meanDiff + borderBonus, isSolid))
            }

            let avgScore = scores.reduce(0.0) { $0 + $1.score } / Double(scores.count)
            guard let best = scores.max(by: { $0.score < $1.score }), best.score > avgScore * 1.15 else {
                return expectedNorm
            }
            return Double(best.x) / Double(bufW)
        }

        func findHorizontalSplit(expectedNorm: Double) -> Double {
            let expectedY = Int(round(expectedNorm * Double(bufH)))
            let radius = max(3, Int(round(0.04 * Double(bufH))))
            let minY = max(2, expectedY - radius)
            let maxY = min(bufH - 3, expectedY + radius)
            guard minY <= maxY else { return expectedNorm }

            var scores = [(y: Int, score: Double, isSolidBorder: Bool)]()
            for y in minY...maxY {
                let rowOffset = y * bufW
                let prevRowOffset = (y - 1) * bufW
                var diffSum = 0.0
                var valSum = 0.0
                var valSqSum = 0.0
                for x in 0..<bufW {
                    let cur = Double(gray[rowOffset + x])
                    let prev = Double(gray[prevRowOffset + x])
                    diffSum += abs(cur - prev)
                    valSum += cur
                    valSqSum += cur * cur
                }
                let n = Double(bufW)
                let meanDiff = diffSum / n
                let meanVal = valSum / n
                let stdDev = sqrt(max(0.0, valSqSum / n - meanVal * meanVal))
                let isSolid = stdDev < 6.0 && (meanVal > 240.0 || meanVal < 18.0)
                let borderBonus = isSolid ? 28.0 : max(0.0, (12.0 - stdDev)) * 1.2
                scores.append((y, meanDiff + borderBonus, isSolid))
            }

            let avgScore = scores.reduce(0.0) { $0 + $1.score } / Double(scores.count)
            guard let best = scores.max(by: { $0.score < $1.score }), best.score > avgScore * 1.15 else {
                return expectedNorm
            }
            return Double(best.y) / Double(bufH)
        }

        var xSplits = [0.0]
        if cols > 1 {
            for c in 1..<cols {
                xSplits.append(findVerticalSplit(expectedNorm: Double(c) / Double(cols)))
            }
        }
        xSplits.append(1.0)

        var ySplits = [0.0]
        if rows > 1 {
            for r in 1..<rows {
                ySplits.append(findHorizontalSplit(expectedNorm: Double(r) / Double(rows)))
            }
        }
        ySplits.append(1.0)

        var rects: [CGRect] = []
        for r in 0..<rows {
            for c in 0..<cols {
                let x0 = xSplits[c]
                let x1 = xSplits[c + 1]
                let y0 = ySplits[r]
                let y1 = ySplits[r + 1]
                rects.append(CGRect(x: x0, y: y0, width: max(0.05, x1 - x0), height: max(0.05, y1 - y0)))
            }
        }
        return rects
    }

    private static func uniformGridRects(rows: Int, cols: Int) -> [CGRect] {
        var rects: [CGRect] = []
        let w = 1.0 / Double(cols)
        let h = 1.0 / Double(rows)
        for r in 0..<rows {
            for c in 0..<cols {
                rects.append(CGRect(x: Double(c) * w, y: Double(r) * h, width: w, height: h))
            }
        }
        return rects
    }

    /// 阶段一预检专用：将 1~18 张原始图片在端侧拼为「单张带 #01~#N 编号的预览总图」，
    /// 让阶段一只需 1 次 TOS 上传 + 1 张图请求大模型即可完成全部版面/宫格/无关图判定。
    public static func buildStage1PreviewSheet(images: [UIImage]) -> UIImage? {
        let clipped = Array(images.prefix(20))
        guard !clipped.isEmpty else { return nil }
        if clipped.count == 1 {
            return clipped[0]
        }

        let count = clipped.count
        let cols: Int
        switch count {
        case 1...2: cols = count
        case 3...4: cols = 2
        case 5...9: cols = 3
        case 10...16: cols = 4
        default: cols = 5
        }
        let rows = Int(ceil(Double(count) / Double(cols)))
        let cellW: CGFloat = cols <= 3 ? 380 : 300
        let cellH: CGFloat = cols <= 3 ? 440 : 350
        let gap: CGFloat = 6
        let canvasW = CGFloat(cols) * cellW + CGFloat(cols + 1) * gap
        let canvasH = CGFloat(rows) * cellH + CGFloat(rows + 1) * gap

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasW, height: canvasH), format: format)
        return renderer.image { ctx in
            UIColor(white: 0.06, alpha: 1.0).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

            for (idx, rawImg) in clipped.enumerated() {
                autoreleasepool {
                    let col = idx % cols
                    let row = idx / cols
                    let x = gap + CGFloat(col) * (cellW + gap)
                    let y = gap + CGFloat(row) * (cellH + gap)
                    let cellRect = CGRect(x: x, y: y, width: cellW, height: cellH)

                    UIColor(white: 0.14, alpha: 1.0).setFill()
                    ctx.fill(cellRect)

                    let imgSize = rawImg.size
                    if imgSize.width > 0 && imgSize.height > 0 {
                        let scale = min(cellW / imgSize.width, cellH / imgSize.height)
                        let drawW = imgSize.width * scale
                        let drawH = imgSize.height * scale
                        let drawRect = CGRect(
                            x: x + (cellW - drawW) * 0.5,
                            y: y + (cellH - drawH) * 0.5,
                            width: drawW,
                            height: drawH
                        )
                        rawImg.draw(in: drawRect)
                    } else {
                        rawImg.draw(in: cellRect)
                    }

                    // 醒目编号角标 #01 ~ #18
                    let label = String(format: "#%02d", idx + 1) as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.boldSystemFont(ofSize: 20),
                        .foregroundColor: UIColor(red: 1.0, green: 0.86, blue: 0.22, alpha: 1.0)
                    ]
                    let tSize = label.size(withAttributes: attrs)
                    let badgeRect = CGRect(x: x + 6, y: y + 6, width: tSize.width + 14, height: tSize.height + 6)
                    UIColor.black.withAlphaComponent(0.78).setFill()
                    UIBezierPath(roundedRect: badgeRect, cornerRadius: 7).fill()
                    label.draw(at: CGPoint(x: badgeRect.minX + 7, y: badgeRect.minY + 3), withAttributes: attrs)
                }
            }
        }
    }

    public static func process(images: [UIImage]) throws -> Result {
        let wrapped = images.enumerated().map { idx, img in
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
        return try process(photos: wrapped)
    }

    public static func process(photos: [ProcessedRecipePhoto]) throws -> Result {
        guard !photos.isEmpty else {
            throw NSError(domain: "PhotoStitch", code: -1, userInfo: [NSLocalizedDescriptionKey: "图片列表为空"])
        }

        // 均衡分片：避免 10 张图被拆成「9+1」导致最后 1 张图被放大 9 倍、吸引模型全部注意力而忽略前 9 张
        let maxPerSheet = 9
        let sheetCount = max(1, Int(ceil(Double(photos.count) / Double(maxPerSheet))))
        let balancedPerSheet = Int(ceil(Double(photos.count) / Double(sheetCount)))
        let thumbW: CGFloat = 420
        let thumbH: CGFloat = 520

        var sheets: [UIImage] = []
        var ocrLogs: [String] = []
        ocrLogs.append("Photo Count: \(photos.count)")

        for start in stride(from: 0, to: photos.count, by: balancedPerSheet) {
            let end = min(photos.count, start + balancedPerSheet)
            let chunk = Array(photos[start..<end])
            let chunkCount = chunk.count
            let cols = chunkCount <= 2 ? chunkCount : (chunkCount <= 4 ? 2 : 3)
            let rows = Int(ceil(Double(chunkCount) / Double(cols)))
            let canvasW = thumbW * CGFloat(cols)
            let canvasH = thumbH * CGFloat(rows)

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasW, height: canvasH), format: format)
            let sheet = renderer.image { ctx in
                UIColor(white: 0.08, alpha: 1.0).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

                for (localIdx, photo) in chunk.enumerated() {
                    autoreleasepool {
                        let col = localIdx % cols
                        let row = localIdx / cols
                        let x = CGFloat(col) * thumbW
                        let y = CGFloat(row) * thumbH
                        let rect = CGRect(x: x, y: y, width: thumbW, height: thumbH)

                        let img = photo.image
                        let imgSize = img.size
                        if imgSize.width > 0 && imgSize.height > 0 {
                            let scale = min(thumbW / imgSize.width, thumbH / imgSize.height)
                            let drawW = imgSize.width * scale
                            let drawH = imgSize.height * scale
                            let drawRect = CGRect(
                                x: x + (thumbW - drawW) * 0.5,
                                y: y + (thumbH - drawH) * 0.5,
                                width: drawW,
                                height: drawH
                            )
                            img.draw(in: drawRect)
                        } else {
                            img.draw(in: rect)
                        }

                        // 绘制编号徽章（自适应宽度，兼容 #04-1 图）
                        let label = photo.badgeLabel as NSString
                        let textAttrs: [NSAttributedString.Key: Any] = [
                            .font: UIFont.boldSystemFont(ofSize: 13),
                            .foregroundColor: UIColor(red: 1.0, green: 0.85, blue: 0.2, alpha: 1.0)
                        ]
                        let textSize = label.size(withAttributes: textAttrs)
                        let badgeW = max(68, ceil(textSize.width) + 16)
                        let badgeRect = CGRect(x: x + 8, y: y + 8, width: badgeW, height: 24)
                        UIColor.black.withAlphaComponent(0.78).setFill()
                        UIBezierPath(roundedRect: badgeRect, cornerRadius: 5).fill()
                        label.draw(at: CGPoint(x: x + 16, y: y + 11), withAttributes: textAttrs)

                        // 空间排序后的逐格 Vision OCR
                        let line = recognizeSortedText(in: img)
                        let roleTag = displayRoleTag(photo.role)
                        ocrLogs.append("\(photo.specId) (\(photo.badgeLabel) · \(roleTag)): \(line)")
                    }
                }
            }
            sheets.append(sheet)
        }

        guard let firstSheet = sheets.first else {
            throw NSError(domain: "PhotoStitch", code: -2, userInfo: [NSLocalizedDescriptionKey: "拼图渲染失败"])
        }
        return Result(
            stitchedImage: firstSheet,
            stitchedImages: sheets,
            ocrText: ocrLogs.joined(separator: "\n"),
            imagesCount: photos.count
        )
    }

    private static func displayRoleTag(_ role: String) -> String {
        switch role {
        case "cover": return "封面"
        case "ingredients": return "配料"
        case "step_panel": return "步骤分格"
        default: return "步骤"
        }
    }

    /// 空间阅读顺序排序 + UI 噪点过滤的端侧 Vision OCR
    private static func recognizeSortedText(in image: UIImage) -> String {
        let upright = normalizeUpImage(image)
        guard let cgImg = upright.cgImage else { return "无文字" }

        let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
        var items: [(topY: CGFloat, minX: CGFloat, text: String)] = []
        let req = VNRecognizeTextRequest { request, _ in
            guard let obs = request.results as? [VNRecognizedTextObservation] else { return }
            for o in obs {
                guard let top = o.topCandidates(1).first, top.confidence > 0.4 else { continue }
                let cleaned = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !isUINoiseText(cleaned) else { continue }
                let box = o.boundingBox
                // Vision 坐标原点在左下角，翻转为顶部向下递增的 topY
                let topY = 1.0 - box.midY
                items.append((topY: topY, minX: box.minX, text: cleaned))
            }
        }
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        try? handler.perform([req])

        guard !items.isEmpty else { return "无文字" }

        // 按行聚簇（Y 差 <= 0.04 视为同行，同行按从左到右排列）
        items.sort { a, b in
            if abs(a.topY - b.topY) > 0.04 {
                return a.topY < b.topY
            }
            return a.minX < b.minX
        }
        return items.map { $0.text }.joined(separator: " | ")
    }

    private static func isUINoiseText(_ text: String) -> Bool {
        if text.isEmpty { return true }
        let singleNoise: Set<String> = ["<", ">", "‹", "›", "·", "•", "...", "…", "×", "+"]
        if singleNoise.contains(text) { return true }
        if text.range(of: #"^\d{1,2}/\d{1,2}$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }
}


