# WhaleMusic 工程协作指南（AGENTS.md）

## 1. 架构概览

WhaleMusic 采用 **「Rust 共享核心内核（内嵌 QuickJS LX 运行时）+ 原生端壳」** 架构，零云端依赖、本地优先（Local-First）：

- `core/whale-plugin-runtime`：`rquickjs` QuickJS-NG 隔离沙箱 + `reqwest` (`rustls-tls`) HTTP 桥接 + `flate2` zlib 压缩解压 + 纯 **落雪（LX Music）自定义音源** 运行时（`shim/dist/lx-shim.js`，完整支持 `globalThis.lx` 事件协议、`utils.crypto.md5`/`aesEncrypt`/`rsaEncrypt`/`randomBytes` 与 `utils.zlib`）。
- `core/whale-core`：
  - **底层内置平台引擎（`platforms/`）**：纯 Rust 原生实现网易云音乐（`wy`，支持 EAPI 加密）、QQ 音乐（`tx`，`musicu.fcg`、`uin` 解析）、酷狗音乐（`kg`）与酷我音乐（`kw`），完整覆盖 4 维搜索（含歌手）、榜单、推荐歌单、歌单导入、专辑详情、歌手作品、双语/标准歌词、可选 `cookie` 变量与 CDN URL 清洗。
  - **上层 LX 双层播放解析（`resolver.rs`）**：SQLite 存储、4 级本地优先 + 多 LX 音源按优先级轮询故障转移 + 内置平台直链兜底 + 智能跨平台换源引擎、HTTP `Range` 断点续传下载器 + `lofty` 标签/封面/歌词写入、双语 LRC 解析、本地曲库扫描、局域网直连加密同步（LAN P2P）与 `.whalebkp` 加密备份。
- `core/whale-ffi-uniffi`：面向 macOS 与 Android 的 UniFFI 薄桥接层。
- `core/whale-ffi-ohos`：面向 HarmonyOS 7（API 26）的 `napi-ohos` N-API 薄桥接层。

## 2. 平台维护优先级（Maintenance Priority）

- **第一优先维护目标**：**HarmonyOS 7（`apps/harmonyos/`）** 与 **macOS（`apps/macos/`）**。
- **暂缓维护**：`apps/android/` 仅作保留骨架，除非用户明确提出 Android 需求，否则功能演进与视觉迭代优先并同步落在 **HarmonyOS 7** 与 **macOS** 两端。

## 3. 语言与文案统一规范

- **全端统一使用简体中文**：所有面向用户的界面标题、页签名称、按钮、空状态提示、错误反馈、状态标签（如「等待中」「下载中」「已换源」「无损 FLAC」）必须统一使用自然、简洁的简体中文，禁止出现中英混排或英文残留标签。

## 4. 视觉与 UI 设计规范

### 4.0 全局统一品牌色彩与临时标识

- **统一主题色：深海鲸蓝**：
  - 浅色主色 `#0A66FF`（柔光底 `rgba(10, 102, 255, 0.12–0.14)`）
  - 深色主色 `#3B9EFF`（柔光底 `rgba(59, 158, 255, 0.20)`）
  - 品牌渐变 `#34A2FF → #0047CC`
- **品牌标识（极简几何「鲸尾 × 声波」）**：矢量源文件保存在 `assets/brand/`，通过 `swift scripts/generate-brand-assets.swift` 同步生成 macOS `.icns` 与 HarmonyOS 7 分层/启动/端内图标资源。

### 4.1 HarmonyOS 7 移动端（`apps/harmonyos/`）

- **严格原生组件规范（强制）**：所有交互控件优先并全面采用 HarmonyOS `@kit.ArkUI` 与 `@kit.UIDesignKit` 官方原生组件，禁止手写伪按钮、伪分段栏、伪页签或自拼搜索框：
  - 应用级沉浸材质开关：`entry/src/main/module.json5` 启用 `ohos.arkui.UIMaterial.state = enable`，使原生 `Toggle`、`Slider`、`SegmentButton`、`ChipGroup`、`Menu`、`Dialog`、`Toast` 等获得系统级材质效果。
  - 顶栏与二级路由：`HdsNavigation` + `HdsNavDestination`（`@kit.UIDesignKit`），统一配置 `ScrollEffectType.IMMERSIVE_GRADIENT_BLUR`（`maskExtraHeight: 32`）与 `hdsMaterial.MaterialType.IMMERSIVE` + `MaterialLevel.ADAPTIVE`，并显式设置 `contentStyle`（`WhaleTheme.TEXT_PRIMARY`）及绑定 `AppStorage` `isDarkMode` / `wm_showNowPlaying` 的 `.systemBarStyle(...)` 与 `window.setWindowSystemBarProperties`，配合顶部/底部 `ignoreLayoutSafeArea` 全屏贯通滚动。
  - 一体式居中 Dock 暨持续悬浮播控：主壳采用隐藏默认底栏的原生 `Tabs`（支持临界阻尼弹簧平滑切页动画，默认启动进入「我的」页）搭配根层唯一一层均匀雾面 56vp 原生圆角玻璃胶囊（`MiniPlayerBar`，直接挂载 ArkUI 原生 `.borderRadius(28)` + `.backgroundEffect({ radius: 32, ... color: WhaleTheme.DOCK_GLASS, policy: BlurStyleActivePolicy.ALWAYS_ACTIVE })` + `0.7vp` `DOCK_BORDER` + 柔和悬空投影，保证半圆胶囊与阴影轮廓完全重合、无四角重影；全端 `ImmersiveMaterial` 禁用 `lightEffect` 且禁止任何中心高亮/点光源发白效果；根层底部渐变蒙层使用同色相 `tabbar_mask_start -> tabbar_mask` 防止浅色模式灰黑条；一级页宽 `86% / max 322vp`、二级页宽 `71% / max 269vp`）。一级页所有元素在同一层级平铺（「首页」· `[封面 + 歌名/歌手]` 跑马灯式连续左右滑切歌——触发阈值加长至 ≥54vp/42% 视口宽、常驻 `BlendMode.DST_IN` 左右双侧羽化模糊边缘过渡且槽内左缩进 `10vp` 保证静止态不遮挡封面、整块曲目信息完全滑走后相邻曲目衔接滑入 · 单键播放/暂停 ·「我的」，带 `BounceSymbolEffect`；自动持久化恢复上次播放记录，无记录时仅显示「暂无播放」）；进入歌单/曲库/本地与下载等音乐二级页后平滑收窄为居中纯播控胶囊并切换为 **3 键（上一首 / 播放暂停 / 下一首）**，仅歌单多选（下沉缩放淡出消失）与设置页自动隐藏。
  - 顶部提示与搜索栏：全局操作反馈统一采用鸿蒙原生 `UIContext.getPromptAction().showToast`（顶部 `Alignment.Top` + `vp2px` 安全区偏移弹出，原生自带沉浸光感）；「首页」与「我的」顶栏右侧均提供原生沉浸光感搜索图标（位于「我的」设置按钮左侧），点击触发挂载在 `Index` 根层的统一搜索浮层——**不切换底层 Tab**，`EntryAbility` 在 `windowStage.loadContent` 完成后同步真实 `topSafeVp`/`bottomSafeVp` 并监听 `avoidAreaChange`，搜索框以顶栏 `40×40vp` 搜索圆形按钮真实高度与位置（全屏根 `Stack` 内 `y = topSafeVp + 7.5vp, h = 40vp`）及 `24vp` 放大镜图标尺寸为基准，采用单一连续 G2 玻璃胶囊从圆形按钮无缝形变为顶部搜索框（同一 `24vp` 放大镜图标像素级重合起手并平滑左移、无拼接切换），同时底层当前页面下沉淡出；歌单/收藏详情页同样在根层以同一无拼接 G2 玻璃胶囊从顶栏右侧搜索按钮形变并全程悬浮于歌单顶部（顶部渐隐遮罩与容器高度同步计入 `topSafeVp`），下方曲目列表可自由滚动；点进搜索结果详情页时全局搜索浮层自动让位并在返回后保留结果，`Index.onBackPress` 与取消按钮逆向平滑收缩回原页搜索按钮。
  - 分段切换 / 菜单 / 分组标题 / 设置列表与按压态：设置二级页尽量避免使用 `SegmentButton` Tab 切换——播放/下载/缓存设置页采用原生设置列表行 + `bindMenu(..., { placement: Placement.BottomRight, offset: { x: -12, y: 2 }, systemMaterial: THICK })` 就近贴右侧交互项下方展开，外观主题页采用原生单选勾选列表；音质档位文案全端统一为「标准 / 高品质 / 极高 / 无损」；LX 音源设置页列表项仅展示「名称 · 版本 + 支持平台图标」（左滑或轻触菜单就近右侧弹出删除；内置 LX 共 16 源、默认启用前 4 源，已下线 `lx_builtin_jiexiang`），「更新」按钮置入标题栏右上角原生沉浸光感按钮。
- **G2 连续曲率圆角（Squircle）与鸿蒙 7 中性分层**：
  - 几何引擎：`theme/SmoothCorner.ets` 通过 `vp2px()` 精确生成 G2 曲率连续三阶贝塞尔 `PathShape` 裁剪路径（覆盖全应用所有非正圆矩形、胶囊按钮/搜索栏/Dock 以及底部抽屉仅顶部双角 `createTopClipShape`，仅正圆保留原生几何精度），`components/G2Container.ets` 提供 `G2Card`、`G2Artwork`（外层阴影与内层 `clipShape` 分离避免阴影被裁）与通用轻量裁切容器 `G2ClipBox`。
  - 深浅色分层与外观模式：全面对齐 HarmonyOS 7 官方中性灰黑体系，彻底消除与原生 `ImmersiveMaterial` 的冷暖色差——浅色模式采用 **雪域灰** 分层（`page_bg: #F1F3F5`、`surface_card: #FFFFFF`、`surface_elevated: #E6E8EB`、`card_border: #0A000000`）；深色模式采用 **纯黑中性炭灰** 分层（`page_bg: #000000`、`surface_card: #191A1C`、`surface_elevated: #26282B`、`card_border: #14FFFFFF`）；半模态（`bindSheet` `ULTRA_THICK` + `RenderStrategy.OFFSCREEN`）内卡片统一使用 `surface_sheet_card`（`#EBFFFFFF` / `#E6202226`，避免卡片过透发虚）。`EntryAbility` 启动与 `WhaleStore.setThemeMode` 支持「跟随系统 / 浅色模式 / 深色模式」三档持久化切换与状态栏实时对比度联动。
- **信息架构与页面交互**：
  - 「我的」页与「首页」共享 `56vp` `HdsNavigationTitleMode.MINI` 顶部栏，两页主 `Scroll` 显式设置 `.align(Alignment.TopStart)`（避免短内容被默认居中拉偏）并在内层 `Column` 统一设置 `.padding({ top: Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 8 })`，使首页首元素（「推荐歌单」无外边距标题行）与我的首元素（登录账号卡）均准确位于标题栏下方等距 `8vp` 且零重叠；首页推荐歌单卡片标题区限定最多 2 行并固定 2 行基准高度（`38vp`，`lineHeight: 19`），确保全部推荐歌单卡片高度严格齐平；「我的」页支持账号卡片内联平台切换/登录（已删除头像右下角重复平台徽标，弹窗无「当前平台操作」冗余标题、压缩右侧状态为单行「已登录 / 未登录」并约束宽度 `224–260vp` 零换行，自动过滤「设置 → 平台」中已关闭的平台）、`BindSheet` 半模态（平台登录管理）、紧凑单行 4 列视觉快捷卡片（**收藏、本地、下载、最近播放**——其中「本地」与「下载」分别直达独立页面，「最近播放」去重保留最新 500 条并虚拟化流畅滚动）；「云端歌单」（首次加载后本地缓存列表与已打开详情，切换平台或退出时自动释放旧平台内存与磁盘缓存并加载新平台，外层按屏幕左右边距 `padding + clip(true)` 固定裁剪防止横滑越界，QQ 端自动过滤 `"?n=1"` 等无效短路径并从歌单首曲 `album.pmid` / 有效 CDN 补全「我喜欢」封面）与「自定义歌单」（`3/4/5` 列网格，内核与详情页统一自动选取歌单最上方第一首有效歌曲作为歌单封面，同歌单按「歌名 + 歌手」仅保留最新添加平台版本）均去掉外层盒子与副标题，仅展示无框 **120% 放大封面 + 歌单名称** 并保持左右严格齐边；右上角原生「设置」入口内建 4 组 `HdsListItemCard` 菜单及对应详情子页（含平台账号、精简 LX 音源、原生菜单/单选列表风格的播放/下载/缓存/外观主题设置；缓存支持按最大缓存空间或最大缓存歌曲数 LRU 管理，且在线播放歌曲自动静默缓存，下次收听无需联网）。
  - 歌单与曲库详情页（`SheetDetailView` & `LibraryCategoryView` 「收藏」）：统一采用参考现代流媒体排布的去外框设计——顶栏 `<` 与歌单内搜索图标 + 无框 `104vp` 封面与标题 + 双全宽圆角胶囊主按钮（自建歌单「添加歌曲 / 下载」，其余歌单与收藏「存入歌单 / 下载」）+ 「播放全部 N / 排序 / 多选」操控栏（排序方式按歌单/收藏独立持久化记忆，下次进入自动沿用）+ 去外盒舒展列表；手机单列列表采用 `ListItemGroup` + `LazyForEach`（`TrackListDataSource` + `@ObjectLink ReactiveTrackRow`）按需虚拟化与 O(1) 原位状态刷新，流畅承载数千首云端歌单；全部歌单与「收藏」均支持长按或点击多选图标进入多选态——选中曲目采用柔和品牌柔光圆角底板（无生硬细框线）+ 主题色标题高亮 + 自定义圆形勾选徽章；进入多选时执行三阶段衔接动画（① 曲目列表集体向右平滑平移露出勾选框、② 延迟 90ms 主 Dock 向下缩小收起消失、③ 延迟 115ms 多选底部操作栏自下方缓慢放大浮起；退出多选时完整逆向平滑还原），系统返回键优先退出多选或悬浮搜索不退出当前页面。
  - 播放详情页（`NowPlayingSheet`）放弃抽屉拉起，改以 Dock 播控区（`wm_dockPlayX/Y/W/H`）为精确起点与终点在根 `Stack` 原地做漏斗收缩展开/收起（小尺寸折叠前夕顶部 `MiniMorphPreview` 与共享封面动态并排对齐 `[封面] [歌名/歌手] [播放/暂停]` 并平滑对齐落入 Dock、强制白色状态栏、`onBackPress` 拦截系统返回收缩回 Dock），支持单手势跟手下拉缩回、`sm` 封面页采用大封面窄边距布局（左右各约 `18vp`）并在歌名与进度条之间展示 1–2 行可点实时同步歌词、非当前页子树以 `Visibility.None` 与动态 `zIndex` 隔离防止歌词 `List` 拦截封面页红心收藏点击、横滑共享封面缩小锚定到歌词页左上角 `46vp` 迷你封面（顶栏仅留 `∨` 与弹性形变双点指示器，已删除右上角三点菜单）、`md`/`lg` 双栏分屏、暗调专辑光晕背景、整体上移的现代播放器控制区（进度条、5 键主播控区含 4 档循环模式，与底部 3 枚纯图标拉开 `28vp` 间距，仅保留：`音质 sq_circle` / `下载 arrow_down_circle` / `加歌单 plus_square`；歌词页右下角合并为单一「词」`lyrics_square` 按钮，点开呼出底部抽屉支持调节歌词大小、双语翻译开关与快慢同步偏移）及上滑深色玻璃待播队列；`AVSessionManager` 与 `WhaleStore` 同步注册 `setSupportedLoopModes` 与 `on('setLoopMode')`/`on('setTargetLoopMode')`，在鸿蒙实况窗/灵动胶囊卡片内即可直接切换顺序播放、单曲循环、列表循环与随机播放。
- **首页聚合推荐**：首页**取消按音源分类的 Chip 切换**，小标题精简为「推荐歌单」（已移除右侧手动刷新按钮）与「热门歌曲」，初始加载展示呼吸动效骨架屏；顶部接入原生 `Refresh` 下拉刷新（阈值 `64vp`，指示胶囊精准锚定在 `HdsTitleBar` 正下方，仅刷新推荐歌单与热门歌曲）；每次刷新由 Rust 内核并发拉取各已启用平台最多 12 张靠前热门榜单（按步长每批 3 榜轮换）与跨热门分类/页码轮换推荐歌单，基于按排名衰减权重的无放回随机抽样（Efraimidis–Spirakis）并按「歌名 + 主歌手」与「歌单标题」跨源去重展示（移动端歌单 30 个，热门歌曲固定分页默认 30 首、滑到底部继续上滑每批自动续载 30 首不重复新歌），兼顾高热度与持续探索体验。
- **平台账号 VIP 严格校验**：各平台登录态解析均执行有效会员校验，杜绝未开通或已过期账号误显会员（QQ 音乐严格过滤 `lvinfo` 中 `_g.png`/`_gray`/`_off`/`0` 级置灰或普通图标，仅认点亮会员徽标；网易云对 `vipType > 0` 账号二次校验 `/api/music-vip-membership/{front,client}/vip/info` 的 `rights === true && expireTime > now_ms`；酷我/酷狗校验有效标志位与到期时间）。
- **搜索全源聚合**：搜索页由内核 `search_all_with_sort` 并发查询全部支持该类型的已启用音源并跨源去重（单曲：歌名 + 主歌手；歌手：歌手名；专辑：专辑名 + 主歌手；歌单：歌单标题），顶部提供原生排序下拉菜单（「默认排序」或指定单一平台优先排序，`THICK` 菜单材质）；第 N 页为各音源第 N 页的合并结果，任一音源仍有下一页即可继续加载；专辑与歌手均支持点击打开曲目详情页。
- **鸿蒙 7 原生能力**：全面融合 HarmonyOS 7 原生材质与系统模糊（`.backgroundEffect`、`uiMaterial`、`hdsMaterial`，全局禁用中心高光 `lightEffect: null`）、阻尼比 `1` 弹簧动效（`curves.springMotion(0.4, 1)` / `curves.responsiveSpringMotion(0.3, 1)`）、真实 G2 连续曲率圆角（`PathShape`）与 `.edgeEffect(EdgeEffect.Spring)` 边界回弹。
- **深浅色对比度红线（强制）**：
  - 严禁在浅色或自适应页面上为 `ImmersiveMaterial` 设置 `colorInvert: true`，避免底部页签文字/图标反白导致白底白字不可读；`HdsNavigation` / `HdsNavDestination` 启用 `IMMERSIVE` 材质时必须显式设置 `contentStyle` 与跟随 `isDarkMode` 的 `systemBarStyle`。
  - 严禁在可随系统深浅色切换的容器或文本上硬编码单色 hex（如 `#FFFFFF` / `#F3F6FB`），必须统一使用 `resources/base/element/color.json` 与 `resources/dark/element/color.json` 中的语义颜色资源 `$r('app.color.*')`。

### 4.2 macOS 桌面端（`apps/macos/`）

- **信息架构**：左侧栏设置 **3 个一级项（「发现」「我的曲库」「设置」）**；「我的曲库」下设可折叠二级菜单（「喜欢的音乐」「歌单」「最近播放」「本地音乐」）；全局搜索（`⌘F` 聚焦、`Esc` 退出）集成到窗口顶栏覆盖全页面；「已下载与下载队列」作为顶栏右侧独立胶囊按钮弹出的液态玻璃 Popover（不设导航栏标签页）；「音源中心」内嵌在「设置」页内。
- **发现页全源聚合**：发现页**取消音源 Picker**；自动聚合全部已启用音源的榜单歌曲与推荐歌单，由内核跨源去重后统一展示（歌曲 40 首、歌单 30 个）。
- **搜索全源聚合**：搜索提供原生排序菜单（「默认排序」或指定平台优先排序），统一走内核 `search_all_with_sort`，合并去重规则、专辑/歌手可点击打开及分页语义和 HarmonyOS 端保持一致。
- 原生 SwiftUI **液态玻璃（Liquid Glass）**（严格遵循 Apple HIG 分层纪律）：仅对浮动功能层（顶栏搜索胶囊、独立下载胶囊与 Popover、底部悬浮播控栏、全局提示胶囊）在 macOS 26+ 使用 `.glassEffect(...)` 与 `GlassEffectContainer`（macOS 14–15 降级 `.ultraThinMaterial`），内容层卡片使用原生语义表面，全端响应 `accessibilityReduceMotion` 与 `accessibilityReduceTransparency`；保留菜单栏歌词、可拖拽/鼠标穿透悬浮桌面歌词与 Security-Scoped Bookmark 持久化授权。

## 5. 常用构建、测试与无线部署命令

- **重生成跨端图标与 Logo**：`swift scripts/generate-brand-assets.swift`

- **Rust 核心测试**：`./scripts/test-core.sh`
- **macOS 构建、测试与 DMG 打包**：`./scripts/build-macos.sh [--package]`
- **HarmonyOS 7 编译与签名打包**：`./scripts/build-ohos.sh`
  - 注意：`hvigor/hvigor-config.json5` 与根 `oh-package.json5` 须保持 `modelVersion: "6.0.0"`，`build-profile.json5` 使用 API 26 (`26.0.1`)，本地签名目录 `apps/harmonyos/.sign/` 严禁提交至 Git。
- **HarmonyOS 修改自动构建并更新真机（强制）**：每次完成涉及 HarmonyOS 端（包括 `apps/harmonyos/`、共享内核 `core/` 或跨端资源）的修改后，必须自动执行 `./scripts/build-ohos.sh` 重新编译签名，并通过 `hdc list targets` 检测在线设备，将最新的 `apps/harmonyos/entry/build/default/outputs/default/entry-default-signed.hap` 覆盖安装（`install -r`）到 HarmonyOS 真机并自动拉起 `EntryAbility`（`com.whalemusic.harmony`）；若当前未检测到在线设备，则在回复中明确说明未连接设备及已生成的签名包路径。
- **HarmonyOS 无线调试安装**：
  ```zsh
  HDC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
  "$HDC" tconn <设备IP:端口>
  "$HDC" -t <设备IP:端口> install -r apps/harmonyos/entry/build/default/outputs/default/entry-default-signed.hap
  "$HDC" -t <设备IP:端口> shell aa start -a EntryAbility -b com.whalemusic.harmony
  ```
