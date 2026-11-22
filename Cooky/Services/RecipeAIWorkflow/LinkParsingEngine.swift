import Foundation
import UIKit

/// 云端可热更新的链接解析规则配置（拉取失败时自动使用本地缓存或内置默认规则）
public struct LinkParsingRulesConfig: Codable {
    public var version: String
    public var platforms: [LinkPlatformRule]

    public static let `default` = LinkParsingRulesConfig(
        version: "2026.11.v1",
        platforms: [
            LinkPlatformRule(
                id: "xhs",
                name: "小红书",
                domains: ["xiaohongshu.com", "xhslink.com", "xhslink.cn"],
                userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
                useEphemeralSession: true,
                titlePatterns: [
                    #"<meta[^>]+(?:property|name)=["']og:title["'][^>]+content=["']([^"']+)["']"#,
                    #"<title[^>]*>([^<]+)</title>"#
                ],
                descPatterns: [
                    #"<meta[^>]+(?:property|name)=["'](?:og:description|description)["'][^>]+content=["']([^"']+)["']"#,
                    #""desc"\s*:\s*"([^"]{8,})""#
                ],
                videoPatterns: [
                    #"<meta[^>]+(?:property|name)=["']og:video["'][^>]+content=["']([^"']+)["']"#,
                    #"<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']og:video["']"#,
                    #""masterUrl"\s*:\s*"([^"]+)""#,
                    #"(https?:\\?(?:/|\\u002[fF]){2}[^"'\s<>\\]+\.mp4[^"'\s<>\\]*)"#
                ],
                imageArrayKey: "imageList",
                imageArrayUrlPatterns: [
                    #""urlDefault"\s*:\s*"([^"]+)""#,
                    #""url"\s*:\s*"([^"]+)""#,
                    #""urlPre"\s*:\s*"([^"]+)""#
                ],
                fallbackImagePatterns: [
                    #""urlDefault"\s*:\s*"([^"]+)""#,
                    #""urlPre"\s*:\s*"([^"]+)""#,
                    #"<meta[^>]+(?:property|name)=["']og:image["'][^>]+content=["']([^"']+)["']"#,
                    #"<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']og:image["']"#,
                    #"((?:https?:)?(?:\\/|\\u002[fF]|/){2}[^"'\s<>]*?(?:xhscdn\.com|ci\.xiaohongshu\.com|sns-webpic|sns-img)[^"'\s<>]*)"#
                ],
                excludeUrlKeywords: ["avatar", "sns-avatar", "logo", "fe-platform", "favicon", "emoticon", "qrcode"],
                maxImages: 18
            ),
            LinkPlatformRule(
                id: "douyin",
                name: "抖音",
                domains: ["douyin.com", "iesdouyin.com"],
                userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
                useEphemeralSession: true,
                titlePatterns: [
                    #"<meta[^>]+(?:property|name)=["']og:title["'][^>]+content=["']([^"']+)["']"#,
                    #"<title[^>]*>([^<]+)</title>"#
                ],
                descPatterns: [
                    #"<meta[^>]+(?:property|name)=["'](?:og:description|description)["'][^>]+content=["']([^"']+)["']"#,
                    #""desc"\s*:\s*"([^"]{6,})""#
                ],
                videoPatterns: [
                    #"<meta[^>]+(?:property|name)=["']og:video["'][^>]+content=["']([^"']+)["']"#,
                    #""play_addr"[\s\S]{0,300}?"url_list"\s*:\s*\[\s*"([^"]+)""#,
                    #"(https?:\\?(?:/|\\u002[fF]){2}[^"'\s<>\\]+\.mp4[^"'\s<>\\]*)"#
                ],
                imageArrayKey: "images",
                imageArrayUrlPatterns: [
                    #""url_list"\s*:\s*\[\s*"([^"]+)""#,
                    #""url"\s*:\s*"([^"]+)""#
                ],
                fallbackImagePatterns: [
                    #"<meta[^>]+(?:property|name)=["']og:image["'][^>]+content=["']([^"']+)["']"#
                ],
                excludeUrlKeywords: ["avatar", "logo", "favicon", "music"],
                maxImages: 18
            ),
            LinkPlatformRule(
                id: "generic",
                name: "通用网页",
                domains: [],
                userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
                useEphemeralSession: true,
                titlePatterns: [
                    #"<meta[^>]+(?:property|name)=["']og:title["'][^>]+content=["']([^"']+)["']"#,
                    #"<title[^>]*>([^<]+)</title>"#
                ],
                descPatterns: [
                    #"<meta[^>]+(?:property|name)=["'](?:og:description|description)["'][^>]+content=["']([^"']+)["']"#
                ],
                videoPatterns: [
                    #"<meta[^>]+(?:property|name)=["']og:video["'][^>]+content=["']([^"']+)["']"#,
                    #"(https?:\\?(?:/|\\u002[fF]){2}[^"'\s<>\\]+\.mp4[^"'\s<>\\]*)"#
                ],
                imageArrayKey: nil,
                imageArrayUrlPatterns: [],
                fallbackImagePatterns: [
                    #"<meta[^>]+(?:property|name)=["']og:image["'][^>]+content=["']([^"']+)["']"#,
                    #"<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']og:image["']"#
                ],
                excludeUrlKeywords: ["avatar", "logo", "favicon", "emoticon", "qrcode"],
                maxImages: 12
            )
        ]
    )
}

public struct LinkPlatformRule: Codable {
    public var id: String
    public var name: String
    public var domains: [String]
    public var userAgent: String?
    public var useEphemeralSession: Bool?
    public var titlePatterns: [String]
    public var descPatterns: [String]
    public var videoPatterns: [String]
    public var imageArrayKey: String?
    public var imageArrayUrlPatterns: [String]
    public var fallbackImagePatterns: [String]
    public var excludeUrlKeywords: [String]
    public var maxImages: Int?
}

public enum LinkInspectionResult {
    case video(URL)
    case images([UIImage], contextText: String)
    case webContent(text: String, coverImage: UIImage?)
}

/// 统一链接解析引擎（由云端下发的 LinkParsingRulesConfig 驱动，离线/拉取失败时自动沿用上次缓存）
public final class LinkParsingEngine {
    public static let shared = LinkParsingEngine()
    private init() {}

    public func fetchAndInspectLink(_ targetURL: URL) async throws -> LinkInspectionResult {
        let rulesConfig = CloudKitConfigManager.shared.activeConfig.parsedLinkRules
        let initialRule = matchRule(for: targetURL, in: rulesConfig)
        let useEphemeral = initialRule.useEphemeralSession ?? true
        let session = useEphemeral ? URLSession(configuration: .ephemeral) : URLSession.shared

        let req = makeBrowserRequest(url: targetURL, userAgent: initialRule.userAgent)
        let (data, response) = try await session.data(for: req)
        let mime = response.mimeType?.lowercased() ?? ""
        let finalURL = response.url ?? targetURL
        let ext = finalURL.pathExtension.lowercased()

        // 1. 直链视频
        if mime.contains("video") || ext == "mp4" || ext == "mov" || ext == "m4v" {
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("link_download_\(UUID().uuidString).mp4")
            try data.write(to: dest)
            return .video(dest)
        }

        // 2. 直链图片
        if mime.contains("image") || ["jpg", "jpeg", "png", "webp", "heic"].contains(ext),
           let img = UIImage(data: data) {
            return .images([img], contextText: "")
        }

        // 3. 按重定向后的最终域名重新匹配平台规则
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii),
              !html.isEmpty else {
            throw NSError(domain: "LinkParser", code: -1, userInfo: [NSLocalizedDescriptionKey: "未能读取链接页面内容"])
        }

        let rule = matchRule(for: finalURL, in: rulesConfig)
        let referer = finalURL.scheme.map { "\($0)://\(finalURL.host ?? "")/" }

        let ogTitle = extractFirstMatch(in: html, patterns: rule.titlePatterns) ?? ""
        let ogDesc = extractFirstMatch(in: html, patterns: rule.descPatterns) ?? ""
        let combinedMeta = [ogTitle, ogDesc]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "小红书" && !$0.contains("安全验证") && !$0.contains("你的生活指南") }
            .joined(separator: "\n")

        // 3a. 视频提取
        if let videoURLString = extractFirstMatch(in: html, patterns: rule.videoPatterns),
           let videoURL = URL(string: upgradeURLString(unescapeJSONURL(videoURLString))) {
            if let (vData, vResp) = try? await session.data(for: makeBrowserRequest(url: videoURL, referer: referer, userAgent: rule.userAgent)),
               (vResp as? HTTPURLResponse)?.statusCode ?? 500 < 400,
               vData.count > 10_000 {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("link_video_\(UUID().uuidString).mp4")
                try vData.write(to: dest)
                return .video(dest)
            }
        }

        // 3b. 组图提取：优先使用括号配对提取指定 JSON 数组（如小红书 imageList），无命中再回退全页规则
        var rawImageCandidates: [String] = []
        if let arrayKey = rule.imageArrayKey, !arrayKey.isEmpty,
           let chunk = extractJSONArray(in: html, key: arrayKey) {
            for pat in rule.imageArrayUrlPatterns {
                rawImageCandidates.append(contentsOf: extractAllMatches(in: chunk, pattern: pat))
            }
        }
        if rawImageCandidates.isEmpty {
            for pat in rule.fallbackImagePatterns {
                rawImageCandidates.append(contentsOf: extractAllMatches(in: html, pattern: pat))
            }
        }

        let maxCount = max(1, rule.maxImages ?? 18)
        var seenAssetKeys = Set<String>()
        var targetImageURLs: [URL] = []

        for rawStr in rawImageCandidates {
            let clean = upgradeURLString(unescapeJSONURL(rawStr))
            guard !clean.isEmpty,
                  !rule.excludeUrlKeywords.contains(where: { clean.localizedCaseInsensitiveContains($0) }),
                  let imgURL = URL(string: clean) else { continue }

            let lastSegment = imgURL.lastPathComponent.components(separatedBy: "!").first ?? ""
            let baseKey: String
            if !lastSegment.isEmpty && lastSegment.count >= 12 {
                baseKey = lastSegment
            } else {
                let withoutScheme = clean
                    .replacingOccurrences(of: "https://", with: "")
                    .replacingOccurrences(of: "http://", with: "")
                baseKey = withoutScheme
                    .components(separatedBy: "?").first?
                    .components(separatedBy: "!").first ?? withoutScheme
            }
            guard !seenAssetKeys.contains(baseKey) else { continue }
            seenAssetKeys.insert(baseKey)

            targetImageURLs.append(imgURL)
            if targetImageURLs.count >= maxCount { break }
        }

        if !targetImageURLs.isEmpty {
            let indexedImages = await withTaskGroup(of: (Int, UIImage?).self) { group in
                for (idx, imgURL) in targetImageURLs.enumerated() {
                    let req = makeBrowserRequest(url: imgURL, referer: referer, userAgent: rule.userAgent)
                    group.addTask {
                        guard let (imgData, imgResp) = try? await session.data(for: req),
                              (imgResp as? HTTPURLResponse)?.statusCode ?? 500 < 400,
                              let uiImg = UIImage(data: imgData) else {
                            return (idx, nil)
                        }
                        return (idx, uiImg)
                    }
                }
                var results: [(Int, UIImage)] = []
                for await (idx, img) in group {
                    if let img { results.append((idx, img)) }
                }
                return results.sorted { $0.0 < $1.0 }.map { $0.1 }
            }

            if !indexedImages.isEmpty {
                return .images(indexedImages, contextText: combinedMeta)
            }
        }

        if !combinedMeta.isEmpty {
            return .webContent(text: combinedMeta, coverImage: nil)
        }

        throw NSError(domain: "LinkParser", code: -2, userInfo: [NSLocalizedDescriptionKey: "平台触发登录或反爬验证，未获取到图文或视频；请复制带菜名的完整分享文案或保存图片/视频后导入"])
    }

    private func matchRule(for url: URL, in config: LinkParsingRulesConfig) -> LinkPlatformRule {
        let host = (url.host ?? "").lowercased()
        if let matched = config.platforms.first(where: { rule in
            rule.domains.contains { host.contains($0.lowercased()) }
        }) {
            return matched
        }
        return config.platforms.first(where: { $0.id == "generic" || $0.domains.isEmpty })
            ?? LinkParsingRulesConfig.default.platforms.last!
    }

    private func makeBrowserRequest(url: URL, referer: String? = nil, userAgent: String? = nil) -> URLRequest {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue(
            userAgent ?? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,image/*,video/*;q=0.8,*/*;q=0.7", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh-Hans;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let referer {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        }
        return req
    }

    private func unescapeJSONURL(_ s: String) -> String {
        s.replacingOccurrences(of: "\\u002F", with: "/")
            .replacingOccurrences(of: "\\u002f", with: "/")
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private func upgradeURLString(_ s: String) -> String {
        if s.hasPrefix("//") { return "https:" + s }
        if s.hasPrefix("http://") { return "https://" + s.dropFirst(7) }
        return s
    }

    private func extractJSONArray(in text: String, key: String) -> String? {
        guard let keyRange = text.range(of: "\"\(key)\"") else { return nil }
        let afterKey = text[keyRange.upperBound...]
        guard let openBracket = afterKey.firstIndex(of: "[") else { return nil }

        var depth = 0
        var inString = false
        var escaped = false
        var idx = openBracket

        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" && inString {
                escaped = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "[" { depth += 1 }
                else if ch == "]" {
                    depth -= 1
                    if depth == 0 { return String(text[openBracket...idx]) }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private func extractFirstMatch(in text: String, patterns: [String]) -> String? {
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            if let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: text) {
                return String(text[range])
            }
        }
        return nil
    }

    private func extractAllMatches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { m in
            guard m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }
}

