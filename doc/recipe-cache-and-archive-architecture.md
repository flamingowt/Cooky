# Cooky AI 菜谱解析缓存、大模型日志落盘与 NAS 媒体归档技术方案

> **文档定位**：飞岛科技 · Cooky 菜谱解析低成本后端架构设计留底文档。
> **适用阶段**：上线冷启动至 DAU 1 万 ~ 3 万（基于现有 99 元/年阿里云 ECS + 绿联 NAS，**0 额外云服务费用**）。
> **核心目标**：
> 1. 大模型每次请求的输入（原帖文案、OCR 文本）与输出 JSON 全量落盘，支持在飞岛中台实时查看与人工纠偏；
> 2. 同一内容链接全局共享缓存，**彻底避免重复调用大模型（0 重复 Token、秒级出结果）**；
> 3. 菜谱图片与视频资产永久归档至本地绿联 NAS，不撑爆 99 元 ECS 的 3 Mbps 带宽与 40 GB 磁盘。

---

## 一、现有资源容量评估与技术选型结论

### 1.1 99 元/年阿里云 ECS 承载边界（2 vCPU / 2 GiB / 3 Mbps / 40 GB）

ECS 的真实瓶颈是 **3 Mbps 公网带宽（峰值约 375 KB/s）**，而非 CPU 与内存：

| 业务负载 | 单次响应体积 | 3 Mbps 并发上限 | 估算可支撑规模 |
| :--- | :--- | :--- | :--- |
| **纯文本 JSON**（配置下发、埋点、URL 菜谱缓存） | 5 ~ 10 KB | ~40 QPS | **DAU 10,000 ~ 30,000** |
| **直接托管/分发菜谱图片**（封面 + 步骤图） | 800 KB ~ 1.5 MB | ~0.3 QPS | **同时 3 人刷图即跑满卡死** |

- **磁盘估算**（40 GB 系统盘，可用约 28 GB）：单条 LLM 文本输入 + 菜谱 JSON 约 10 KB，**存 100 万条仅占 ~10 GB**；若存原视频/原图则很快耗尽。

### 1.2 组件选型结论（为什么现阶段全部 0 额外成本）

| 候选组件 | 结论 | 原因与替代方案 |
| :--- | :--- | :--- |
| **阿里云 SLS（日志服务）** | ❌ **不开** | 按写入流量 + 索引 + 存储持续计费，且不支持高效的 URL 精确缓存命中与后台纠偏；直接落 **ECS SQLite**（0 元）+ 90 天冷数据归档至 **绿联 NAS** 即可。 |
| **阿里云 OSS + CDN** | ❌ **暂不开** | 采用「图与文分离」架构：个人菜谱存手机本地 + **CloudKit Private**（用户自有 iCloud 空间，0 成本）；URL 缓存仅下发纯文本 JSON，图片由客户端从原站直拉或走 CloudKit Public 兜底。 |
| **CloudKit Public Database** | ⚠️ **仅作可选图片兜底，不做主缓存** | 苹果免费额度大且带全球 CDN，适合作为原帖删除后的压缩图兜底；但未登录 iCloud 无法写入、国内偶发超时、中台后台不方便直接运营审核与跨平台复用，因此**主缓存与日志必须落在 ECS SQLite**。 |
| **绿联 NAS** | ✅ **媒体资产永久仓库 + 冷数据归档** | 利用家庭宽带 300M~1000M 下行与数 TB 硬盘，异步拉取归档所有图片/视频与历史日志，供中台切「绿联 NAS 历史库」随时回溯预览。 |

---

## 二、核心架构与全链路时序

```mermaid
flowchart TD
    A["用户复制分享链接（小红书/抖音/B站）"] --> B["手机端请求链接并完成 302 重定向<br/>拿到 finalURL（含新鲜 xsec_token）"]
    B --> C["提取永久归一化内容 Key<br/>(如 xhs:66a8f12b... / douyin:7421... / bili:BV1...)"]
    C --> D{"查 ECS 缓存<br/>GET /api/v1/recipes/cache?key=..."}

    D -- "命中 (Hit)" --> E["ECS 返回纯文本菜谱 JSON (5KB)<br/>0 大模型调用 · 耗时 <100ms"]
    E --> F["手机端用刚拉到的原站图/视频<br/>按 JSON 中 frame_spec 本地裁图入库"]

    D -- "未命中 (Miss)" --> G["端侧抽帧/拼图/OCR + 拼接原帖正文<br/>调用大模型生成结构化菜谱 JSON"]
    G --> H["异步上报 ECS 落盘<br/>POST /api/v1/recipes/cache<br/>(输入文案/OCR + 输出 JSON + 新鲜链接)"]
    G --> I["后台静默上传压缩后封面+步骤图包 (~200KB)<br/>至 ECS 临时中转区 /uploads/temp_archive"]

    H --> J["飞岛中台「AI 解析内容与缓存库」<br/>实时查看输入/输出 · 人工纠偏修正"]
    I --> K["绿联 NAS 每 1~2 分钟轮询同步<br/>拉走压缩图包 + 用千兆下行抓原图/原视频落盘"]
    K --> L["NAS 确认落盘后回调 ACK<br/>ECS 自动清理临时图包，保持磁盘轻盈"]
```

---

## 三、小红书短链与 `xsec_token` 过期问题专项解法

### 3.1 解决「每次分享短链和 `xsec_token` 都不同导致无法命中缓存」

**铁律：绝对不用原始短链或带 `xsec_token` 的完整 URL 做缓存 Key，必须提取平台永久唯一的资源 ID。**

| 平台 | 原始分享/落地链接示例 | 归一化永久缓存 Key (`url_key`) |
| :--- | :--- | :--- |
| **小红书** | `xhslink.com/a/xxx` → `xiaohongshu.com/explore/66a8f12b000000001e03a1b2?xsec_token=...` | `xhs:66a8f12b000000001e03a1b2`（提取 `/explore/` 或 `/discovery/item/` 后 24 位十六进制 ID） |
| **抖音** | `v.douyin.com/xxx` → `douyin.com/video/7421983123456789012?...` | `douyin:7421983123456789012`（提取 `/video/` 或 `/note/` 后数字 ID） |
| **B 站** | `b23.tv/xxx` → `bilibili.com/video/BV1xx411c7mD?...` | `bili:BV1xx411c7mD`（提取 `BV` 号） |
| **其他网页** | `xiachufang.com/recipe/12345/?utm_source=...` | 剥离 `utm_*`、`xsec_*`、`share_*` 等追踪参数后取 `url:<sha256(host+path)>` |

> **效果**：10,000 个用户分别生成 10,000 条不同的 `xhslink` 短链和 `xsec_token`，重定向后全部归一化为同一个 `xhs:<note_id>`，缓存命中率 100%。

### 3.2 解决「`xsec_token` 过期导致拉不到图」

1. **C 端用户 B 命中缓存拉图（天然不过期）**：
   - 用户 B 刚从小红书点分享复制的链接，**自带用户 B 刚刚生成、热乎未过期的 `xsec_token`**。
   - 用户 B 用自己的新鲜链接拉取小红书页面图/视频，同时用提取出的 `xhs:<note_id>` 命中 ECS 的 JSON 缓存，直接在本地裁图保存（**完全跳过 OCR 和大模型**），不受用户 A 历史 token 过期影响。
2. **绿联 NAS 永久归档（双轨制，彻底避开 token 过期与反爬）**：
   - **主轨（最稳，推荐优先实现）**：用户 A 解析完成后，客户端在后台静默把**已经裁切好的 1 张封面（~40 KB）+ 5~8 张步骤图（~25 KB/张，整道菜总计 ~200 KB）**上传至 ECS 临时区；绿联 NAS 每 1~2 分钟拉走落盘并发送 ACK 通知 ECS 立即删除临时文件。此方式 **100% 不受 `xsec_token` 过期和平台反爬影响**，且同时覆盖相机拍照/相册导入的纯本地菜谱。
   - **辅轨（原视频/原图归档，可选）**：用户 A 上报缓存时附带刚拿到的新鲜 `finalURL` 和直链 `mediaUrls`，绿联 NAS 每 1~2 分钟高频拉取并用家里千兆下行下载原图/原视频落盘；若偶发过期失败，下次用户 B 分享同一篇笔记时，自动用用户 B 的新 `xsec_token` 刷新队列触发 NAS 补录重试。
3. **防原帖删除的 C 端图片兜底（0 元扩展）**：
   - 可选让用户 A 将 ~200 KB 的压缩封面+步骤图顺手作为 `CKAsset` 写入 **CloudKit Public Database**（按 `xhs:<note_id>` 索引）。当未来某天原帖被删、用户 B 拉不到原站图时，自动从 CloudKit Public 兜底读图（走苹果全球 CDN，0 服务器成本）。

---

## 四、数据库表结构设计（SQLite @ `/opt/Cooky/cooky-admin/data/cooky.db`）

### 4.1 `recipe_url_cache`（URL 归一化菜谱缓存表）

```sql
CREATE TABLE IF NOT EXISTS recipe_url_cache (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  url_key TEXT NOT NULL UNIQUE,           -- 归一化永久 Key，如 xhs:66a8f12b...
  platform TEXT NOT NULL DEFAULT '',      -- xhs / douyin / bilibili / web
  source_url TEXT NOT NULL DEFAULT '',    -- 最新一次带新鲜 token 的落地 URL
  dish_name TEXT NOT NULL DEFAULT '',     -- 菜名（便于中台搜索）
  prompt_version TEXT NOT NULL DEFAULT '',-- 生成该缓存的 Prompt 版本
  recipe_json TEXT NOT NULL,              -- 完整结构化菜谱 JSON（含 frame_spec）
  context_text TEXT NOT NULL DEFAULT '',  -- 原帖标题与正文文案
  hit_count INTEGER NOT NULL DEFAULT 0,   -- 缓存命中复用次数（直接衡量省下的大模型次数）
  is_manual_edited INTEGER NOT NULL DEFAULT 0, -- 是否经过人工纠偏锁定（锁定后不被自动覆盖）
  media_archived INTEGER NOT NULL DEFAULT 0,   -- 0=未归档 1=已归档至 NAS
  last_hit_at TEXT,
  created_at TEXT NOT NULL DEFAULT (datetime('now')),
  updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS idx_recipe_cache_platform ON recipe_url_cache(platform);
CREATE INDEX IF NOT EXISTS idx_recipe_cache_hits ON recipe_url_cache(hit_count DESC);
```

### 4.2 `llm_parse_logs`（大模型请求输入与输出审计日志表）

```sql
CREATE TABLE IF NOT EXISTS llm_parse_logs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  app_id TEXT NOT NULL DEFAULT 'cooky',
  device_id TEXT NOT NULL DEFAULT '',
  url_key TEXT NOT NULL DEFAULT '',       -- 关联缓存 Key（非链接导入可为空）
  kind TEXT NOT NULL DEFAULT '',          -- link / video / images / text
  prompt_version TEXT NOT NULL DEFAULT '',
  model_name TEXT NOT NULL DEFAULT '',
  cache_hit INTEGER NOT NULL DEFAULT 0,   -- 1=命中缓存跳过大模型 0=真实调用大模型
  input_context_text TEXT NOT NULL DEFAULT '', -- 喂给大模型的原帖文案
  input_ocr_text TEXT NOT NULL DEFAULT '',     -- 喂给大模型的 OCR 时间轴文本
  output_json TEXT NOT NULL DEFAULT '',        -- 大模型原始输出 JSON
  status TEXT NOT NULL DEFAULT 'completed',    -- completed / nonFood / failed
  error_message TEXT NOT NULL DEFAULT '',
  duration_ms INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS idx_llm_logs_created ON llm_parse_logs(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_llm_logs_url_key ON llm_parse_logs(url_key);
```

### 4.3 `media_archive_tasks`（ECS 临时中转 → 绿联 NAS 媒体归档队列）

```sql
CREATE TABLE IF NOT EXISTS media_archive_tasks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  url_key TEXT NOT NULL,                  -- 归档目录标识，如 xhs_66a8f12b... 或 local_<uuid>
  source_url TEXT NOT NULL DEFAULT '',    -- 带新鲜 token 的原帖 URL
  media_urls_json TEXT NOT NULL DEFAULT '[]', -- 提取出的原图/原视频直链列表
  temp_bundle_path TEXT NOT NULL DEFAULT '',  -- ECS 临时压缩图包路径（NAS 拉走后删除）
  status TEXT NOT NULL DEFAULT 'pending', -- pending / archived / failed / cleaned
  nas_archive_path TEXT NOT NULL DEFAULT '',  -- NAS 本地落盘路径
  retry_count INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL DEFAULT (datetime('now')),
  updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS idx_media_archive_status ON media_archive_tasks(status);
```

---

## 五、接口设计与飞岛中台能力规划

### 5.1 客户端接口
- `GET /api/v1/recipes/cache?key=xhs:66a8f12b...`
  - 命中时返回 `{ hit: true, recipeJson, promptVersion, isManualEdited }`，并自动 `hit_count += 1`、更新 `last_hit_at`。
- `POST /api/v1/recipes/cache`
  - 大模型解析结束后异步上报：写入 `llm_parse_logs`；若带 `url_key` 且解析成功且原缓存未被人工锁定，则写入/更新 `recipe_url_cache` 并生成一条 `media_archive_tasks`。
- `POST /api/v1/recipes/media-temp`（可选，Multipart 上传 ~200 KB 压缩步骤图包）
  - 暂存至 `/opt/Cooky/cooky-admin/uploads/temp_archive/`，供绿联 NAS 拉取后清理。

### 5.2 绿联 NAS 同步接口（`sync.js` 定时调用）
- `GET /admin/api/sync/archive-tasks?limit=20`：拉取待归档的 `recipe_url_cache`、`llm_parse_logs` 与 `media_archive_tasks`。
- `POST /admin/api/sync/archive-ack`：NAS 确认文件已落盘到本地大硬盘后回调，ECS 自动删除 `temp_bundle_path` 释放系统盘空间。

### 5.3 飞岛科技中台新增模块（Cooky 工作台 → 「AI 内容与缓存库」）
1. **缓存统计看板**：总缓存菜谱数、总缓存命中次数（直接换算节省的大模型 Token 费用）、总命中率。
2. **解析内容审计表**：支持按菜名 / `url_key` / 平台 / 状态检索，点开单条即可同屏对比 **「喂给大模型的原帖文案 + OCR 文本」** 与 **「大模型输出的菜谱 JSON」**。
3. **爆款菜谱人工纠偏**：管理员可直接在线编辑某条缓存的菜谱 JSON 并标记「人工锁定」，后续所有解析同一链接的用户立刻拿到修正后的完美菜谱。
4. **切 NAS 看原图与原视频**：在中台右上角数据源切到「绿联 NAS 历史库」时，同一界面自动关联展示 NAS 本地归档的封面、步骤图与原视频。

---

## 六、演进路线（平滑扩容，不过度设计）

| 阶段 | 日活规模 | 存储与媒体方案 | 额外月成本 |
| :--- | :--- | :--- | :--- |
| **Phase 1（当前）** | 0 ~ 10,000 DAU | ECS SQLite 存缓存与日志 + 原站拉图 + 绿联 NAS 异步归档 | **0 元**（复用现有 99 元 ECS + NAS） |
| **Phase 2（成长期）** | 10,000 ~ 50,000 DAU | 热门菜谱压缩图同步至 CloudKit Public 或 Cloudflare R2（10 GB 免费 + 0 出口流量费）做防失效兜底 | **0 ~ 20 元/月** |
| **Phase 3（规模化）** | 50,000+ DAU | SQLite 迁至阿里云 RDS（PostgreSQL），ECS 升配或加负载均衡，媒体全量接入 OSS + CDN | 按营收弹性扩容 |

