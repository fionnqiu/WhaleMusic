import { common } from '@kit.AbilityKit';
import {
  DownloadTask,
  LocalTrack,
  Playlist,
  PluginMeta,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';
import { HarmonyFilePicker } from '../storage/HarmonyFilePicker';
import { TrackRow } from '../components/TrackRow';
import { SheetNavParam } from '../components/SheetDetailView';

/**
 * Apple Music 风格「资料库 / 曲库」视图：
 * - 顶部标志性分类入口行（我喜欢的歌曲、歌单、本地音乐、最近播放、下载管理）
 * - 分段详情：支持播放、创建/导入外部歌单、导入/扫描本地音频
 */
@Component
export struct LibraryView {
  @StorageProp('wm_favorites') favorites: Track[] = [];
  @StorageProp('wm_playlists') playlists: Playlist[] = [];
  @StorageProp('wm_history') history: Track[] = [];
  @StorageProp('wm_localTracks') localTracks: LocalTrack[] = [];
  @StorageProp('wm_downloads') downloads: DownloadTask[] = [];
  @StorageProp('wm_scanStatus') scanStatus: string = '';
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_activePluginId') activePluginId: string = '';
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private segment: number = 0; // 0: 我喜欢, 1: 歌单, 2: 最近播放, 3: 本地音乐
  @State private newPlaylistName: string = '';
  @State private importSheetUrl: string = '';
  @State private statusMsg: string = '';

  private async openPlaylist(pl: Playlist): Promise<void> {
    try {
      const tracks = await WhaleCoreBridge.getPlaylistTracks(pl.id);
      const param: SheetNavParam = {
        pluginId: 'library',
        title: pl.name,
        coverUrl: pl.cover_url,
        extraJson: '{}',
        isTopList: false,
        preloadedSheet: {
          plugin_id: 'library',
          raw_id: pl.id,
          title: pl.name,
          cover_url: pl.cover_url,
          tracks: tracks,
          extra_json: '{}'
        }
      };
      this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    }
  }

  private async handleImportAudio(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    try {
      const stagedDir = await HarmonyFilePicker.pickAndStageAudioFiles(ctx, filesDir);
      const scanned = await WhaleCoreBridge.scanLocalDirectory(stagedDir);
      await WhaleStore.get().refreshLocalTracks();
      this.statusMsg = `已导入并扫描 ${scanned.length} 首本地歌曲`;
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    }
  }

  private async handleRescanSandbox(): Promise<void> {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    const localDir = HarmonyFilePicker.ensureSandboxDir(filesDir, 'LocalMusic');
    try {
      const scanned = await WhaleCoreBridge.scanLocalDirectory(localDir);
      await WhaleStore.get().refreshLocalTracks();
      this.statusMsg = `已重新扫描本地目录：共 ${scanned.length} 首`;
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    }
  }

  @Builder
  CategoryRow(icon: Resource, title: string, countText: string, segIdx: number, isDownloads: boolean = false) {
    Column() {
      Row({ space: 14 }) {
        SymbolGlyph(icon)
          .fontSize(20)
          .fontColor([ImmersiveLight.ACCENT_PRIMARY])
        Text(title)
          .fontSize(16)
          .fontWeight(!isDownloads && this.segment === segIdx ? FontWeight.Bold : FontWeight.Regular)
          .fontColor(!isDownloads && this.segment === segIdx ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_PRIMARY)
          .layoutWeight(1)
        Text(countText)
          .fontSize(13)
          .fontColor(ImmersiveLight.TEXT_MUTED)
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([ImmersiveLight.TEXT_MUTED])
      }
      .width('100%')
      .height(48)
      .padding({ left: 16, right: 16 })

      Divider()
        .color(ImmersiveLight.DIVIDER)
        .strokeWidth(0.5)
        .margin({ left: 50, right: 16 })
    }
    .onClick(() => {
      if (isDownloads) {
        this.navPathStack.pushPath({ name: 'Downloads' });
      } else {
        this.segment = segIdx;
      }
    })
  }

  build() {
    Column({ space: 8 }) {
      // Apple Music 曲库顶部导航列表
      Column() {
        this.CategoryRow($r('sys.symbol.heart_fill'), '我喜欢的音乐', `${this.favorites.length}`, 0)
        this.CategoryRow($r('sys.symbol.music_note_list'), '自建与导入歌单', `${this.playlists.length}`, 1)
        this.CategoryRow($r('sys.symbol.clock'), '最近播放', `${this.history.length}`, 2)
        this.CategoryRow($r('sys.symbol.folder'), '本地音乐', `${this.localTracks.length}`, 3)
        this.CategoryRow($r('sys.symbol.circle_and_arrow_down_fill'), '已下载与下载队列', `${this.downloads.length}`, -1, true)
      }
      .width('100%')
      .backgroundColor(ImmersiveLight.PAGE_BG)

      if (this.statusMsg.length > 0) {
        Text(this.statusMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_PRIMARY)
          .padding({ left: 16, right: 16 })
      }

      if (this.segment === 0) {
        List({ space: 4 }) {
          if (this.favorites.length > 0) {
            ListItem() {
              Row() {
                Text(`我喜欢 · ${this.favorites.length} 首`)
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                Blank()
                Button('播放全部')
                  .height(30)
                  .fontSize(12)
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(() => {
                    WhaleStore.get().playTrack(this.favorites[0], this.favorites);
                  })
              }
              .width('100%')
              .padding({ left: 6, right: 6, top: 6, bottom: 8 })
            }
          } else {
            ListItem() {
              Text('还没有收藏歌曲，点击歌曲右侧红心即可加入「我喜欢」。')
                .fontSize(13)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
                .padding(20)
            }
          }

          ForEach(this.favorites, (track: Track) => {
            ListItem() {
              TrackRow({
                track: track,
                isActive: this.currentTrack?.uid === track.uid,
                onPlay: () => {
                  WhaleStore.get().playTrack(track, this.favorites);
                },
                onNotify: (msg: string) => {
                  this.statusMsg = msg;
                }
              })
            }
          }, (track: Track) => track.uid)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12 })
        .edgeEffect(EdgeEffect.Spring)
      } else if (this.segment === 1) {
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 10 }) {
              Row({ space: 8 }) {
                TextInput({ text: this.newPlaylistName, placeholder: '输入新歌单名称' })
                  .layoutWeight(1)
                  .height(38)
                  .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .placeholderColor(ImmersiveLight.TEXT_MUTED)
                  .onChange((val: string) => {
                    this.newPlaylistName = val;
                  })
                Button('新建')
                  .height(38)
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(async () => {
                    const name = this.newPlaylistName.trim();
                    if (name.length === 0) {
                      return;
                    }
                    try {
                      await WhaleCoreBridge.createPlaylist(name);
                      this.newPlaylistName = '';
                      await WhaleStore.get().refreshPlaylists();
                      this.statusMsg = `已创建歌单「${name}」`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
              }

              Row({ space: 8 }) {
                TextInput({ text: this.importSheetUrl, placeholder: '粘贴外部歌单链接或歌单 ID' })
                  .layoutWeight(1)
                  .height(38)
                  .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .placeholderColor(ImmersiveLight.TEXT_MUTED)
                  .onChange((val: string) => {
                    this.importSheetUrl = val;
                  })
                Button('导入')
                  .height(38)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                  .onClick(async () => {
                    const targetPlugin = this.activePluginId.length > 0
                      ? this.activePluginId
                      : (this.plugins.find((p) => p.enabled)?.id ?? '');
                    if (targetPlugin.length === 0 || this.importSheetUrl.trim().length === 0) {
                      this.statusMsg = '请先启用至少一个音源并填写歌单链接';
                      return;
                    }
                    try {
                      const pl = await WhaleCoreBridge.importMusicSheet(
                        targetPlugin,
                        this.importSheetUrl.trim()
                      );
                      this.importSheetUrl = '';
                      await WhaleStore.get().refreshPlaylists();
                      this.statusMsg = `已导入歌单「${pl.title}」`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
              }
            }
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
          }

          ForEach(this.playlists, (pl: Playlist) => {
            ListItem() {
              Row({ space: 12 }) {
                if (pl.cover_url && pl.cover_url.length > 0) {
                  Image(pl.cover_url)
                    .width(50)
                    .height(50)
                    .borderRadius(8)
                    .objectFit(ImageFit.Cover)
                    .clip(true)
                } else {
                  Column() {
                    SymbolGlyph($r('sys.symbol.music_note_list'))
                      .fontSize(22)
                      .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                  }
                  .width(50)
                  .height(50)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                  .borderRadius(8)
                }
                Column({ space: 3 }) {
                  Text(pl.name)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Text(`共 ${pl.track_count} 首歌曲`)
                    .fontSize(12)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.trash'))
                    .fontSize(15)
                    .fontColor([ImmersiveLight.TEXT_SECONDARY])
                }
                .width(34)
                .height(34)
                .backgroundColor(Color.Transparent)
                .onClick(async () => {
                  await WhaleCoreBridge.deletePlaylist(pl.id);
                  await WhaleStore.get().refreshPlaylists();
                })
              }
              .width('100%')
              .padding(12)
              .backgroundColor(ImmersiveLight.SURFACE_CARD)
              .borderRadius(14)
              .onClick(() => {
                this.openPlaylist(pl);
              })
            }
          }, (pl: Playlist) => pl.id)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      } else if (this.segment === 2) {
        List({ space: 4 }) {
          if (this.history.length === 0) {
            ListItem() {
              Text('暂无播放记录。')
                .fontSize(13)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
                .padding(20)
            }
          }
          ForEach(this.history, (track: Track, idx: number) => {
            ListItem() {
              TrackRow({
                track: track,
                isActive: this.currentTrack?.uid === track.uid,
                onPlay: () => {
                  WhaleStore.get().playTrack(track, this.history);
                }
              })
            }
          }, (track: Track, idx: number) => `${track.uid}_${idx}`)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12 })
        .edgeEffect(EdgeEffect.Spring)
      } else {
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 8 }) {
              Row({ space: 10 }) {
                Button('选择音频导入')
                  .height(36)
                  .layoutWeight(1)
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(() => {
                    this.handleImportAudio();
                  })
                Button('重新扫描目录')
                  .height(36)
                  .layoutWeight(1)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                  .onClick(() => {
                    this.handleRescanSandbox();
                  })
              }
              if (this.scanStatus.length > 0) {
                Text(this.scanStatus)
                  .fontSize(12)
                  .fontColor(ImmersiveLight.TEXT_SECONDARY)
              }
            }
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
          }

          if (this.localTracks.length === 0) {
            ListItem() {
              Text('暂无已索引的本地音频文件，点击上方按钮从系统文件导入。')
                .fontSize(13)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
                .padding(16)
            }
          }

          ForEach(this.localTracks, (local: LocalTrack) => {
            ListItem() {
              Row({ space: 12 }) {
                Column() {
                  SymbolGlyph($r('sys.symbol.music_fill'))
                    .fontSize(20)
                    .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                }
                .width(44)
                .height(44)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                .borderRadius(8)

                Column({ space: 3 }) {
                  Text(local.title)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    .maxLines(1)
                  Text(`${local.artist} · ${local.format.toUpperCase()} · ${ImmersiveLight.formatBytes(local.file_size)}`)
                    .fontSize(12)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    .maxLines(1)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Text(ImmersiveLight.formatDurationSec(local.duration_sec))
                  .fontSize(12)
                  .fontColor(ImmersiveLight.TEXT_MUTED)
              }
              .width('100%')
              .padding(12)
              .backgroundColor(ImmersiveLight.SURFACE_CARD)
              .borderRadius(14)
              .onClick(() => {
                WhaleStore.get().playLocalTrack(local, this.localTracks);
              })
            }
          }, (local: LocalTrack) => local.id)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.PAGE_BG)
  }
}
