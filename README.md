# WhaleMusic

WhaleMusic 是一款本地优先的聚合音乐播放器，提供 macOS 和 HarmonyOS 7 原生客户端。两个客户端通过 Rust 共享核心访问音乐平台，并通过 QuickJS 沙箱运行落雪（LX Music）自定义音源。

[下载 macOS 版（Apple 芯片）](https://github.com/fionnqiu/WhaleMusic/releases/tag/macos-v0.1.0) · [下载 HarmonyOS 7 版](https://github.com/fionnqiu/WhaleMusic/releases/tag/v1.0.0)

## 这是什么

- 它把网易云音乐、QQ 音乐、酷狗音乐三个平台的搜索、榜单、推荐歌单、歌单导入、歌词等能力，用纯 Rust 内核原生实现，并统一聚合到一个界面里——搜索与推荐会并发查询全部已启用平台并跨源去重。
- 它内置落雪（LX Music）自定义音源运行时，可在设置里管理、启用多个音源，播放时按优先级轮询、失败自动转移，并支持跨平台智能换源。
- 它是**本地优先**的：播放记录、歌单、下载与缓存全部保存在设备本地 SQLite，不依赖任何自建云端服务；多设备之间通过局域网直连加密同步或 `.whalebkp` 加密备份文件迁移数据。
> 免责声明：本项目仅供个人学习与技术研究使用。应用本身不提供、不托管任何音乐内容；所有音频资源来自用户自行配置的第三方平台与音源，请在使用时遵守相关平台的服务条款并尊重音乐版权。

## HarmonyOS 截图

| 首页 | 我的 | 播放详情 |
|---|---|---|
| ![首页](./assets/screenshots/01-home.jpg) | ![我的](./assets/screenshots/02-mine.jpg) | ![播放详情](./assets/screenshots/03-now-playing.jpg) |

| 歌曲菜单 | 全源聚合搜索 | 歌单详情 |
|---|---|---|
| ![歌曲菜单](./assets/screenshots/04-song-menu.jpg) | ![搜索](./assets/screenshots/05-search.jpg) | ![歌单详情](./assets/screenshots/06-playlist.jpg) |

| 设置 | LX 音源 |
|---|---|
| ![设置](./assets/screenshots/07-settings.jpg) | ![LX 音源](./assets/screenshots/08-lx-sources.jpg) |

## 特性

- **内置平台引擎**：纯 Rust 原生实现网易云音乐、QQ 音乐、酷狗音乐，覆盖搜索（歌曲 / 歌手 / 专辑 / 歌单）、榜单、推荐歌单、歌单导入、专辑与歌手详情、歌词。
- **LX 音源运行时**：`rquickjs` 隔离沙箱 + HTTP 桥接 + zlib，完整支持 `globalThis.lx` 事件协议与 `utils.crypto` / `utils.zlib`，内置 16 个 LX 音源，支持多源按优先级故障转移。
- **双层播放解析**：本地优先 4 级缓存 → LX 音源轮询 → 内置平台直链兜底 → 跨平台智能换源。
- **下载与曲库**：HTTP `Range` 断点续传、`lofty` 标签 / 封面 / 歌词写入、双语 LRC 解析、本地曲库扫描。
- **同步与备份**：局域网直连加密同步（LAN P2P）与 `.whalebkp` 加密备份。
- **全源聚合搜索与推荐**：并发查询全部已启用音源并跨源去重，支持指定平台优先排序与分页续载。
- **平台账号**：各平台登录态管理与严格 VIP 有效性校验。

## 架构

```
core/
  whale-plugin-runtime/   QuickJS-NG 沙箱 + HTTP 桥接 + LX 音源运行时（shim/dist/lx-shim.js）
  whale-core/             内置平台引擎、播放解析、下载器、歌词、曲库扫描、同步、SQLite 存储
  whale-ffi-ohos/         面向 HarmonyOS 7 的 napi-ohos N-API 桥接层
  whale-ffi-uniffi/       macOS 等客户端使用的 UniFFI 桥接层
apps/
  macos/                  macOS 14 及以上 SwiftUI 原生端
  harmonyos/              HarmonyOS 7（API 26）ArkTS/ArkUI 原生端
assets/                   品牌标识矢量源文件与截图
scripts/                  构建、测试与图标生成脚本
```

## HarmonyOS 端能力

`@kit.ArkUI` / `@kit.UIDesignKit` 原生组件、G2 连续曲率圆角、沉浸材质、漏斗形变播放详情页、悬浮玻璃 Dock 播控、多选三阶段衔接动画、AVSession 实况窗循环模式切换、深浅色三档外观模式。

## macOS 安装与构建

适用于搭载 Apple 芯片的 Mac，需 macOS 14 或更高版本。支持菜单栏歌词、桌面悬浮歌词、本地曲库和局域网同步。

下载 [WhaleMusic_v0.1.0_macOS.dmg](https://github.com/fionnqiu/WhaleMusic/releases/download/macos-v0.1.0/WhaleMusic_v0.1.0_macOS.dmg)，打开磁盘映像，将 WhaleMusic 拖入「应用程序」。此版本采用本地临时签名，未经 Apple 公证，首次打开时系统可能提示无法验证开发者。

从源码构建时，请安装 Xcode 26 和 Rust 工具链，在仓库根目录运行以下命令。脚本会生成 Swift 绑定和 XCFramework，运行测试并打包。

```zsh
rustup target add aarch64-apple-darwin
./scripts/build-macos.sh --package
```

构建产物位于 `apps/macos/build/WhaleMusic.app` 和 `apps/macos/build/WhaleMusic.dmg`。

## HarmonyOS 安装

### 方式一：直接安装发布包（推荐）

1. 打开本仓库的 [**Releases**](https://github.com/fionnqiu/WhaleMusic/releases) 页面，下载最新版本的安装包，命名格式为 `WhaleMusic_<版本号>_HarmonyOS.hap`（例如 `WhaleMusic_v1.0.0_HarmonyOS.hap`）。
2. 用数据线或无线调试把 hap 装到 HarmonyOS 7 真机上。

无线调试安装（需先在手机「设置 → 开发者选项 → 无线调试」中开启，并确保电脑与手机在同一局域网）：

```zsh
HDC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"

# 连接设备（IP:端口 取自手机无线调试页面）
"$HDC" tconn <设备IP:端口>

# 安装（-r 表示覆盖升级）
"$HDC" -t <设备IP:端口> install -r WhaleMusic_v1.0.0_HarmonyOS.hap

# 启动
"$HDC" -t <设备IP:端口> shell aa start -a EntryAbility -b com.whalemusic.harmony
```

USB 连接时更简单：`"$HDC" install -r WhaleMusic_v1.0.0_HarmonyOS.hap` 即可。

### 方式二：用 DevEco Studio 运行

1. 用 DevEco Studio 打开 `apps/harmonyos` 目录。
2. 在 **File > Project Structure > Signing Configs** 中勾选自动签名。
3. 选择真机或模拟器，点击 **Run**，或执行 `./scripts/build-ohos.sh` 后手动安装 `entry/build/default/outputs/default/entry-default-signed.hap`。

### 安装要求

- 系统版本：**HarmonyOS 7（API 26）** 及以上，手机 / 平板 / 2in1 设备均可。
- 架构：arm64-v8a。
- 首次启动后，请在「我的 → 设置」中按需启用平台与 LX 音源；如需使用平台账号能力，需自行登录对应平台账号。

## HarmonyOS 源码构建

### 环境要求

- Rust 工具链（`cargo`、`rustup`）
- DevEco Studio（含 OpenHarmony NDK），API 26

### 常用命令

```zsh
# Rust 内核测试
./scripts/test-core.sh

# HarmonyOS 7 编译与签名打包
./scripts/build-ohos.sh

# 重生成图标与 Logo
swift scripts/generate-brand-assets.swift
```

构建产物位于 `apps/harmonyos/entry/build/default/outputs/default/entry-default-signed.hap`，安装方式见上文「安装」一节。

## 设计规范

品牌主题色为**深海鲸蓝**（浅色 `#0A66FF` / 深色 `#3B9EFF`，渐变 `#34A2FF → #0047CC`），界面文案统一使用简体中文。

## 许可证

MIT
