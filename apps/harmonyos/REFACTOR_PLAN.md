# WhaleMusic 鸿蒙端 UI 全面重构实施计划

## 0. 决策前提（用户已确认）

| 决策 | 选择 |
|---|---|
| 对齐深度 | **布局骨架 + 交互逻辑**（功能与数据逻辑完全不动） |
| 导航结构 | **只规范化，不改结构**：保持「首页」「我的」2 枚页签、现有二级页与设置入口层级 |
| 品牌色 | **保持深海鲸蓝** `#0A66FF` / `#3B9EFF` |
| 验证方式 | **构建 + 真机安装验证**（`192.168.8.10:41699`） |

张力处理：用户同时选了「改布局骨架」与「不改导航结构」。落地为——**信息架构与导航层级不动**，但**页面内部布局骨架与交互逻辑按华为音乐对齐**。

## 1. 调研结论（已核实的关键事实）

### 1.1 官方设计规范（数值已核对，见 `WhaleTheme.ets` 注释）
- 圆角 5 档：4 / 8 / 16 / 20 / 32vp；图片类用 8vp，卡片 16vp，按钮 20vp，半模态 32vp
- 间隔：手机边距 16vp，卡片间 12vp，控件间 16/8vp，主次文本上下 2vp
- 字阶：Title 30/24/20 Bold；Subtitle 18/16/14 Medium；Body 16/14/12；Caption 12/10
- 色彩语义：font_primary 90% / secondary 60% / tertiary 40%；comp_divider 20%
- 悬浮页签：56vp 高、图标 24vp、2 枚固定宽度 168vp（<600）/ 184vp（≥600）
- 沉浸光感场景：顶部悬浮 ULTRA_THIN；底部悬浮 THIN；任意位置弹出 THICK；半模态 ULTRA_THICK
- 触控热区：推荐 ≥48vp，必须 ≥40vp；字号推荐 ≥12vp
- 对比度：深色正文 ≥5:1、浅色正文 ≥4.5:1、图标/辅助文本 ≥3:1

### 1.2 华为音乐关键事实（含来源可信度）
- **底部导航 = 悬浮胶囊 + MiniBar 并排**（`HdsTabs` + `barFloatingStyle` + `miniBar`）——第三方实测「播放入口做成底部导航旁的小圆盘」+ 官方「MiniBar 跟页签栏高度相等且水平对齐」。**这是华为音乐最强布局签名**。
- **MiniBar 折叠/展开双态**：窄屏默认折叠（紧凑控制条），宽屏默认展开（完整信息+控制按钮），系统按设备宽度自动适配（官方明确）。
- **MiniBar 封面 = 圆形 + `Stack` 层叠环形进度条**（官方最佳实践明确）。
- **首页顶栏常驻搜索框**（官方《多设备音乐应用最佳实践》首页分区 2「顶部页签及搜索框」）。
- **歌单详情 = 标题栏滚动渐变模糊（`IMMERSIVE_GRADIENT_BLUR`）+ 封面信息区 + 曲目列表**（官方明确）。
- **一镜到底转场**（首页→歌单详情，引力动效）——媒体反复强调的最强交互签名。
- **播放页 = Swiper 横向分页（封面/歌词）+ 下滑手势收起 + 封面 `scale()` 缩放**（官方明确）。
- **「歌曲/歌手栏」与「进度条」之间大幅留白**（12.11.35.100 起签名式留白）。
- 搜索页三层：历史搜索 → 猜你喜欢 → 热搜榜（官方模板 README）。

### 1.3 明确不复刻（无来源支持 / 与项目规范冲突）
滑动封面切歌、列表行滑动操作、下拉刷新、华为音乐红色品牌色、会员中心、听书、「音乐厅」页签、AI 助手入口、动态封面。

## 2. SDK 能力核实结论

| 能力 | 状态 | 说明 |
|---|---|---|
| `HdsTabs` + `barFloatingStyle` | ✅ 可用 | `@kit.UIDesignKit`，6.1.0(23) 起 |
| `HdsTabs.miniBar` | ✅ 可用 | `miniBarBuilder` / `miniBarWidth` / `miniBarStyle` / `onBarStyleChange` / `barLayoutMode` |
| `HdsTabsFloatingStyle` | ✅ 可用 | `barWidth` / `barSideMargin` / `barBottomMargin` / `gradientMask` / `miniBar` / `adaptToHandedness` / `systemMaterialEffect` |
| `ScrollEffectType.IMMERSIVE_GRADIENT_BLUR` | ✅ 可用 | HDS 标题栏滚动渐变模糊 |
| `hdsMaterial.getSystemMaterialTypes()` | ✅ 可用 | 材质能力检测，避免硬编码档位 |
| ArkUI `Tabs.barFloatingStyle` | ✅ 可用 | API 26 降级路径，无 MiniBar |

**风险点**：HDS 组件对 `@kit.UIDesignKit` 的依赖需在 `oh-package.json5` 确认；真机需 HarmonyOS 7（已连接设备待确认版本）。若 HDS 不可用则整体降级到 ArkUI 原生 `Tabs` + 自建 MiniBar 并排布局。

### 2.1 真机验证结论（设备 `192.168.8.10:41699` = HarmonyOS 7.0.0.130 / SGT-AL00）

已用临时探针页实测，**结论如下**（探针已删除，产物已清理）：

| 验证项 | 结果 |
|---|---|
| `HdsTabs` 编译 | ✅ 通过（`@kit.UIDesignKit` 为系统 kit，无需 ohpm 依赖） |
| `HdsTabs` 运行 | ✅ 悬浮胶囊页签正常渲染，2 枚页签显示正确 |
| `barFloatingStyle` + `gradientMask` + `systemMaterialEffect` | ✅ 正常，渐变蒙层与材质生效 |
| `miniBar` 折叠/展开切换 | ✅ 正常：窄屏默认折叠（页签胶囊在左 + MiniBar 圆形在右），展开时互换 |
| **`miniBarBuilder` 写法** | ⚠️ **只接受官方箭头包装形式** `() => this.builder()` |

**关键踩坑（必须写进实现）**：
1. `miniBarBuilder: this.builder`（裸引用）→ MiniBar 容器出现但**内容完全为空**
2. `miniBarBuilder: this.builder(args)`（带括号直接调用）→ 内容**渲染成全屏尺寸**铺在页签后方，不受 MiniBar 约束
3. `miniBarBuilder: () => { this.builder() }`（箭头 + 块体）→ **应用启动即 JsError 崩溃**
4. `miniBarBuilder: () => this.builder()`（官方箭头 + 表达式体）→ ✅ **正确**，MiniBar 圆形封面正常渲染
5. 调试陷阱：临时页若不在 `main_pages.json` 中，`loadContent` 会静默失败导致整页空白；`EntryAbility` 硬编码 `loadContent('pages/Index')`，换页需同步改这两处
6. `TabBarSymbol` 不能从 `@kit.ArkUI` 导入（需用对象字面量，与上一提交修的黑屏问题同源）

## 3. 现状与目标差距清单

| # | 文件 | 现状问题 | 目标 |
|---|---|---|---|
| 1 | `pages/Index.ets` | 页签 `barSideMargin: 44`、`barHeight: 58` 硬编码；MiniBar 悬浮在页签上方（与华为音乐相反） | `HdsTabs` 悬浮胶囊 + MiniBar 并排；宽度按断点 168/184vp；高度 56vp |
| 2 | `components/MiniPlayerBar.ets` | 独立悬浮胶囊，`bottom: 82` 与页签叠放冲突 | 移入 `HdsTabs.miniBar`，圆形封面 + 环形进度；折叠/展开双态 |
| 3 | `views/DiscoverView.ets` | 搜索框藏在标题栏图标后（`hideTitleBar` 切换）；歌单用 2 列 Grid | 顶栏常驻搜索框；歌单横向滚动卡片；歌曲列表单列 |
| 4 | `components/SheetDetailView.ets` | 居中大图 + 双胶囊按钮；无标题栏模糊 | 标题栏 `IMMERSIVE_GRADIENT_BLUR`；封面信息区窄屏水平布局；曲目单列 |
| 5 | `components/NowPlayingSheet.ets` | 顶部 SegmentButton 三态切换；封面 268 固定尺寸 | Swiper 横向分页（封面/歌词）；下滑手势收起 + 封面 `scale()`；歌名与进度条间大幅留白 |
| 6 | `components/TrackRow.ets` | 封面 48vp 圆角 8、字号 15/12、圆角 12 | 对齐内容型列表行高 64vp、封面 48vp/8vp 圆角、字号 14/12、右侧 12vp 间隔 |
| 7 | `views/LibraryView.ets` | 3 卡片并排 + 横向云端歌单 | 分类导航卡片网格（我的喜欢/歌单/本地/最近播放/已下载）+ 常用服务列表 |
| 8 | `views/SearchView.ets` | 无搜索页前置层；结果单列固定 | 历史搜索 → 推荐词 → 热搜榜三层；结果直板机单列 / 折叠屏平板双列 |
| 9 | 全局 | 圆角 10/14/18/22/28 自造；字号 10/11/13vp 低于推荐值 | 官方 5 档圆角；字号 ≥12vp（角标例外按 Caption 10vp） |

## 4. 实施阶段

### 阶段 0：基础令牌 ✅ 已完成
- [x] `color.json` base/dark 改为官方语义 Token（font 90/60/40%、divider 20%），新增 `tabbar_mask`
- [x] 新建 `theme/WhaleTheme.ets`（圆角/间隔/字阶/控件规格/动效/材质/工具方法）
- [x] 14 个文件全量改名为 `WhaleTheme`（35 个成员全覆盖校验后执行），构建通过
- [ ] **待清理**：`theme/ImmersiveLight.ets` 已无任何引用，需删除（删除操作被权限策略拦截，留给用户执行）

### 阶段 1：App Shell ✅ 已完成并真机验证
- [x] `Index.ets` 改用 `HdsTabs` + `barFloatingStyle` + `miniBar`；保留 2 枚页签与全部 `navPathStack` 路由
- [x] `MiniPlayerBar.ets` 重写为 MiniBar builder：圆形封面 + `Stack` 环形进度 + 播放/暂停/下一首；折叠态紧凑、展开态完整
- [x] 保留 `bindSheet` 播放页、`GlobalToastBanner`、平台登录菜单
- [x] 真机验证（HarmonyOS 7.0.0.130）：启动无黑屏、页签切换正常、MiniBar 显示封面+环形进度、点击展开播放页正常、音频在播
- [x] 已移除原「左右滑动切歌」手势（与 HdsTabs 页签切换手势冲突，且华为音乐无此来源支持）

### 阶段 2：列表基元（影响面最大，先做）
- `TrackRow.ets` 按内容型列表规范重做；保留收藏、菜单、选择模式、长按回调全部接口
- 抽出 `SectionHeader`（内容型子标题，对齐宫格左边缘）与 `EmptyState`（统一空状态）共享组件

### 阶段 3：首页
- 顶栏常驻搜索框（sm 两行 / md+ 单行），点击进入搜索页
- 全源热门歌曲单列列表；推荐歌单横向滚动卡片 + 「更多」
- 保留 `aggregateHomeFeed(20, 30)` 与跨源去重逻辑

### 阶段 4：歌单/专辑/歌手详情
- `NavDestination` 标题栏滚动渐变模糊
- 封面信息区：窄屏水平布局（封面 + 标题 + meta），宽屏垂直
- 保留播放全部、下载全部、批量选择、跨源加载全部逻辑

### 阶段 5：播放页
- Swiper 横向分页（封面 ↔ 歌词）；保留队列面板
- 下滑手势收起 + 封面 `scale()` 缩放
- 歌名/歌手与进度条间大幅留白
- 保留双语歌词、点句跳转、歌词偏移、音质菜单、下载菜单、歌单菜单、换源展示

### 阶段 6：我的 + 搜索
- `LibraryView` 分类导航卡片网格 + 常用服务列表；设置入口位置**保持右上角**（用户选「不改结构」）
- `SearchView` 三层前置（历史/推荐/热搜）；结果列表按断点单列/双列

### 阶段 7：验证与收尾
- `./scripts/build-ohos.sh` 构建 → hdc 安装 → 逐页截图检查后删除
- 深浅色两套均需检查对比度
- 同步更新 `AGENTS.md`（仅记录实际改动，不改未落地项）
- 写全局 + 项目工作日志

## 5. 不改动的部分（硬约束）
- Rust 内核、FFI 桥接、`WhaleCoreBridge` / `WhaleStore` 全部接口
- 全源聚合 + 跨源去重 + 分页语义
- 品牌色、深浅色语义资源机制、`colorInvert: false` 红线
- 2 枚页签、设置入口在「我的」右上角
- 全端简体中文文案

## 6. 已知风险
1. **HDS 依赖**：需确认 `oh-package.json5` 与真机 HarmonyOS 7 版本；不可用则降级 ArkUI 原生路径
2. **HdsTabs 行为差异**：MiniBar 折叠/展开由系统按宽度自动控制，需真机确认 2 枚页签下的实际表现
3. **回归风险**：上一提交刚修过 `TabBarSymbol` 构造导致的黑屏，换 HdsTabs 需重新验证启动
4. **官方文档空白**：G2 连续圆角、行高、搜索框尺寸、媒体列表行高、mini player 规格均无官方数值，需按项目约定自定并在代码注释标明
