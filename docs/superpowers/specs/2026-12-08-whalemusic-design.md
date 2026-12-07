# WhaleMusic 三端音乐播放器架构设计规格（Design Spec）

- **日期**：2026-12-08
- **项目名称**：WhaleMusic
- **目标平台**：macOS（原生 SwiftUI / 液态玻璃设计）、Android（Jetpack Compose / Material Design 3）、HarmonyOS 7（ArkTS / ArkUI 沉浸光感设计）
- **产品定位**：个人自用 / 开源免费分发、本地优先（Local-First）、零后端依赖的插件化音乐播放器

---

## 1. 背景与核心目标

WhaleMusic 的核心特征是**「纯工具空壳 + 用户自主填入音乐源」**：应用本身不内置任何版权音乐或曲库爬虫，而是通过导入社区或自定义的 JS 音源脚本与订阅链接，在 macOS、Android、HarmonyOS 7 三端提供一致且高水准的在线搜索、多音质播放、智能换源、断点续传下载（含元数据与封面/歌词写入）、歌词展示、本地曲库管理与纯本地局域网多端同步体验。

### 1.1 已确认的业务范围（V1 完整功能集）

| 业务域 | 核心能力 |
| --- | --- |
| **音源中心** | 兼容 MusicFree 插件协议；支持单插件 `.js`（URL/本地文件）导入、远程订阅 JSON 批量导入与更新、启用/禁用、自定义 `userVariables` 配置、插件单步调试台 |
| **搜索与发现** | 多音源切换/聚合搜索（单曲、歌手、专辑、歌单）、各音源排行榜与推荐歌单浏览 |
| **播流与智能换源** | 多音质选择（`low` / `standard` / `high` / `super`）、播放队列与循环模式、**本地优先 + 智能跨源替补 + 音质回退**、三端后台播放与系统媒体中心播控 |
| **增强下载管理** | 单曲与歌单批量下载、指定下载音质、并发队列、HTTP `Range` 断点续传、音频魔数校验、自动写入封面/歌词/基础标签（ID3v2.4 / FLAC Vorbis / M4A）及可选 `.lrc`、自定义下载目录与命名模板 |
| **歌词体验** | 同步滚动歌词、原文/翻译双语切换、在线与本地歌词匹配、macOS 菜单栏歌词 + 可拖拽/穿透悬浮桌面歌词 |
| **曲库与歌单** | 我喜欢、自建歌单、通过音源导入外部歌单链接、本地音频文件扫描与在线曲库统一管理 |
| **本地多端同步与备份** | 纯本地局域网直连同步（同 Wi-Fi 下扫码/配对码双向加密增量同步音源、订阅、歌单、收藏与偏好，零云端依赖）+ `.whalebkp` 离线备份包导入导出 |

### 1.2 明确不做的范围（Non-Goals）

- 不自建中心化账号系统、云端转码服务、不依赖任何云盘/WebDAV 等外部云端存储，也不内置任何第三方平台默认抓取代码。
- 局域网同步默认不同步音频本体文件，避免移动端存储空间暴涨；已下载音频按需在各端获取。
- 不针对 Mac App Store / 华为应用市场 / Google Play 的动态代码审核规则阉割 JS 插件运行时能力。

---

## 2. 总体架构与职责划分

采用 **「Rust 共享核心内核（内嵌 QuickJS）+ 三端原生 UI 与音频壳」** 架构。核心原则是：**内核管数据、网络、插件、下载与标签；原生壳管音频硬件、系统媒体会话与平台原生交互**。

```mermaid
flowchart TB
    subgraph Clients["三端原生客户端（Native Shells）"]
        MAC["macOS App<br/>SwiftUI (Liquid Glass)<br/>AVPlayer + MPNowPlaying + 桌面/菜单栏歌词"]
        AND["Android App<br/>Jetpack Compose (Material 3)<br/>Media3 ExoPlayer + MediaSessionService"]
        OHOS["HarmonyOS 7 App<br/>ArkTS / ArkUI (沉浸光感)<br/>AVPlayer + AVSession + BackgroundTasks"]
    end

    subgraph FFI["薄跨端桥接层（Zero Business Logic）"]
        UNIFFI["whale-ffi-uniffi<br/>(Swift + Kotlin 强类型绑定)"]
        NAPI["whale-ffi-ohos<br/>(ohos-rs / N-API .so + .d.ts)"]
    end

    subgraph Core["whale-core（Rust 共享核心）"]
        FACADE["WhaleEngine Facade + Event Bus"]
        RESOLVER["Playable Resolver<br/>(本地优先 + 智能换源 + 音质回退)"]
        DL["DownloadManager + Tagger<br/>(Range 续传 + 魔数校验 + lofty)"]
        STORAGE["SQLite Repository + Local Scanner"]
        SYNC["LAN P2P Sync + .whalebkp 备份"]
        LRC["Lyrics Parser (LRC / 双语合并)"]
    end

    subgraph Runtime["whale-plugin-runtime"]
        QJS["QuickJS-NG 隔离沙箱 (rquickjs)"]
        SHIM["MusicFree Shim Bundle<br/>(axios→reqwest / cheerio / crypto-js / dayjs / he / qs)"]
    end

    MAC --> UNIFFI
    AND --> UNIFFI
    OHOS --> NAPI
    UNIFFI --> FACADE
    NAPI --> FACADE
    FACADE --> RESOLVER
    FACADE --> DL
    FACADE --> STORAGE
    FACADE --> SYNC
    FACADE --> LRC
    RESOLVER --> QJS
    DL --> RESOLVER
    QJS --> SHIM
```

### 2.1 Monorepo 仓库骨架

一次性搭建四模块完整骨架，再按阶段并行推进业务填充：

```text
WhaleMusic/
├── Cargo.toml                     # Rust Workspace 根配置
├── core/
│   ├── whale-core/                # 纯 Rust 核心域：模型、SQLite、Resolver、下载/标签、歌词、LAN 同步
│   ├── whale-plugin-runtime/      # rquickjs 沙箱 + 预编译 MusicFree JS 兼容运行时（shim/）
│   ├── whale-ffi-uniffi/          # UniFFI 适配层 → macOS XCFramework + Android .so/Kotlin
│   └── whale-ffi-ohos/            # ohos-rs / N-API 适配层 → HarmonyOS 7 .so + index.d.ts
├── apps/
│   ├── macos/                     # SwiftUI 液态玻璃原生项目（SwiftPM / Xcode）
│   ├── android/                   # Jetpack Compose + Media3（Gradle Kotlin DSL）
│   └── harmonyos/                 # HarmonyOS 7 ArkTS / ArkUI（Hvigor / ohpm）
├── scripts/
│   ├── build-shim.sh              # 打包 MusicFree JS shim bundle
│   ├── build-macos.sh             # 编译 Rust core + 生成 Swift 绑定 + 打包 XCFramework
│   ├── build-android.sh           # cargo-ndk 编译 .so + 生成 Kotlin 绑定
│   ├── build-ohos.sh              # ohos-rs 编译 arm64-v8a/x86_64 .so + .d.ts
│   └── test-core.sh               # 运行 Rust 单元与集成测试套件
└── docs/
    └── superpowers/specs/         # 设计规格与后续实施计划
```

### 2.2 跨端 FFI 契约设计

`whale-ffi-uniffi` 与 `whale-ffi-ohos` 不承载任何业务分支，只暴露同一份 `WhaleEngine` Facade：

- **命令与查询接口（Async）**：
  - 音源管理：`install_plugin_from_url` / `install_plugin_from_code` / `list_plugins` / `set_plugin_enabled` / `set_plugin_user_vars` / `add_subscription` / `sync_subscriptions` / `debug_plugin`
  - 发现与搜索：`search(plugin_id, query, page, search_type)` / `get_top_lists` / `get_top_list_detail` / `get_recommend_sheets` / `import_music_sheet`
  - 播流与歌词：`resolve_playable(track, quality_pref)` / `get_lyric(track)`
  - 曲库与歌单：`toggle_favorite` / `list_playlists` / `create_playlist` / `add_tracks_to_playlist` / `scan_local_directory` / `record_play_history`
  - 下载管理：`enqueue_download(tracks, quality, target_dir)` / `pause_download` / `resume_download` / `cancel_download` / `list_downloads`
  - 局域网同步与备份：`start_lan_sync_host` / `stop_lan_sync_host` / `sync_with_lan_peer(pairing_payload)` / `export_backup(path, passphrase)` / `import_backup(path, passphrase)`
- **事件订阅流（Callback / Listener）**：
  - `DownloadProgress { task_id, received_bytes, total_bytes, speed_bps }`
  - `DownloadStateChanged { task_id, state, local_path, error }`
  - `LocalScanProgress { scanned, indexed, finished }`
  - `PluginLog { plugin_id, level, message, timestamp_ms }`
- **统一可播载体（`PlayableSource`）**：
  - `{ uri: String, is_local: bool, headers: Map<String, String>, quality: AudioQuality, mime_hint: Option<String>, resolved_plugin_id: Option<String>, fallback_used: bool, expires_at_ms: Option<i64> }`
  - 三端播放器拿到 `PlayableSource` 后：若 `is_local == true` 直接播本地文件；否则将 `headers`（含 `Referer` / `User-Agent` / `Cookie`）原样透传给原生音频引擎。

---

## 3. `whale-core` 核心子系统设计

### 3.1 QuickJS 插件沙箱与 MusicFree 协议兼容层（`whale-plugin-runtime`）

1. **沙箱隔离与稳定性**：
   - 使用 `rquickjs` 运行 QuickJS-NG，每个插件执行独立隔离上下文。
   - 限制单次调用超时（默认 `15_000 ms`）与运行内存上限（默认 `64 MB`），防止死循环或内存泄漏拖垮宿主 App。
2. **MusicFree 兼容运行时（`shim/`）**：
   - 构建期使用 Node/esbuild 将开源兼容库打包为单份纯 JS 字节码/源码嵌入 Rust 二进制，支持插件内的 CommonJS `require(name)`：
     - `axios`：由 JS 壳封装参数/拦截器/responseType，底层调用 Rust 注入的 `__whale_http_request(req)`（基于 `reqwest` + `rustls`），统一支持 HTTPS/TLS、超时、重定向、Cookie、二进制 `ArrayBuffer` 和代理配置。
     - `cheerio`、`crypto-js`、`dayjs`、`he`、`qs`、`big-integer`：直接运行在 QuickJS 沙箱中。
     - 全局补丁：`Buffer`、`URL`、`URLSearchParams`、`TextEncoder`、`TextDecoder`、`atob`/`btoa`、`console`（重定向至内核脱敏日志环）。
3. **支持的标准插件接口**：
   - 元信息：`platform`、`version`、`author`、`srcUrl`、`primaryKey`、`supportedSearchType`、`userVariables`、`hints`、`whaleExt`（可选 WhaleMusic 扩展声明）。
   - 方法：`search`、`getMediaSource`、`getLyric`、`getAlbumInfo`、`getMusicSheetInfo`、`getArtistWorks`、`importMusicSheet`、`importMusicItem`、`getTopLists`、`getTopListDetail`、`getRecommendSheetTags`、`getRecommendSheetsByTag`。
4. **订阅源格式**：
   - 兼容 MusicFree 常见订阅 JSON 格式（`{ "plugins": [{ "name": "...", "url": "...", "version": "..." }] }`），支持一键批量安装、增量检测更新与禁用管理。

### 3.2 本地优先 + 智能换源决策引擎（`Resolver`）

`resolve_playable(track, quality_pref, fallback_policy)` 执行确定性的四级流水线：

1. **Stage 1 — 本地优先命中**：
   - 优先查询 `download_tasks`（已完成）与 `local_tracks`；验证磁盘文件存在且非空。若命中且满足策略（默认：已下载即优先播本地，除非用户显式要求重新拉取更高无损音质），直接返回本地 `PlayableSource`。
2. **Stage 2 — 原音源直链与音质回退**：
   - 若命中 5 分钟内有效内存直链缓存，直接复用。
   - 否则调用原属插件 `getMediaSource(track, preferred_quality)`；若返回空且允许同源降级，按序尝试下一档音质（`super -> high -> standard -> low`）。
   - 若用户设置「无损优先于原源」（即原源缺 `super` 时先跨源寻找 `super`），则在降级前先进入 Stage 3 尝试获取目标音质。
3. **Stage 3 — 智能跨源替补（Smart Fallback）**：
   - 筛选其他已启用、支持 `search(music)` 且未被短期熔断（连续失败 3 次熔断 5 分钟）的插件，并发执行搜索（查询词 `"{title} {artist}"`，限并发 4 路、单路超时 6 秒）。
   - 候选匹配打分规则（满分 100，门槛 ≥ 65 分）：
     - 标准化歌名匹配（去括号版本标注如 `(Live)` 区分处理、繁简/大小写归一化）：最高 50 分
     - 歌手集合交集匹配：最高 30 分
     - 时长偏差匹配（`|d1 - d2| <= 3s` 满分，`<= 8s` 线性衰减，`> 15s` 扣分）：最高 20 分
   - 按分值由高到低依次调用 `getMediaSource`，拿到第一个有效直链即返回，并标记 `fallback_used = true` 与 `resolved_plugin_id`。
4. **Stage 4 — 全部失败**：
   - 返回结构化 `WhaleError::FallbackExhausted { attempts }`，供三端展示具体原因并一键触发「手动换源搜索」。

### 3.3 增强下载器与元数据写入（`DownloadManager` + `Tagger`）

1. **持久化并发队列**：
   - 下载任务写入 SQLite `download_tasks` 表，App 重启后自动恢复 `paused` / `pending` 任务；默认最大并发 3（可配置 1~5）。
   - 支持单曲入队与整张歌单批量入队；重复下载同一曲目同音质时自动去重。
2. **断点续传与防脏文件校验**：
   - 通过 `Resolver` 获取下载直链与 `headers`（同样享受智能换源与音质回退）。
   - 数据先写入 `<target>.whale.part`；若已存在 `.part` 文件则自动附加 `Range: bytes=<offset>-` 续传（若服务端返回 `200 OK` 而非 `206 Partial Content` 则清空重写）。
   - 下载完毕后校验文件前 16 字节魔数（识别 `ID3`/`0xFF 0xFB` MP3、`fLaC` FLAC、`ftyp` M4A/MP4、`OggS` OGG、`RIFF` WAV），**拦截返回 200 但正文为 HTML/JSON 错误页的脏文件**；校验通过后再原子重命名为正式音频文件。
3. **音频元数据与封面/歌词写入（`lofty`）**：
   - 下载完成后后台拉取歌曲封面（JPEG/PNG）与歌词（通过插件 `getLyric`）。
   - 使用 Rust `lofty` 写入标准标签：Title、Artist、Album、Picture（FrontCover）、Lyrics（ID3v2.4 `USLT` / FLAC `LYRICS` / MP4 `©lyr`）；标签写入失败不回滚已下载音频，只记告警日志。
   - 可选配置同步生成同名 `.lrc` 歌词文件；文件命名支持模板（默认 `{artist} - {title}.{ext}`），自动替换路径非法字符并处理重名后缀 ` (1)`。
4. **在线试听缓存与正式下载隔离**：
   - 在线试听缓存存放于独立缓存目录并由 LRU 策略管理上限（默认 `1 GB`，用户可调或一键清空）；正式下载文件存放于用户指定下载目录，两者严格分离。

### 3.4 本地存储与纯本地局域网同步（`Storage` + `LanSync`）

1. **SQLite 核心表设计**：
   - `plugins`（id, name, version, src_url, code, enabled, user_vars_json, updated_at, deleted_at）
   - `subscriptions`（id, name, url, last_synced_at, updated_at, deleted_at）
   - `tracks`（uid, plugin_id, raw_id, title, artist, album, duration_sec, artwork_url, extra_json）
   - `playlists`（id, name, cover_url, source_url, sort_order, updated_at, deleted_at）
   - `playlist_tracks`（playlist_id, track_uid, position, added_at, deleted_at）
   - `favorites`（track_uid, added_at, deleted_at）
   - `play_history`（id, track_uid, played_at）
   - `local_tracks`（id, file_path, title, artist, album, duration_sec, file_size, mtime, format）
   - `download_tasks`（id, track_uid, quality, state, received_bytes, total_bytes, temp_path, final_path, error_msg, created_at, updated_at）
   - `settings`（key, value_json, updated_at）
2. **纯本地局域网直连同步协议（LAN P2P Sync，零云端）**：
   - **临时服务与配对**：任意一台设备点击「开启局域网同步」后，`whale-core` 临时在局域网随机端口启动本地 HTTP 同步服务（同步结束或超时 5 分钟后自动关闭），生成一次性配对信息 `{ host_ip, port, session_token, pairing_pin, expires_at }`，由客户端展示为**二维码 + 6 位数字配对码**（同时广播 mDNS `_whalemusic._tcp.local.` 便于同 Wi-Fi 设备自动发现）。
   - **端到端加密传输**：对端扫码或输入配对码后，双方基于 `session_token + pairing_pin` 通过 HKDF-SHA256 派生一次性会话密钥，使用 AES-256-GCM 加密整个同步报文，防止同局域网明文窃听（保护插件 `userVariables` 等隐私数据）。
   - **一次握手双向合并**：对端发送本地带 `updated_at` 与 `deleted_at` 墓碑的轻量元数据快照（包含 `plugins`、`subscriptions`、`playlists`、`playlist_tracks`、`favorites`、`settings`）→ 主机端在事务内执行 **LWW（Last-Write-Wins）+ 30 天软删除墓碑合并** 并落盘 → 主机端返回加密后的合并结果 → 对端原子写入本地 SQLite，双端即刻一致。
3. **离线备份包（`.whalebkp`）**：
   - 导出为包含 `manifest.json` + 数据快照的 ZIP 文件，便于不在同一局域网时通过 AirDrop / 文件传输完成换机迁移；当用户设置口令时，使用 Argon2id + AES-256-GCM 加密快照以保护敏感插件变量。

---

## 4. 三端原生壳设计

三端保持统一的一级信息架构：**发现/榜单、搜索、我的曲库（收藏/歌单/本地音乐）、下载管理、音源中心、设置** + 全局迷你播控栏与沉浸播放详情页（封面取色 + 双语滚动歌词），并在视觉与系统能力上各自深度原生化。

### 4.1 macOS 端（原生 SwiftUI · 液态玻璃设计）

- **视觉与交互语言**：
  - 采用 **macOS 原生 SwiftUI 液态玻璃（Liquid Glass）设计语言**（目标 macOS 26+ 原生液态玻璃 API：`.glassEffect()`、`GlassEffectContainer`、悬浮式液态玻璃导航栏/底部悬浮播控胶囊、同心圆角层级与专辑封面背景光影折射；在 macOS 15/14 上通过 `#available` 条件优雅降级为 `.ultraThinMaterial`）。
  - 主架构使用 `NavigationSplitView` 侧边栏 + 内容区 + 悬浮玻璃播控胶囊；支持原生键盘快捷键（空格播放/暂停、`⌘F` 搜索、媒体键控制）。
- **音频与系统集成**：
  - `AVPlayer` 配合 `AVURLAssetHTTPHeaderFieldsKey` 透传音源 `headers`；对于极少数 AVPlayer 不原生支持的容器封装（如 OGG/Opus），预留本地音频解码桥接扩展位。
  - 集成 `MPNowPlayingInfoCenter` 与 `MPRemoteCommandCenter`，支持控制中心、锁屏、AirPods 手势切歌与进度拖拽。
- **macOS 专属特性**：
  - **菜单栏歌词**：通过 `NSStatusItem` 在顶部菜单栏实时显示当前单行歌词与快捷播放控制。
  - **悬浮桌面歌词**：无边框浮动 `NSPanel`，支持拖拽定位、字号/配色调节、锁定鼠标穿透模式。
  - **目录持久化权限**：下载目录与本地音乐扫描目录通过 Security-Scoped Bookmark 持久化授权。

### 4.2 Android 端（Jetpack Compose · Material Design 3）

- **视觉与交互语言**：
  - 采用 Jetpack Compose + **Material Design 3**（支持系统 Dynamic Color 及播放页专辑封面动态取色），底部导航栏 + 丝滑可手势上拉展开的沉浸播放详情页（支持双语歌词滚动与点句跳转）。
- **音频与系统集成**：
  - 使用 **AndroidX Media3 (`ExoPlayer`)**，通过 `DefaultHttpDataSource.Factory` 透传音源 `headers`，结合 `SimpleCache` 管理在线试听缓存。
  - 播放引擎托管在 `MediaSessionService` 前台服务中，完整支持锁屏通知栏控制、蓝牙耳机/车载媒体协议、音频焦点打断与拔出耳机暂停。
- **Android 专属特性**：
  - 通过 MediaStore + SAF（Storage Access Framework）扫描本地音频文件与自定义下载保存目录。
  - 下载队列接入前台服务通知进度条；支持按需申请悬浮窗权限开启桌面悬浮歌词。

### 4.3 HarmonyOS 7 端（ArkTS / ArkUI · 沉浸光感设计）

- **视觉与交互语言**：
  - 严格对齐 **HarmonyOS 7 沉浸光感设计规范**：基于 ArkUI `Navigation` 与响应式栅格断点适配手机/折叠屏/平板，采用通透光感材质层次、专辑主色光晕与原生弹簧动效。
- **音频与系统集成**：
  - 使用系统媒体框架 `media.AVPlayer`（通过 `media.createMediaSourceWithUrl` 传入自定义 HTTP Headers）进行在线流式与本地无损播放。
  - 集成 `AVSession` 接入鸿蒙系统播控中心、锁屏卡片与耳机/穿戴设备联动；结合 `BackgroundTasksKit` 申请 `AUDIO_PLAYBACK` 长时后台任务确保持续播流不中断。
- **HarmonyOS 7 专属特性**：
  - 直接加载 `whale-ffi-ohos` 编译产出的 `libwhale_ffi_ohos.so` 与强类型 `index.d.ts` 接口。
  - 通过系统 `AudioViewPicker` / `DocumentViewPicker` 合规访问用户授权的本地音频目录与下载目录。

---

## 5. 错误处理与可观测性

### 5.1 统一跨端错误模型（`WhaleError`）

| 错误类型 | 典型场景 | 系统行为与 UI 反馈 |
| --- | --- | --- |
| `PluginError` | JS 语法错、执行超时（>15s）、缺少必要导出字段、脚本抛出异常 | 隔离单插件失败，不影响其他插件；「音源调试台」可查看脱敏错误堆栈 |
| `FallbackExhausted` | 原音源失效且所有已启用替补源均无法获取有效直链 | 清晰展示尝试过的音源摘要，提供「手动换源搜索」一键入口 |
| `NetworkError` | 断网、DNS 失败、TLS 异常、HTTP 403/404/429 | 下载任务指数退避重试（最多 3 次）；播放时自动尝试换源或给出离线提示 |
| `CorruptMedia` | 下载流校验魔数失败（如收到 HTML 拦截页或 0 字节文件） | 立即丢弃 `.whale.part` 临时文件，拒绝落盘，标记任务失败并提示换源重下 |
| `StorageError` | 目录无写权限、磁盘空间不足、本地文件被外部删除 | 引导用户重新授权目录或清理缓存；本地文件缺失时自动回退在线解析 |
| `SyncError` | 配对码过期/错误、局域网不可达、会话密钥校验失败、协议版本不匹配 | 绝对保护本地 SQLite 事务不损坏，明确提示检查是否处于同一 Wi-Fi 并重新生成配对码 |

### 5.2 脱敏日志与音源调试台

- 内核维护固定容量（如 500 条）的内存环状日志，自动正则脱敏 `Cookie`、`Authorization`、局域网配对令牌与 `userVariables` 中的敏感字段。
- 三端在「音源中心」均提供轻量调试台：选中任意已安装插件，直接输入关键词执行 `search` / `getMediaSource` / `getLyric`，直观看到耗时与原始返回结构，大幅降低社区音源排障成本。

---

## 6. 三层测试与验证策略

1. **L1 核心层（Rust 自动化测试 — 最高覆盖度）**：
   - 使用 `wiremock` 搭建本地 Mock HTTP 音源服务，并在回环地址上直接起停双实例 `whale-core` 端到端测试局域网 P2P 同步。
   - 内置 3 套仿真 MusicFree JS 测试插件：`mock_full.js`（完整正常源）、`mock_no_lossless.js`（缺无损触发跨源替补）、`mock_broken.js`（超时 + 返回 HTML 假音频页）。
   - 自动验证：QuickJS `axios/cheerio/crypto-js/dayjs` 兼容层、15s 超时熔断、本地优先与智能换源打分、HTTP `Range` 断点续传、魔数防脏文件拦截、`lofty` 真实 MP3/FLAC 标签与封面写入并回读校验、LAN P2P 配对加密与双向 LWW/墓碑合并、`.whalebkp` 加密导入导出。
2. **L2 跨端契约层（FFI 冒烟验证）**：
   - 验证 `whale-ffi-uniffi` 生成 Swift / Kotlin 绑定无编译告警，`whale-ffi-ohos` 生成 `.so` 与 `.d.ts` 类型声明完整；验证异步任务取消、错误枚举映射与下载进度回调流。
3. **L3 三端构建与真机验证**：
   - **macOS**：在本机执行 `xcodebuild` 编译并运行真机端到端验收（导入音源 → 搜索 → 液态玻璃播放页 → 智能换源 → 下载校验标签 → 菜单栏/悬浮歌词）。
   - **Android**：执行 `./gradlew assembleDebug testDebugUnitTest` 校验构建与单测，并支持真机/模拟器安装验收。
   - **HarmonyOS 7**：通过 DevEco Studio 工具链（`hvigorw`）编译验证 `.hap` 与 N-API `.so` 集成，在模拟器或真机验证沉浸光感 UI、`AVPlayer` + `AVSession`。

---

## 7. 分阶段里程碑（一次性骨架 + 并行填充）

为匹配「一次性完成总架构与四模块骨架，再分阶段并行填充业务功能」的节奏，后续实施计划将划分为以下阶段：

- **Phase 0（骨架与工具链就绪）**：初始化 Rust Workspace（`whale-core` / `whale-plugin-runtime` / `whale-ffi-uniffi` / `whale-ffi-ohos`）、构建脚本以及 macOS / Android / HarmonyOS 7 三个可编译的最小可运行壳工程，打通三端到内核的 `ping / version` FFI 闭环。
- **Phase 1（内核核心能力闭环）**：完成 QuickJS + MusicFree Shim、SQLite 曲库模型、本地优先 + 智能换源引擎、断点续传下载器 + `lofty` 标签写入、歌词解析与局域网 P2P 同步/离线备份，并通过全量 L1 自动化测试。
- **Phase 2（三端主流程并行填充）**：三端原生壳并行接入「音源中心 → 搜索与发现 → 播放引擎与系统播控 → 歌词页 → 歌单与下载管理 → 本地扫描与局域网扫码同步」，并打磨各端专属体验（macOS 液态玻璃与桌面/菜单栏歌词、Android Media3 与动态取色、HarmonyOS 7 沉浸光感与 AVSession）。
- **Phase 3（端到端联调与发布打包）**：真实社区音源回归测试、三端局域网直连互同步联调、产出 macOS DMG / Android APK / HarmonyOS 7 HAP 构建流程。
