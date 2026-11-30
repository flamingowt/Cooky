# Feidao 应用中台 & Cooky App 埋点规范文档 (Tracking Spec)

> **文档定位**：面向 Feidao（飞岛数字）产品、数据与研发团队的全链路埋点与中台数据规范留底文档。
> **文档状态**：v2.0（已全量落地实现至 iOS 客户端 `Cooky` 与 Feidao 多应用管理中台）
> **关联代码**：
> - 客户端埋点管理器：[AnalyticsManager.swift](file:///Users/dufangchi/Antigravity/MealColl/Cooky/Services/Analytics/AnalyticsManager.swift)
> - 服务端数据表与分流：[db.js](file:///Users/dufangchi/Antigravity/MealColl/cooky-admin/db.js)、[server.js](file:///Users/dufangchi/Antigravity/MealColl/cooky-admin/server.js)
> - Feidao 多应用中台页面：[index.html](file:///Users/dufangchi/Antigravity/MealColl/cooky-admin/public/index.html)

---

## 一、分析目标与核心指标体系（北极星与漏斗）

1. **公司级多应用视角（Feidao 中台）**：
   - 支持按 `appId`（`all` 跨应用综合大盘 / 单应用独立大盘）查看总 DAU、周期活跃设备、累计设备、人均启动次数、平均会话时长、VIP 曝光/点击/CTR 及各应用横向对比。
2. **Cooky 北极星指标**：**周/日成功入库菜谱用户数**（完成「导入 → AI 解析 → 选分类入库」闭环的活跃设备数）。
3. **AI 导入核心漏斗**：
   `入口点击 (import_click)` → `提交素材 (import_submit)` → `开始解析 (parse_start)` → `解析完成 (parse_result)` → `正式入库 (pending_commit)`
4. **留存与高频价值验证**：
   - D1 / D7 留存率、Aha Moment 首日/首次入库转化率 (`ahaCommitRate`) 与首次入库平均耗时 (`avgTimeToFirstCommitSec`)
   - 菜谱详情浏览 (`dish_view`) → 做菜打卡 (`cook_checkin`) 转化率
   - 桌面小组件引流占比 (`widget_open / app_open`)
   - 菜谱分享点击 (`dish_share_click`)
5. **商业化与模型质量闭环**：
   - VIP 转化漏斗：`vip_exposure`（带入口归因 `entry_source`）→ `vip_plan_select` → `vip_click` → `vip_purchase_result`
   - **按 `prompt_version` 对比**：解析成功率、平均耗时、`nonFood` 判定率、用户点击「重新识别」率（隐性负反馈）、平台域名分布 (`link_domain`)、未匹配食材占比 (`ingredient_unmatched`)。

---

## 二、全局埋点规范与公共属性

### 2.1 通用公共属性（每条事件自动携带）

| 字段名 | 类型 | 说明 | 示例 |
| :--- | :--- | :--- | :--- |
| `eventId` | String | UUID 事件唯一 ID（服务端 `UNIQUE` 索引幂等去重） | `"9A2C..."` |
| `appId` | String | 应用标识（区分 Feidao 旗下不同 App） | `"cooky"` |
| `eventName` | String | 事件名称（`snake_case`） | `"dish_view"` |
| `deviceId` | String | 设备唯一匿名 ID（持久化于 `UserDefaults`） | `"7F3A...C91"` |
| `userId` | String | 登录用户 ID（未登录为空） | `""` |
| `appVersion` | String | App 版本号 | `"1.0.0"` |
| `osVersion` | String | iOS 系统版本 | `"18.1"` |
| `promptVersion` | String | 当前生效的远端 Prompt 版本 | `"2026.11.v6"` |
| `sessionId` | String | 单次前后台会话 ID（冷/热启动重置） | `"A12E..."` |
| `isVip` | Bool | 当前是否为 VIP 会员 | `false` |
| `networkType` | String | 实时网络状态（`wifi` / `cellular` / `offline`） | `"wifi"` |
| `dishCount` | Int | 当前本地菜谱总数（用户分层） | `12` |
| `categoryCount` | Int | 当前本地分类总数 | `4` |
| `timestamp` | String | ISO8601 客户端触发时间 | `"2026-11-24T06:25:00Z"` |

### 2.2 页面曝光与停留时长规范（统一约定）

- **进入页面**（`.onAppear`）：`AnalyticsManager.shared.trackPageView(pageName, properties)` 记录进入时间戳并上报 `page_view`。
- **离开页面**（`.onDisappear` 或 App 退入后台 `didEnterBackgroundNotification`）：`AnalyticsManager.shared.trackPageLeave(pageName, properties)` 自动结算 `duration_ms`。
- **防误触与切后台清洗**：
  1. `duration_ms < 300` 自动标记 `is_bounce = true`，聚合平均停留时长时自动剔除误触。
  2. App 退入后台时自动结算所有未关闭页面并上报 `app_background`（`session_duration_ms`、`pages_viewed_count`），不把锁屏时间计入停留时长。

---

## 三、全量页面与功能埋点明细（已全量实现）

### 0. 全局生命周期与桌面小组件（`CookyApp` / `ContentView` / `CookyWidgets`）

| 状态 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- |
| ✅ | `app_open` | 冷启动 / 切回前台热启动 | `launch_type` (`cold`/`warm`), `entry` (`icon`/`widget`) |
| ✅ | `app_background` | App 退入后台并结算会话 | `session_duration_ms`, `pages_viewed_count` |
| ✅ | `widget_open` | 通过桌面小组件 DeepLink 唤起 App | `target` (`quick_import`/`calendar`/`category` 等) |

### 1. 首页分类列表页（`CategoryListView`）

| 状态 | 类别 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- | :--- |
| ✅ | 曝光/停留 | `page_view` / `page_leave` | 进入/离开首页 | `page_name: "category_list"`, `category_count`, `total_dish_count`, `pending_count`, `duration_ms`, `is_bounce` |
| ✅ | 点击 | `category_card_click` | 点击某分类卡片进入详情 | `category_id`, `category_name`, `dish_count` |
| ✅ | 点击 | `import_click` | 点击导入入口（悬浮菜单 / 小组件） | `source` (`camera`/`link` 等), `entry` (`fab`/`widget`) |
| ✅ | 点击 | `pending_entry_click` | 点击待入库列表入口按钮 | `pending_count` |
| ✅ | 编辑 | `category_edit_action` | 首页长按编辑态 / 删除分类 | `action` (`enter_edit`/`delete`), `category_id` |

### 2. 分类详情菜谱页（`CategoryDetailView`）

| 状态 | 类别 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- | :--- |
| ✅ | 点击 | `dish_card_click` | 点击菜谱卡片打开详情 | `dish_id`, `dish_name`, `category_id`, `position_index` |
| ✅ | 编辑 | `dish_edit_action` | 详情页长按编辑态 / 删除菜谱 | `action` (`enter_edit`/`delete`), `dish_id`, `category_id` |

### 3. 菜谱导入与 AI 解析流程（`RecipeImportSourcePickerSheet` / `RecipeAIWorkflowManager`）

| 状态 | 类别 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- | :--- |
| ✅ | 提交 | `import_submit` | 确认提交相机/相册/链接素材 | `kind` (`link`/`video`/`images`), `source_tag`, `link_domain` (仅域名脱敏), `image_count` |
| ✅ | 过程 | `parse_start` | 队列开始执行 AI 解析 | `kind`, `source_tag` |
| ✅ | 结果 | `parse_result` | 单条解析任务结束 | `kind`, `source_tag`, `link_domain`, `status` (`completed`/`nonFood`/`failed`), `success`, `duration_ms`, `error` |
| ✅ | 细分 | `parse_non_food` | AI 识别为非美食内容 | `kind`, `source_tag`, `link_domain`, `duration_ms` |

### 4. 待入库清单页（`PendingRecipesSheetView` / `PendingRecipeQueueManager`）

| 状态 | 类别 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- | :--- |
| ✅ | 点击 | `pending_reprocess_click` | 点击「重新识别」按钮（AI 质量负反馈） | `item_id`, `prev_status`, `source_tag` |
| ✅ | 转化 | `pending_commit` | 选定分类并正式入库 | `title`, `category_id`, `source_tag` |

### 5. 菜谱详情页（`DishDetailModalView`）

| 状态 | 类别 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- | :--- |
| ✅ | 曝光/停留 | `page_view` / `dish_view` / `page_leave` | 打开/关闭菜谱详情浮层 | `page_name: "dish_detail"`, `dish_id`, `dish_name`, `max_mode` (`card`/`fullscreen`), `duration_ms`, `is_bounce` |
| ✅ | 转化 | `cook_checkin` | 点击底部「今日做了这道菜 · 记入日历」 | `dish_id`, `dish_name`, `checked_in` |
| ✅ | 分享 | `dish_share_click` | 点击右上角分享按钮 | `dish_id`, `dish_name` |
| ✅ | 质量 | `ingredient_unmatched` | 食材未匹配本地/远端图标库 | `raw_name`, `category`（同步汇总缺失食材用户数） |

### 6. 美食日历页（`RecipeCalendarView`）

| 状态 | 类别 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- | :--- |
| ✅ | 曝光/停留 | `page_view` / `page_leave` | 切换进入/离开日历页 | `page_name: "recipe_calendar"`, `duration_ms`, `is_bounce` |

### 7. 个人中心与回收站（`ProfileView` / `TrashCanView`）

| 状态 | 类别 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- | :--- |
| ✅ | 曝光/停留 | `page_view` / `page_leave` | 打开/关闭个人设置页 | `page_name: "profile"`, `duration_ms`, `is_bounce` |
| ✅ | 点击 | `profile_action` | 个人页打开回收站等核心操作 | `action` (`open_trash`) |
| ✅ | 操作 | `trash_action` | 回收站内恢复分类/菜品 | `action` (`restore`), `item_type` (`category`/`dish`), `item_id` |

### 8. VIP 会员购买页（`VIPMembershipView`）

| 状态 | 类别 | 事件名 | 触发时机 | 核心属性 (`properties`) |
| :--- | :--- | :--- | :--- | :--- |
| ✅ | 曝光/停留 | `page_view` / `vip_exposure` / `page_leave` | 打开/关闭 VIP 购买页 | `page_name: "vip_membership"`, `is_vip`, `entry_source`, `selected_plan_id`, `duration_ms` |
| ✅ | 点击 | `vip_plan_select` | 切换不同会员套餐卡片 | `plan_id`, `plan_title`, `price` |
| ✅ | 点击 | `vip_click` | 点击「立即开通 VIP / 升级续费」 | `plan_id`, `plan_title`, `price` |
| ✅ | 转化 | `vip_purchase_result` | 开通/支付结果回调 | `plan_id`, `price`, `status` (`success`) |

---

## 四、服务端数据库表结构（SQLite @ `/opt/Cooky/cooky-admin/data/cooky.db`）

| 表名 | 用途 | 核心维度 |
| :--- | :--- | :--- |
| `apps` | Feidao 公司应用注册表 | `app_id`, `name`, `platform`, `bundle_id`, `icon_emoji`, `color`, `status` |
| `analytics_events` | 全量原始事实表 | `event_id` (唯一防重), `app_id`, `event_name`, `device_id`, `session_id`, `prompt_version`, `is_vip`, `network_type`, `dish_count`, `category_count`, `properties_json` |
| `analytics_devices` | 设备用户画像与生命周期表 | `app_id`, `device_id`, `first_seen_at`, `first_import_at`, `first_commit_at`, `time_to_first_commit_sec`, `is_vip`, `total_opens/parses/commits/checkins` |
| `analytics_sessions` | 会话与入口归因表 | `session_id`, `app_id`, `device_id`, `entry_source`, `launch_type`, `duration_ms`, `pages_viewed` |
| `analytics_page_views` | 页面曝光与有效停留表 | `app_id`, `page_name`, `target_id`, `max_mode`, `duration_ms`, `is_bounce` (`<300ms`) |
| `analytics_parse_jobs` | AI 解析质量与域名表 | `app_id`, `prompt_version`, `kind`, `link_domain`, `status`, `duration_ms`, `is_reprocess` |
| `analytics_vip_funnel` | VIP 商业化漏斗明细表 | `app_id`, `action`, `entry_source`, `plan_id`, `price` |
| `analytics_daily_metrics` | 每日核心指标快照表 | `day`, `app_id`, `dau`, `app_opens`, `parses_total/success`, `commits`, `checkins`, `vip_exposures/clicks` |
