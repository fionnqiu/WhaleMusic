import {
  SymbolGlyphModifier,
  TextModifier
} from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { HdsListItemCard, IconSize, PrefixIcon, SuffixArrow } from '@kit.UIDesignKit';
import {
  AppSettings,
  AudioQuality,
  BackupSummary,
  FallbackPolicy,
  LanSyncHostInfo,
  LanSyncResult,
  PluginMeta,
  StreamCacheLimitMode,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import {
  AppImmersiveStyle,
  AppMaterialComponentKey,
  AppMaterialLevel,
  AppThemeMode,
  WhaleTheme
} from '../theme/WhaleTheme';
import { SmoothCorner } from '../theme/SmoothCorner';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { defaultAppSettings, WhaleStore } from '../state/WhaleStore';
import { HarmonyFilePicker } from '../storage/HarmonyFilePicker';
import { G2Card, G2ClipBox } from '../components/G2Container';
import { MiniPlayerBar } from '../components/MiniPlayerBar';
import { MultiSelectBottomDock } from '../components/MultiSelectBars';
import { PluginsView } from './PluginsView';

export type SettingsSectionKey =
  | 'platforms'
  | 'lx_sources'
  | 'playback'
  | 'download'
  | 'cache'
  | 'lan_sync'
  | 'backup'
  | 'appearance'
  | 'about';

export interface SettingsNavParam {
  initialTab?: number;
}

export interface SettingsSectionParam {
  section: SettingsSectionKey;
  title: string;
}

export interface AppearanceComponentParam {
  componentKey: AppMaterialComponentKey;
  title: string;
}

interface SettingsMenuItem {
  key: SettingsSectionKey;
  title: string;
  subtitle: string;
  icon: Resource;
  tint: string | Resource;
  badgeBg: Resource;
}

/**
 * 一级「设置」菜单列表页（HarmonyOS 7 分组 G2 卡片设计）：
 * - 按鸿蒙原生设置视觉风格划分为 4 个 G2 卡片分组（音源与平台 / 播放与存储 / 数据与同步 / 关于），
 *   保留全部 8 个二级设置页面入口不变。
 */
@Component
export struct SettingsView {
  @Prop initialTab: number = 0;

  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_cacheBytes') cacheBytes: number = 0;
  @StorageProp('wm_cacheTrackCount') cacheTrackCount: number = 0;
  @StorageProp('wm_settings') storedSettings: AppSettings = defaultAppSettings();
  @StorageProp('wm_engineVersion') engineVersion: string = '';
  @StorageProp('wm_themeMode') themeMode: AppThemeMode = 'system';
  @StorageProp('wm_immersiveStyle') immersiveStyle: AppImmersiveStyle = WhaleTheme.DEFAULT_IMMERSIVE_STYLE;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Consume('navPathStack') navPathStack: NavPathStack;

  private formatCacheCapLabel(bytes: number): string {
    const mb = Math.round(bytes / (1024 * 1024));
    if (mb >= 1024) {
      return `${(mb / 1024).toFixed(mb % 1024 === 0 ? 0 : 1)} GB`;
    }
    return `${mb} MB`;
  }

  private sourceItems(): SettingsMenuItem[] {
    const builtinCount = this.plugins.filter((p: PluginMeta) => p.source_kind === 'builtin_platform' && p.enabled).length;
    const lxCount = this.plugins.filter((p: PluginMeta) => p.source_kind !== 'builtin_platform' && p.enabled).length;
    return [
      {
        key: 'platforms',
        title: '平台',
        subtitle: `已启用 ${builtinCount} 个平台`,
        icon: $r('sys.symbol.music_house_fill'),
        tint: WhaleTheme.ACCENT_PRIMARY,
        badgeBg: WhaleTheme.ACCENT_SOFT
      },
      {
        key: 'lx_sources',
        title: 'LX 音源',
        subtitle: `已启用 ${lxCount} 个音源`,
        icon: $r('sys.symbol.dot_radiowaves'),
        tint: WhaleTheme.ACCENT_EMERALD,
        badgeBg: WhaleTheme.CARD_EMERALD_SOFT
      }
    ];
  }

  private mediaItems(): SettingsMenuItem[] {
    return [
      {
        key: 'playback',
        title: '播放设置',
        subtitle: '音质、换源策略与本地优先',
        icon: $r('sys.symbol.slider_horizontal_2'),
        tint: WhaleTheme.ACCENT_PRIMARY,
        badgeBg: WhaleTheme.ACCENT_SOFT
      },
      {
        key: 'download',
        title: '下载设置',
        subtitle: '音质、目录、命名模板与歌词',
        icon: $r('sys.symbol.arrow_down_circle'),
        tint: WhaleTheme.ACCENT_AMBER,
        badgeBg: WhaleTheme.CARD_AMBER_SOFT
      },
      {
        key: 'cache',
        title: '缓存设置',
        subtitle: (this.storedSettings.stream_cache_limit_mode ?? 'bytes') === 'count'
          ? `已缓存 ${this.cacheTrackCount} 首 / 上限 ${this.storedSettings.stream_cache_max_tracks ?? 100} 首`
          : `已用 ${WhaleTheme.formatBytes(this.cacheBytes)} / 上限 ${this.formatCacheCapLabel(this.storedSettings.stream_cache_max_bytes)}`,
        icon: $r('sys.symbol.externaldrive'),
        tint: WhaleTheme.ACCENT_EMERALD,
        badgeBg: WhaleTheme.CARD_TEAL_SOFT
      }
    ];
  }

  private syncItems(): SettingsMenuItem[] {
    return [
      {
        key: 'lan_sync',
        title: '局域网同步',
        subtitle: '同 Wi-Fi 设备直连同步',
        icon: $r('sys.symbol.wifi'),
        tint: WhaleTheme.ACCENT_PRIMARY,
        badgeBg: WhaleTheme.ACCENT_SOFT
      },
      {
        key: 'backup',
        title: '离线备份',
        subtitle: '自建歌单与收藏导出恢复',
        icon: $r('sys.symbol.archivebox'),
        tint: WhaleTheme.ACCENT_AMBER,
        badgeBg: WhaleTheme.CARD_AMBER_SOFT
      }
    ];
  }

  private aboutItems(): SettingsMenuItem[] {
    return [
      {
        key: 'appearance',
        title: '外观主题',
        subtitle: `${WhaleTheme.themeModeLabel(this.themeMode)} · 组件级沉浸光感`,
        icon: $r('sys.symbol.paintbrush'),
        tint: WhaleTheme.ACCENT_PRIMARY,
        badgeBg: WhaleTheme.ACCENT_SOFT
      },
      {
        key: 'about',
        title: '关于',
        subtitle: this.engineVersion.length > 0 ? `WhaleMusic · v${this.engineVersion}` : 'WhaleMusic',
        icon: $r('sys.symbol.info_circle'),
        tint: WhaleTheme.TEXT_SECONDARY,
        badgeBg: WhaleTheme.SURFACE_ELEVATED
      }
    ];
  }

  private openSection(item: SettingsMenuItem): void {
    const param: SettingsSectionParam = {
      section: item.key,
      title: item.title
    };
    this.navPathStack.pushPath({ name: 'SettingsSection', param: param });
  }

  @Builder
  SettingsGroupCard(items: SettingsMenuItem[]) {
    G2Card({
      radius: WhaleTheme.RADIUS_MD,
      cardPadding: { left: 4, right: 4, top: 4, bottom: 4 }
    }) {
      Column() {
        ForEach(items, (item: SettingsMenuItem, idx: number) => {
          Column() {
            // 采用鸿蒙原生 HdsListItemCard + sys.symbol.* 系统图标，统一按压态、排版字阶与深浅色对比度
            HdsListItemCard({
              prefixItem: new PrefixIcon({
                iconSize: IconSize.SYSTEM_ICON,
                iconValue: {
                  symbol: new SymbolGlyphModifier(item.icon).fontColor([item.tint])
                }
              }),
              textItem: {
                primaryText: {
                  text: item.title,
                  modifier: new TextModifier().fontColor(WhaleTheme.TEXT_PRIMARY)
                },
                secondaryText: {
                  text: item.subtitle,
                  modifier: new TextModifier().fontColor(WhaleTheme.TEXT_SECONDARY)
                }
              },
              suffixItem: new SuffixArrow({ color: WhaleTheme.TEXT_MUTED }),
              cardBackgroundColor: Color.Transparent,
              cardBorderRadius: WhaleTheme.RADIUS_MD,
              hoverBorderRadius: WhaleTheme.RADIUS_MD,
              onClick: () => {
                this.openSection(item);
              }
            })

            if (idx < items.length - 1) {
              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 56, right: 12 })
            }
          }
          .width('100%')
        }, (item: SettingsMenuItem) => `${item.key}_${item.subtitle}`)
      }
      .width('100%')
    }
  }

  build() {
    List({ space: WhaleTheme.GAP_CARD }) {
      ListItem() {
        Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
      }

      ListItem() {
        this.SettingsGroupCard(this.sourceItems())
      }

      ListItem() {
        this.SettingsGroupCard(this.mediaItems())
      }

      ListItem() {
        this.SettingsGroupCard(this.syncItems())
      }

      ListItem() {
        this.SettingsGroupCard(this.aboutItems())
      }

      ListItem() {
        Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
      }
    }
    .width('100%')
    .height('100%')
    .padding({
      left: WhaleTheme.pageMargin(this.breakpoint),
      right: WhaleTheme.pageMargin(this.breakpoint)
    })
    .backgroundColor(WhaleTheme.PAGE_BG)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }
}

/**
 * 独立设置项行组件：使用 @Prop 按组件属性传递文案，确保选中菜单项后 100% 响应式刷新右侧当前值。
 */
@Component
struct SettingMenuRowView {
  @Prop title: string = '';
  @Prop valueText: string = '';
  @Prop subtitle: string = '';

  build() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(WhaleTheme.BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(WhaleTheme.TEXT_PRIMARY)
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(WhaleTheme.BODY_S)
            .fontColor(WhaleTheme.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Row({ space: 4 }) {
        Text(this.valueText)
          .fontSize(WhaleTheme.BODY_M)
          .fontColor(WhaleTheme.TEXT_SECONDARY)
          .maxLines(1)
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([WhaleTheme.TEXT_MUTED])
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 54 })
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }
}

/**
 * 二级设置详情页（HarmonyOS 7 G2 卡片 + 全局沉浸控件规范）：
 * - 统一适配 `HdsNavDestination` 顶部/底部安全区与雪域灰卡片层级；
 * - 保留 8 个设置模块全部功能不变。
 */
@Component
export struct SettingsSectionView {
  @Prop param: SettingsSectionParam = {
    section: 'about',
    title: '设置'
  };

  @StorageProp('wm_settings') @Watch('syncDraftFromStore') storedSettings: AppSettings = defaultAppSettings();
  @StorageProp('wm_cacheBytes') cacheBytes: number = 0;
  @StorageProp('wm_cacheTrackCount') cacheTrackCount: number = 0;
  @StorageProp('wm_lanHostInfo') lanHostInfo: LanSyncHostInfo | null = null;
  @StorageProp('wm_engineVersion') engineVersion: string = '';
  @StorageProp('wm_themeMode') @Watch('syncThemeMode') storedThemeMode: AppThemeMode = 'system';
  @StorageProp('wm_mixWithOthers') mixWithOthers: boolean = false;
  @StorageProp('wm_autoResumeAfterInterrupt') autoResumeAfterInterrupt: boolean = true;
  @StorageProp('wm_materialRev') materialRev: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private preferredQuality: AudioQuality = 'low';
  @State private downloadQuality: AudioQuality = 'low';
  @State private fallbackPolicy: FallbackPolicy = 'same_source_quality_first';
  @State private selectedThemeMode: AppThemeMode = 'system';

  @State private preferLocalPlayback: boolean = true;
  @State private maxConcurrent: number = 3;
  @State private downloadDir: string = '';
  @State private filenameTemplate: string = '{artist} - {title}.{ext}';
  @State private writeSiblingLrc: boolean = false;
  @State private streamCacheMaxBytes: number = 1024 * 1024 * 1024;
  @State private streamCacheLimitMode: StreamCacheLimitMode = 'bytes';
  @State private streamCacheMaxTracks: number = 100;

  @State private peerPairingPayload: string = '';
  @State private lanSyncResult: LanSyncResult | null = null;
  @State private backupPassphrase: string = '';
  @State private backupSummary: BackupSummary | null = null;

  private qualityOrder: AudioQuality[] = ['low', 'standard', 'high', 'super'];
  private themeOrder: AppThemeMode[] = ['system', 'light', 'dark'];
  private templatePresets: string[] = [
    '{artist} - {title}.{ext}',
    '{title} - {artist}.{ext}',
    '{album}/{artist} - {title}.{ext}'
  ];
  private templatePresetLabels: string[] = [
    '歌手 - 歌名',
    '歌名 - 歌手',
    '专辑 / 歌手 - 歌名'
  ];
  private cacheLimitPresetsBytes: number[] = [
    256 * 1024 * 1024,
    512 * 1024 * 1024,
    1024 * 1024 * 1024,
    2 * 1024 * 1024 * 1024,
    5 * 1024 * 1024 * 1024
  ];
  private cacheLimitLabels: string[] = ['256 MB', '512 MB', '1 GB', '2 GB', '5 GB'];
  private cacheTrackPresets: number[] = [30, 50, 100, 200, 500];

  aboutToAppear(): void {
    this.syncDraftFromStore();
    this.syncThemeMode();
    if (this.param.section === 'cache') {
      WhaleStore.get().refreshCacheSize();
    }
  }

  syncThemeMode(): void {
    this.selectedThemeMode = this.storedThemeMode;
  }

  syncDraftFromStore(): void {
    this.preferredQuality = this.storedSettings.preferred_quality;
    this.downloadQuality = this.storedSettings.download_quality;
    this.fallbackPolicy = this.storedSettings.fallback_policy;
    this.preferLocalPlayback = this.storedSettings.prefer_local_playback;
    this.maxConcurrent = this.storedSettings.max_concurrent_downloads;
    this.downloadDir = this.storedSettings.download_dir;
    this.filenameTemplate = this.storedSettings.filename_template;
    this.writeSiblingLrc = this.storedSettings.write_sibling_lrc;
    this.streamCacheMaxBytes = this.storedSettings.stream_cache_max_bytes;
    this.streamCacheLimitMode = this.storedSettings.stream_cache_limit_mode ?? 'bytes';
    this.streamCacheMaxTracks = this.storedSettings.stream_cache_max_tracks ?? 100;
  }

  private policyLabel(policy: FallbackPolicy): string {
    return policy === 'lossless_over_original' ? '同音质换源' : '同源降低音质';
  }

  private templateDisplayLabel(tpl: string): string {
    const idx = this.templatePresets.indexOf(tpl);
    if (idx >= 0) {
      return this.templatePresetLabels[idx];
    }
    return '自定义模板';
  }

  private formatChineseTemplatePreview(tpl: string): string {
    const clean = tpl.trim().length > 0 ? tpl : '{artist} - {title}.{ext}';
    return clean
      .replace(/\{artist\}/g, '周杰伦')
      .replace(/\{title\}/g, '晴天')
      .replace(/\{album\}/g, '叶惠美')
      .replace(/\{ext\}/g, 'flac');
  }

  private formatCacheCapText(bytes: number): string {
    const mb = Math.round(bytes / (1024 * 1024));
    if (mb >= 1024) {
      return `${(mb / 1024).toFixed(mb % 1024 === 0 ? 0 : 1)} GB`;
    }
    return `${mb} MB`;
  }

  @Builder
  PlaybackQualityMenu() {
    Menu() {
      ForEach(this.qualityOrder, (q: AudioQuality) => {
        MenuItem({ content: WhaleTheme.qualityLabel(q) })
          .selected(this.preferredQuality === q)
          .selectIcon(true)
          .onClick(() => {
            if (this.preferredQuality !== q) {
              this.preferredQuality = q;
              this.saveSettings();
            }
          })
      }, (q: AudioQuality) => `play_${q}`)
    }
  }

  @Builder
  DownloadQualityMenu() {
    Menu() {
      ForEach(this.qualityOrder, (q: AudioQuality) => {
        MenuItem({ content: WhaleTheme.qualityLabel(q) })
          .selected(this.downloadQuality === q)
          .selectIcon(true)
          .onClick(() => {
            if (this.downloadQuality !== q) {
              this.downloadQuality = q;
              this.saveSettings();
            }
          })
      }, (q: AudioQuality) => `dl_${q}`)
    }
  }

  @Builder
  FallbackPolicyMenu() {
    Menu() {
      MenuItem({ content: '同源降低音质' })
        .selected(this.fallbackPolicy === 'same_source_quality_first')
        .selectIcon(true)
        .onClick(() => {
          if (this.fallbackPolicy !== 'same_source_quality_first') {
            this.fallbackPolicy = 'same_source_quality_first';
            this.saveSettings();
          }
        })
      MenuItem({ content: '同音质换源' })
        .selected(this.fallbackPolicy === 'lossless_over_original')
        .selectIcon(true)
        .onClick(() => {
          if (this.fallbackPolicy !== 'lossless_over_original') {
            this.fallbackPolicy = 'lossless_over_original';
            this.saveSettings();
          }
        })
    }
  }

  @Builder
  FilenameTemplateMenu() {
    Menu() {
      ForEach(this.templatePresets, (tpl: string, idx: number) => {
        MenuItem({ content: this.templatePresetLabels[idx] })
          .selected(this.filenameTemplate === tpl)
          .onClick(() => {
            this.filenameTemplate = tpl;
            this.saveSettings();
          })
      }, (tpl: string) => tpl)
    }
  }

  @Builder
  CacheModeMenu() {
    Menu() {
      MenuItem({ content: '按最大缓存空间' })
        .selected(this.streamCacheLimitMode === 'bytes')
        .onClick(async () => {
          if (this.streamCacheLimitMode !== 'bytes') {
            this.streamCacheLimitMode = 'bytes';
            await this.saveSettings();
            await WhaleStore.get().refreshCacheSize();
          }
        })
      MenuItem({ content: '按最大缓存歌曲数' })
        .selected(this.streamCacheLimitMode === 'count')
        .onClick(async () => {
          if (this.streamCacheLimitMode !== 'count') {
            this.streamCacheLimitMode = 'count';
            await this.saveSettings();
            await WhaleStore.get().refreshCacheSize();
          }
        })
    }
  }

  @Builder
  CacheSizeMenu() {
    Menu() {
      ForEach(this.cacheLimitPresetsBytes, (bytes: number, idx: number) => {
        MenuItem({ content: this.cacheLimitLabels[idx] })
          .selected(this.streamCacheMaxBytes === bytes)
          .onClick(async () => {
            if (this.streamCacheMaxBytes !== bytes) {
              this.streamCacheMaxBytes = bytes;
              await this.saveSettings();
              await WhaleStore.get().refreshCacheSize();
            }
          })
      }, (bytes: number) => `${bytes}`)
    }
  }

  @Builder
  CacheTrackCountMenu() {
    Menu() {
      ForEach(this.cacheTrackPresets, (count: number) => {
        MenuItem({ content: `${count} 首` })
          .selected(this.streamCacheMaxTracks === count)
          .onClick(async () => {
            if (this.streamCacheMaxTracks !== count) {
              this.streamCacheMaxTracks = count;
              await this.saveSettings();
              await WhaleStore.get().refreshCacheSize();
            }
          })
      }, (count: number) => `${count}`)
    }
  }

  /** 统一设置项下拉菜单配置：锚定在行右侧选项/箭头正下方就近展开，避免默认 BottomLeft 偏移到最左侧 */
  private settingMenuOptions(): MenuOptions {
    return {
      placement: Placement.BottomRight,
      offset: { x: -12, y: 2 },
      systemMaterial: WhaleTheme.createThickMaterial()
    };
  }

  /** 外观配置项下拉菜单遵循「弹出菜单」组件的独立沉浸材质配置。 */
  private appearanceMenuOptions(): MenuOptions {
    return {
      placement: Placement.BottomRight,
      offset: { x: -12, y: 2 },
      systemMaterial: this.materialRev >= 0 ? WhaleTheme.createComponentMaterial('menu', true) : undefined
    };
  }

  @Builder
  ThemeModeMenu() {
    Menu() {
      ForEach(this.themeOrder, (mode: AppThemeMode) => {
        MenuItem({ content: WhaleTheme.themeModeLabel(mode) })
          .selected(this.selectedThemeMode === mode)
          .selectIcon(true)
          .onClick(() => {
            if (this.selectedThemeMode !== mode) {
              this.selectedThemeMode = mode;
              WhaleStore.get().setThemeMode(mode);
            }
          })
      }, (mode: AppThemeMode) => mode)
    }
  }

  private async saveSettings(): Promise<void> {
    const next: AppSettings = {
      preferred_quality: this.preferredQuality,
      download_quality: this.downloadQuality,
      fallback_policy: this.fallbackPolicy,
      prefer_local_playback: this.preferLocalPlayback,
      max_concurrent_downloads: this.maxConcurrent,
      download_dir: this.downloadDir,
      filename_template: this.filenameTemplate,
      write_sibling_lrc: this.writeSiblingLrc,
      stream_cache_max_bytes: this.streamCacheMaxBytes,
      stream_cache_limit_mode: this.streamCacheLimitMode,
      stream_cache_max_tracks: this.streamCacheMaxTracks
    };
    try {
      await WhaleCoreBridge.saveSettings(next);
      AppStorage.setOrCreate<AppSettings>('wm_settings', next);
      WhaleStore.get().showSuccess('设置已保存');
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async handlePickDownloadFolder(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    const picked = await HarmonyFilePicker.pickDownloadFolder(ctx, filesDir);
    if (picked !== null) {
      this.downloadDir = picked;
      await this.saveSettings();
    }
  }

  private async handleExportBackup(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    const tempPath = `${filesDir}/whalemusic_export.whalebkp`;
    const pass = this.backupPassphrase.trim().length > 0 ? this.backupPassphrase.trim() : undefined;
    try {
      const summary = await WhaleCoreBridge.exportBackup(tempPath, pass);
      const savedUri = await HarmonyFilePicker.saveBackupFromSandbox(
        ctx,
        tempPath,
        `WhaleMusic_${new Date().toISOString().slice(0, 10)}.whalebkp`
      );
      this.backupSummary = summary;
      WhaleStore.get().showSuccess(
        savedUri !== null
          ? `已导出备份（${summary.playlists_count} 歌单、${summary.favorites_count} 收藏）`
          : `已导出至沙箱：${tempPath}`
      );
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async handleImportBackup(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    const pass = this.backupPassphrase.trim().length > 0 ? this.backupPassphrase.trim() : undefined;
    try {
      const stagedPath = await HarmonyFilePicker.pickBackupToSandbox(ctx, filesDir);
      if (stagedPath === null) {
        return;
      }
      const summary = await WhaleCoreBridge.importBackup(stagedPath, pass);
      this.backupSummary = summary;
      await WhaleStore.get().refreshAllState();
      WhaleStore.get().showSuccess(`已恢复备份（${summary.playlists_count} 歌单、${summary.favorites_count} 收藏）`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  build() {
    if (this.param.section === 'platforms') {
      PluginsView({ mode: 'platforms' })
    } else if (this.param.section === 'lx_sources') {
      PluginsView({ mode: 'lx_sources' })
    } else if (this.param.section === 'playback') {
      List({ space: WhaleTheme.GAP_CARD }) {
        ListItem() {
          Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 0, right: 0, top: 4, bottom: 4 } }) {
            Column() {
              Column() {
                SettingMenuRowView({ title: '播放音质', valueText: WhaleTheme.qualityLabel(this.preferredQuality) })
              }
              .width('100%')
              .bindMenu(this.PlaybackQualityMenu(), this.settingMenuOptions())

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              Column() {
                SettingMenuRowView({ title: '音质回退策略', valueText: this.policyLabel(this.fallbackPolicy) })
              }
              .width('100%')
              .bindMenu(this.FallbackPolicyMenu(), this.settingMenuOptions())

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text('优先播放本地与已下载曲目')
                    .fontSize(WhaleTheme.BODY_L)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(WhaleTheme.TEXT_PRIMARY)
                  Text('存在已下载或本地扫描匹配文件时免流量播放')
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(WhaleTheme.TEXT_SECONDARY)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Toggle({ type: ToggleType.Switch, isOn: this.preferLocalPlayback })
                  .selectedColor(WhaleTheme.ACCENT_PRIMARY)
                  .onChange((isOn: boolean) => {
                    this.preferLocalPlayback = isOn;
                    this.saveSettings();
                  })
              }
              .width('100%')
              .constraintSize({ minHeight: 58 })
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              // 允许与其他应用同时混音播放；关闭时才存在音频焦点打断场景，因此条件展开「自动续播」开关
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text('与其他应用同时播放')
                    .fontSize(WhaleTheme.BODY_L)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(WhaleTheme.TEXT_PRIMARY)
                  Text('开启后可与其他应用的音频同时播放，不互相打断')
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(WhaleTheme.TEXT_SECONDARY)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Toggle({ type: ToggleType.Switch, isOn: this.mixWithOthers })
                  .selectedColor(WhaleTheme.ACCENT_PRIMARY)
                  .onChange((isOn: boolean) => {
                    this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
                      WhaleStore.get().setMixWithOthers(isOn);
                    });
                  })
              }
              .width('100%')
              .constraintSize({ minHeight: 58 })
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })

              if (!this.mixWithOthers) {
                Column() {
                  Divider()
                    .color(WhaleTheme.DIVIDER)
                    .strokeWidth(0.5)
                    .margin({ left: 16, right: 16 })

                  Row({ space: 10 }) {
                    Column({ space: 2 }) {
                      Text('自动续播')
                        .fontSize(WhaleTheme.BODY_L)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                      Text('被其他应用音频打断后，待对方停止时自动继续播放')
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.TEXT_SECONDARY)
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    Toggle({ type: ToggleType.Switch, isOn: this.autoResumeAfterInterrupt })
                      .selectedColor(WhaleTheme.ACCENT_PRIMARY)
                      .onChange((isOn: boolean) => {
                        WhaleStore.get().setAutoResumeAfterInterrupt(isOn);
                      })
                  }
                  .width('100%')
                  .constraintSize({ minHeight: 58 })
                  .padding({ left: 16, right: 16, top: 10, bottom: 10 })
                }
                .width('100%')
                .transition(TransitionEffect.OPACITY.animation({ curve: WhaleTheme.SPRING_TRANSITION }))
              }
            }
            .width('100%')
          }
        }

        ListItem() {
          Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
        }
      }
      .width('100%')
      .height('100%')
      .padding({
        left: WhaleTheme.pageMargin(this.breakpoint),
        right: WhaleTheme.pageMargin(this.breakpoint)
      })
      .backgroundColor(WhaleTheme.PAGE_BG)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    } else if (this.param.section === 'download') {
      List({ space: WhaleTheme.GAP_CARD }) {
        ListItem() {
          Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 0, right: 0, top: 4, bottom: 4 } }) {
            Column() {
              Column() {
                SettingMenuRowView({ title: '默认下载音质', valueText: WhaleTheme.qualityLabel(this.downloadQuality) })
              }
              .width('100%')
              .bindMenu(this.DownloadQualityMenu(), this.settingMenuOptions())

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text('下载保存目录')
                    .fontSize(WhaleTheme.BODY_L)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(WhaleTheme.TEXT_PRIMARY)
                  Text(this.downloadDir.length > 0 ? this.downloadDir : '默认应用沙箱下载目录')
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(WhaleTheme.TEXT_SECONDARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                G2ClipBox({ radius: 17 }) {
                  Button('选择目录')
                    .height(34)
                    .padding({ left: 12, right: 12 })
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(WhaleTheme.ACCENT_PRIMARY)
                    .backgroundColor(WhaleTheme.ACCENT_SOFT)
                    .borderRadius(17)
                    .onClick(() => {
                      this.handlePickDownloadFolder();
                    })
                }
              }
              .width('100%')
              .constraintSize({ minHeight: 58 })
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              Column() {
                SettingMenuRowView({
                  title: '文件命名格式',
                  valueText: this.templateDisplayLabel(this.filenameTemplate),
                  subtitle: `示例：${this.formatChineseTemplatePreview(this.filenameTemplate)}`
                })
              }
              .width('100%')
              .bindMenu(this.FilenameTemplateMenu(), this.settingMenuOptions())

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              Row({ space: 10 }) {
                Text('同步生成同名 .lrc 歌词文件')
                  .fontSize(WhaleTheme.BODY_L)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(WhaleTheme.TEXT_PRIMARY)
                  .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.writeSiblingLrc })
                  .selectedColor(WhaleTheme.ACCENT_PRIMARY)
                  .onChange((isOn: boolean) => {
                    this.writeSiblingLrc = isOn;
                    this.saveSettings();
                  })
              }
              .width('100%')
              .constraintSize({ minHeight: 54 })
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            }
            .width('100%')
          }
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
            Column({ space: 10 }) {
              Text('自定义命名模板')
                .fontSize(WhaleTheme.BODY_M)
                .fontWeight(FontWeight.Medium)
                .fontColor(WhaleTheme.TEXT_PRIMARY)
              Row({ space: 8 }) {
                Column() {
                  G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%' }) {
                    TextInput({ text: this.filenameTemplate, placeholder: '{artist} - {title}.{ext}' })
                      .width('100%')
                      .height(40)
                      .borderRadius(WhaleTheme.RADIUS_MD)
                      .backgroundColor(WhaleTheme.SURFACE_INPUT)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                      .placeholderColor(WhaleTheme.TEXT_MUTED)
                      .onChange((v: string) => {
                        this.filenameTemplate = v;
                      })
                      .onSubmit(() => {
                        this.saveSettings();
                      })
                  }
                }
                .layoutWeight(1)
                G2ClipBox({ radius: 20 }) {
                  Button('应用')
                    .height(40)
                    .padding({ left: 16, right: 16 })
                    .fontSize(WhaleTheme.BODY_S)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#FFFFFF')
                    .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
                    .borderRadius(20)
                    .onClick(() => {
                      this.saveSettings();
                    })
                }
              }
              .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
        }

        ListItem() {
          Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
        }
      }
      .width('100%')
      .height('100%')
      .padding({
        left: WhaleTheme.pageMargin(this.breakpoint),
        right: WhaleTheme.pageMargin(this.breakpoint)
      })
      .backgroundColor(WhaleTheme.PAGE_BG)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    } else if (this.param.section === 'cache') {
      List({ space: WhaleTheme.GAP_CARD }) {
        ListItem() {
          Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
            Row({ space: 12 }) {
              Column({ space: 4 }) {
                Text('播放缓存')
                  .fontSize(WhaleTheme.SUBTITLE_M)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(WhaleTheme.TEXT_PRIMARY)
                Text(`已占用 ${WhaleTheme.formatBytes(this.cacheBytes)} · 已缓存 ${this.cacheTrackCount} 首`)
                  .fontSize(WhaleTheme.BODY_S)
                  .fontColor(WhaleTheme.TEXT_SECONDARY)
                Text('播放过的歌曲将自动缓存，再次收听无需联网')
                  .fontSize(WhaleTheme.CAPTION_L)
                  .fontColor(WhaleTheme.TEXT_MUTED)
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              G2ClipBox({ radius: 18 }) {
                Button('清空缓存')
                  .height(36)
                  .padding({ left: 14, right: 14 })
                  .fontSize(WhaleTheme.BODY_S)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(WhaleTheme.ACCENT_PRIMARY)
                  .backgroundColor(WhaleTheme.ACCENT_SOFT)
                  .borderRadius(18)
                  .onClick(async () => {
                    await WhaleCoreBridge.clearStreamCache();
                    await WhaleStore.get().refreshCacheSize();
                    WhaleStore.get().showSuccess('已清空播放缓存');
                  })
              }
            }
            .width('100%')
          }
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 0, right: 0, top: 4, bottom: 4 } }) {
            Column() {
              Column() {
                SettingMenuRowView({
                  title: '缓存限制方式',
                  valueText: this.streamCacheLimitMode === 'count' ? '按最大缓存歌曲数' : '按最大缓存空间'
                })
              }
              .width('100%')
              .bindMenu(this.CacheModeMenu(), this.settingMenuOptions())

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              if (this.streamCacheLimitMode === 'count') {
                Column() {
                  SettingMenuRowView({ title: '最大缓存歌曲数', valueText: `${this.streamCacheMaxTracks} 首` })
                }
                .width('100%')
                .bindMenu(this.CacheTrackCountMenu(), this.settingMenuOptions())
              } else {
                Column() {
                  SettingMenuRowView({ title: '最大缓存空间', valueText: this.formatCacheCapText(this.streamCacheMaxBytes) })
                }
                .width('100%')
                .bindMenu(this.CacheSizeMenu(), this.settingMenuOptions())
              }
            }
            .width('100%')
          }
        }

        ListItem() {
          Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
        }
      }
      .width('100%')
      .height('100%')
      .padding({
        left: WhaleTheme.pageMargin(this.breakpoint),
        right: WhaleTheme.pageMargin(this.breakpoint)
      })
      .backgroundColor(WhaleTheme.PAGE_BG)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    } else if (this.param.section === 'lan_sync') {
      List({ space: WhaleTheme.GAP_CARD }) {
        ListItem() {
          Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
            Column({ space: 14 }) {
              Text('局域网直连同步')
                .fontSize(WhaleTheme.SUBTITLE_M)
                .fontWeight(FontWeight.Bold)
                .fontColor(WhaleTheme.TEXT_PRIMARY)
              Text('在同一 Wi-Fi 下与其他设备互传歌单、收藏与设置')
                .fontSize(WhaleTheme.BODY_S)
                .fontColor(WhaleTheme.TEXT_SECONDARY)

              if (this.lanHostInfo === null) {
                G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                  Button('开启局域网同步服务')
                    .height(44)
                    .width('100%')
                    .fontSize(WhaleTheme.BODY_M)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#FFFFFF')
                    .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
                    .borderRadius(WhaleTheme.RADIUS_LG)
                    .onClick(async () => {
                      try {
                        const info = await WhaleCoreBridge.startLanSyncHost();
                        AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', info);
                        WhaleStore.get().showSuccess(`同步服务已开启：${info.host_ip}:${info.port}`);
                      } catch (err) {
                        WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                      }
                    })
                }
              } else {
                G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%', bgColor: WhaleTheme.SURFACE_ELEVATED }) {
                  Column({ space: 12 }) {
                    QRCode(this.lanHostInfo.qr_payload)
                      .width(172)
                      .height(172)
                      .color('#111111')
                      .backgroundColor('#FFFFFF')
                      .padding(8)
                      .borderRadius(WhaleTheme.RADIUS_MD)
                      .clipShape(SmoothCorner.createClipShape(172, 172, WhaleTheme.RADIUS_MD))

                    Text(`配对码：${this.lanHostInfo.pairing_pin}`)
                      .fontSize(WhaleTheme.TITLE_M)
                      .fontWeight(FontWeight.Bold)
                      .letterSpacing(3)
                      .fontColor(WhaleTheme.ACCENT_PRIMARY)

                    Text(`${this.lanHostInfo.host_ip}:${this.lanHostInfo.port}`)
                      .fontSize(WhaleTheme.BODY_M)
                      .fontColor(WhaleTheme.TEXT_SECONDARY)

                    Text(this.lanHostInfo.qr_payload)
                      .fontSize(WhaleTheme.CAPTION_L)
                      .fontColor(WhaleTheme.TEXT_MUTED)
                      .copyOption(CopyOptions.LocalDevice)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })

                    G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
                      Button('停止同步服务')
                        .height(WhaleTheme.TOUCH_MIN)
                        .padding({ left: 18, right: 18 })
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.ACCENT_PRIMARY)
                        .backgroundColor(WhaleTheme.ACCENT_SOFT)
                        .borderRadius(WhaleTheme.RADIUS_LG)
                        .onClick(async () => {
                          await WhaleCoreBridge.stopLanSyncHost();
                          AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', null);
                          WhaleStore.get().showToast('已停止局域网同步服务');
                        })
                    }
                  }
                  .width('100%')
                  .padding(14)
                }
              }

              Row({ space: 8 }) {
                Column() {
                  G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%' }) {
                    TextInput({
                      text: this.peerPairingPayload,
                      placeholder: '粘贴对端配对码串或二维码内容…'
                    })
                      .width('100%')
                      .height(42)
                      .borderRadius(WhaleTheme.RADIUS_MD)
                      .backgroundColor(WhaleTheme.SURFACE_INPUT)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                      .placeholderColor(WhaleTheme.TEXT_MUTED)
                      .onChange((v: string) => {
                        this.peerPairingPayload = v;
                      })
                  }
                }
                .layoutWeight(1)
                G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
                  Button('连接同步')
                    .height(42)
                    .padding({ left: 16, right: 16 })
                    .fontSize(WhaleTheme.BODY_M)
                    .fontColor('#FFFFFF')
                    .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
                    .borderRadius(WhaleTheme.RADIUS_LG)
                    .onClick(async () => {
                      const payload = this.peerPairingPayload.trim();
                      if (payload.length === 0) {
                        return;
                      }
                      try {
                        const res = await WhaleCoreBridge.syncWithLanPeer(payload);
                        this.lanSyncResult = res;
                        await WhaleStore.get().refreshAllState();
                        WhaleStore.get().showSuccess('局域网双向合并同步完成');
                      } catch (err) {
                        WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                      }
                    })
                }
              }
              .width('100%')

              if (this.lanSyncResult !== null) {
                Text(
                  `本次合并：${this.lanSyncResult.merged_plugins} 音源 · ${this.lanSyncResult.merged_playlists} 歌单 · ${this.lanSyncResult.merged_favorites} 收藏`
                )
                  .fontSize(WhaleTheme.BODY_S)
                  .fontColor(WhaleTheme.ACCENT_EMERALD)
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
        }

        ListItem() {
          Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
        }
      }
      .width('100%')
      .height('100%')
      .padding({
        left: WhaleTheme.pageMargin(this.breakpoint),
        right: WhaleTheme.pageMargin(this.breakpoint)
      })
      .backgroundColor(WhaleTheme.PAGE_BG)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    } else if (this.param.section === 'backup') {
      List({ space: WhaleTheme.GAP_CARD }) {
        ListItem() {
          Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
            Column({ space: 12 }) {
              Text('离线备份')
                .fontSize(WhaleTheme.SUBTITLE_M)
                .fontWeight(FontWeight.Bold)
                .fontColor(WhaleTheme.TEXT_PRIMARY)
              Text('默认备份范围：本地自建歌单与收藏')
                .fontSize(WhaleTheme.BODY_S)
                .fontColor(WhaleTheme.TEXT_SECONDARY)

              G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%' }) {
                TextInput({
                  text: this.backupPassphrase,
                  placeholder: '可选加密口令'
                })
                  .width('100%')
                  .type(InputType.Password)
                  .height(42)
                  .borderRadius(WhaleTheme.RADIUS_MD)
                  .backgroundColor(WhaleTheme.SURFACE_INPUT)
                  .fontColor(WhaleTheme.TEXT_PRIMARY)
                  .placeholderColor(WhaleTheme.TEXT_MUTED)
                  .onChange((v: string) => {
                    this.backupPassphrase = v;
                  })
              }

              Row({ space: 12 }) {
                Column() {
                  G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                    Button('导出备份')
                      .width('100%')
                      .height(44)
                      .fontSize(WhaleTheme.BODY_M)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#FFFFFF')
                      .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
                      .borderRadius(WhaleTheme.RADIUS_LG)
                      .onClick(() => {
                        this.handleExportBackup();
                      })
                  }
                }
                .layoutWeight(1)
                Column() {
                  G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                    Button('导入备份')
                      .width('100%')
                      .height(44)
                      .fontSize(WhaleTheme.BODY_M)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(WhaleTheme.ACCENT_PRIMARY)
                      .backgroundColor(WhaleTheme.ACCENT_SOFT)
                      .borderRadius(WhaleTheme.RADIUS_LG)
                      .onClick(() => {
                        this.handleImportBackup();
                      })
                  }
                }
                .layoutWeight(1)
              }
              .width('100%')

              if (this.backupSummary !== null) {
                Text(
                  `最近备份（${this.backupSummary.encrypted ? '已加密' : '未加密'}）：${this.backupSummary.playlists_count} 歌单 · ${this.backupSummary.favorites_count} 收藏`
                )
                  .fontSize(WhaleTheme.BODY_S)
                  .fontColor(WhaleTheme.TEXT_SECONDARY)
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
        }

        ListItem() {
          Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
        }
      }
      .width('100%')
      .height('100%')
      .padding({
        left: WhaleTheme.pageMargin(this.breakpoint),
        right: WhaleTheme.pageMargin(this.breakpoint)
      })
      .backgroundColor(WhaleTheme.PAGE_BG)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    } else if (this.param.section === 'appearance') {
      List({ space: WhaleTheme.GAP_CARD }) {
        ListItem() {
          Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
        }

        // 1. 最上方：色彩模式（跟随系统 / 浅色模式 / 深色模式）
        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 0, right: 0, top: 4, bottom: 4 } }) {
            Column() {
              SettingMenuRowView({ title: '色彩模式', valueText: WhaleTheme.themeModeLabel(this.selectedThemeMode) })
            }
            .width('100%')
            .bindMenu(this.ThemeModeMenu(), this.appearanceMenuOptions())
          }
        }

        // 2. 所有可调节组件一级入口列表：点击任一组件进入二级页调节强度与厚度并查看独立预览
        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 0, right: 0, top: 4, bottom: 4 } }) {
            Column() {
              ForEach(WhaleTheme.VISIBLE_MATERIAL_COMPONENT_KEYS, (key: AppMaterialComponentKey, idx: number) => {
                Column() {
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    SettingMenuRowView({
                      title: WhaleTheme.componentMaterialLabel(key),
                      valueText: this.materialRev >= 0 ? WhaleTheme.componentTierSummary(key) : ''
                    })
                  }
                  .width('100%')
                  .backgroundColor(Color.Transparent)
                  .onClick(() => {
                    const nextParam: AppearanceComponentParam = {
                      componentKey: key,
                      title: WhaleTheme.componentMaterialLabel(key)
                    };
                    this.navPathStack.pushPath({ name: 'AppearanceComponent', param: nextParam });
                  })

                  if (idx < WhaleTheme.VISIBLE_MATERIAL_COMPONENT_KEYS.length - 1) {
                    Divider()
                      .color(WhaleTheme.DIVIDER)
                      .strokeWidth(0.5)
                      .margin({ left: 16, right: 16 })
                  }
                }
                .width('100%')
              }, (key: AppMaterialComponentKey) => `${key}_${this.materialRev}`)
            }
            .width('100%')
          }
        }

        ListItem() {
          Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
        }
      }
      .width('100%')
      .height('100%')
      .padding({
        left: WhaleTheme.pageMargin(this.breakpoint),
        right: WhaleTheme.pageMargin(this.breakpoint)
      })
      .backgroundColor(WhaleTheme.PAGE_BG)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    } else {
      List({ space: WhaleTheme.GAP_CARD }) {
        ListItem() {
          Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
            Row({ space: 14 }) {
              Image($r('app.media.whale_logo'))
                .width(58)
                .height(58)
                .objectFit(ImageFit.Contain)
              Column({ space: 4 }) {
                Text('WhaleMusic')
                  .fontSize(WhaleTheme.SUBTITLE_L)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(WhaleTheme.TEXT_PRIMARY)
                Text(
                  this.engineVersion.length > 0
                    ? `版本 v${this.engineVersion}`
                    : 'WhaleMusic'
                )
                  .fontSize(WhaleTheme.BODY_S)
                  .fontColor(WhaleTheme.TEXT_SECONDARY)
              }
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
          }
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
            Column({ space: 6 }) {
              Text('应用简介')
                .fontSize(WhaleTheme.SUBTITLE_S)
                .fontWeight(FontWeight.Bold)
                .fontColor(WhaleTheme.TEXT_PRIMARY)
              Text('聚合主流音乐平台曲库，播放时自动切换可用音源。')
                .fontSize(WhaleTheme.BODY_S)
                .lineHeight(18)
                .fontColor(WhaleTheme.TEXT_SECONDARY)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
        }

        ListItem() {
          Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
        }
      }
      .width('100%')
      .height('100%')
      .padding({
        left: WhaleTheme.pageMargin(this.breakpoint),
        right: WhaleTheme.pageMargin(this.breakpoint)
      })
      .backgroundColor(WhaleTheme.PAGE_BG)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }
}

/**
 * 外观主题二级页：单个可调组件的沉浸光感强度与材质厚度配置 + 仅当前组件的实时预览效果。
 */
@Component
export struct ComponentMaterialDetailView {
  @Prop param: AppearanceComponentParam = {
    componentKey: 'dock',
    title: '底部播控栏'
  };

  @StorageProp('wm_materialRev') @Watch('syncFromStore') materialRev: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;

  @State private selectedLevel: AppMaterialLevel = WhaleTheme.DEFAULT_MATERIAL_LEVEL;
  @State private selectedStyle: AppImmersiveStyle = WhaleTheme.DEFAULT_IMMERSIVE_STYLE;
  @State private showPreviewSheet: boolean = false;

  private materialLevelOrder: AppMaterialLevel[] = ['exquisite', 'gentle', 'smooth', 'adaptive'];
  private immersiveStyleOrder: AppImmersiveStyle[] = ['ultra_thin', 'thin', 'regular', 'thick', 'ultra_thick'];

  aboutToAppear(): void {
    this.syncFromStore();
  }

  syncFromStore(): void {
    const cfg = WhaleTheme.getComponentConfig(this.param.componentKey);
    this.selectedLevel = cfg.materialLevel;
    this.selectedStyle = cfg.immersiveStyle;
  }

  private dropdownMenuOptions(): MenuOptions {
    return {
      placement: Placement.BottomRight,
      offset: { x: -12, y: 2 },
      systemMaterial: this.materialRev >= 0 ? WhaleTheme.createComponentMaterial('menu', true) : undefined
    };
  }

  @Builder
  MaterialLevelMenu() {
    Menu() {
      ForEach(this.materialLevelOrder, (level: AppMaterialLevel) => {
        MenuItem({ content: WhaleTheme.materialLevelLabel(level) })
          .selected(this.selectedLevel === level)
          .selectIcon(true)
          .onClick(() => {
            if (this.selectedLevel !== level) {
              this.selectedLevel = level;
              WhaleStore.get().setComponentMaterialLevel(this.param.componentKey, level);
            }
          })
      }, (level: AppMaterialLevel) => level)
    }
  }

  @Builder
  ImmersiveStyleMenu() {
    Menu() {
      ForEach(this.immersiveStyleOrder, (style: AppImmersiveStyle) => {
        MenuItem({ content: WhaleTheme.immersiveStyleLabel(style) })
          .selected(this.selectedStyle === style)
          .selectIcon(true)
          .onClick(() => {
            if (this.selectedStyle !== style) {
              this.selectedStyle = style;
              WhaleStore.get().setComponentImmersiveStyle(this.param.componentKey, style);
            }
          })
      }, (style: AppImmersiveStyle) => style)
    }
  }

  @Builder
  PreviewSampleMenu() {
    Menu() {
      MenuItem({ content: '立即播放' })
      MenuItem({ content: '添加到播放列表' })
      MenuItem({ content: '添加到「收藏」' })
      MenuItem({ content: '下载歌曲' })
    }
  }

  /** 半模态面板真实预览内容：避免嵌套模拟页面或假卡片 */
  @Builder
  PreviewSheetContent() {
    Column({ space: 16 }) {
      Text('半模态面板')
        .fontSize(WhaleTheme.TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(WhaleTheme.TEXT_PRIMARY)

      Text('调整上方沉浸光感强度与材质厚度后，再次打开即可直观对比半模态材质变化。')
        .fontSize(WhaleTheme.BODY_M)
        .lineHeight(20)
        .fontColor(WhaleTheme.TEXT_SECONDARY)

      Button('关闭', { type: ButtonType.Capsule, stateEffect: true })
        .height(40)
        .padding({ left: 20, right: 20 })
        .fontSize(WhaleTheme.BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(WhaleTheme.ACCENT_PRIMARY)
        .backgroundColor(WhaleTheme.ACCENT_SOFT)
        .onClick(() => {
          this.showPreviewSheet = false;
        })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 20, bottom: 28 })
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * 仅直接渲染当前选中组件的真实实例，不再包一层预览卡片或假页面。
   */
  @Builder
  CurrentComponentPreview() {
    if (this.param.componentKey === 'dock') {
      MiniPlayerBar({
        showNavTabs: true,
        activeTabIndex: 1,
        previewMode: true
      })
    } else if (this.param.componentKey === 'titlebar') {
      // 无外框 56vp 透明横条承载 3 枚光学磨砂圆形标题栏按钮
      Row({ space: 10 }) {
        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(17)
            .fontColor([WhaleTheme.TEXT_PRIMARY])
            .rotate({ angle: 180 })
        }
        .width(40)
        .height(40)
        .backgroundColor(Color.Transparent)
        .backgroundEffect(
          this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('titlebar', this.isDarkMode) : undefined
        )
        .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('titlebar', this.isDarkMode) : undefined)
        .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('titlebar', this.isDarkMode) : undefined)

        Text('操作按钮')
          .fontSize(WhaleTheme.TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(WhaleTheme.TEXT_PRIMARY)
          .layoutWeight(1)

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(18)
            .fontColor([WhaleTheme.TEXT_PRIMARY])
        }
        .width(40)
        .height(40)
        .backgroundColor(Color.Transparent)
        .backgroundEffect(
          this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('titlebar', this.isDarkMode) : undefined
        )
        .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('titlebar', this.isDarkMode) : undefined)
        .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('titlebar', this.isDarkMode) : undefined)

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.gearshape'))
            .fontSize(18)
            .fontColor([WhaleTheme.TEXT_PRIMARY])
        }
        .width(40)
        .height(40)
        .backgroundColor(Color.Transparent)
        .backgroundEffect(
          this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('titlebar', this.isDarkMode) : undefined
        )
        .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('titlebar', this.isDarkMode) : undefined)
        .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('titlebar', this.isDarkMode) : undefined)
      }
      .width('100%')
      .height(WhaleTheme.TITLEBAR_HEIGHT)
      .alignItems(VerticalAlign.Center)
    } else if (this.param.componentKey === 'multiSelectBar') {
      MultiSelectBottomDock({
        selectedCount: 6,
        isCustomPlaylist: true,
        breakpoint: this.breakpoint,
        previewMode: true
      })
    } else if (this.param.componentKey === 'menu') {
      Button('打开弹出菜单', { type: ButtonType.Capsule, stateEffect: true })
        .height(44)
        .padding({ left: 20, right: 20 })
        .fontSize(WhaleTheme.BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
        .bindMenu(this.PreviewSampleMenu(), this.dropdownMenuOptions())
    } else if (this.param.componentKey === 'sheet') {
      Button('打开半模态面板', { type: ButtonType.Capsule, stateEffect: true })
        .height(44)
        .padding({ left: 20, right: 20 })
        .fontSize(WhaleTheme.BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
        .onClick(() => {
          this.showPreviewSheet = true;
        })
        .bindSheet($$this.showPreviewSheet, this.PreviewSheetContent(), {
          height: SheetSize.MEDIUM,
          dragBar: true,
          showClose: true,
          radiusRenderStrategy: RenderStrategy.OFFSCREEN,
          systemMaterial: this.materialRev >= 0 ? WhaleTheme.createComponentMaterial('sheet', true) : undefined,
          onDisappear: () => {
            this.showPreviewSheet = false;
          }
        })
    } else {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.music_note_list'))
            .fontSize(20)
            .fontColor([WhaleTheme.ACCENT_PRIMARY])
        }
        .width(44)
        .height(44)
        .borderRadius(10)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(WhaleTheme.ACCENT_SOFT)

        Column({ space: 2 }) {
          Text('夜曲')
            .fontSize(WhaleTheme.BODY_L)
            .fontWeight(FontWeight.Medium)
            .fontColor(WhaleTheme.TEXT_PRIMARY)
          Text('周杰伦 · 十一月的萧邦')
            .fontSize(WhaleTheme.BODY_S)
            .fontColor(WhaleTheme.TEXT_SECONDARY)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding(16)
      .borderRadius(WhaleTheme.RADIUS_MD)
      .backgroundColor(Color.Transparent)
      .backgroundEffect(
        this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('card', this.isDarkMode) : undefined
      )
      .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('card', this.isDarkMode) : undefined)
      .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('card', this.isDarkMode) : undefined)
    }
  }

  /** 设置行：直接读取 StorageProp 派生的当前配置，确保下拉选择后文案响应式刷新 */
  private currentLevel(): AppMaterialLevel {
    return this.materialRev >= 0 ? WhaleTheme.getComponentConfig(this.param.componentKey).materialLevel : this.selectedLevel;
  }

  private currentStyle(): AppImmersiveStyle {
    return this.materialRev >= 0 ? WhaleTheme.getComponentConfig(this.param.componentKey).immersiveStyle : this.selectedStyle;
  }

  build() {
    // 与真实 Dock 一致的层级：根 Stack 内「背景内容层 → 页面内容 → 悬浮组件」，
    // 不再把组件放进 List/ListItem（滚动容器的独立渲染层会让内联沉浸材质无法采样背后内容，表现为无背景无边框）。
    Stack({ alignContent: Alignment.TopStart }) {
      // 背景内容层：柔化彩色色块，仅作为被材质折射的背景（无边框、非卡片）
      Row({ space: 0 }) {
        Column()
          .width(120)
          .height(120)
          .borderRadius(60)
          .backgroundColor(this.isDarkMode ? '#3B9EFF' : '#34A2FF')
          .opacity(0.8)
          .blur(24)
        Column()
          .width(110)
          .height(110)
          .borderRadius(55)
          .backgroundColor(this.isDarkMode ? '#FB7185' : '#FF8FA8')
          .opacity(0.75)
          .blur(24)
        Column()
          .width(120)
          .height(120)
          .borderRadius(60)
          .backgroundColor(this.isDarkMode ? '#34D399' : '#4FD8A8')
          .opacity(0.75)
          .blur(24)
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceAround)
      .margin({ top: WhaleTheme.contentTopInset(this.topSafeVp) + 150 })
      .hitTestBehavior(HitTestMode.None)

      Column({ space: 0 }) {
        // 1. 顶部：沉浸光感强度与材质厚度双下拉菜单（普通 Column 卡片，避免 BuilderParam 闭包导致文案不刷新）
        Column() {
          Column() {
            SettingMenuRowView({
              title: '沉浸光感强度',
              valueText: WhaleTheme.materialLevelLabel(this.selectedLevel)
            })
          }
          .width('100%')
          .bindMenu(this.MaterialLevelMenu(), this.dropdownMenuOptions())

          Divider()
            .color(WhaleTheme.DIVIDER)
            .strokeWidth(0.5)
            .margin({ left: 16, right: 16 })

          Column() {
            SettingMenuRowView({
              title: '材质厚度',
              valueText: WhaleTheme.immersiveStyleLabel(this.selectedStyle)
            })
          }
          .width('100%')
          .bindMenu(this.ImmersiveStyleMenu(), this.dropdownMenuOptions())
        }
        .width('100%')
        .padding({ top: 4, bottom: 4 })
        .borderRadius(WhaleTheme.RADIUS_MD)
        .backgroundColor(WhaleTheme.SURFACE_CARD)
        .border({ width: 0.5, color: WhaleTheme.CARD_BORDER })

        // 2. 下方：当前组件本身，悬浮于背景色块之上
        Column() {
          this.CurrentComponentPreview()
        }
        .width('100%')
        .margin({ top: 60 })
        .alignItems(HorizontalAlign.Center)
        .id(`comp_preview_${this.param.componentKey}_${this.materialRev}_${this.isDarkMode}`)
      }
      .width('100%')
      .padding({
        top: WhaleTheme.contentTopInset(this.topSafeVp),
        left: WhaleTheme.pageMargin(this.breakpoint),
        right: WhaleTheme.pageMargin(this.breakpoint)
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WhaleTheme.PAGE_BG)
  }
}
