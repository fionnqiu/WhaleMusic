import {
  ChipGroup,
  ChipGroupItemOptions,
  ChipSize,
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import {
  AppSettings,
  AudioQuality,
  BackupSummary,
  FallbackPolicy,
  LanSyncHostInfo,
  LanSyncResult,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { defaultAppSettings, WhaleStore } from '../state/WhaleStore';
import { HarmonyFilePicker } from '../storage/HarmonyFilePicker';
import { PluginsView } from './PluginsView';

export interface SettingsNavParam {
  initialTab?: number;
}

/**
 * 「设置与音源」整合二级页（100% 鸿蒙官方原生组件）：
 * - 顶部分段切换、音质档位选择、换源策略切换均使用原生 `SegmentButton`。
 * - 文件命名模板预设使用原生 `ChipGroup`。
 * - 原生 `Toggle` / `TextInput` / `Button` / `QRCode`。
 */
@Component
export struct SettingsView {
  @Prop initialTab: number = 0;

  @StorageProp('wm_settings') @Watch('syncDraftFromStore') storedSettings: AppSettings = defaultAppSettings();
  @StorageProp('wm_cacheBytes') cacheBytes: number = 0;
  @StorageProp('wm_lanHostInfo') lanHostInfo: LanSyncHostInfo | null = null;
  @StorageProp('wm_engineVersion') engineVersion: string = '';

  @State private activeTab: number = 0;
  @State @Watch('onTabIndexesChanged') tabSelectedIndexes: number[] = [0];

  @State private preferredQuality: AudioQuality = 'high';
  @State @Watch('onPrefQualityChanged') prefQualityIndexes: number[] = [2];

  @State private downloadQuality: AudioQuality = 'super';
  @State @Watch('onDownloadQualityChanged') dlQualityIndexes: number[] = [3];

  @State private fallbackPolicy: FallbackPolicy = 'same_source_quality_first';
  @State @Watch('onPolicyChanged') policyIndexes: number[] = [0];

  @State private preferLocalPlayback: boolean = true;
  @State private maxConcurrent: number = 3;
  @State private downloadDir: string = '';
  @State private filenameTemplate: string = '{artist} - {title}.{ext}';
  @State private writeSiblingLrc: boolean = false;

  @State private peerPairingPayload: string = '';
  @State private lanSyncResult: LanSyncResult | null = null;
  @State private backupPassphrase: string = '';
  @State private backupSummary: BackupSummary | null = null;
  @State private statusMsg: string = '';

  private syncingDraft: boolean = false;
  private qualityOrder: AudioQuality[] = ['low', 'standard', 'high', 'super'];
  private policyOrder: FallbackPolicy[] = ['same_source_quality_first', 'lossless_over_original'];
  private templatePresets: string[] = [
    '{artist} - {title}.{ext}',
    '{title} - {artist}.{ext}',
    '{album}/{artist} - {title}.{ext}'
  ];

  @State private topSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '音源与订阅' },
      { text: '播放与存储' },
      { text: '同步与备份' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: ImmersiveLight.TEXT_SECONDARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 12,
    selectedFontSize: 12,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: ImmersiveLight.SURFACE_CARD,
    selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY
  });

  @State private qualitySegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '标准' },
      { text: '高品' },
      { text: '极高' },
      { text: '无损' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: ImmersiveLight.TEXT_PRIMARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 11,
    selectedFontSize: 11,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: ImmersiveLight.SURFACE_ELEVATED,
    selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY
  });

  @State private policySegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '同源降级优先' },
      { text: '无损跨源优先' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: ImmersiveLight.TEXT_PRIMARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 11,
    selectedFontSize: 11,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: ImmersiveLight.SURFACE_ELEVATED,
    selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY
  });

  aboutToAppear(): void {
    this.activeTab = this.initialTab;
    this.tabSelectedIndexes = [this.initialTab];
    this.syncDraftFromStore();
  }

  syncDraftFromStore(): void {
    this.syncingDraft = true;
    this.preferredQuality = this.storedSettings.preferred_quality;
    this.downloadQuality = this.storedSettings.download_quality;
    this.fallbackPolicy = this.storedSettings.fallback_policy;
    this.preferLocalPlayback = this.storedSettings.prefer_local_playback;
    this.maxConcurrent = this.storedSettings.max_concurrent_downloads;
    this.downloadDir = this.storedSettings.download_dir;
    this.filenameTemplate = this.storedSettings.filename_template;
    this.writeSiblingLrc = this.storedSettings.write_sibling_lrc;

    const pIdx = this.qualityOrder.indexOf(this.preferredQuality);
    this.prefQualityIndexes = [pIdx >= 0 ? pIdx : 2];
    const dIdx = this.qualityOrder.indexOf(this.downloadQuality);
    this.dlQualityIndexes = [dIdx >= 0 ? dIdx : 3];
    const polIdx = this.policyOrder.indexOf(this.fallbackPolicy);
    this.policyIndexes = [polIdx >= 0 ? polIdx : 0];
    this.syncingDraft = false;
  }

  onTabIndexesChanged(): void {
    if (this.tabSelectedIndexes.length > 0 && this.tabSelectedIndexes[0] !== this.activeTab) {
      const next = this.tabSelectedIndexes[0];
      this.getUIContext().animateTo({ curve: ImmersiveLight.SPRING_TRANSITION }, () => {
        this.activeTab = next;
      });
    }
  }

  onPrefQualityChanged(): void {
    if (this.syncingDraft || this.prefQualityIndexes.length === 0) {
      return;
    }
    const q = this.qualityOrder[this.prefQualityIndexes[0]];
    if (q !== undefined && q !== this.preferredQuality) {
      this.preferredQuality = q;
      this.saveSettings();
    }
  }

  onDownloadQualityChanged(): void {
    if (this.syncingDraft || this.dlQualityIndexes.length === 0) {
      return;
    }
    const q = this.qualityOrder[this.dlQualityIndexes[0]];
    if (q !== undefined && q !== this.downloadQuality) {
      this.downloadQuality = q;
      this.saveSettings();
    }
  }

  onPolicyChanged(): void {
    if (this.syncingDraft || this.policyIndexes.length === 0) {
      return;
    }
    const p = this.policyOrder[this.policyIndexes[0]];
    if (p !== undefined && p !== this.fallbackPolicy) {
      this.fallbackPolicy = p;
      this.saveSettings();
    }
  }

  private templateChipItems(): ChipGroupItemOptions[] {
    return this.templatePresets.map((tpl: string): ChipGroupItemOptions => {
      return { label: { text: tpl } };
    });
  }

  private selectedTemplateIndex(): number {
    return this.templatePresets.indexOf(this.filenameTemplate);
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
      stream_cache_max_bytes: this.storedSettings.stream_cache_max_bytes
    };
    try {
      await WhaleCoreBridge.saveSettings(next);
      AppStorage.setOrCreate<AppSettings>('wm_settings', next);
      AppStorage.setOrCreate<AudioQuality>('wm_qualityPref', next.preferred_quality);
      this.statusMsg = '设置已保存';
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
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
      this.statusMsg = savedUri !== null
        ? `已导出 .whalebkp（含 ${summary.plugins_count} 个音源、${summary.playlists_count} 个歌单）`
        : `已导出至沙箱路径：${tempPath}`;
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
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
      this.statusMsg = `已恢复 .whalebkp（${summary.plugins_count} 个音源、${summary.favorites_count} 首收藏）`;
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    }
  }

  build() {
    Column({ space: 8 }) {
      // 原生 SegmentButton 顶部 3 段切换
      Column() {
        SegmentButton({
          options: this.topSegmentOptions,
          selectedIndexes: $tabSelectedIndexes,
          enableStateAnimation: true
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 6 })

      if (this.activeTab === 0) {
        Column() {
          PluginsView()
        }
        .width('100%')
        .layoutWeight(1)
        .transition(TransitionEffect.OPACITY.animation({ curve: ImmersiveLight.SPRING_TRANSITION }))
      } else if (this.activeTab === 1) {
        List({ space: 12 }) {
          if (this.statusMsg.length > 0) {
            ListItem() {
              Text(this.statusMsg)
                .fontSize(12)
                .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                .padding({ left: 4, top: 4 })
            }
          }

          // 音质与换源策略（全部采用原生 SegmentButton）
          ListItem() {
            Column({ space: 12 }) {
              Text('音质与智能换源策略')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)

              Text('在线试听偏好音质')
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
              SegmentButton({
                options: this.qualitySegmentOptions,
                selectedIndexes: $prefQualityIndexes,
                enableStateAnimation: true
              })

              Text('默认下载音质')
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
              SegmentButton({
                options: this.qualitySegmentOptions,
                selectedIndexes: $dlQualityIndexes,
                enableStateAnimation: true
              })

              Text('换源回退策略')
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
              SegmentButton({
                options: this.policySegmentOptions,
                selectedIndexes: $policyIndexes,
                enableStateAnimation: true
              })

              Row() {
                Text('已下载或本地匹配曲目优先本地播放')
                  .fontSize(13)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                Blank()
                Toggle({ type: ToggleType.Switch, isOn: this.preferLocalPlayback })
                  .selectedColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onChange((isOn: boolean) => {
                    this.preferLocalPlayback = isOn;
                    this.saveSettings();
                  })
              }
              .width('100%')
            }
            .width('100%')
            .padding(16)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
            .alignItems(HorizontalAlign.Start)
          }

          // 存储、命名与缓存
          ListItem() {
            Column({ space: 12 }) {
              Text('存储、命名模板与缓存')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)

              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text('下载保存目录')
                    .fontSize(12)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                  Text(this.downloadDir.length > 0 ? this.downloadDir : '默认应用沙箱下载目录')
                    .fontSize(12)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button('选择目录')
                  .height(32)
                  .fontSize(11)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                  .onClick(() => {
                    this.handlePickDownloadFolder();
                  })
              }
              .width('100%')

              Text('文件命名模板')
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
              TextInput({ text: this.filenameTemplate, placeholder: '{artist} - {title}.{ext}' })
                .height(38)
                .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .placeholderColor(ImmersiveLight.TEXT_MUTED)
                .onChange((v: string) => {
                  this.filenameTemplate = v;
                })
                .onSubmit(() => {
                  this.saveSettings();
                })

              // 原生 ChipGroup 命名模板快捷选择
              ChipGroup({
                items: this.templateChipItems(),
                itemStyle: {
                  size: ChipSize.SMALL,
                  backgroundColor: ImmersiveLight.SURFACE_ELEVATED,
                  fontColor: ImmersiveLight.TEXT_SECONDARY,
                  selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY,
                  selectedFontColor: '#FFFFFF'
                },
                selectedIndexes: this.selectedTemplateIndex() >= 0 ? [this.selectedTemplateIndex()] : [],
                multiple: false,
                chipGroupSpace: { itemSpace: 6, startSpace: 0, endSpace: 0 },
                chipGroupPadding: { top: 2, bottom: 2 },
                onChange: (indexes: Array<number>) => {
                  if (indexes.length > 0 && indexes[0] < this.templatePresets.length) {
                    this.filenameTemplate = this.templatePresets[indexes[0]];
                    this.saveSettings();
                  }
                }
              })

              Row() {
                Text('下载时同步生成同名 .lrc 歌词文件')
                  .fontSize(13)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                Blank()
                Toggle({ type: ToggleType.Switch, isOn: this.writeSiblingLrc })
                  .selectedColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onChange((isOn: boolean) => {
                    this.writeSiblingLrc = isOn;
                    this.saveSettings();
                  })
              }
              .width('100%')

              Button('保存存储与命名设置')
                .height(36)
                .width('100%')
                .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                .onClick(() => {
                  this.saveSettings();
                })

              Divider().color(ImmersiveLight.DIVIDER)

              Row() {
                Column({ space: 2 }) {
                  Text('在线试听缓存')
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Text(ImmersiveLight.formatBytes(this.cacheBytes))
                    .fontSize(12)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                }
                .alignItems(HorizontalAlign.Start)
                Blank()
                Button('清空缓存')
                  .height(32)
                  .fontSize(12)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                  .onClick(async () => {
                    await WhaleCoreBridge.clearStreamCache();
                    await WhaleStore.get().refreshCacheSize();
                    this.statusMsg = '已清空在线试听缓存';
                  })
              }
              .width('100%')
            }
            .width('100%')
            .padding(16)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
            .alignItems(HorizontalAlign.Start)
          }

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 4 })
        .edgeEffect(EdgeEffect.Spring)
        .transition(TransitionEffect.OPACITY.animation({ curve: ImmersiveLight.SPRING_TRANSITION }))
      } else {
        List({ space: 12 }) {
          if (this.statusMsg.length > 0) {
            ListItem() {
              Text(this.statusMsg)
                .fontSize(12)
                .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                .padding({ left: 4, top: 4 })
            }
          }

          // 纯本地局域网直连同步
          ListItem() {
            Column({ space: 12 }) {
              Text('局域网直连同步（零云端）')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
              Text('在同一 Wi-Fi 下通过一次性加密隧道，与其他 WhaleMusic 设备双向同步音源、订阅、歌单、我喜欢与偏好设置。')
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)

              if (this.lanHostInfo === null) {
                Button('开启局域网同步服务')
                  .height(38)
                  .width('100%')
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(async () => {
                    try {
                      const info = await WhaleCoreBridge.startLanSyncHost();
                      AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', info);
                      this.statusMsg = `局域网同步已就绪：${info.host_ip}:${info.port}`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
              } else {
                Column({ space: 10 }) {
                  QRCode(this.lanHostInfo.qr_payload)
                    .width(172)
                    .height(172)
                    .color('#111111')
                    .backgroundColor('#FFFFFF')
                    .padding(8)
                    .borderRadius(ImmersiveLight.RADIUS_ARTWORK)

                  Text(`配对码：${this.lanHostInfo.pairing_pin}`)
                    .fontSize(24)
                    .fontWeight(FontWeight.Bold)
                    .letterSpacing(3)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)

                  Text(`${this.lanHostInfo.host_ip}:${this.lanHostInfo.port}`)
                    .fontSize(13)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)

                  Text(this.lanHostInfo.qr_payload)
                    .fontSize(10)
                    .fontColor(ImmersiveLight.TEXT_MUTED)
                    .copyOption(CopyOptions.LocalDevice)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })

                  Button('停止同步服务')
                    .height(34)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                    .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                    .onClick(async () => {
                      await WhaleCoreBridge.stopLanSyncHost();
                      AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', null);
                    })
                }
                .width('100%')
                .padding(12)
                .backgroundColor(ImmersiveLight.SURFACE_ELEVATED)
                .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
              }

              Row({ space: 8 }) {
                TextInput({
                  text: this.peerPairingPayload,
                  placeholder: '粘贴对端配对码串或二维码内容...'
                })
                  .layoutWeight(1)
                  .height(38)
                  .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .placeholderColor(ImmersiveLight.TEXT_MUTED)
                  .onChange((v: string) => {
                    this.peerPairingPayload = v;
                  })
                Button('连接同步')
                  .height(38)
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(async () => {
                    const payload = this.peerPairingPayload.trim();
                    if (payload.length === 0) {
                      return;
                    }
                    try {
                      const res = await WhaleCoreBridge.syncWithLanPeer(payload);
                      this.lanSyncResult = res;
                      await WhaleStore.get().refreshAllState();
                      this.statusMsg = '局域网双向合并同步完成';
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
              }

              if (this.lanSyncResult !== null) {
                Text(
                  `本次合并：${this.lanSyncResult.merged_plugins} 音源 · ${this.lanSyncResult.merged_playlists} 歌单 · ${this.lanSyncResult.merged_favorites} 收藏`
                )
                  .fontSize(12)
                  .fontColor(ImmersiveLight.ACCENT_EMERALD)
              }
            }
            .width('100%')
            .padding(16)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
            .alignItems(HorizontalAlign.Start)
          }

          // .whalebkp 离线备份与恢复
          ListItem() {
            Column({ space: 10 }) {
              Text('离线备份与恢复 (.whalebkp)')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)

              TextInput({
                text: this.backupPassphrase,
                placeholder: '可选加密口令（使用 Argon2id + AES-256-GCM 加密）'
              })
                .type(InputType.Password)
                .height(38)
                .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .placeholderColor(ImmersiveLight.TEXT_MUTED)
                .onChange((v: string) => {
                  this.backupPassphrase = v;
                })

              Row({ space: 10 }) {
                Button('导出 .whalebkp')
                  .layoutWeight(1)
                  .height(38)
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(() => {
                    this.handleExportBackup();
                  })
                Button('导入 .whalebkp')
                  .layoutWeight(1)
                  .height(38)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                  .onClick(() => {
                    this.handleImportBackup();
                  })
              }
              .width('100%')

              if (this.backupSummary !== null) {
                Text(
                  `最近备份（${this.backupSummary.encrypted ? '已加密' : '未加密'}）：${this.backupSummary.plugins_count} 音源 · ${this.backupSummary.subscriptions_count} 订阅 · ${this.backupSummary.playlists_count} 歌单 · ${this.backupSummary.favorites_count} 收藏`
                )
                  .fontSize(12)
                  .fontColor(ImmersiveLight.TEXT_SECONDARY)
              }
            }
            .width('100%')
            .padding(16)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
            .alignItems(HorizontalAlign.Start)
          }

          // WhaleMusic 品牌标识与内核版本卡片
          ListItem() {
            Row({ space: 14 }) {
              Image($r('app.media.whale_logo'))
                .width(48)
                .height(48)
                .borderRadius(12)
                .clip(true)
              Column({ space: 3 }) {
                Text('WhaleMusic · 鲸音')
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                Text(
                  this.engineVersion.length > 0
                    ? `纯本地内核 v${this.engineVersion} · 深海鲸蓝`
                    : '纯本地跨端 Hi-Fi 播放器 · 深海鲸蓝'
                )
                  .fontSize(12)
                  .fontColor(ImmersiveLight.TEXT_SECONDARY)
              }
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(16)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
          }

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 4 })
        .edgeEffect(EdgeEffect.Spring)
        .transition(TransitionEffect.OPACITY.animation({ curve: ImmersiveLight.SPRING_TRANSITION }))
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.PAGE_BG)
  }
}
