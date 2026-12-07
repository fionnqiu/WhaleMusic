# WhaleMusic 工程协作指南（AGENTS.md）

## 1. 架构概览

WhaleMusic 采用 **「Rust 共享核心内核（内嵌 QuickJS）+ 原生端壳」** 架构，零云端依赖、本地优先（Local-First）：

- `core/whale-plugin-runtime`：`rquickjs` QuickJS-NG 隔离沙箱 + `reqwest` (`rustls-tls`) HTTP 桥接 + MusicFree JS 兼容运行时（`shim/dist/musicfree-shim.js`）。
- `core/whale-core`：SQLite 存储、4 级本地优先 + 智能跨源换源引擎、HTTP `Range` 断点续传下载器 + `lofty` 标签/封面/歌词写入、双语 LRC 解析、本地曲库扫描、局域网直连加密同步（LAN P2P）与 `.whalebkp` 加密备份。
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

- **严格原生组件规范（强制）**：所有交互控件优先并全面采用 HarmonyOS `@kit.ArkUI` 官方原生组件，禁止手写伪按钮、伪分段栏、伪页签或自拼搜索框：
  - 顶栏与右上角入口：原生 `Navigation.title(..., { systemMaterial })` + `Navigation.menus(Array<NavigationMenuItem>)`
  - 底部页签栏：原生 `Tabs` + `BottomTabBarStyle.of(TabBarSymbol, title)`（仅保留 **「首页」「我的」** 2 枚）
  - 搜索栏：原生 `Search` + 原生文本 `Button('取消')`（「首页」顶栏点击搜索图标触发 `hideTitleBar` 平滑切换展开）
  - 分段切换 / 筛选胶囊 / 分组标题 / 卡片与列表按压态：原生 `SegmentButton`、`ChipGroup`、`SubHeader` 与 `Button({ type: ButtonType.Normal, stateEffect: true })`
- **信息架构**：「我的」页右上角提供原生「设置」入口（内部以 `SegmentButton` 整合「音源与订阅」「播放与存储」「同步与备份」），页面下方所有二级曲库内容（我喜欢的音乐、自建与导入歌单、最近播放、本地音乐、已下载与队列）**全部采用视觉卡片展示**，配合下方自建歌单快捷卡片区、悬浮胶囊迷你播控栏与暗调专辑光晕沉浸播放详情页。
- **鸿蒙 7 原生能力**：融合 HarmonyOS 7 **沉浸光感**（`uiMaterial.ImmersiveMaterial`）、阻尼比 `1` 弹簧动效（`curves.springMotion(0.4, 1)` / `curves.responsiveSpringMotion(0.3, 1)`）、G2 连续曲线圆角（`.borderRadius(...)` + `.clip(true)`）与 `.edgeEffect(EdgeEffect.Spring)` 边界回弹。
- **深浅色对比度红线（强制）**：
  - 严禁在浅色或自适应页面上为 `ImmersiveMaterial` 设置 `colorInvert: true`，避免底部页签文字/图标反白导致白底白字不可读。
  - 严禁在可随系统深浅色切换的容器或文本上硬编码单色 hex（如 `#FFFFFF` / `#F3F6FB`），必须统一使用 `resources/base/element/color.json` 与 `resources/dark/element/color.json` 中的语义颜色资源 `$r('app.color.*')`。

### 4.2 macOS 桌面端（`apps/macos/`）

- **信息架构**：左侧栏设置 **3 个一级项（「发现」「我的曲库」「设置」）**；「我的曲库」下设可折叠二级菜单（「喜欢的音乐」「歌单」「最近播放」「本地音乐」）；全局搜索（`⌘F` 聚焦、`Esc` 退出）集成到窗口顶栏覆盖全页面；「已下载与下载队列」作为顶栏右侧独立胶囊按钮弹出的液态玻璃 Popover（不设导航栏标签页）；「音源中心」内嵌在「设置」页内。
- 原生 SwiftUI **液态玻璃（Liquid Glass）**（严格遵循 Apple HIG 分层纪律）：仅对浮动功能层（顶栏搜索胶囊、独立下载胶囊与 Popover、底部悬浮播控栏、全局提示胶囊）在 macOS 26+ 使用 `.glassEffect(...)` 与 `GlassEffectContainer`（macOS 14–15 降级 `.ultraThinMaterial`），内容层卡片使用原生语义表面，全端响应 `accessibilityReduceMotion` 与 `accessibilityReduceTransparency`；保留菜单栏歌词、可拖拽/鼠标穿透悬浮桌面歌词与 Security-Scoped Bookmark 持久化授权。

## 5. 常用构建、测试与无线部署命令

- **重生成跨端图标与 Logo**：`swift scripts/generate-brand-assets.swift`

- **Rust 核心测试**：`./scripts/test-core.sh`
- **macOS 构建、测试与 DMG 打包**：`./scripts/build-macos.sh [--package]`
- **HarmonyOS 7 编译与签名打包**：`./scripts/build-ohos.sh`
  - 注意：`hvigor/hvigor-config.json5` 与根 `oh-package.json5` 须保持 `modelVersion: "6.0.0"`，`build-profile.json5` 使用 API 26 (`26.0.1`)，本地签名目录 `apps/harmonyos/.sign/` 严禁提交至 Git。
- **HarmonyOS 无线调试安装**：
  ```zsh
  HDC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
  "$HDC" tconn <设备IP:端口>
  "$HDC" -t <设备IP:端口> install -r apps/harmonyos/entry/build/default/outputs/default/entry-default-signed.hap
  "$HDC" -t <设备IP:端口> shell aa start -a EntryAbility -b com.whalemusic.harmony
  ```
