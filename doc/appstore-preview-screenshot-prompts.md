# Cooky（船长.de私厨）App Store 预览截屏设计规范与生图 Prompt

> 参考标准：
> - Apple 官方 [App Store 资源与素材最佳实践（Asset Best Practices）](https://developer.apple.com/cn/app-store/asset-best-practices/)
> - Apple App Review Guidelines § 2.3.3（截屏须真实呈现 App 实际体验）
> - Apple Design 原则（Simplicity not minimalism、Optical Typography、Translucent Materials & Depth、Spatial Consistency、Craft）

---

## 一、App Store Connect 尺寸与审核合规规范

| 规范项 | 要求（对照 App Store Connect 后台） |
| :--- | :--- |
| **目标设备槽位** | 带灵动岛的 iPhone（中等显示屏 · 6.1" / 6.3"） |
| **标准竖屏尺寸** | **`1206 × 2622 px`**（兼容 `1179 × 2556 px`，比例约 `9 : 19.56`） |
| **文件格式** | PNG 或 JPEG，**sRGB 色彩空间，严禁透明通道（`hasAlpha: no`）** |
| **状态栏规范** | 遵循 Apple 官方营销图惯例：统一为 `9:41`、满格信号、满格 Wi-Fi、满电图标 |
| **审核红线** | 1. 手机屏幕内必须真实展示当前版本 App 界面，不得虚构不存在的 UI<br>2. 不得包含价格、打折、限时免费、外部网址或未获认证的奖项徽章<br>3. 不得包含第三方平台 Logo 或水印（例如清理原截图菜品图上的第三方平台水印）<br>4. 内容须符合 4+ 全年龄安全标准 |

---

## 二、Apple Design 视觉语言体系（五联画统一规范）

为了在 App Store 搜索页（前三图联排）与产品详情页（横向滑动画廊）呈现杂志级的整体质感，5 张图共享同一套克制、温润的「私厨纸感」Apple Editorial 视觉系统：

- **色彩系统（Warm Culinary Editorial）**
  - **背景主色**：暖纸白 `#FAF7F2` → 浅燕麦米 `#F2EBE0` 柔和径向漫射渐变，局部点缀极淡暖陶土光晕（`#E87A5D` at 8%–12%）或自然鼠尾草光晕（`#6B8E76` at 8%），呼应 Cooky 品牌色而不抢夺屏幕焦点。
  - **主文字墨色**：深炭墨 `#1C1C1E`（与 Apple HIG 高对比阅读规范一致）。
  - **品牌点缀色**：温润陶土红 `#D95338`（眉标 / 核心高亮胶囊）、自然橄榄绿 `#4A7C59`（备菜/健康语义）。
- **光学排版（Optical Typography）**
  - **眉标（Eyebrow）**：小号半粗体、微宽字距（`+0.08em`），用一句话点明场景分类。
  - **主标题（Display Headline）**：特粗无衬线/现代编辑体（PingFang SC Semibold/Heavy），**紧行距（`1.14`）+ 轻微负字距（`-0.02em`）**，控制在 **1 行或 2 行短句（每行 ≤ 9 字）**，确保用户在 App Store 搜索列表缩略图下依然一眼读清。
  - **副标题（Subheadline）**：中等字重、低饱和炭灰 `#5C5852`，解释具体收益，与主标题形成「字重 + 字号 + 对比度」三维层级。
- **设备材质与空间景深（Materials & Depth）**
  - 统一使用 **自然钛金属（Natural Titanium）带灵动岛 iPhone 16 Pro 样机**，屏幕圆角与机身同心圆严格对齐。
  - 手机底部与背部采用**双层物理阴影**：近距离接触阴影（Contact Shadow）+ 柔和暖调环境漫射影（Ambient Shadow），避免生硬黑边。
  - 仅在图 01 等需要补充输入路径的场景，使用克制的 **Apple 风格毛玻璃浮层标签（Frosted Translucent Pill）**，且避免浅色毛玻璃直接叠在低对比浅色区域上。
- **五联画空间一致性（Spatial Consistency）**
  - 5 张图的顶部文案安全区基线（Top Safe Zone `y = 140–580 px`）与 iPhone 设备顶部起始线保持节奏统一，同时通过微幅景深构图变化（正面悬浮、局部高亮、轻柔斜角、双卡纵深）营造呼吸感与节奏感。

---

## 三、五联画叙事规划（对应 `doc/preview_assets/` 原始截图）

> 前 3 张图在 App Store 搜索结果中会并排展示，因此 **01–03 完整讲清“一键转菜谱 → 高质量结构化呈现 → 精美私人菜谱库”**；**04–05 深化“分类图鉴浏览 → 日历打卡习惯”**。

| 序号 | 输出文件名 | 对应真实截图 | 核心卖点 | 主标题 / 副标题文案 |
| :---: | :--- | :--- | :--- | :--- |
| **01** | `appstore_01_ai_convert_1206x2622.png` | `IMG_3454.PNG` | 拍照、视频、图文一键转高质量菜谱 | 眉标：`AI 智能转菜谱`<br>主标题：`拍照、视频、图文`<br>`一键变身精美食谱`<br>副标题：`粘贴链接或随手拍，自动提炼主辅料与做法` |
| **02** | `appstore_02_structured_recipe_1206x2622.png` | `IMG_3455.PNG` | 食材图鉴 + 量化调料条 + 分阶段步骤 | 眉标：`结构化烹饪体验`<br>主标题：`食材图鉴与量化调料`<br>`下厨一目了然`<br>副标题：`主辅料清晰配比，备菜与下锅两阶段有序跟做` |
| **03** | `appstore_03_private_cookbook_1206x2622.png` | `IMG_3453.PNG` | 精美交互与设计 · 私人菜谱库 | 眉标：`私房菜谱美学`<br>主标题：`质感交互与卡牌堆叠`<br>`珍藏你的专属私厨`<br>副标题：`3D 扇形分类卡片，把拿手好菜装进纸感菜谱本` |
| **04** | `appstore_04_dish_gallery_1206x2622.png` | `IMG_3456.PNG` | 沉浸菜系图鉴 · 灵感随时翻阅 | 眉标：`灵感菜单图鉴`<br>主标题：`精美菜系画廊`<br>`今天吃什么一眼决定`<br>副标题：`清晰标注耗时、热量与难度，翻阅就像逛美食杂志` |
| **05** | `appstore_05_cooking_calendar_1206x2622.png` | `IMG_3457.PNG` | 做菜日历打卡 · 记录三餐烟火气 | 眉标：`三餐烹饪日历`<br>主标题：`每日做菜打卡`<br>`把烟火气存进日历`<br>副标题：`美食圆标点亮每一天，轻松回看下厨足迹与热量` |

---

## 四、5 张 App Store 预览图生图 Prompt 详表

### 通用负面提示词（Negative Prompt，全部 5 张共用）
```text
blurry UI, garbled Chinese characters, misspelled text, distorted app screen, fake buttons, third-party app logos, Xiaohongshu watermark, price tags, discount badges, sale stickers, URLs, low-resolution screenshot, harsh neon gradients, cluttered background, cartoon clip-art, floating random vegetables blocking UI text, stretched phone proportions, alpha transparency, dark muddy shadows
```

---

### 图 01 · AI 一键转菜谱（参考 `doc/preview_assets/IMG_3454.PNG`）

- **设计要点**：突出 Cooky 最核心的「拍照 / 视频 / 图文链接 → 高质量菜谱」转化价值。背景采用温暖晨光纸感渐变，手机展示 `IMG_3454.PNG` 标志性的 3D 悬浮菜谱卡片（「番茄肥牛滑蛋饭」）；标题与手机之间以三枚极简苹果毛玻璃小胶囊轻盈排布（`相机拍照` · `视频导入` · `图文链接`），清晰传达输入方式而不遮挡任何真实界面。
- **中文生图 Prompt**：
  > 苹果 App Store 官方推荐风格竖屏预览截图，严格 9:19.56 竖版构图（目标 1206×2622px）。背景为极具质感的暖纸白到浅燕麦米柔光工作室渐变（#FAF7F2 到 #F1E8DC），顶部右上角带有极柔和的暖陶土漫射光晕。画面上部 26% 为干净克制的苹果编辑风排版区域：顶部一枚小号温润陶土红胶囊眉标「AI 智能转菜谱」；下方居中两行特粗深炭墨简体中文主标题「拍照、视频、图文 / 一键变身精美食谱」，字距微紧、行距紧凑利落；再下方一行精致炭灰副标题「粘贴链接或随手拍，自动提炼主辅料与做法」；标题下方并排三枚极简磨砂白半透明胶囊标签（带精致线性图标）：「拍照识别」「视频转谱」「链接导入」。画面下部 70% 居中摆放一台自然钛金属带灵动岛的 iPhone 16 Pro 样机，呈现真实柔和的桌面悬浮阴影；手机屏幕内 100% 清晰忠实还原参考截图 IMG_3454.PNG 的真实界面（悬浮 3D 卡片「番茄肥牛滑蛋饭」、4 项核心指标、4 列高清食材图鉴），状态栏干净整洁为 9:41 满格信号与满电。整体留白呼吸感十足，苹果 HIG 级光影与工艺质感。
- **English Image Generation Prompt**：
  > Official Apple App Store editorial vertical screenshot composition, tall 9:19.56 portrait aspect ratio (1206x2622px). Clean warm alabaster-to-oatmeal studio gradient backdrop (#FAF7F2 to #F1E8DC) with a subtle diffused warm terracotta ambient glow in the upper right corner. Top 26% features Apple-grade optical typography with generous breathing room: a refined small warm terracotta eyebrow pill reading "AI 智能转菜谱", below it a bold tight-leading two-line Simplified Chinese display headline in deep charcoal (#1C1C1E) reading "拍照、视频、图文" on line 1 and "一键变身精美食谱" on line 2, followed by a crisp muted gray subtitle "粘贴链接或随手拍，自动提炼主辅料与做法", and three minimal frosted-glass horizontal pills with subtle SF-style icons ("拍照识别", "视频转谱", "链接导入"). Lower 70% showcases a sleek Natural Titanium iPhone 16 Pro with Dynamic Island centered cleanly, casting a soft layered ambient and contact shadow. The iPhone screen faithfully and sharply displays the exact UI from reference screenshot IMG_3454.PNG (floating 3D recipe card "番茄肥牛滑蛋饭", 4-column metrics, illustrated ingredient grid), with a clean 9:41 iOS status bar. Ultra-crisp, restrained, Apple Design Award aesthetic.

---

### 图 02 · 结构化高质量菜谱（参考 `doc/preview_assets/IMG_3455.PNG`）

- **设计要点**：放大展示 Cooky 区别于普通笔记类菜谱的「设计护城河」——高清食材图鉴、可视化量化调料配比横条（`盐`、`番茄酱 2勺`、`生抽 1.5勺`、`蚝油 1勺`、`白糖 半勺`）以及「备菜准备 / 下锅制作」两阶段清晰步骤。配色呼应调料条的暖陶土与橄榄绿，在保持极简留白的前提下凸显信息层次。
- **中文生图 Prompt**：
  > 苹果 App Store 官方推荐风格竖屏预览截图，严格 9:19.56 竖版构图（目标 1206×2622px）。背景为柔和暖米白到极淡鼠尾草暖灰工作室渐变（#F9F7F3 到 #EFECE4），带细腻温润自然漫射光。顶部排版区严格与系列第一张保持相同基线高度：小号橄榄绿胶囊眉标「结构化烹饪体验」；两行特粗深炭墨简体中文主标题「食材图鉴与量化调料 / 下厨一目了然」；副标题「主辅料清晰配比，备菜与下锅两阶段有序跟做」。画面下部居中展示一台自然钛金属带灵动岛的 iPhone 16 Pro 样机，屏幕内 100% 精准还原参考截图 IMG_3455.PNG 的全屏菜谱界面（主料 4 种与辅料 2 种高清食材图鉴、彩色量化调料配比横条、Steps 备菜准备与下锅制作分组步骤），顶部状态栏整洁干净（9:41，无模糊重叠背景字）。整体克制高级，柔和自然阴影，苹果杂志级清晰度。
- **English Image Generation Prompt**：
  > Official Apple App Store editorial vertical screenshot composition, tall 9:19.56 portrait aspect ratio (1206x2622px), spatially consistent with card 01. Soft warm ivory-to-linen studio gradient backdrop (#F9F7F3 to #EFECE4) with subtle natural daylight diffusion. Top typography zone aligned to the exact same headline baseline: a refined muted sage-green eyebrow pill "结构化烹饪体验", bold tight-leading two-line Simplified Chinese display headline in deep charcoal (#1C1C1E) reading "食材图鉴与量化调料" on line 1 and "下厨一目了然" on line 2, and clean subtitle "主辅料清晰配比，备菜与下锅两阶段有序跟做". Lower section centers a sleek Natural Titanium iPhone 16 Pro with Dynamic Island and soft studio shadow, faithfully displaying reference screenshot IMG_3455.PNG (4-column illustrated main & auxiliary ingredients, signature color-coded seasoning ratio bars, and two-stage Steps "备菜准备" & "下锅制作") with a clean 9:41 status bar and crisp white top fade. Pure Apple HIG craft and restraint.

---

### 图 03 · 精美交互与私人菜谱库（参考 `doc/preview_assets/IMG_3453.PNG`）

- **设计要点**：展示首页「船长.de私厨 · 家味」标志性的纸感极简排版与 3D 扇形卡牌堆叠分类（米饭精选、经典炒菜、特色面食），让用户一眼爱上这款 App 的交互美学与私人收藏仪式感。
- **中文生图 Prompt**：
  > 苹果 App Store 官方推荐风格竖屏预览截图，严格 9:19.56 竖版构图（目标 1206×2622px），与前两张组成和谐的搜索页三联画。背景为温润奶油白到浅暖沙色工作室渐变（#FBF8F3 到 #F3E9DD），带有极柔和的晨光阴影过渡。顶部统一基线排版：小号暖陶土眉标「私房菜谱美学」；两行特粗深炭墨简体中文主标题「质感交互与卡牌堆叠 / 珍藏你的专属私厨」；副标题「3D 扇形分类卡片，把拿手好菜装进纸感菜谱本」。画面下部居中摆放一台自然钛金属带灵动岛的 iPhone 16 Pro 样机，屏幕内 100% 清晰还原参考截图 IMG_3453.PNG 的首页界面（「船长.de私厨」与「家味」印章、搜索框、米饭精选与经典炒菜的 3D 扇形美食卡牌堆叠），状态栏整洁为 9:41。构图纯粹大气，高级生活美学感。
- **English Image Generation Prompt**：
  > Official Apple App Store editorial vertical screenshot composition, tall 9:19.56 portrait aspect ratio (1206x2622px), completing a cohesive three-panel App Store search triptych with cards 01 and 02. Warm cream-to-soft-sand studio gradient backdrop (#FBF8F3 to #F3E9DD) with gentle sunlit ambient falloff. Top typography aligned to the shared series baseline: small warm terracotta eyebrow pill "私房菜谱美学", bold tight-leading two-line Simplified Chinese display headline in deep charcoal (#1C1C1E) reading "质感交互与卡牌堆叠" on line 1 and "珍藏你的专属私厨" on line 2, and subtitle "3D 扇形分类卡片，把拿手好菜装进纸感菜谱本". Lower section centers a sleek Natural Titanium iPhone 16 Pro with Dynamic Island casting soft layered shadows, faithfully displaying reference screenshot IMG_3453.PNG (editorial home header "船长.de私厨" with subtle "家味" seal, search bar, and signature 3D fanned recipe card decks for "米饭精选" and "经典炒菜") with a crisp 9:41 status bar.

---

### 图 04 · 精美菜系图鉴（参考 `doc/preview_assets/IMG_3456.PNG`）

- **设计要点**：展示二级分类的双列大图美食画廊（「经典炒菜」），每一张美食卡都清晰标注耗时、卡路里和难度，解决“每天不知道吃什么”的高频痛点。**合规特别处理**：彻底清理 `IMG_3456.PNG` 左上角「蒜蓉西兰花」图片中央的微小第三方水印，保证画面纯净无第三方平台痕迹。
- **中文生图 Prompt**：
  > 苹果 App Store 官方推荐风格竖屏预览截图，严格 9:19.56 竖版构图（目标 1206×2622px）。背景为纯净浅暖灰白到淡羊皮纸色工作室渐变（#F8F6F2 到 #EDE7DC），凸显屏幕内垂涎欲滴的美食摄影色彩。顶部统一基线排版：小号深炭灰眉标「灵感菜单图鉴」；两行特粗深炭墨简体中文主标题「精美菜系画廊 / 今天吃什么一眼决定」；副标题「清晰标注耗时、热量与难度，翻阅就像逛美食杂志」。画面下部居中呈现一台自然钛金属带灵动岛的 iPhone 16 Pro 样机，屏幕内忠实还原参考截图 IMG_3456.PNG 的双列美食图鉴界面（蒜蓉西兰花、嫩滑番茄炒蛋、湖南辣椒炒肉、秘制可乐鸡翅、蒜蓉清炒西兰花卡片与底部耗时/大卡/难度标签），并确保西兰花照片画面纯净无任何第三方平台水印，状态栏整洁为 9:41。
- **English Image Generation Prompt**：
  > Official Apple App Store editorial vertical screenshot composition, tall 9:19.56 portrait aspect ratio (1206x2622px). Clean soft warm stone-white to pale parchment studio gradient backdrop (#F8F6F2 to #EDE7DC) so the vibrant food photography inside the app pops naturally. Top typography aligned to the series baseline: refined charcoal eyebrow pill "灵感菜单图鉴", bold tight-leading two-line Simplified Chinese display headline in deep charcoal (#1C1C1E) reading "精美菜系画廊" on line 1 and "今天吃什么一眼决定" on line 2, and subtitle "清晰标注耗时、热量与难度，翻阅就像逛美食杂志". Lower section centers a sleek Natural Titanium iPhone 16 Pro with Dynamic Island and soft studio shadow, faithfully showing reference screenshot IMG_3456.PNG (2-column magazine-style recipe cards with time, calorie, and difficulty badges), with the top-left broccoli photo completely clean and free of any third-party platform watermark, and a clean 9:41 status bar.

---

### 图 05 · 做菜日历打卡（参考 `doc/preview_assets/IMG_3457.PNG`）

- **设计要点**：展示 Cooky 独具温度的情感留存功能——「做菜日历打卡」。日历格子里用圆润精致的真实菜品缩略图点亮下厨日期，下方汇总当日烹饪菜品与总热量，传递“好好吃饭、记录生活烟火气”的长期价值。
- **中文生图 Prompt**：
  > 苹果 App Store 官方推荐风格竖屏预览截图，严格 9:19.56 竖版构图（目标 1206×2622px）。背景为温暖浅杏奶白到柔和暖灰工作室渐变（#FAF7F2 到 #EFE9E0），顶部左侧带一抹极柔和的暖阳橙光晕。顶部统一基线排版：小号温润陶土红眉标「三餐烹饪日历」；两行特粗深炭墨简体中文主标题「每日做菜打卡 / 把烟火气存进日历」；副标题「美食圆标点亮每一天，轻松回看下厨足迹与热量」。画面下部居中呈现一台自然钛金属带灵动岛的 iPhone 16 Pro 样机，屏幕内 100% 精准还原参考截图 IMG_3457.PNG 的做菜日历打卡界面（2026年12月月历视图、日期上的圆形美食打卡缩略图、选中日期高亮与下方「番茄肥牛滑蛋饭」当日记录卡片及「+ 添加菜谱」按钮），状态栏整洁为 9:41。整体温暖治愈、精致克制。
- **English Image Generation Prompt**：
  > Official Apple App Store editorial vertical screenshot composition, tall 9:19.56 portrait aspect ratio (1206x2622px). Warm apricot-cream to soft linen studio gradient backdrop (#FAF7F2 to #EFE9E0) with a delicate warm sunlit glow in the upper left. Top typography aligned to the series baseline: small warm terracotta eyebrow pill "三餐烹饪日历", bold tight-leading two-line Simplified Chinese display headline in deep charcoal (#1C1C1E) reading "每日做菜打卡" on line 1 and "把烟火气存进日历" on line 2, and subtitle "美食圆标点亮每一天，轻松回看下厨足迹与热量". Lower section centers a sleek Natural Titanium iPhone 16 Pro with Dynamic Island casting soft layered shadows, faithfully displaying reference screenshot IMG_3457.PNG (monthly cooking calendar with circular dish photo badges on cooked dates, selected day card "番茄肥牛滑蛋饭 · 15分钟 · 620 kcal", and "+ 添加菜谱" button) with a clean 9:41 status bar. Warm, tactile, Apple-curated editorial finish.

---

## 五、交付物清单与合规自检

生成的 5 张成品均存放于 `doc/preview_assets/` 下：
- `doc/preview_assets/appstore_01_ai_convert_1206x2622.png`
- `doc/preview_assets/appstore_02_structured_recipe_1206x2622.png`
- `doc/preview_assets/appstore_03_private_cookbook_1206x2622.png`
- `doc/preview_assets/appstore_04_dish_gallery_1206x2622.png`
- `doc/preview_assets/appstore_05_cooking_calendar_1206x2622.png`

自检项：
- [x] 分辨率严格为 `1206 × 2622 px`（适配 App Store Connect「带灵动岛的 iPhone 6.1"/6.3"」）
- [x] 不透明 RGB PNG（`hasAlpha: no`）
- [x] 全部中文字体清晰准确，无错别字或乱码
- [x] 手机屏幕内容 100% 忠实于真实 App 截图，无第三方水印或违规促销信息
