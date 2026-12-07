import {
  AudioQuality,
  LyricLine,
  PlayableSource,
  Playlist,
  PluginMeta,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { LOOP_LIST, LOOP_SHUFFLE, LOOP_SINGLE, WhaleStore } from '../state/WhaleStore';

/**
 * Full immersive Now Playing sheet hosted inside `bindSheet` (`ULTRA_THICK` material).
 * Features:
 * - Adaptive album color halo
 * - Bilingual scrolling lyrics with tap-to-seek
 * - Quality picker (Low / Standard / High / Super)
 * - Fallback badge + manual cross-source plugin switcher
 * - Queue drawer toggle & playlist/download actions
 */
@Component
export struct NowPlayingSheet {
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @StorageProp('wm_currentSource') currentSource: PlayableSource | null = null;
  @StorageProp('wm_isPlaying') isPlaying: boolean = false;
  @StorageProp('wm_isBuffering') isBuffering: boolean = false;
  @StorageProp('wm_positionMs') positionMs: number = 0;
  @StorageProp('wm_durationMs') durationMs: number = 0;
  @StorageProp('wm_loopMode') loopMode: number = LOOP_LIST;
  @StorageProp('wm_qualityPref') qualityPref: AudioQuality = 'high';
  @StorageProp('wm_lyricLines') lyricLines: LyricLine[] = [];
  @StorageProp('wm_activeLyricIdx') @Watch('onActiveLyricChanged') activeLyricIdx: number = -1;
  @StorageProp('wm_favoriteUids') favoriteUids: string[] = [];
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_playlists') playlists: Playlist[] = [];
  @StorageProp('wm_queue') queue: Track[] = [];
  @StorageProp('wm_queueIndex') queueIndex: number = -1;
  @StorageProp('wm_playbackError') playbackError: string = '';
  @StorageLink('wm_showNowPlaying') showNowPlaying: boolean = false;

  @State private showLyricsTab: boolean = false;
  @State private showQueuePanel: boolean = false;
  @State private isSeeking: boolean = false;
  @State private seekDraftMs: number = 0;
  @State private feedbackMsg: string = '';

  private lyricScroller: Scroller = new Scroller();

  onActiveLyricChanged(): void {
    if (this.activeLyricIdx >= 0 && this.showLyricsTab) {
      try {
        this.lyricScroller.scrollToIndex(this.activeLyricIdx, true, ScrollAlign.CENTER);
      } catch (_err) {
        // Ignore out-of-range index during track swap.
      }
    }
  }

  private haloColor(): string {
    const seed = `${this.currentTrack?.title ?? 'Whale'}:${this.currentTrack?.artist ?? 'Music'}`;
    return ImmersiveLight.deriveHaloColor(seed);
  }

  private isFavorite(): boolean {
    if (this.currentTrack === null) {
      return false;
    }
    return this.favoriteUids.indexOf(this.currentTrack.uid) !== -1;
  }

  private enabledPlugins(): PluginMeta[] {
    return this.plugins.filter((p) => p.enabled);
  }

  @Builder
  QualityMenu() {
    Menu() {
      ForEach(['low', 'standard', 'high', 'super'] as AudioQuality[], (q: AudioQuality) => {
        MenuItem({ content: ImmersiveLight.qualityLabel(q) })
          .selected(this.qualityPref === q)
          .onClick(() => {
            WhaleStore.get().switchQuality(q);
          })
      }, (q: AudioQuality) => q)
    }
  }

  @Builder
  PluginSwitchMenu() {
    Menu() {
      ForEach(this.enabledPlugins(), (p: PluginMeta) => {
        MenuItem({ content: `${p.name} (${p.id})` })
          .selected(this.currentSource?.resolved_plugin_id === p.id)
          .onClick(async () => {
            this.feedbackMsg = `Searching ${p.name}...`;
            const res = await WhaleStore.get().switchTrackToPlugin(p.id);
            this.feedbackMsg = res;
          })
      }, (p: PluginMeta) => p.id)
    }
  }

  @Builder
  PlaylistAddMenu() {
    Menu() {
      if (this.playlists.length === 0) {
        MenuItem({ content: 'No playlists yet (create in Library)' })
      } else {
        ForEach(this.playlists, (pl: Playlist) => {
          MenuItem({ content: pl.name })
            .onClick(async () => {
              if (this.currentTrack !== null) {
                await WhaleCoreBridge.addTracksToPlaylist(pl.id, [this.currentTrack]);
                WhaleStore.get().refreshPlaylists();
                this.feedbackMsg = `Added to ${pl.name}`;
              }
            })
        }, (pl: Playlist) => pl.id)
      }
    }
  }

  private loopIcon(): Resource {
    if (this.loopMode === LOOP_SINGLE) {
      return $r('sys.symbol.repeat_1');
    }
    if (this.loopMode === LOOP_SHUFFLE) {
      return $r('sys.symbol.shuffle');
    }
    return $r('sys.symbol.repeat');
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // Adaptive album color halo backdrop
      Column()
        .width('100%')
        .height(340)
        .linearGradient({
          angle: 180,
          colors: [
            [`${this.haloColor()}48`, 0.0],
            [`${this.haloColor()}16`, 0.55],
            ['#00000000', 1.0]
          ]
        })

      Column({ space: 14 }) {
        // Header: collapse, view switcher (Cover / Lyrics / Queue), quality badge
        Row({ space: 8 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(20)
              .fontColor([ImmersiveLight.TEXT_PRIMARY])
          }
          .width(36)
          .height(36)
          .backgroundColor('#14000000')
          .onClick(() => {
            this.showNowPlaying = false;
          })

          Row({ space: 6 }) {
            Button('Player')
              .height(30)
              .fontSize(12)
              .fontColor(!this.showLyricsTab && !this.showQueuePanel ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
              .backgroundColor(
                !this.showLyricsTab && !this.showQueuePanel ? ImmersiveLight.ACCENT_PRIMARY : '#12000000'
              )
              .onClick(() => {
                this.showLyricsTab = false;
                this.showQueuePanel = false;
              })
            Button(`Lyrics (${this.lyricLines.length})`)
              .height(30)
              .fontSize(12)
              .fontColor(this.showLyricsTab && !this.showQueuePanel ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
              .backgroundColor(
                this.showLyricsTab && !this.showQueuePanel ? ImmersiveLight.ACCENT_PRIMARY : '#12000000'
              )
              .onClick(() => {
                this.showLyricsTab = true;
                this.showQueuePanel = false;
                this.onActiveLyricChanged();
              })
            Button(`Queue (${this.queue.length})`)
              .height(30)
              .fontSize(12)
              .fontColor(this.showQueuePanel ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
              .backgroundColor(this.showQueuePanel ? ImmersiveLight.ACCENT_PRIMARY : '#12000000')
              .onClick(() => {
                this.showQueuePanel = !this.showQueuePanel;
              })
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)

          Button(ImmersiveLight.qualityShortBadge(this.currentSource?.quality ?? this.qualityPref))
            .height(30)
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.ACCENT_PRIMARY)
            .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
            .bindMenu(this.QualityMenu())
        }
        .width('100%')
        .padding({ top: 12 })

        if (this.showQueuePanel) {
          // Queue Drawer
          List({ space: 8 }) {
            ForEach(this.queue, (item: Track, index: number) => {
              ListItem() {
                Row({ space: 10 }) {
                  Text(`${index + 1}`)
                    .fontSize(12)
                    .fontColor(index === this.queueIndex ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_MUTED)
                    .width(24)
                  Column({ space: 2 }) {
                    Text(item.title)
                      .fontSize(14)
                      .fontWeight(index === this.queueIndex ? FontWeight.Bold : FontWeight.Medium)
                      .fontColor(
                        index === this.queueIndex ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_PRIMARY
                      )
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${item.artist} · ${item.plugin_id}`)
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                      .maxLines(1)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .padding(12)
                .backgroundColor(index === this.queueIndex ? '#EBF2FF' : '#99FFFFFF')
                .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
                .onClick(() => {
                  WhaleStore.get().playTrack(item, this.queue);
                })
              }
            }, (item: Track, index: number) => `${item.uid}_${index}`)
          }
          .width('100%')
          .layoutWeight(1)
          .edgeEffect(EdgeEffect.Spring)
        } else if (this.showLyricsTab) {
          // Bilingual Scrolling Lyrics with Tap-to-Seek
          if (this.lyricLines.length === 0) {
            Column({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.waveform'))
                .fontSize(36)
                .fontColor([ImmersiveLight.TEXT_MUTED])
              Text('No synced lyrics available for this track')
                .fontSize(14)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else {
            List({ space: 12, scroller: this.lyricScroller }) {
              ForEach(this.lyricLines, (line: LyricLine, idx: number) => {
                ListItem() {
                  Column({ space: 4 }) {
                    Text(line.text)
                      .fontSize(idx === this.activeLyricIdx ? 20 : 16)
                      .fontWeight(idx === this.activeLyricIdx ? FontWeight.Bold : FontWeight.Regular)
                      .fontColor(
                        idx === this.activeLyricIdx ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_SECONDARY
                      )
                      .textAlign(TextAlign.Center)
                      .animation({ curve: ImmersiveLight.SPRING_TRANSITION })
                    if (line.translation && line.translation.length > 0) {
                      Text(line.translation)
                        .fontSize(idx === this.activeLyricIdx ? 14 : 12)
                        .fontColor(
                          idx === this.activeLyricIdx ? ImmersiveLight.TEXT_PRIMARY : ImmersiveLight.TEXT_MUTED
                        )
                        .textAlign(TextAlign.Center)
                    }
                  }
                  .width('100%')
                  .padding({ left: 16, right: 16, top: 8, bottom: 8 })
                  .borderRadius(ImmersiveLight.RADIUS_SMALL)
                  .backgroundColor(idx === this.activeLyricIdx ? '#160A59F7' : Color.Transparent)
                  .onClick(() => {
                    WhaleStore.get().seekTo(line.time_ms);
                  })
                }
              }, (line: LyricLine, idx: number) => `${line.time_ms}_${idx}`)
            }
            .width('100%')
            .layoutWeight(1)
            .edgeEffect(EdgeEffect.Spring)
          }
        } else {
          // Artwork Hero + Track Info + Source/Fallback Strip
          Column({ space: 16 }) {
            Stack({ alignContent: Alignment.Center }) {
              if (this.currentTrack?.artwork_url && this.currentTrack.artwork_url.length > 0) {
                Image(this.currentTrack.artwork_url)
                  .width(248)
                  .height(248)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(ImmersiveLight.RADIUS_SHEET)
                  .clip(true)
                  .shadow({ radius: 32, color: `${this.haloColor()}55`, offsetY: 14 })
              } else {
                Column() {
                  SymbolGlyph($r('sys.symbol.music_fill'))
                    .fontSize(72)
                    .fontColor([this.haloColor()])
                }
                .width(248)
                .height(248)
                .justifyContent(FlexAlign.Center)
                .backgroundColor('#CCFFFFFF')
                .borderRadius(ImmersiveLight.RADIUS_SHEET)
                .clip(true)
                .shadow({ radius: 28, color: `${this.haloColor()}33`, offsetY: 12 })
              }
            }
            .scale({ x: this.isPlaying ? 1.0 : 0.93, y: this.isPlaying ? 1.0 : 0.93 })
            .animation({ curve: ImmersiveLight.SPRING_TRANSITION })
            .onClick(() => {
              this.showLyricsTab = true;
            })

            Column({ space: 4 }) {
              Text(this.currentTrack?.title ?? 'Not Playing')
                .fontSize(22)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(
                this.currentTrack?.album
                  ? `${this.currentTrack.artist} — ${this.currentTrack.album}`
                  : (this.currentTrack?.artist ?? '')
              )
                .fontSize(14)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)

            // Source Badge + Fallback Badge + Manual Source Switch
            Row({ space: 8 }) {
              Text(`Source: ${this.currentSource?.resolved_plugin_id ?? this.currentTrack?.plugin_id ?? 'none'}`)
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .backgroundColor('#12000000')
                .borderRadius(14)

              if (this.currentSource?.fallback_used) {
                Text('Cross-Source Fallback')
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#B45309')
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .backgroundColor('#FEF3C7')
                  .borderRadius(14)
              }

              if (this.enabledPlugins().length > 0) {
                Button('Switch Source')
                  .height(28)
                  .fontSize(11)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                  .bindMenu(this.PluginSwitchMenu())
              }
            }
            .justifyContent(FlexAlign.Center)

            // Quick Lyric Preview (tap to open full bilingual lyrics)
            if (this.lyricLines.length > 0 && this.activeLyricIdx >= 0 && this.activeLyricIdx < this.lyricLines.length) {
              Column({ space: 2 }) {
                Text(this.lyricLines[this.activeLyricIdx].text)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (this.lyricLines[this.activeLyricIdx].translation) {
                  Text(this.lyricLines[this.activeLyricIdx].translation ?? '')
                    .fontSize(12)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
              }
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .onClick(() => {
                this.showLyricsTab = true;
              })
            }
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        }

        if (this.playbackError.length > 0) {
          Text(this.playbackError)
            .fontSize(12)
            .fontColor(ImmersiveLight.ACCENT_ROSE)
            .maxLines(2)
        } else if (this.feedbackMsg.length > 0) {
          Text(this.feedbackMsg)
            .fontSize(12)
            .fontColor(ImmersiveLight.ACCENT_EMERALD)
        }

        // Scrubber Slider
        Column({ space: 4 }) {
          Slider({
            value: this.isSeeking ? this.seekDraftMs : this.positionMs,
            min: 0,
            max: this.durationMs > 0 ? this.durationMs : 100,
            style: SliderStyle.OutSet
          })
            .selectedColor(ImmersiveLight.ACCENT_PRIMARY)
            .trackColor('#22000000')
            .onChange((val: number, mode: SliderChangeMode) => {
              if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                this.isSeeking = true;
                this.seekDraftMs = val;
              } else {
                this.isSeeking = false;
                WhaleStore.get().seekTo(val);
              }
            })

          Row() {
            Text(ImmersiveLight.formatDurationMs(this.isSeeking ? this.seekDraftMs : this.positionMs))
              .fontSize(12)
              .fontColor(ImmersiveLight.TEXT_SECONDARY)
            Blank()
            Text(ImmersiveLight.formatDurationMs(this.durationMs))
              .fontSize(12)
              .fontColor(ImmersiveLight.TEXT_SECONDARY)
          }
          .width('100%')
          .padding({ left: 4, right: 4 })
        }
        .width('100%')

        // Primary Transport Row
        Row({ space: 18 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(this.loopIcon())
              .fontSize(20)
              .fontColor([ImmersiveLight.TEXT_SECONDARY])
          }
          .width(42)
          .height(42)
          .backgroundColor('#0D000000')
          .onClick(() => {
            WhaleStore.get().cycleLoopMode();
          })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.backward_end_fill'))
              .fontSize(24)
              .fontColor([ImmersiveLight.TEXT_PRIMARY])
          }
          .width(48)
          .height(48)
          .backgroundColor('#12000000')
          .onClick(() => {
            WhaleStore.get().playPrevious();
          })

          Button({ type: ButtonType.Circle }) {
            if (this.isBuffering) {
              LoadingProgress().width(28).height(28).color('#FFFFFF')
            } else {
              SymbolGlyph(this.isPlaying ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
                .fontSize(28)
                .fontColor(['#FFFFFF'])
            }
          }
          .width(66)
          .height(66)
          .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
          .shadow({ radius: 18, color: '#440A59F7', offsetY: 6 })
          .onClick(() => {
            WhaleStore.get().togglePlayPause();
          })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.forward_end_fill'))
              .fontSize(24)
              .fontColor([ImmersiveLight.TEXT_PRIMARY])
          }
          .width(48)
          .height(48)
          .backgroundColor('#12000000')
          .onClick(() => {
            WhaleStore.get().playNext();
          })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(this.isFavorite() ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
              .fontSize(20)
              .fontColor([this.isFavorite() ? ImmersiveLight.ACCENT_ROSE : ImmersiveLight.TEXT_SECONDARY])
          }
          .width(42)
          .height(42)
          .backgroundColor('#0D000000')
          .onClick(() => {
            if (this.currentTrack !== null) {
              WhaleStore.get().toggleFavorite(this.currentTrack);
            }
          })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)

        // Secondary Actions: Download + Add to Playlist
        Row({ space: 12 }) {
          Button('Download')
            .height(34)
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
            .backgroundColor('#12000000')
            .onClick(async () => {
              if (this.currentTrack !== null) {
                try {
                  await WhaleCoreBridge.enqueueDownload([this.currentTrack], this.qualityPref);
                  WhaleStore.get().refreshDownloads();
                  this.feedbackMsg = `Queued ${this.currentTrack.title}`;
                } catch (err) {
                  this.feedbackMsg = err instanceof Error ? err.message : String(err);
                }
              }
            })

          Button('Add to Playlist')
            .height(34)
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
            .backgroundColor('#12000000')
            .bindMenu(this.PlaylistAddMenu())
        }
        .padding({ bottom: 20 })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 20, right: 20 })
    }
    .width('100%')
    .height('100%')
  }
}
