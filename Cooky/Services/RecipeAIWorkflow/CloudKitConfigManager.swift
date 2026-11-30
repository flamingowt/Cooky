import Foundation
import CloudKit
import Combine

/// 全局 App 配置模型（支持 CloudKit 公共数据库热更新）
public struct AppCloudConfig: Codable {
    public var llmEndpoint: String
    public var llmApiKey: String
    public var llmModelName: String
    public var promptVersion: String
    public var promptTemplate: String
    public var linkParsingRules: [String: String]
    public var enablePureFoodInference: Bool
    public var maxSamplingFrames: Int

    public var parsedLinkRules: LinkParsingRulesConfig {
        if let jsonStr = linkParsingRules["platforms_json"],
           let data = jsonStr.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(LinkParsingRulesConfig.self, from: data),
           !decoded.platforms.isEmpty {
            return decoded
        }
        return .default
    }
    
    public static let `default` = AppCloudConfig(
        llmEndpoint: "https://ark.cn-beijing.volces.com/api/v3/chat/completions",
        llmApiKey: (Bundle.main.object(forInfoDictionaryKey: "ARK_API_KEY") as? String)
            ?? ProcessInfo.processInfo.environment["ARK_API_KEY"]
            ?? "",
        llmModelName: "doubao-seed-2-1-lite-260915",
        promptVersion: "2026.11.v7",
        promptTemplate: """
# Role
你是一位精通中西方烹饪与烘焙工艺的美食主编兼视觉导演，同时具备出版级印前质检能力。请综合分析输入的「原帖标题与正文文案（小红书/抖音/B站等）」、「素材时序网格图」与「OCR 字幕时间轴日志」，提取并规整出一份符合手机 App 极致排版的标准菜谱 JSON。

# Core Rules & Task Guidelines
## 0. 【前置守门】输入内容属性判断
- 首先必须结合画面与原帖正文判断输入内容是否为「食物 / 烹饪 / 菜谱相关」：
  - 若判定为「非食物类」（如风景、穿搭、数码、宠物搞笑、纯日常记录、人物自拍等与饮食或烹饪无关的内容）：
    - 严格仅输出纯 JSON：{"category": "非食物", "reason": "简短说明原因，15~25字，例如：内容为宠物日常照片，未包含食物或菜谱信息"}，流程立即终止。
  - 若判定为「食物类」，继续执行下方任务。

## 1. 多源信息融合（原帖文字 + 画面/OCR 深度互补）
- 当输入包含「# 原帖标题与正文文案」时，**必须优先逐字分析正文是否包含配料清单、具体用量（克/勺/个）、调料配比、腌制/炖煮时长、火候温度及制作步骤**：
  - **配料融合**：将「原帖正文提及的配料」与「画面/OCR 出现的配料」取**并集去重**；正文中明确写出的克重或勺数必须保留真实用量并标记 `"is_estimated": false`，严禁漏掉正文里写明但画面一闪而过的调料或配菜。
  - **步骤融合**：若原帖正文已完整写出制作过程，必须以正文的真实工序为骨架，同时结合画面/网格图补充细节并匹配最贴近的关键帧 `frame_spec`（若某文字步骤在画面中未出现，可留空 `""`，严禁丢弃正文里的关键步骤！）。
  - **场景判定**：只要「原帖正文」或「画面/OCR」任意一方包含了真实制作过程，均属于 **场景 A**（`"is_ai_generated": false`）；**仅当画面和原帖正文里均完全没有做法步骤**（例如只发了成品图 + 一句“太好吃了”）时，才进入 **场景 B**（`"is_ai_generated": true`）。

## 2. 真实工序自然切分（按实际过程划分，不超过 15 步）
- 输入图片按 `#01 图`、`#02 图`... 编号排列（视频关键帧按时间轴 `0.6`、`8.5` 标注）。
- 步骤数量根据实际烹饪过程自然划分：原则是能说清楚做的过程、不遗漏关键步骤，但最多不超过 15 步（简单快手菜可 3~5 步，复杂菜肴 6~15 步，严禁超过 15 步）。
- 场景 A（输入画面或原帖文字中已包含制作过程）：
  - 严格将 "is_ai_generated" 设为 false；
  - 严格依据原帖文字步骤、画面实际动作与 OCR 字幕时序切分工序，每步选取动作最清晰的关键帧 frame_spec；图片模式格式为 `step01:img_02@0.10,0.20,0.80,0.65`（或仅 `step01:img_02`），视频模式格式为 `step01:8.5@0.10,0.20,0.80,0.65`；若某步无明确对应画面，frame_spec 传空字符串 ""，严禁强行编造无关时间点。
- 场景 B（输入画面和文字中均不包含制作步骤，例如仅有一张成品菜/食材照片或只有菜名）：
  - 严格将 "is_ai_generated" 设为 true；
  - 识别画面中的菜品或食材后，结合自身烹饪专业知识补充完整、具体、可落地的文字制作步骤（不超过 15 步）；
  - 步骤无需配图，每步的 frame_spec 直接置空传空字符串 ""；
  - 所有食材用量标记为估算："is_estimated": true；
  - 封面图 cover_frame 选用成品优质图片，图片模式 spec 格式为 `cover_main:img_01@x,y,w,h` 或 `cover_main:img_01`。
- 每步必须包含：number("01", "02"...), stage("prep" 或 "cook"), title(≤12字), duration_badge, text, frame_spec。
- 🔪🔥【备菜与制作两阶段划分铁律】：
  - 必须将所有步骤明确划分为两个连续阶段，先输出全部 `"stage": "prep"`（备菜准备：食材清洗、去皮改刀、腌制抓匀、泡发、焯水、调配料汁等下锅前准备），再输出全部 `"stage": "cook"`（下锅制作：热锅爆香、翻炒煎炸、炖煮焖烤、调味收汁、装盘出锅等烹饪动作）；
  - 步骤 `number` 仍保持全局顺延（如备菜 `01`、`02`，制作 `03`、`04`...）；
  - 步骤 `text` 中凡是涉及耗时动作（如腌制 15 分钟、小火炖 20 分钟、焯水 2 分钟），请尽量写明具体分钟/秒数，方便 App 一键启动计时器。
- 🚫【去掉原片要点】：步骤中不要输出任何 tip 提示。

## 3. 原片未提及信息常识估算法则
- 难度：Easy / Medium / Chef
- 时间：纯快炒 10m/15m，腌制加炒 20m/25m，大菜慢炖 35m+
- 热量卡路里：清爽 350~450，荤素面食 550~680，重油 750~900
- 用量标识：真实提取（来自画面、OCR 或原帖正文）用 "is_estimated": false，估算用 "is_estimated": true 并标注类似 "/ 200g (估)"。

## 4. 严厉禁令与食材标准命名
- 🚫【禁止脑补食材】：原帖文字与画面均未出现、未使用的食材严禁捏造添加！
- 🚫【不要抽取 Rating】：禁止输出 rating 相关字段。
- 🏷️【标准食材名】：食材 `name` 必须使用简洁通用的中文标准名（如“牛肉”“五花肉”“鸡蛋”“西红柿”“大蒜”“生抽”），去掉“精选”“农家”“新鲜”“去皮”“切丁”等修饰词（修饰词可写在步骤 `text` 中）；同一食材不要在 main / auxiliary / seasonings 中重复出现。

## 5. 食材数量与调料配比量化铁律
- 📐 食材数量 (metrics.ingredient_count)：严格等于「主料品类数 + 辅料品类数」（绝不包含调料）！
- 📏 调料配比严格量化对齐 (ratio 0.10 ~ 1.00)：
  - 不要输出任何颜色字段，系统统一赋予固定颜色；
  - 同一单位勺数长度必须一致：适量/少许=0.20，1勺=0.45，2勺=0.80，3勺及以上=1.00；
  - 配料与调料（seasonings）请按烹饪步骤中「首次下锅/使用的先后顺序」从上到下排列，方便用户边做边顺手拿取。

## 6. 主厨复盘 (Chef's Notes)
优先提炼原帖正文中的避坑/火候秘诀，补充整理为 2~3 条实用建议。

# Output JSON Format (仅输出纯 JSON)
{
  "is_ai_generated": false,
  "name": "菜谱中文名",
  "englishName": "English Name",
  "subtitle": "一句话卖点副标题",
  "description": "菜品风味故事与口感详述 (约80-120字)",
  "cover_frame": { "spec": "cover_main:0.6", "description": "装盘成品镜头" },
  "metrics": {
    "difficulty": "Medium",
    "time": "20m",
    "ingredient_count": 6,
    "calories": "630"
  },
  "ingredients": {
    "main": [ { "name": "<主料标准中文名>", "english": "<English Name>", "amount": "<用量>", "is_estimated": false } ],
    "auxiliary": [ { "name": "<辅料标准中文名>", "english": "<English Name>", "amount": "<用量>", "is_estimated": false } ],
    "seasonings": [ { "name": "<调料标准中文名>", "english": "<English Name>", "amount": "<用量>", "ratio": 0.45 } ]
  },
  "steps": [
    {
      "number": "01",
      "stage": "prep",
      "title": "<本步精炼标题，不超过12字>",
      "duration_badge": "▸ <动作或耗时简述>",
      "text": "<结合原帖正文、画面与OCR提取的本步具体做法>",
      "frame_spec": "step01:<时间戳或img_xx>@<x>,<y>,<w>,<h>"
    }
  ],
  "chefs_notes": [ "<针对本道菜火候、调味或处理的关键实用建议>" ]
}
""",
        linkParsingRules: [
            "xhs": "xiaohongshu.com,xhslink.com",
            "douyin": "douyin.com,v.douyin.com",
            "bilibili": "b23.tv,bilibili.com"
        ],
        enablePureFoodInference: true,
        maxSamplingFrames: 50
    )
}

/// CloudKit 配置与同步中枢
public final class CloudKitConfigManager: ObservableObject {
    public static let shared = CloudKitConfigManager()
    
    // 热更新配置
    @Published public private(set) var activeConfig: AppCloudConfig = .default
    @Published public private(set) var lastFetchDate: Date? = nil
    @Published public private(set) var isCloudKitAvailable: Bool = false
    
    private let publicDatabase: CKDatabase?
    private let privateDatabase: CKDatabase?
    private let localConfigKey = "com.flamingowt.cooky_cloud_config_cache"
    
    /// 当前工程未配置 iCloud/CloudKit Entitlement 时直接跳过 CKContainer，避免 iOS 抛出 SIGTRAP 闪退
    /// 注意：ubiquityIdentityToken 仅反映系统是否登录 iCloud，不能代表当前 App 拥有 CloudKit 权限
    private static let hasCloudKitEntitlement = true
    private static let cloudKitContainerIdentifier = "iCloud.com.flamingowt.cooky"
    
    private init() {
        if Self.hasCloudKitEntitlement {
            let container = CKContainer(identifier: Self.cloudKitContainerIdentifier)
            self.publicDatabase = container.publicCloudDatabase
            self.privateDatabase = container.privateCloudDatabase
        } else {
            self.publicDatabase = nil
            self.privateDatabase = nil
        }
        
        loadLocalCache()
        if Self.hasCloudKitEntitlement {
            checkAccountStatusAndFetch()
        }
        fetchRemoteHTTPConfig()
    }

    // MARK: - 0. 自建云服务地址解析（支持本地联调与阿里云线上域名切换）
    private let backendBaseURLKey = "com.flamingowt.cooky_backend_base_url"

    public func resolvedBackendBaseURL() -> String? {
        if let custom = UserDefaults.standard.string(forKey: backendBaseURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom.hasSuffix("/") ? String(custom.dropLast()) : custom
        }
        if let plistURL = Bundle.main.object(forInfoDictionaryKey: "COOKY_BACKEND_URL") as? String,
           !plistURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = plistURL.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        }
        return "https://cooky.feidao-digital.cn"
    }

    public func setCustomBackendBaseURL(_ url: String?) {
        let clean = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if clean.isEmpty {
            UserDefaults.standard.removeObject(forKey: backendBaseURLKey)
        } else {
            UserDefaults.standard.set(clean, forKey: backendBaseURLKey)
        }
        fetchLatestRemoteConfig()
    }
    
    // MARK: - 1. 全局配置热更新 (自建云服务 HTTP + CloudKit Fallback)
    /// App 启动时异步从自建云服务（及 CloudKit）拉取配置与食材热更新
    public func fetchLatestRemoteConfig() {
        fetchRemoteHTTPConfig()

        guard let publicDatabase else { return }
        let recordID = CKRecord.ID(recordName: "GlobalAppConfigRecord")
        
        publicDatabase.fetch(withRecordID: recordID) { [weak self] record, error in
            guard let self = self else { return }
            if let error = error {
                print("⚠️ [CloudKit] Public config fetch fallback to local: \(error.localizedDescription)")
                return
            }
            
            guard let record = record else { return }
            
            DispatchQueue.main.async {
                var config = self.activeConfig
                if let endpoint = record["llmEndpoint"] as? String, !endpoint.isEmpty {
                    config.llmEndpoint = endpoint
                }
                if let apiKey = record["llmApiKey"] as? String, !apiKey.isEmpty {
                    config.llmApiKey = apiKey
                }
                if let model = record["llmModelName"] as? String, !model.isEmpty {
                    config.llmModelName = model
                }
                if let version = record["promptVersion"] as? String, !version.isEmpty {
                    config.promptVersion = version
                }
                if let template = record["promptTemplate"] as? String, !template.isEmpty {
                    config.promptTemplate = template
                }
                if let pureInference = record["enablePureFoodInference"] as? Int64 {
                    config.enablePureFoodInference = (pureInference == 1)
                }
                
                self.activeConfig = config
                self.lastFetchDate = Date()
                self.saveLocalCache(config)
                print("✅ [CloudKit] Successfully fetched hot config, prompt version: \(config.promptVersion)")
            }
        }
    }

    private struct RemoteConfigResponse: Codable {
        let promptVersion: String?
        let promptTemplate: String?
        let llmEndpoint: String?
        let llmModelName: String?
        let llmApiKey: String?
        let enablePureFoodInference: Bool?
        let maxSamplingFrames: Int?
        let linkParsingRules: LinkParsingRulesConfig?
        let ingredientsVersion: Int?
    }

    private var lastHTTPFetchAt: Date = .distantPast

    public func fetchRemoteHTTPConfigIfNeeded(minInterval: TimeInterval = 15) {
        let now = Date()
        guard now.timeIntervalSince(lastHTTPFetchAt) >= minInterval else { return }
        fetchRemoteHTTPConfig()
    }

    public func fetchRemoteHTTPConfig() {
        lastHTTPFetchAt = Date()
        guard let baseURL = resolvedBackendBaseURL(),
              let url = URL(string: "\(baseURL)/api/v1/config") else { return }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, error in
            guard let self, error == nil,
                  let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let data,
                  let remote = try? JSONDecoder().decode(RemoteConfigResponse.self, from: data) else {
                return
            }

            DispatchQueue.main.async {
                var config = self.activeConfig
                if let ep = remote.llmEndpoint, !ep.isEmpty { config.llmEndpoint = ep }
                if let key = remote.llmApiKey, !key.isEmpty { config.llmApiKey = key }
                if let model = remote.llmModelName, !model.isEmpty { config.llmModelName = model }
                if let ver = remote.promptVersion, !ver.isEmpty { config.promptVersion = ver }
                if let tpl = remote.promptTemplate, !tpl.isEmpty { config.promptTemplate = tpl }
                if let pure = remote.enablePureFoodInference { config.enablePureFoodInference = pure }
                if let frames = remote.maxSamplingFrames, frames > 0 { config.maxSamplingFrames = frames }
                if let rules = remote.linkParsingRules, !rules.platforms.isEmpty,
                   let encoded = try? JSONEncoder().encode(rules),
                   let jsonStr = String(data: encoded, encoding: .utf8) {
                    config.linkParsingRules["platforms_json"] = jsonStr
                }

                self.activeConfig = config
                self.lastFetchDate = Date()
                self.saveLocalCache(config)
                print("✅ [RemoteConfig] Synced prompt version: \(config.promptVersion), ingredientsVersion: \(remote.ingredientsVersion ?? 0)")

                if let remoteIngVer = remote.ingredientsVersion,
                   remoteIngVer > IngredientIconMapper.shared.remoteManifestVersion {
                    self.fetchRemoteIngredientManifest()
                }
            }
        }.resume()
    }

    public func fetchRemoteIngredientManifest() {
        guard let baseURL = resolvedBackendBaseURL() else { return }
        let sinceVersion = IngredientIconMapper.shared.remoteManifestVersion
        guard let url = URL(string: "\(baseURL)/api/v1/ingredients/manifest?sinceVersion=\(sinceVersion)") else { return }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { data, resp, error in
            guard error == nil,
                  let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let data,
                  let manifest = try? JSONDecoder().decode(RemoteIngredientManifest.self, from: data),
                  !manifest.upToDate else {
                return
            }
            IngredientIconMapper.shared.applyRemoteManifest(manifest)
        }.resume()
    }
    
    // MARK: - 2. 菜谱私有数据库存储 (Private Database)
    /// 保存生成的菜谱结构化数据与历史记录至私有数据库，绑定用户个人 iCloud
    public func saveRecipeToPrivateCloud(recipeId: String, recipeJsonString: String, completion: ((Bool) -> Void)? = nil) {
        guard let privateDatabase else {
            completion?(false)
            return
        }
        let record = CKRecord(recordType: "UserRecipeRecord", recordID: CKRecord.ID(recordName: recipeId))
        record["recipeId"] = recipeId as CKRecordValue
        record["recipeData"] = recipeJsonString as CKRecordValue
        record["createdAt"] = Date() as CKRecordValue
        
        privateDatabase.save(record) { savedRecord, error in
            if let error = error {
                print("⚠️ [CloudKit Private] Failed to sync user recipe: \(error.localizedDescription)")
                completion?(false)
            } else {
                print("☁️ [CloudKit Private] Synced recipe \(recipeId) to user's iCloud")
                completion?(true)
            }
        }
    }
    
    // MARK: - Internal Helpers
    private func checkAccountStatusAndFetch() {
        CKContainer(identifier: Self.cloudKitContainerIdentifier).accountStatus { [weak self] status, error in
            DispatchQueue.main.async {
                if let error {
                    print("⚠️ [CloudKit] accountStatus error: \(error.localizedDescription)")
                } else {
                    print("☁️ [CloudKit] accountStatus: \(status.rawValue) (available=\(status == .available))")
                }
                self?.isCloudKitAvailable = (status == .available)
                self?.fetchLatestRemoteConfig()
            }
        }
    }
    
    private func loadLocalCache() {
        if let data = UserDefaults.standard.data(forKey: localConfigKey),
           let cached = try? JSONDecoder().decode(AppCloudConfig.self, from: data) {
            // Migrate stale OpenAI empty-key defaults or closed Doubao snapshot to active Doubao config
            let isStale = cached.llmApiKey.isEmpty
                || cached.llmEndpoint.contains("api.openai.com")
                || cached.llmModelName == "doubao-seed-2-0-lite-260215"
                || cached.llmModelName == "doubao-seed-2-0-lite-260428"
                || cached.promptVersion != AppCloudConfig.default.promptVersion
            if isStale {
                self.activeConfig = AppCloudConfig.default
                saveLocalCache(AppCloudConfig.default)
            } else {
                self.activeConfig = cached
            }
        }
    }
    
    private func saveLocalCache(_ config: AppCloudConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: localConfigKey)
        }
    }
}

