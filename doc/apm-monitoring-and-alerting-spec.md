# 飞岛科技应用管理中台 · 全链路监控与告警方案 (APM & Observability Spec)

> **文档定位**：面向飞岛科技多应用与 Cooky iOS App 的轻量级、0 额外云成本稳定性监控、性能观测（APM）与自动告警技术方案。
> **设计原则**：复用现有 99 元阿里云 ECS + SQLite + 飞岛中台 + 免费群机器人 Webhook（钉钉/企微/飞书），**不买昂贵第三方 APM / SLS**，覆盖 **客户端稳定性、核心业务链路（链接抓取 & 大模型）、ECS 服务端健康** 三大维度。

---

## 一、我们到底要监控什么？（监控指标全景图）

对于 Cooky 这类 **「端侧多媒体处理 + 外部平台链接抓取 + 外部大模型 API + 自建 ECS 后台」** 的应用，最容易导致用户流失的故障集中在这 **4 大维度**：

### 1.1 客户端稳定性监控（App 是否有 Bug / 闪退 / 卡顿）

| 指标 | 定义 / 采集方式 | 监控价值 |
| :--- | :--- | :--- |
| **Crash-Free 率（无崩溃用户/会话率）** | `1 - (发生崩溃的会话数 / 总会话数)` | 衡量版本质量的第一生命线（行业健康线 ≥ 99.5%） |
| **崩溃堆栈聚合（Crash Diagnostics）** | 通过 iOS 原生 **MetricKit** (`MXCrashDiagnostic`) + `NSSetUncaughtExceptionHandler` 捕获，下次启动补报；按 `error_type + top_frame` 生成 `fingerprint` 自动聚合 | 自动统计每个 Bug 的**发生次数、影响独立设备数、影响 App 版本与 iOS 系统版本** |
| **主线程卡顿 / 假死（Hang / OOM）** | iOS 原生 **MetricKit** (`MXHangDiagnostic` > 250ms 卡顿、`MXDiskWriteExceptionDiagnostic`) | 捕获列表滑动卡顿、视频抽帧误占主线程、内存暴涨被系统强杀（Jetsam OOM） |
| **冷启动耗时（Cold Launch P50 / P95）** | 从 `CookyApp.init` 到首页首帧 `.onAppear` 的毫秒数 | 防止后续迭代引入初始化阻塞导致启动变慢（目标 P95 < 1500ms） |
| **非致命业务异常（Non-Fatal Error）** | `try/catch` 捕获的异常主动上报：`JSONDecodeError`、`CloudKitError`、`ImageLoadError`、`StoreKitError` | 很多 Bug 不会闪退但会让功能失效，通过非致命错误实时暴露 |

### 1.2 核心业务链路监控（解析链接失败 & 大模型延时超标）

这是 **Cooky 最核心、最脆弱的外部依赖**，必须做**分段监控**：

| 指标 | 维度拆解 | 监控价值 |
| :--- | :--- | :--- |
| **分平台链接抓取成功率** | 按 `platform`（`xhs` / `douyin` / `bilibili` / `web`）统计成功率、HTTP 状态码与失败原因枚举：`anti_bot`（反爬验证码）、`login_wall`（强制登录）、`timeout`、`no_media`（无图无视频）、`network_error` | **一旦小红书/抖音改版或反爬升级，10 分钟内即可触发告警**，立即在中台热更新 `link_parsing_rules`，不等用户差评 |
| **AI 解析全链路分段耗时（P50 / P95 / P99）** | 拆解 4 段耗时：<br>1. `link_fetch_ms`（网页抓取）<br>2. `video_sample_ms`（端侧抽帧+拼图+OCR）<br>3. `llm_request_ms`（大模型 HTTP 响应）<br>4. `total_parse_ms`（端到端总耗时） | 延时超标时**一眼定位是“小红书慢”、“手机抽帧慢”还是“豆包大模型慢”** |
| **大模型 API 健康度** | HTTP 状态码分布（`429` 限流、`401/403` Key 失效/欠费、`5xx` 供应商故障、`timeout`）+ **JSON 结构解析失败率** | 及时发现大模型欠费、限频或新 Prompt 导致输出格式损坏（方便一键回滚 Prompt） |
| **URL 缓存命中率波动** | `cache_hit_count / total_link_parses` | 监控缓存系统是否异常失效导致 Token 成本突然飙升 |

### 1.3 服务端接口监控（ECS API 延时与错误率 — RED 黄金指标）

在 Express 全局中间件中无侵入拦截所有 `/api/v1/*` 与 `/admin/api/*` 请求（按路由模板聚合，避免动态参数爆炸）：

| 指标 | 定义 | 监控价值 |
| :--- | :--- | :--- |
| **RPM（每分钟请求量）** | 每分钟总请求数与 Top 接口分布 | 发现异常刷接口、爬虫攻击或客户端死循环重试 |
| **接口错误率（4xx / 5xx）** | `5xx` 服务端内部错误占比、`4xx` 参数/鉴权异常占比 | 第一时间发现后端代码 Bug 或 SQLite 锁表报错 |
| **接口响应延时（P50 / P95 / P99）** | 每个路由的响应毫秒数分位数 + **慢请求日志（> 1000ms）** | 捕获 SQL 慢查询或 3M 带宽拥塞 |

### 1.4 ECS 宿主机与 NAS 归档健康度（防宕机与爆盘）

通过 Node.js 内置 `os` 与 `fs.statfsSync` 每 60 秒采样一次（0 外部依赖）：

| 指标 | 监控项 | 预警意义 |
| :--- | :--- | :--- |
| **CPU / 内存水位** | 1 分钟负载、系统内存使用率、Node 进程 RSS 内存 | 你的 ECS 是 2G 内存，防内存泄漏导致 PM2 频繁 OOM 重启 |
| **40G 磁盘水位 & DB 体积** | 系统盘剩余 GB、使用率 %、`cooky.db` + WAL 大小、`temp_archive` 暂存目录体积 | **防止临时图片或日志撑爆 40G 磁盘导致整个服务挂掉** |
| **进程稳定性** | PM2 重启次数、Uptime、未捕获异常计数 | 发现服务端隐性崩溃 |
| **NAS 归档积压** | `media_archive_tasks` 中 `status = 'pending'` 数量 & 最老积压时间 | 发现家里绿联 NAS 断网或同步停止，及时提醒排查 |

---

## 二、告警分级与默认阈值建议

采用 **P0（立即电话/钉钉@人）/ P1（工作时间及时处理）/ P2（日报汇总观察）** 三级机制，并内置 **告警冷却期（Cooldown：同一规则 30 分钟内不重复刷屏）** 与 **自动恢复通知**：

| 级别 | 告警规则 | 触发阈值（滑动窗口） | 典型根因与应对动作 |
| :--- | :--- | :--- | :--- |
| **P0 严重** | 服务端 5xx 错误飙升 | 近 5 分钟 `5xx` 占比 > 5% 或连续 ≥ 5 次 | 后端接口崩溃/DB 异常 → 查日志、回滚代码 |
| **P0 严重** | 小红书/抖音抓取大面积失败 | 近 15 分钟单平台抓取失败率 > 40%（样本 ≥ 5） | 平台改版/触发反爬 → 中台热更新 `link_parsing_rules` |
| **P0 严重** | 大模型 API 不可用 / 限流 | 近 10 分钟 `401/403/429/5xx` ≥ 3 次 | API Key 欠费/额度耗尽/供应商故障 → 切模型或充值 |
| **P0 严重** | ECS 磁盘或内存告急 | 磁盘使用率 > 85% 或 内存 > 90% | 磁盘将满 → 清理 `temp_archive` / 触发归档 |
| **P1 警告** | 大模型 / 解析延时超标 | 近 15 分钟 `llm_request_ms` P95 > 18,000ms 或总解析 P95 > 28,000ms | 模型拥堵/图片过大 → 调整抽帧数或切轻量模型 |
| **P1 警告** | ECS 接口慢响应 | 近 10 分钟 `/api/v1/*` P95 > 1,500ms | 3M 带宽打满或 SQL 缺索引 → 查慢请求 Top |
| **P1 警告** | 客户端崩溃 / 卡顿抬头 | 当日 Crash-Free 率 < 99% 或同一 Bug 影响 ≥ 3 台设备 | 新版本引入 Bug → 查堆栈指纹发修复版 |
| **P1 警告** | Prompt 输出 JSON 格式异常 | 近 15 分钟 JSON 解析失败率 > 10% | 新发布的 Prompt 破坏格式 → **中台一键回滚上一版 Prompt** |
| **P2 提示** | NAS 归档任务积压 | 待归档任务 > 50 条或超过 24 小时未同步 | 家里 NAS 离线或断电 → 检查绿联 NAS 状态 |

### 0 成本推送通道
- **钉钉 / 企业微信 / 飞书群机器人 Webhook**（免费，在飞岛中台「监控设置」里粘贴 Webhook URL 即可，支持自定义关键字与一键发测试告警）。

---

## 三、数据库表结构设计（轻量 SQLite，自动滚动清理防爆盘）

为避免监控数据本身反过来撑爆 ECS 40G 磁盘，**所有监控明细表默认仅保留 14 ~ 30 天**（由 `startRetentionJob` 每天自动 `DELETE` 清理）。

```sql
-- 1. 客户端与链路错误聚合表（Crash / 卡顿 / 链接抓取失败 / LLM 报错 / 业务异常）
CREATE TABLE IF NOT EXISTS monitor_error_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  app_id TEXT NOT NULL DEFAULT 'cooky',
  category TEXT NOT NULL,           -- crash / hang / link_fetch / llm_error / json_parse / network / business
  level TEXT NOT NULL DEFAULT 'error', -- fatal / error / warn
  fingerprint TEXT NOT NULL,        -- 错误聚合指纹（同根因自动归类）
  platform TEXT NOT NULL DEFAULT '',-- xhs / douyin / bilibili / ios
  error_code TEXT NOT NULL DEFAULT '',
  message TEXT NOT NULL DEFAULT '',
  stack_or_detail TEXT NOT NULL DEFAULT '',
  device_id TEXT NOT NULL DEFAULT '',
  app_version TEXT NOT NULL DEFAULT '',
  os_version TEXT NOT NULL DEFAULT '',
  prompt_version TEXT NOT NULL DEFAULT '',
  duration_ms INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS idx_mon_err_created ON monitor_error_events(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_mon_err_fp ON monitor_error_events(fingerprint);
CREATE INDEX IF NOT EXISTS idx_mon_err_cat ON monitor_error_events(category);

-- 2. 接口与核心链路耗时采样表（用于计算 P50 / P95 / P99 与慢请求追踪）
CREATE TABLE IF NOT EXISTS monitor_perf_samples (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  app_id TEXT NOT NULL DEFAULT 'cooky',
  source TEXT NOT NULL,             -- server_api / link_fetch / video_sample / llm_request / cold_launch
  target TEXT NOT NULL,             -- 路由名(如 GET /api/v1/config) 或平台名(xhs/douyin) 或模型名
  status_code INTEGER NOT NULL DEFAULT 200,
  success INTEGER NOT NULL DEFAULT 1,
  duration_ms INTEGER NOT NULL DEFAULT 0,
  meta_json TEXT NOT NULL DEFAULT '{}',
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS idx_mon_perf_created ON monitor_perf_samples(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_mon_perf_source ON monitor_perf_samples(source, target);

-- 3. 宿主机资源时序快照表（每 5 分钟落 1 条，1 个月仅 ~8600 行，极省空间）
CREATE TABLE IF NOT EXISTS monitor_host_metrics (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  cpu_load_1m REAL NOT NULL DEFAULT 0,
  mem_used_pct REAL NOT NULL DEFAULT 0,
  rss_mb REAL NOT NULL DEFAULT 0,
  disk_used_pct REAL NOT NULL DEFAULT 0,
  disk_free_gb REAL NOT NULL DEFAULT 0,
  db_size_mb REAL NOT NULL DEFAULT 0,
  pending_archive_count INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS idx_mon_host_created ON monitor_host_metrics(created_at DESC);

-- 4. 告警规则与触发历史表
CREATE TABLE IF NOT EXISTS monitor_alerts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  app_id TEXT NOT NULL DEFAULT 'all',
  rule_key TEXT NOT NULL,           -- 如 xhs_fetch_fail_high / llm_latency_high / ecs_disk_high
  level TEXT NOT NULL DEFAULT 'P1', -- P0 / P1 / P2
  title TEXT NOT NULL,
  detail TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'firing', -- firing / resolved / muted
  notified_at TEXT,
  resolved_at TEXT,
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS idx_mon_alerts_status ON monitor_alerts(status, created_at DESC);
```

---

## 四、中台监控页面规划（融入现有飞岛科技应用管理中台）

遵循「公司层看基础设施与全局告警，应用层看业务链路与 Crash」的分层原则：

### 4.1 左侧「平台总览」新增：`监控告警中心`（全局视角）
1. **顶部红/黄/绿健康状态灯 + 活跃告警横幅**：当前有无 P0/P1 告警一眼可见，支持一键「确认/静默」与配置钉钉/企微/飞书 Webhook 测试发送。
2. **ECS 宿主机实时仪表盘**：CPU 负载、内存使用率、40G 磁盘剩余空间、SQLite 数据库体积、`temp_archive` 临时目录大小、NAS 归档队列积压数（附 24 小时折线图）。
3. **后端 API 黄金指标表**：列出 `/api/v1/*` 各接口的近 24h 请求量、5xx 错误率、P50 / P95 延时，高亮标红超标慢接口。

### 4.2 单应用工作台（Cooky）新增：`稳定性与性能监控` Tab
1. **顶部 4 张健康 KPI 卡**：
   - Crash-Free 会话率（目标 ≥ 99.5%）
   - 链接抓取综合成功率（含小红书/抖音/B站分平台健康状态）
   - 大模型请求 P95 延时 & API 成功率
   - App 冷启动 P95 耗时
2. **解析链路分段耗时拆解图**：对比 `网页抓取`、`端侧抽帧 OCR`、`大模型响应` 三段的 P50 / P95 耗时，清晰定位性能瓶颈。
3. **分平台链接抓取监控表**：小红书 / 抖音 / B站各自成功率、常见报错分布（反爬/登录墙/超时），旁置快捷按钮一键跳转「Prompt 与配置」热更新抓取规则。
4. **Bug 与异常聚合列表（按 `fingerprint` 聚合）**：展示错误类别（Crash / 卡顿 / JSON 解析失败 / 链接失败 / LLM 报错）、报错摘要、影响设备数、发生次数、最近出现版本，点击可展开完整堆栈与设备环境。

---

## 五、分阶段落地计划（推荐顺序）

| 阶段 | 落地内容 | 预计收益 |
| :--- | :--- | :--- |
| **Phase 1（立即可做，价值最大）** | 1. ECS 建 4 张监控表 + Express 全局 API 耗时/5xx 拦截中间件 + 宿主机 CPU/内存/磁盘定时采样；<br>2. iOS 在 `LinkParsingEngine` 和 `LLMRecipeClient` 补上报失败原因与分段耗时（`link_fetch`、`video_sample`、`llm_request`、`json_parse`）至 `/api/v1/monitor/report`；<br>3. 飞岛中台上线 **「监控告警中心」** 与 Cooky **「稳定性与性能监控」** 页面 + 钉钉/企微/飞书 Webhook 告警。 | 立刻监控到 **小红书反爬失效、大模型超时/欠费、接口 5xx、ECS 爆盘/内存不足** |
| **Phase 2（上线前补齐）** | iOS 集成苹果原生 `MetricKit` (`MXMetricManager`) + 未捕获异常本地落盘补报 + 冷启动耗时打点。 | 零第三方 SDK、零性能损耗获取线上真实 **Crash 堆栈、主线程卡顿与 OOM** |
| **Phase 3（精细化运维）** | 告警规则在线自定义阈值、每日早报自动推送（昨日 DAU + 故障数 + 缓存省下的 Token 费用汇总）。 | 每天早上在群里 10 秒掌握 App 健康度与业务增长 |

