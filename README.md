# WhaleMusic

零云端依赖、本地优先（Local-First）的 HarmonyOS 7 音乐播放器。采用 **「Rust 共享核心内核 + ArkTS 原生端壳」** 架构：Rust 内核内嵌 QuickJS 沙箱以运行落雪（LX Music）自定义音源。

> 当前首个版本仅包含 **HarmonyOS 7** 端。

## 截图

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

- **内置平台引擎**：纯 Rust 原生实现网易云音乐、QQ 音乐、酷狗音乐、酷我音乐，覆盖搜索（歌曲 / 歌手 / 专辑 / 歌单）、榜单、推荐歌单、歌单导入、专辑与歌手详情、歌词。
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
  whale-ffi-uniffi/       UniFFI 桥接层（预留给后续桌面 / 移动端）
apps/
  harmonyos/              HarmonyOS 7（API 26）ArkTS/ArkUI 原生端
assets/                   品牌标识矢量源文件与截图
scripts/                  构建、测试与图标生成脚本
```

## HarmonyOS 端能力

`@kit.ArkUI` / `@kit.UIDesignKit` 原生组件、G2 连续曲率圆角、沉浸材质、漏斗形变播放详情页、悬浮玻璃 Dock 播控、多选三阶段衔接动画、AVSession 实况窗循环模式切换、深浅色三档外观模式。

## 快速开始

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

真机无线安装：

```zsh
HDC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
"$HDC" tconn <设备IP:端口>
"$HDC" -t <设备IP:端口> install -r apps/harmonyos/entry/build/default/outputs/default/entry-default-signed.hap
"$HDC" -t <设备IP:端口> shell aa start -a EntryAbility -b com.whalemusic.harmony
```

## 设计规范

品牌主题色为**深海鲸蓝**（浅色 `#0A66FF` / 深色 `#3B9EFF`，渐变 `#34A2FF → #0047CC`），界面文案统一使用简体中文。

## 许可证

MIT
