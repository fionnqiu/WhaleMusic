import { common } from '@kit.AbilityKit';
import {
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
 * Library view combining Favorites, Playlists (create/import/view/delete),
 * Play History, and Local Audio scanning via HarmonyFilePicker.
 */
@Component
export struct LibraryView {
  @StorageProp('wm_favorites') favorites: Track[] = [];
  @StorageProp('wm_playlists') playlists: Playlist[] = [];
  @StorageProp('wm_history') history: Track[] = [];
  @StorageProp('wm_localTracks') localTracks: LocalTrack[] = [];
  @StorageProp('wm_scanStatus') scanStatus: string = '';
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_activePluginId') activePluginId: string = '';
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private segment: number = 0; // 0: Favorites, 1: Playlists, 2: History, 3: Local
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
      this.statusMsg = `Imported & indexed ${scanned.length} local tracks`;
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
      this.statusMsg = `Rescanned LocalMusic: ${scanned.length} tracks`;
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    }
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        ForEach(['Favorites', 'Playlists', 'History', 'Local'], (label: string, idx: number) => {
          Button(label)
            .height(32)
            .fontSize(12)
            .layoutWeight(1)
            .fontColor(this.segment === idx ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
            .backgroundColor(
              this.segment === idx ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.SURFACE_CARD_LIGHT
            )
            .onClick(() => {
              this.segment = idx;
            })
        }, (label: string) => label)
      }
      .padding({ left: 16, right: 16, top: 8 })
      .width('100%')

      if (this.statusMsg.length > 0) {
        Text(this.statusMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_PRIMARY)
          .padding({ left: 16, right: 16 })
      }

      if (this.segment === 0) {
        // Favorites
        List({ space: 10 }) {
          if (this.favorites.length > 0) {
            ListItem() {
              Row() {
                Text(`${this.favorites.length} Favorite Tracks`)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(ImmersiveLight.TEXT_SECONDARY)
                Blank()
                Button('Play All')
                  .height(30)
                  .fontSize(12)
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(() => {
                    WhaleStore.get().playTrack(this.favorites[0], this.favorites);
                  })
              }
              .width('100%')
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

          if (this.favorites.length === 0) {
            ListItem() {
              Text('Tap the heart icon on any track to save it here.')
                .fontSize(13)
                .fontColor(ImmersiveLight.TEXT_MUTED)
                .padding(24)
            }
          }

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      } else if (this.segment === 1) {
        // Playlists
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 10 }) {
              Row({ space: 8 }) {
                TextInput({ text: this.newPlaylistName, placeholder: 'New playlist name...' })
                  .layoutWeight(1)
                  .height(38)
                  .onChange((v: string) => {
                    this.newPlaylistName = v;
                  })
                Button('Create')
                  .height(38)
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
                      this.statusMsg = `Created playlist "${name}"`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
              }

              if (this.activePluginId.length > 0) {
                Row({ space: 8 }) {
                  TextInput({ text: this.importSheetUrl, placeholder: 'Import playlist URL/ID...' })
                    .layoutWeight(1)
                    .height(38)
                    .onChange((v: string) => {
                      this.importSheetUrl = v;
                    })
                  Button('Import')
                    .height(38)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                    .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                    .onClick(async () => {
                      const u = this.importSheetUrl.trim();
                      if (u.length === 0) {
                        return;
                      }
                      try {
                        const sheet = await WhaleCoreBridge.importMusicSheet(this.activePluginId, u);
                        const created = await WhaleCoreBridge.createPlaylist(sheet.title);
                        if (sheet.tracks.length > 0) {
                          await WhaleCoreBridge.addTracksToPlaylist(created.id, sheet.tracks);
                        }
                        this.importSheetUrl = '';
                        await WhaleStore.get().refreshPlaylists();
                        this.statusMsg = `Imported "${sheet.title}" (${sheet.tracks.length} tracks)`;
                      } catch (err) {
                        this.statusMsg = err instanceof Error ? err.message : String(err);
                      }
                    })
                }
              }
            }
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
          }

          ForEach(this.playlists, (pl: Playlist) => {
            ListItem() {
              Row({ space: 12 }) {
                Column() {
                  SymbolGlyph($r('sys.symbol.music_note_list'))
                    .fontSize(22)
                    .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                }
                .width(48)
                .height(48)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                .borderRadius(ImmersiveLight.RADIUS_SMALL)

                Column({ space: 2 }) {
                  Text(pl.name)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Text(`${pl.track_count} tracks`)
                    .fontSize(12)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.trash'))
                    .fontSize(16)
                    .fontColor([ImmersiveLight.ACCENT_ROSE])
                }
                .width(34)
                .height(34)
                .backgroundColor('#10F43F5E')
                .onClick(async () => {
                  await WhaleCoreBridge.deletePlaylist(pl.id);
                  await WhaleStore.get().refreshPlaylists();
                })
              }
              .width('100%')
              .padding(12)
              .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
              .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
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
        // History
        List({ space: 10 }) {
          ForEach(this.history, (track: Track, idx: number) => {
            ListItem() {
              TrackRow({
                track: track,
                isActive: this.currentTrack?.uid === track.uid,
                onPlay: () => {
                  WhaleStore.get().playTrack(track, this.history);
                },
                onNotify: (msg: string) => {
                  this.statusMsg = msg;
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
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      } else {
        // Local Music
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 10 }) {
              Row({ space: 10 }) {
                Button('Pick Audio Files')
                  .layoutWeight(1)
                  .height(38)
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(() => {
                    this.handleImportAudio();
                  })
                Button('Rescan Local')
                  .layoutWeight(1)
                  .height(38)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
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
            .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
          }

          ForEach(this.localTracks, (item: LocalTrack) => {
            ListItem() {
              Row({ space: 12 }) {
                Column() {
                  Text(item.format.toUpperCase())
                    .fontSize(10)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                }
                .width(44)
                .height(44)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                .borderRadius(ImmersiveLight.RADIUS_SMALL)

                Column({ space: 2 }) {
                  Text(item.title)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`${item.artist} · ${ImmersiveLight.formatBytes(item.file_size)}`)
                    .fontSize(12)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    .maxLines(1)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Text(ImmersiveLight.formatDurationSec(item.duration_sec))
                  .fontSize(12)
                  .fontColor(ImmersiveLight.TEXT_MUTED)
              }
              .width('100%')
              .padding(12)
              .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
              .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
              .onClick(() => {
                WhaleStore.get().playLocalTrack(item, this.localTracks);
              })
            }
          }, (item: LocalTrack) => item.id)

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
  }
}
