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

/**
 * Settings view covering:
 * - Playback & Download quality, Fallback Policy, Local-first preference
 * - Download Folder Picker, Filename Template presets/editor, Sibling `.lrc` toggle
 * - Stream Cache monitoring & clearing
 * - LAN P2P Sync with native ArkUI `QRCode()` + 6-digit PIN + Peer pairing
 * - Encrypted/plain `.whalebkp` Backup Export & Import
 */
@Component
export struct SettingsView {
  @StorageProp('wm_settings') @Watch('syncDraftFromStore') storedSettings: AppSettings = defaultAppSettings();
  @StorageProp('wm_cacheBytes') cacheBytes: number = 0;
  @StorageProp('wm_lanHostInfo') lanHostInfo: LanSyncHostInfo | null = null;
  @StorageProp('wm_engineVersion') engineVersion: string = '';

  @State private preferredQuality: AudioQuality = 'high';
  @State private downloadQuality: AudioQuality = 'super';
  @State private fallbackPolicy: FallbackPolicy = 'same_source_quality_first';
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

  aboutToAppear(): void {
    this.syncDraftFromStore();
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
      this.statusMsg = 'Settings saved';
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
        ? `Exported .whalebkp (${summary.plugins_count} plugins, ${summary.playlists_count} playlists)`
        : `Exported to sandbox: ${tempPath}`;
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
      this.statusMsg = `Imported .whalebkp (${summary.plugins_count} plugins, ${summary.favorites_count} favorites)`;
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    }
  }

  build() {
    List({ space: 12 }) {
      if (this.statusMsg.length > 0) {
        ListItem() {
          Text(this.statusMsg)
            .fontSize(12)
            .fontColor(ImmersiveLight.ACCENT_PRIMARY)
            .padding({ left: 4, top: 4 })
        }
      }

      // Playback & Audio Quality
      ListItem() {
        Column({ space: 12 }) {
          Text('Audio & Fallback Policy')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)

          Text('Preferred Streaming Quality')
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
          Row({ space: 6 }) {
            ForEach(['low', 'standard', 'high', 'super'] as AudioQuality[], (q: AudioQuality) => {
              Button(ImmersiveLight.qualityShortBadge(q))
                .height(30)
                .fontSize(11)
                .layoutWeight(1)
                .fontColor(this.preferredQuality === q ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
                .backgroundColor(
                  this.preferredQuality === q ? ImmersiveLight.ACCENT_PRIMARY : '#10000000'
                )
                .onClick(() => {
                  this.preferredQuality = q;
                  this.saveSettings();
                })
            }, (q: AudioQuality) => q)
          }
          .width('100%')

          Text('Download Quality')
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
          Row({ space: 6 }) {
            ForEach(['low', 'standard', 'high', 'super'] as AudioQuality[], (q: AudioQuality) => {
              Button(ImmersiveLight.qualityShortBadge(q))
                .height(30)
                .fontSize(11)
                .layoutWeight(1)
                .fontColor(this.downloadQuality === q ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
                .backgroundColor(
                  this.downloadQuality === q ? ImmersiveLight.ACCENT_PRIMARY : '#10000000'
                )
                .onClick(() => {
                  this.downloadQuality = q;
                  this.saveSettings();
                })
            }, (q: AudioQuality) => q)
          }
          .width('100%')

          Text('Fallback Strategy')
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
          Row({ space: 8 }) {
            Button('Same Source First')
              .height(32)
              .fontSize(11)
              .layoutWeight(1)
              .fontColor(
                this.fallbackPolicy === 'same_source_quality_first' ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY
              )
              .backgroundColor(
                this.fallbackPolicy === 'same_source_quality_first'
                  ? ImmersiveLight.ACCENT_PRIMARY
                  : '#10000000'
              )
              .onClick(() => {
                this.fallbackPolicy = 'same_source_quality_first';
                this.saveSettings();
              })

            Button('Lossless Cross-Source')
              .height(32)
              .fontSize(11)
              .layoutWeight(1)
              .fontColor(
                this.fallbackPolicy === 'lossless_over_original' ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY
              )
              .backgroundColor(
                this.fallbackPolicy === 'lossless_over_original'
                  ? ImmersiveLight.ACCENT_PRIMARY
                  : '#10000000'
              )
              .onClick(() => {
                this.fallbackPolicy = 'lossless_over_original';
                this.saveSettings();
              })
          }
          .width('100%')

          Row() {
            Text('Prefer Local / Downloaded File First')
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
        .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
        .borderRadius(ImmersiveLight.RADIUS_CARD)
        .clip(true)
        .alignItems(HorizontalAlign.Start)
      }

      // Downloads, Folder, Naming Template & Stream Cache
      ListItem() {
        Column({ space: 12 }) {
          Text('Storage, Naming & Cache')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)

          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text('Download Directory')
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
              Text(this.downloadDir.length > 0 ? this.downloadDir : 'Default App Sandbox Downloads')
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Button('Choose Folder')
              .height(32)
              .fontSize(11)
              .fontColor(ImmersiveLight.ACCENT_PRIMARY)
              .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
              .onClick(() => {
                this.handlePickDownloadFolder();
              })
          }
          .width('100%')

          Text('Filename Template')
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
          TextInput({ text: this.filenameTemplate, placeholder: '{artist} - {title}.{ext}' })
            .height(38)
            .onChange((v: string) => {
              this.filenameTemplate = v;
            })
            .onSubmit(() => {
              this.saveSettings();
            })

          Scroll() {
            Row({ space: 6 }) {
              ForEach(
                ['{artist} - {title}.{ext}', '{title} - {artist}.{ext}', '{album}/{artist} - {title}.{ext}'],
                (tpl: string) => {
                  Button(tpl)
                    .height(28)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    .backgroundColor('#10000000')
                    .onClick(() => {
                      this.filenameTemplate = tpl;
                      this.saveSettings();
                    })
                },
                (tpl: string) => tpl
              )
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)

          Row() {
            Text('Write Sibling .lrc Lyric File')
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

          Button('Save Naming & Storage Settings')
            .height(36)
            .width('100%')
            .fontColor(ImmersiveLight.ACCENT_PRIMARY)
            .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
            .onClick(() => {
              this.saveSettings();
            })

          Divider().color('#14000000')

          Row() {
            Column({ space: 2 }) {
              Text('Stream Audio Cache')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
              Text(ImmersiveLight.formatBytes(this.cacheBytes))
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
            }
            .alignItems(HorizontalAlign.Start)
            Blank()
            Button('Clear Cache')
              .height(32)
              .fontSize(12)
              .fontColor(ImmersiveLight.ACCENT_ROSE)
              .backgroundColor('#12F43F5E')
              .onClick(async () => {
                await WhaleCoreBridge.clearStreamCache();
                await WhaleStore.get().refreshCacheSize();
                this.statusMsg = 'Stream cache cleared';
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
        .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
        .borderRadius(ImmersiveLight.RADIUS_CARD)
        .clip(true)
        .alignItems(HorizontalAlign.Start)
      }

      // LAN P2P Sync with Native QRCode & 6-digit PIN
      ListItem() {
        Column({ space: 12 }) {
          Text('LAN P2P Sync')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
          Text('Sync plugins, subscriptions, playlists, favorites, and settings directly with another WhaleMusic device on the same Wi-Fi.')
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)

          if (this.lanHostInfo === null) {
            Button('Start LAN Sync Host')
              .height(38)
              .width('100%')
              .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
              .onClick(async () => {
                try {
                  const info = await WhaleCoreBridge.startLanSyncHost();
                  AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', info);
                  this.statusMsg = `LAN Host listening at ${info.host_ip}:${info.port}`;
                } catch (err) {
                  this.statusMsg = err instanceof Error ? err.message : String(err);
                }
              })
          } else {
            Column({ space: 10 }) {
              QRCode(this.lanHostInfo.qr_payload)
                .width(172)
                .height(172)
                .color(ImmersiveLight.TEXT_PRIMARY)
                .backgroundColor('#FFFFFF')
                .padding(8)
                .borderRadius(ImmersiveLight.RADIUS_ARTWORK)

              Text(`PIN: ${this.lanHostInfo.pairing_pin}`)
                .fontSize(26)
                .fontWeight(FontWeight.Bold)
                .letterSpacing(4)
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

              Button('Stop LAN Host')
                .height(34)
                .fontColor(ImmersiveLight.ACCENT_ROSE)
                .backgroundColor('#12F43F5E')
                .onClick(async () => {
                  await WhaleCoreBridge.stopLanSyncHost();
                  AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', null);
                })
            }
            .width('100%')
            .padding(12)
            .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
            .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
          }

          Row({ space: 8 }) {
            TextInput({
              text: this.peerPairingPayload,
              placeholder: 'Paste peer QR JSON payload...'
            })
              .layoutWeight(1)
              .height(38)
              .onChange((v: string) => {
                this.peerPairingPayload = v;
              })
            Button('Sync Peer')
              .height(38)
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
                  this.statusMsg = 'Peer sync completed';
                } catch (err) {
                  this.statusMsg = err instanceof Error ? err.message : String(err);
                }
              })
          }

          if (this.lanSyncResult !== null) {
            Text(
              `Merged: ${this.lanSyncResult.merged_plugins} plugins, ${this.lanSyncResult.merged_playlists} playlists, ${this.lanSyncResult.merged_favorites} favorites`
            )
              .fontSize(12)
              .fontColor(ImmersiveLight.ACCENT_EMERALD)
          }
        }
        .width('100%')
        .padding(16)
        .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
        .borderRadius(ImmersiveLight.RADIUS_CARD)
        .clip(true)
        .alignItems(HorizontalAlign.Start)
      }

      // .whalebkp Backup Export / Import
      ListItem() {
        Column({ space: 10 }) {
          Text('Backup & Restore (.whalebkp)')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)

          TextInput({
            text: this.backupPassphrase,
            placeholder: 'Optional encryption passphrase'
          })
            .type(InputType.Password)
            .height(38)
            .onChange((v: string) => {
              this.backupPassphrase = v;
            })

          Row({ space: 10 }) {
            Button('Export .whalebkp')
              .layoutWeight(1)
              .height(38)
              .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
              .onClick(() => {
                this.handleExportBackup();
              })
            Button('Import .whalebkp')
              .layoutWeight(1)
              .height(38)
              .fontColor(ImmersiveLight.ACCENT_PRIMARY)
              .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
              .onClick(() => {
                this.handleImportBackup();
              })
          }
          .width('100%')

          if (this.backupSummary !== null) {
            Text(
              `Last backup (${this.backupSummary.encrypted ? 'Encrypted' : 'Plain'}): ${this.backupSummary.plugins_count} plugins, ${this.backupSummary.subscriptions_count} subs, ${this.backupSummary.playlists_count} playlists, ${this.backupSummary.favorites_count} favorites`
            )
              .fontSize(12)
              .fontColor(ImmersiveLight.TEXT_SECONDARY)
          }

          if (this.engineVersion.length > 0) {
            Text(`WhaleCore Engine v${this.engineVersion}`)
              .fontSize(11)
              .fontColor(ImmersiveLight.TEXT_MUTED)
              .padding({ top: 4 })
          }
        }
        .width('100%')
        .padding(16)
        .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
        .borderRadius(ImmersiveLight.RADIUS_CARD)
        .clip(true)
        .alignItems(HorizontalAlign.Start)
      }

      ListItem() {
        Column().height(150)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 8 })
    .edgeEffect(EdgeEffect.Spring)
  }
}
