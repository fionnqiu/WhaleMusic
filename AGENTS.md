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

### 4.1 HarmonyOS 7 移动端（`apps/harmonyos/`）

- **布局基线**：参考 **Apple Music** 移动端信息架构与视觉节奏——大标题导览、5 枚精简底部页签（发现 / 搜索 / 曲库 / 音源 / 设置，下载管理归属曲库首屏入口）、悬浮胶囊迷你播控栏、暗调专辑光晕沉浸播放详情页、清晰的列表分割线与分组设置卡片。
- **鸿蒙 7 原生能力**：融合 HarmonyOS 7 **沉浸光感**（`uiMaterial.ImmersiveMaterial`）、阻尼比 `1` 弹簧动效（`curves.springMotion(0.4, 1)` / `curves.responsiveSpringMotion(0.3, 1)`）、连续曲线圆角（`.borderRadius(...)` + `.clip(true)`）与 `.edgeEffect(EdgeEffect.Spring)` 边界回弹。
- **深浅色对比度红线（强制）**：
  - 严禁在浅色或自适应页面上为 `ImmersiveMaterial` 设置 `colorInvert: true`，避免底部页签文字/图标反白导致白底白字不可读。
  - 严禁在可随系统深浅色切换的容器或文本上硬编码单色 hex（如 `#FFFFFF` / `#F3F6FB`），必须统一使用 `resources/base/element/color.json` 与 `resources/dark/element/color.json` 中的语义颜色资源 `$r('app.color.*')`。

### 4.2 macOS 桌面端（`apps/macos/`）

- 原生 SwiftUI **液态玻璃（Liquid Glass）**：macOS 26+ 使用 `.glassEffect(...)` 与 `GlassEffectContainer`，macOS 14–15 降级 `.ultraThinMaterial`；保留菜单栏歌词、可拖拽/鼠标穿透悬浮桌面歌词与 Security-Scoped Bookmark 持久化授权。

## 5. 常用构建、测试与无线部署命令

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
