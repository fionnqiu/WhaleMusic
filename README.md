# WhaleMusic

零云端依赖、本地优先（Local-First）的跨平台音乐播放器。采用 **「Rust 共享核心内核 + 原生端壳」** 架构：一份 Rust 内核同时驱动 HarmonyOS 7 与 macOS 两端，内嵌 QuickJS 沙箱以运行落雪（LX Music）自定义音源。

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
  whale-ffi-uniffi/       面向 macOS 的 UniFFI 桥接层
  whale-ffi-ohos/         面向 HarmonyOS 7 的 napi-ohos N-API 桥接层
apps/
  harmonyos/              HarmonyOS 7（API 26）ArkTS/ArkUI 原生端
  macos/                  macOS SwiftUI 原生端（macOS 26+ 液态玻璃）
  android/                Android 骨架（暂缓维护）
assets/brand/             品牌标识矢量源文件
scripts/                  构建、测试与图标生成脚本
```

## 端上能力

| 端 | 说明 |
|---|---|
| **HarmonyOS 7** | `@kit.ArkUI` / `@kit.UIDesignKit` 原生组件、G2 连续曲率圆角、沉浸材质、漏斗形变播放页、悬浮玻璃 Dock 播控、AVSession 实况窗循环模式切换 |
| **macOS** | SwiftUI 液态玻璃、3 项侧栏 + 折叠曲库菜单、全局搜索、菜单栏歌词与悬浮桌面歌词、下载队列 Popover |

## 快速开始

### 环境要求

- Rust 工具链（`cargo`、`rustup`）
- HarmonyOS：`DevEco Studio`（含 OpenHarmony NDK），API 26
- macOS：Xcode / Swift 工具链

### 常用命令

```zsh
# Rust 内核测试
./scripts/test-core.sh

# macOS 构建（--package 打包 DMG）
./scripts/build-macos.sh [--package]

# HarmonyOS 7 编译与签名打包
./scripts/build-ohos.sh

# 重生成跨端图标与 Logo
swift scripts/generate-brand-assets.swift
```

HarmonyOS 真机无线安装：

```zsh
HDC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
"$HDC" tconn <设备IP:端口>
"$HDC" -t <设备IP:端口> install -r apps/harmonyos/entry/build/default/outputs/default/entry-default-signed.hap
"$HDC" -t <设备IP:端口> shell aa start -a EntryAbility -b com.whalemusic.harmony
```

## 设计规范

品牌主题色为**深海鲸蓝**（浅色 `#0A66FF` / 深色 `#3B9EFF`，渐变 `#34A2FF → #0047CC`），全端界面文案统一使用简体中文。详细的工程协作与视觉规范见 [AGENTS.md](./AGENTS.md)。

## 许可证

MIT
