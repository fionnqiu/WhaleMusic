import { common } from '@kit.AbilityKit';
import {
  AppSettings,
  AudioQuality,
  BackupSummary,
  FallbackPolicy,
  LanSyncHostInfo,
  LanSyncResult,
  StreamCacheLimitMode,
  WhaleCoreBridge
} from '../../bridge/WhaleCoreBridge';
import {
  AppMaterialComponentKey,
  AppThemeMode,
  WhaleTheme
} from '../../theme/WhaleTheme';
import { SmoothCorner } from '../../theme/SmoothCorner';
import { AppBreakpoint } from '../../entryability/EntryAbility';
import { defaultAppSettings, WhaleStore } from '../../state/WhaleStore';
import { HarmonyFilePicker } from '../../storage/HarmonyFilePicker';
import { G2Card, G2ClipBox } from '../../components/G2Container';
import { PluginsView } from '../PluginsView';
import {
  AppearanceComponentParam,
  SettingMenuRowView,
  SettingsSectionParam
} from './SettingsMenuRows';

/**
 * 二级设置详情页（HarmonyOS 7 G2 卡片 + 全局沉浸控件规范）：
 * - 统一适配 `HdsNavDestination` 顶部/底部安全区与雪域灰卡片层级；
 * - 敏感清空操作接入二次确认对话框，异步调用统一 `try/catch` 保护。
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
              void this.saveSettings();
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
              void this.saveSettings();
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
            void this.saveSettings();
          }
        })
      MenuItem({ content: '同音质换源' })
        .selected(this.fallbackPolicy === 'lossless_over_original')
        .selectIcon(true)
        .onClick(() => {
          if (this.fallbackPolicy !== 'lossless_over_original') {
            this.fallbackPolicy = 'lossless_over_original';
            void this.saveSettings();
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
            void this.saveSettings();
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

  private settingMenuOptions(): MenuOptions {
    return {
      placement: Placement.BottomRight,
      offset: { x: -12, y: 2 },
      systemMaterial: WhaleTheme.createThickMaterial()
    };
  }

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
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    try {
      const picked = await HarmonyFilePicker.pickDownloadFolder(ctx, filesDir);
      if (picked !== null) {
        this.downloadDir = picked;
        await this.saveSettings();
      }
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async handleClearStreamCache(): Promise<void> {
    try {
      const res = await this.getUIContext().getPromptAction().showDialog({
        title: '清空播放缓存',
        message: '确定清空已缓存的音频文件吗？之后收听需重新联网加载。',
        buttons: [
          { text: '取消', color: '#64748B' },
          { text: '清空', color: '#EF4444' }
        ]
      });
      if (res.index !== 1) {
        return;
      }
      await WhaleCoreBridge.clearStreamCache();
      await WhaleStore.get().refreshCacheSize();
      WhaleStore.get().showSuccess('已清空播放缓存');
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async handleExportBackup(): Promise<void> {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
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
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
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
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                SettingMenuRowView({ title: '播放音质', valueText: WhaleTheme.qualityLabel(this.preferredQuality) })
              }
              .width('100%')
              .backgroundColor(Color.Transparent)
              .bindMenu(this.PlaybackQualityMenu(), this.settingMenuOptions())

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              Button({ type: ButtonType.Normal, stateEffect: true }) {
                SettingMenuRowView({ title: '音质回退策略', valueText: this.policyLabel(this.fallbackPolicy) })
              }
              .width('100%')
              .backgroundColor(Color.Transparent)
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
                  .accessibilityText('优先播放本地与已下载曲目')
                  .onChange((isOn: boolean) => {
                    this.preferLocalPlayback = isOn;
                    void this.saveSettings();
                  })
              }
              .width('100%')
              .constraintSize({ minHeight: 58 })
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .accessibilityGroup(true)

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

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
                  .accessibilityText('与其他应用同时播放')
                  .onChange((isOn: boolean) => {
                    this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
                      WhaleStore.get().setMixWithOthers(isOn);
                    });
                  })
              }
              .width('100%')
              .constraintSize({ minHeight: 58 })
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .accessibilityGroup(true)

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
                      .accessibilityText('自动续播')
                      .onChange((isOn: boolean) => {
                        WhaleStore.get().setAutoResumeAfterInterrupt(isOn);
                      })
                  }
                  .width('100%')
                  .constraintSize({ minHeight: 58 })
                  .padding({ left: 16, right: 16, top: 10, bottom: 10 })
                  .accessibilityGroup(true)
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
      .constraintSize({ maxWidth: 960 })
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
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                SettingMenuRowView({ title: '默认下载音质', valueText: WhaleTheme.qualityLabel(this.downloadQuality) })
              }
              .width('100%')
              .backgroundColor(Color.Transparent)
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
                    .responseRegion({ x: -4, y: -3, width: 108, height: 40 })
                    .padding({ left: 12, right: 12 })
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(WhaleTheme.ACCENT_PRIMARY)
                    .backgroundColor(WhaleTheme.ACCENT_SOFT)
                    .borderRadius(17)
                    .onClick(() => {
                      void this.handlePickDownloadFolder();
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

              Button({ type: ButtonType.Normal, stateEffect: true }) {
                SettingMenuRowView({
                  title: '文件命名格式',
                  valueText: this.templateDisplayLabel(this.filenameTemplate),
                  subtitle: `示例：${this.formatChineseTemplatePreview(this.filenameTemplate)}`
                })
              }
              .width('100%')
              .backgroundColor(Color.Transparent)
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
                  .accessibilityText('同步生成同名 .lrc 歌词文件')
                  .onChange((isOn: boolean) => {
                    this.writeSiblingLrc = isOn;
                    void this.saveSettings();
                  })
              }
              .width('100%')
              .constraintSize({ minHeight: 54 })
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .accessibilityGroup(true)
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
                        void this.saveSettings();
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
                    .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
                    .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
                    .borderRadius(20)
                    .onClick(() => {
                      void this.saveSettings();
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
      .constraintSize({ maxWidth: 960 })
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
                  .responseRegion({ x: -4, y: -2, width: 108, height: 40 })
                  .padding({ left: 14, right: 14 })
                  .fontSize(WhaleTheme.BODY_S)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(WhaleTheme.ACCENT_PRIMARY)
                  .backgroundColor(WhaleTheme.ACCENT_SOFT)
                  .borderRadius(18)
                  .onClick(() => {
                    void this.handleClearStreamCache();
                  })
              }
            }
            .width('100%')
          }
        }

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 0, right: 0, top: 4, bottom: 4 } }) {
            Column() {
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                SettingMenuRowView({
                  title: '缓存限制方式',
                  valueText: this.streamCacheLimitMode === 'count' ? '按最大缓存歌曲数' : '按最大缓存空间'
                })
              }
              .width('100%')
              .backgroundColor(Color.Transparent)
              .bindMenu(this.CacheModeMenu(), this.settingMenuOptions())

              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 16, right: 16 })

              if (this.streamCacheLimitMode === 'count') {
                Button({ type: ButtonType.Normal, stateEffect: true }) {
                  SettingMenuRowView({ title: '最大缓存歌曲数', valueText: `${this.streamCacheMaxTracks} 首` })
                }
                .width('100%')
                .backgroundColor(Color.Transparent)
                .bindMenu(this.CacheTrackCountMenu(), this.settingMenuOptions())
              } else {
                Button({ type: ButtonType.Normal, stateEffect: true }) {
                  SettingMenuRowView({ title: '最大缓存空间', valueText: this.formatCacheCapText(this.streamCacheMaxBytes) })
                }
                .width('100%')
                .backgroundColor(Color.Transparent)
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
      .constraintSize({ maxWidth: 960 })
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
                    .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
                    .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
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
                          try {
                            await WhaleCoreBridge.stopLanSyncHost();
                            AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', null);
                            WhaleStore.get().showToast('已停止局域网同步服务');
                          } catch (err) {
                            WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                          }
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
                    .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
                    .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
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
      .constraintSize({ maxWidth: 960 })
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
                      .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
                      .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
                      .borderRadius(WhaleTheme.RADIUS_LG)
                      .onClick(() => {
                        void this.handleExportBackup();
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
                        void this.handleImportBackup();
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
      .constraintSize({ maxWidth: 960 })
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

        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 0, right: 0, top: 4, bottom: 4 } }) {
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              SettingMenuRowView({ title: '色彩模式', valueText: WhaleTheme.themeModeLabel(this.selectedThemeMode) })
            }
            .width('100%')
            .backgroundColor(Color.Transparent)
            .bindMenu(this.ThemeModeMenu(), this.appearanceMenuOptions())
          }
        }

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
      .constraintSize({ maxWidth: 960 })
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
      .constraintSize({ maxWidth: 960 })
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
