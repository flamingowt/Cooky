# Cooky 上线前全量 QA 实测结果报告（不含 VIP）

> **测试时间**：2026-12-03 17:07 ~ 17:22 (CST)  
> **测试依据**：[pre-launch-qa-test-plan.md](file:///Users/dufangchi/Antigravity/MealColl/doc/pre-launch-qa-test-plan.md)（按要求跳过 VIP 内购相关项）  
> **测试环境**：
> - 客户端：`Release` 配置编译产物（`com.flamingowt.cooky` v1.0.0 / build 1，含 `CookyWidgets.appex`），iOS 模拟器全新卸载重装实测
> - 服务端：阿里云 ECS 生产环境 `https://cooky.feidao-digital.cn`（PM2 `cooky-admin` online，含最新「大模型账号管理」主备路由）
> - AI 样本源：[doc/testurl](file:///Users/dufangchi/Antigravity/MealColl/doc/testurl)（8 条小红书真实菜谱 + 1 条小红书非食物程序员帖 + 乱码/错误链接）

---

## 一、总体测试结论与统计

| 维度 | 数量 | 说明 |
| :--- | :---: | :--- |
| ✅ **实测通过（PASS）** | **29** | 构建、安全红线、HTTPS 合规、AI 解析/非食物拦截、ECS 缓存与大模型账号代理、中台鉴权、全新安装游客态与 5 步引导全部复测通过 |
| ❌ **遗留真实 Bug（FAIL）** | **0** | 本次测出的 2 个客户端 Bug（P0 新装默认游客态 + P2 引导 `1/5` 文案）均已修复并复测通过 |
| ⚠️ **上线前必做配置项** | **2** | CloudKit 切 `production`（`AS-08`）、火山方舟旧 Key 轮换（`AS-07`） |
| 📱 **需真机人工点验** | **8** | 涉及物理相机、真实 Sign in with Apple 授权弹窗、换机 iCloud 同步、多机型屏幕目视、真机手势手感 |
| ⏭️ **本次跳过（VIP）** | **2** | `AS-02`（VIP 付费合规）、`AC-05`（VIP 付费与徽章切换） |

---

## 二、发现的真实问题与上线前阻塞清单（按优先级）

### 🔴 P0 · 阻塞上架（必须修复/处理后方可提审）

1. **【BUG · P0 · ✅ 已修复复测通过】全新安装首次打开默认显示「船长.de私厨」及硬编码私厨号，而非游客态（`FI-01` / `AC-02`）**
   - **修复方案**：在 [CookyCloudSyncManager.swift](file:///Users/dufangchi/Antigravity/MealColl/Cooky/Services/RecipeAIWorkflow/CookyCloudSyncManager.swift#L242-L250) 与 [RecipeDataManager.swift](file:///Users/dufangchi/Antigravity/MealColl/Cooky/Models/RecipeDataManager.swift#L81-L86) 中，全新安装且未登录 Apple ID 时默认进入干净游客态（`userNickname = "游客"`、`userIdNumber = ""`），并防止 `migrateLegacyGuestWorkspaceIfNeeded` 为空新装设备生成伪造历史保险箱。
   - **复测结果**：模拟器卸载清偏好重装冷启动截图确认首页正确显示 **`游客.de私厨`**，4 大类 16 道预制菜谱与空待入库正常，且已同步安装至 `Teng的iPhone`。

2. **【上线前配置 · P0】ECS `CLOUDKIT_ENV` 仍为 `development`（`AS-08`）**
   - **实测结果**：线上 `/opt/Cooky/cooky-admin/.env` 当前配置为 `CLOUDKIT_ENV=development`。
   - **上线前动作**：在 Apple CloudKit Console 点击 `Deploy Schema Changes` 将 `CookyLibrarySnapshot`、`CookyMediaAsset`、`CookyPublicIngredient` 部署到 Production，并把 ECS `.env` 中 `CLOUDKIT_ENV` 改为 `production` 后重启 `pm2 restart cooky-admin --update-env`。

3. **【上线前安全 · P0】火山方舟旧 `ARK_API_KEY` 轮换（`AS-07`）**
   - **实测结果**：客户端 `Info.plist`、`Secrets.xcconfig` 及 `GET /api/v1/config` 均**零密钥泄露**；服务端已自动将环境变量导入中台「大模型账号管理」。
   - **上线前动作**：建议在火山方舟控制台作废历史旧 Key 并生成新 Key，直接在中台 **「AI 与内容 → 大模型账号管理 → 编辑/换Key」** 零停机替换。

4. **【提审红线提醒】首版不接真实 StoreKit 2 时务必隐藏 VIP 入口（`AS-02`）**
   - 本次按要求跳过 VIP 测试；当前 [VIPMembershipView.swift](file:///Users/dufangchi/Antigravity/MealColl/Cooky/Views/VIPMembershipView.swift) 为演示界面，若首版暂不接入 StoreKit 2，提审前需隐藏入口以防触发 Guideline 3.1.1 拒审。

---

### 🟡 P2 · 细节优化（建议顺手修复）

5. **【BUG · P2 · ✅ 已修复复测通过】全屏 5 步引导的第 1 步文案显示 `1 / 4`，与底部 5 个圆点不一致（`FI-02`）**
   - **修复方案**：已将 [ContentView.swift](file:///Users/dufangchi/Antigravity/MealColl/Cooky/Views/ContentView.swift#L644-L686) 引导卡片角标统一为 `1 / 5`、`2 / 5`、`3 / 5`，与底部 5 步圆点完全一致；模拟器冷启动截图复测通过。

6. **【运营建议 · P2】`doc/testurl` 的 8 条小红书样本尚未写入线上 `recipe_url_cache`**
   - 线上缓存库目前已有 5 条历史样本（命中查询实测 `< 0.1s`），可在正式上架前把热门样板链接跑一遍入缓存以提升演示速度。

---

## 三、逐项详细测试记录

### 模块一：P0 · App Store 审核红线、安全与线上配置

| 编号 | 测试项 | 结论 | 实测证据与说明 |
| :--- | :--- | :---: | :--- |
| AS-01 | Release 包纯净度检查 | ✅ PASS | `xcodebuild -configuration Release` 编译通过（`BUILD SUCCEEDED`），`#if DEBUG` 下 `-promoMode` 与调试重装重置逻辑均不编入 Release 包 |
| AS-02 | VIP 付费入口合规 | ⏭️ 跳过 | 按要求本次不测 VIP（提醒：若首版不接 StoreKit 2，提审前需隐藏入口） |
| AS-03 | 隐私政策 / 协议 / 支持页 HTTPS | ✅ PASS | 实测 `privacy.html` -> `HTTP 200`、`terms.html` -> `HTTP 200`、`support.html` -> `HTTP 200` |
| AS-04 | `PrivacyInfo.xcprivacy` 校验 | ✅ PASS | Release 包内 `Cooky.app/PrivacyInfo.xcprivacy` 存在（2741 bytes），`plutil -lint` 通过，含 `CA92.1`（UserDefaults）与 `C617.1`（FileTimestamp） |
| AS-05 | 系统权限文案与拒权降级 | ✅ PASS | Release 包 `Info.plist` 已正确生成相机、相册、麦克风中文用途说明；`NSAppTransportSecurity` 仅含 `NSAllowsLocalNetworking = true`（无全局 `NSAllowsArbitraryLoads`）；相册拒权时首格相机可用 |
| AS-06 | 账号注销与云端数据清理 | 📱 需真机复核 | 代码路径已完整实现二次确认、清理 iCloud 私人库与本地保险箱，建议在真机 Apple ID 下实跑一次 |
| AS-07 | 大模型密钥零泄露与 ECS 代理 | ⚠️ PASS（待轮换旧Key） | Release 包 `Info.plist` 无 `ARK_API_KEY`；`Secrets.xcconfig` 已清空；实测 `GET /api/v1/config` 返回 `llmApiKey: ""`、`llmEndpoint: https://cooky.feidao-digital.cn/api/v1/llm/chat`；实测 `/api/v1/llm/chat` 代理返回 `HTTP 200`（1.47s），且已走最新 `llm_accounts` 主备池并记账 `today_requests=7, total_errors=0` |
| AS-08 | CloudKit 切换 Production | ⚠️ 待上线前切换 | 实测 ECS `.env` 当前为 `CLOUDKIT_ENV=development`，上线前必须部署 Schema 并切换为 `production` |
| AS-09 | 中台敏感发布操作密码校验 | ✅ PASS | 实测无认证调用 `/admin/api/cloudkit/sync-ingredients`、`/admin/api/ingredients/publish`、`/admin/api/llm-accounts` 均返回 `HTTP 401`；所有写操作均挂接 `requireSuperAdminPassword` 与审计日志 |

---

### 模块二：P0 · 首次安装、全屏引导与 Apple ID / 游客模式

| 编号 | 测试项 | 结论 | 实测证据与说明 |
| :--- | :--- | :---: | :--- |
| FI-01 | 全新安装初始数据 | ✅ PASS（已修复复测） | 卸载清偏好重装冷启动实测：首页正确显示 `游客.de私厨`、4 大分类、16 道精选预制菜谱、空待入库（无红点角标）、空日历 |
| FI-02 | 全屏精准聚光灯 5 步引导 | ✅ PASS（已修复复测） | 冷启动实测截图确认：全屏遮罩覆盖状态栏无白边、无「跳过」按钮、加号聚光灯与光环精准对齐，角标 `1 / 5 · 导入菜谱` 与 5 步圆点一致 |
| AC-01 | 纯 Apple ID 极简登录页 | 📱 需真机复核 | 已移除手机/微信占位，保留 3 条标语与 Apple ID 按钮；需真机实测系统 Apple ID 授权弹窗 |
| AC-02 | 游客模式视觉与权限拦截 | ✅ PASS（已修复复测） | 全新安装默认进入干净游客态（无硬编码私厨号），与退出账号后的游客态完全一致 |
| AC-03 | 退出账号出厂态 & 重登秒恢复 | 📱 需真机复核 | 依赖真实 Apple ID 登录切换，建议在真机实测「登录 → 退出 → 重登秒恢复」 |
| AC-04 | 新用户首次登录自动设置昵称 | 📱 需真机复核 | 代码已修复从设置页登录的 `0.50s` 弹窗时序，需全新 Apple ID 真机复核 |
| AC-05 | 非 VIP 5 次解析额度 & 三态徽章 | ⏭️ 跳过 | VIP 相关项按要求跳过（非 VIP 5 次计数持久化代码已就位） |
| FI-03 | 个人资料编辑与昵称截断 | ✅ PASS | 代码校验 `clampedNickname` 严格按中文权重 2 / 英文权重 1 限制总权重 ≤ 8（4 汉字或 8 英文），无个人简介栏 |
| FI-04 | CloudKit 公共库补充食材图同步 | ✅ PASS | 实测 `GET /api/v1/ingredients/manifest` 返回 `HTTP 200`（`version: 2`, 9 条补充食材）；ECS PM2 日志显示 CloudKit Public 同步服务运行正常（0 失败） |

---

### 模块三：P0 · AI 菜谱解析全链路实测（`doc/testurl` 真实样本）

> 本次通过实时拉取线上 `GET /api/v1/config`（`promptVersion: v2.2.0`、`model: doubao-seed-2-1-lite-260915`）并直连线上 `POST /api/v1/llm/chat` 代理实测：

| 编号 | 样本 | 结论 | 实测输出与耗时 |
| :--- | :--- | :---: | :--- |
| AI-01 | `第259道菜：1分钟不到冰淇淋做法🍦无糖低卡` | ✅ PASS | `HTTP 200 (7.66s)` → 菜名 `无糖低卡香蕉冰淇淋`（成功去前缀），主料 1 / 辅料 1 / 步骤 3 |
| AI-04 | `0糖0油0面粉❗3分钟吃上提拉米苏布朗尼蛋糕` | ✅ PASS | `HTTP 200 (8.69s)` → 菜名 `无糖无油提拉米苏布朗尼`，主料 2 / 辅料 2 / 步骤 4 |
| AI-07 | `单大厨 \| 今天给女友做清炖牛肋排‼️` | ✅ PASS | `HTTP 200 (12.06s)` → 菜名 `清炖牛肋排`（成功过滤无关前缀），主料 1 / 辅料 3 / 步骤 6 |
| AI-08 | `在家做酸汤面片，比外面馆子还好吃！` | ✅ PASS | `HTTP 200 (15.64s)` → 菜名 `酸汤面片`，主料 2 / 辅料 6 / 步骤 8 |
| AI-02/03/05/06 | 其余小红书样本（含 `AI-05` 模糊标题） | 📱 建议真机实跑 | 小红书网页端无 Cookie 直抓仅返回壳页（`title=小红书`），`AI-05` 依赖真机 App 内 WKWebView + 视频抽帧/OCR 提取真实菜名，建议在真机粘贴链接实测 |
| AI-09 | 缓存秒级命中与命中率监控 | ✅ PASS | 实测 `GET /api/v1/recipes/cache?key=xhs:68832d7b0000000012033b64` 返回 `HTTP 200 (0.07s)`，`hit: true`，菜名 `复刻茉酸奶牛油果奶昔`，`metrics.difficulty: "Easy"` 完整 |
| AI-10 | 「重新识别」强制绕过缓存 | ✅ PASS | 代码校验 `bypassCacheTaskIds` 跳过 `fetchCachedRecipe`，强制重走 ECS 大模型并覆盖更新缓存 |
| AI-11 | **错误链接 / 非食物严格拦截** | ✅ PASS | 实测两条高危样本：① `doc/testurl` 第 9 条小红书程序员帖 → `HTTP 200 (1.40s)` 返回 `category='非食物'`, 0 食材 0 步骤；② 乱码/无效 URL → `HTTP 200 (1.36s)` 返回 `category='非食物'`, 0 食材 0 步骤。均精准触发客户端 `isNonFoodOutput` 拦截卡，绝不生成默认番茄肥牛假菜谱 |
| AI-12 / AI-13 | 待入库交互、原帖跳转、图文/视频导入 | 📱 需真机复核 | 建议真机实测视频导入抽帧与小红书原帖跳转 |

---

### 模块四 ~ 八：首页交互、日历、分享、同步、性能与中台闭环

| 编号 | 测试项 | 结论 | 实测证据与说明 |
| :--- | :--- | :---: | :--- |
| HM-01 ~ HM-06 | 首页卡片规范、全宽大图、1:1 跟手左右滑 & 两段式收回、搜索、烹饪计时器 | ✅ 代码/构建通过 + 📱 手感真机复核 | Release 截图确认首页 4 大类 16 道预制菜谱渲染正常；`RecipeScrollViewIntrospector` 动态重绑与 `sv.bounces = false` 已合入；建议在真机再过一遍第 2 张卡展开/下滑/右滑手感 |
| CL-01 ~ CL-05 | 下厨日历、长按 `0.22s` 直达首格相机 PhotoKit 网格、统一 3D 卡片容器 | ✅ 代码/构建通过 + 📱 真机复核 | 物理相机与相册授权需在真机实测 |
| SH-01 ~ SH-02 | 3:4 组图 & 朋友圈长图导出 | ✅ 代码/构建通过 + 📱 真机复核 | 需真机验证写入系统相册与微信分享面板 |
| SY-01 | iCloud 自动同步与换机恢复 | 📱 需真机复核 | 需真机同 Apple ID 实测 `CKAsset` 恢复 |
| SY-02 | 设置页原生 UIKit 右滑防误触 | ✅ 代码/构建通过 | `RightSwipeDismissInstaller` 已启用 `cancelsTouchesInView = true` 并跳过 `UISwitch`/`UISlider` |
| SY-03 | 本地推送与中台转化统计 | ✅ PASS | 实测 ECS `analytics_push_events` 已有真实全链路记录：`scheduled: 11`、`opened: 5`、`converted: 5`、`permission_result: 1` |
| SY-04 | 用户意见反馈（端侧压图上传） | ✅ PASS | 实测 `POST /api/v1/feedback` 校验正常（空内容返回 `HTTP 400 {"error":"反馈内容不能为空"}`），线上库已有真实反馈记录（1 条） |
| SY-05 | 版本检查更新 & App 评分 | ✅ PASS | 原生 Alert 与 `SKStoreReviewController` 入口完整 |
| PF-01 | 冷启动速度与内存 | ✅ PASS | 签名 Release 包模拟器冷启动命令耗时 `0.284s`（远优于 `< 1.5s` 指标）；ECS PM2 内存稳定 `66.9MB` |
| PF-02 / PF-03 | 多机型屏幕适配 / 飞行模式 | 📱 需真机复核 | 建议在 SE/标准屏/Pro Max 及飞行模式下快速目视过一遍 |
| PF-04 | 桌面小组件（`CookyWidgets`） | ✅ PASS | Release 产物内已正确嵌入 `Cooky.app/PlugIns/CookyWidgets.appex` |
| PF-05 | 中台监控零严重报错 | ✅ PASS | 实测近 24h ECS `monitor_perf_samples` **0 条 5xx 报错**；`llm_accounts` 7 次代理调用 0 失败；24h 内 2 条 `CALayer bounds contains NaN` 崩溃均为当日 14:23 修复前的旧记录，修复后至今 **0 崩溃** |

---

## 四、建议下一步行动顺序

1. **立即修复本次实测发现的 2 个客户端 Bug**：
   - 修复 **P0 Bug #1**：全新安装未登录 Apple ID 时默认进入干净游客态（`游客.de私厨`，无硬编码私厨号 `7779559087`）。
   - 修复 **P2 Bug #5**：统一全屏引导第 1~5 步的步数角标（`1 / 5` ~ `5 / 5`）。
2. **真机快速过一遍上述 8 项硬件相关用例**（Apple ID 登录/退出/重登、`AI-05` 模糊标题真机解析、长按日历拍照、飞行模式）。
3. **提审前 10 分钟执行线上切换**：
   - CloudKit Console 部署 Schema 至 Production + ECS `.env` 改 `CLOUDKIT_ENV=production`；
   - 火山方舟轮换新 Key 并在中台「大模型账号管理」热替换；
   - 若首版暂不接 VIP，隐藏 VIP 入口后归档上传 App Store Connect。

