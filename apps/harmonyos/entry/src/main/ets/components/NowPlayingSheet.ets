import {
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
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
 * Apple Music 风格全屏沉浸播放详情页（位于 `bindSheet` 内）：
 * - 采用深邃专辑氛围光晕渐变背板（固定深色高对比白字渲染，在系统浅色/深色模式下均清晰悦目）
 * - 支持「播放器封面 / 双语滚动歌词（点句跳转） / 播放队列」无缝切换
 * - 支持音质切换、智能换源标识与手动跨源切源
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
  @State @Watch('onModeIndexesChanged') modeIndexes: number[] = [0];
  @State private showTranslation: boolean = true;
  @State private isSeeking: boolean = false;
  @State private seekDraftMs: number = 0;
  @State private feedbackMsg: string = '';

  private lyricScroller: Scroller = new Scroller();

  // 原生 SegmentButton 顶部视图切换（封面 / 歌词 / 队列）
  @State private modeSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '封面' },
      { text: '歌词' },
      { text: '队列' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: '#D9FFFFFF',
    selectedFontColor: '#FFFFFF',
    fontSize: 12,
    selectedFontSize: 12,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: '#24FFFFFF',
    selectedBackgroundColor: '#3B9EFF'
  });

  onModeIndexesChanged(): void {
    if (this.modeIndexes.length === 0) {
      return;
    }
    const idx = this.modeIndexes[0];
    if (idx === 0) {
      this.showLyricsTab = false;
      this.showQueuePanel = false;
    } else if (idx === 1) {
      this.showLyricsTab = true;
      this.showQueuePanel = false;
      this.onActiveLyricChanged();
    } else {
      this.showQueuePanel = true;
    }
  }

  onActiveLyricChanged(): void {
    if (this.activeLyricIdx >= 0 && this.showLyricsTab) {
      try {
        this.lyricScroller.scrollToIndex(this.activeLyricIdx, true, ScrollAlign.CENTER);
      } catch (_err) {
        // 切歌瞬间索引可能尚未对齐，安全忽略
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

  private sourceLabel(): string {
    if (this.currentSource !== null) {
      if (this.currentSource.is_local) {
        return '本地文件直读';
      }
      const pid = this.currentSource.resolved_plugin_id ?? this.currentTrack?.plugin_id ?? '未知';
      return this.currentSource.fallback_used ? `已智能换源 · ${pid}` : `音源 · ${pid}`;
    }
    return `音源 · ${this.currentTrack?.plugin_id ?? '未解析'}`;
  }

  private loopLabel(): string {
    if (this.loopMode === LOOP_SINGLE) {
      return '单曲循环';
    }
    if (this.loopMode === LOOP_SHUFFLE) {
      return '随机播放';
    }
    return '列表循环';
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
            this.feedbackMsg = `正在「${p.name}」中搜索匹配音源...`;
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
        MenuItem({ content: '暂无歌单（请先在「我的」创建）' })
      } else {
        ForEach(this.playlists, (pl: Playlist) => {
          MenuItem({ content: pl.name })
            .onClick(async () => {
              if (this.currentTrack !== null) {
                await WhaleCoreBridge.addTracksToPlaylist(pl.id, [this.currentTrack]);
                WhaleStore.get().refreshPlaylists();
                this.feedbackMsg = `已添加到歌单「${pl.name}」`;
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
      // 固定深邃宝石色调全屏氛围渐变，保证白色文本在任何系统主题下高对比清晰
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 170,
          colors: [
            [this.haloColor(), 0.0],
            ['#181820', 0.58],
            ['#0B0B0F', 1.0]
          ]
        })

      Column({ space: 12 }) {
        // 顶部栏：收起 / 视图切换（封面 / 歌词 / 队列） / 音质
        Row({ space: 8 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(20)
              .fontColor(['#FFFFFF'])
          }
          .width(36)
          .height(36)
          .backgroundColor('#24FFFFFF')
          .onClick(() => {
            this.showNowPlaying = false;
          })

          Column() {
            SegmentButton({
              options: this.modeSegmentOptions,
              selectedIndexes: $modeIndexes,
              enableStateAnimation: true
            })
          }
          .layoutWeight(1)

          Button(ImmersiveLight.qualityShortBadge(this.currentSource?.quality ?? this.qualityPref))
            .height(30)
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor('#28FFFFFF')
            .bindMenu(this.QualityMenu())
        }
        .width('100%')
        .padding({ top: 10 })

        if (this.showQueuePanel) {
          List({ space: 8 }) {
            ForEach(this.queue, (item: Track, index: number) => {
              ListItem() {
                Row({ space: 10 }) {
                  Text(`${index + 1}`)
                    .fontSize(12)
                    .fontColor(index === this.queueIndex ? '#3B9EFF' : '#99FFFFFF')
                    .width(24)
                  Column({ space: 2 }) {
                    Text(item.title)
                      .fontSize(14)
                      .fontWeight(index === this.queueIndex ? FontWeight.Bold : FontWeight.Medium)
                      .fontColor(index === this.queueIndex ? '#3B9EFF' : '#FFFFFF')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${item.artist} · ${item.plugin_id}`)
                      .fontSize(12)
                      .fontColor('#B3FFFFFF')
                      .maxLines(1)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .padding(12)
                .backgroundColor(index === this.queueIndex ? '#2E3B9EFF' : '#18FFFFFF')
                .borderRadius(14)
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
          Column({ space: 8 }) {
            Row() {
              Text(this.currentTrack?.title ?? '歌词')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#D9FFFFFF')
                .maxLines(1)
                .layoutWeight(1)
              Button(this.showTranslation ? '双语译文：开' : '仅原文')
                .height(26)
                .fontSize(11)
                .fontColor('#FFFFFF')
                .backgroundColor('#24FFFFFF')
                .onClick(() => {
                  this.showTranslation = !this.showTranslation;
                })
            }
            .width('100%')
            .padding({ left: 8, right: 8 })

            if (this.lyricLines.length === 0) {
              Column({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.waveform'))
                  .fontSize(38)
                  .fontColor(['#80FFFFFF'])
                Text('当前歌曲暂无同步歌词')
                  .fontSize(14)
                  .fontColor('#B3FFFFFF')
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else {
              List({ space: 14, scroller: this.lyricScroller }) {
                ForEach(this.lyricLines, (line: LyricLine, idx: number) => {
                  ListItem() {
                    Column({ space: 4 }) {
                      Text(line.text)
                        .fontSize(idx === this.activeLyricIdx ? 22 : 17)
                        .fontWeight(idx === this.activeLyricIdx ? FontWeight.Bold : FontWeight.Medium)
                        .fontColor(idx === this.activeLyricIdx ? '#FFFFFF' : '#7AFFFFFF')
                        .textAlign(TextAlign.Start)
                        .animation({ curve: ImmersiveLight.SPRING_TRANSITION })
                      if (this.showTranslation && line.translation && line.translation.length > 0) {
                        Text(line.translation)
                          .fontSize(idx === this.activeLyricIdx ? 15 : 13)
                          .fontColor(idx === this.activeLyricIdx ? '#D9FFFFFF' : '#59FFFFFF')
                          .textAlign(TextAlign.Start)
                      }
                    }
                    .width('100%')
                    .alignItems(HorizontalAlign.Start)
                    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                    .borderRadius(12)
                    .backgroundColor(idx === this.activeLyricIdx ? '#1FFFFFFF' : Color.Transparent)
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
          }
          .width('100%')
          .layoutWeight(1)
        } else {
          // Apple Music 标志性大封面卡片 + 歌曲标题/歌手/收藏 + 换源条
          Column({ space: 16 }) {
            Stack({ alignContent: Alignment.Center }) {
              if (this.currentTrack?.artwork_url && this.currentTrack.artwork_url.length > 0) {
                Image(this.currentTrack.artwork_url)
                  .width(268)
                  .height(268)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(20)
                  .clip(true)
                  .shadow({ radius: 36, color: '#66000000', offsetY: 16 })
              } else {
                Column() {
                  SymbolGlyph($r('sys.symbol.music_fill'))
                    .fontSize(80)
                    .fontColor(['#D9FFFFFF'])
                }
                .width(268)
                .height(268)
                .justifyContent(FlexAlign.Center)
                .backgroundColor('#22FFFFFF')
                .borderRadius(20)
                .clip(true)
                .shadow({ radius: 30, color: '#44000000', offsetY: 12 })
              }
            }
            .scale({ x: this.isPlaying ? 1.0 : 0.91, y: this.isPlaying ? 1.0 : 0.91 })
            .animation({ curve: ImmersiveLight.SPRING_TRANSITION })
            .onClick(() => {
              this.modeIndexes = [1];
            })

            Row({ space: 12 }) {
              Column({ space: 4 }) {
                Text(this.currentTrack?.title ?? '暂无播放曲目')
                  .fontSize(21)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(
                  this.currentTrack?.album
                    ? `${this.currentTrack.artist} — ${this.currentTrack.album}`
                    : (this.currentTrack?.artist ?? '从首页或搜索选择一首歌曲')
                )
                  .fontSize(15)
                  .fontColor('#B8FFFFFF')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph(this.isFavorite() ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
                  .fontSize(21)
                  .fontColor([this.isFavorite() ? '#F43F5E' : '#FFFFFF'])
              }
              .width(38)
              .height(38)
              .backgroundColor('#20FFFFFF')
              .onClick(() => {
                if (this.currentTrack !== null) {
                  WhaleStore.get().toggleFavorite(this.currentTrack);
                }
              })
            }
            .width('100%')

            // 音源与手动换源胶囊条
            Row({ space: 8 }) {
              Text(this.sourceLabel())
                .fontSize(11)
                .fontColor(this.currentSource?.fallback_used ? '#FDE68A' : '#E5FFFFFF')
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .backgroundColor(this.currentSource?.fallback_used ? '#3DF59E0B' : '#20FFFFFF')
                .borderRadius(12)

              if (this.enabledPlugins().length > 0) {
                Button('手动换源')
                  .height(26)
                  .fontSize(11)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#30FFFFFF')
                  .bindMenu(this.PluginSwitchMenu())
              }
            }
            .width('100%')
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        }

        if (this.playbackError.length > 0 || this.feedbackMsg.length > 0) {
          Text(this.playbackError.length > 0 ? this.playbackError : this.feedbackMsg)
            .fontSize(12)
            .fontColor(this.playbackError.length > 0 ? '#FCA5A5' : '#6EE7B7')
            .maxLines(2)
            .textAlign(TextAlign.Center)
        }

        // 进度条与时间
        Column({ space: 4 }) {
          Slider({
            value: this.isSeeking ? this.seekDraftMs : this.positionMs,
            min: 0,
            max: this.durationMs > 0 ? this.durationMs : 1000,
            style: SliderStyle.OutSet
          })
            .selectedColor('#FFFFFF')
            .trackColor('#3DFFFFFF')
            .blockColor('#FFFFFF')
            .onChange((value: number, mode: SliderChangeMode) => {
              if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                this.isSeeking = true;
                this.seekDraftMs = value;
              } else if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.isSeeking = false;
                WhaleStore.get().seekTo(Math.round(value));
              }
            })

          Row() {
            Text(ImmersiveLight.formatDurationMs(this.isSeeking ? this.seekDraftMs : this.positionMs))
              .fontSize(11)
              .fontColor('#B3FFFFFF')
            Blank()
            Text(ImmersiveLight.formatDurationMs(this.durationMs))
              .fontSize(11)
              .fontColor('#B3FFFFFF')
          }
          .width('100%')
        }
        .width('100%')

        // Apple Music 居中主播控按钮组
        Row({ space: 30 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.backward_end_fill'))
              .fontSize(26)
              .fontColor(['#FFFFFF'])
          }
          .width(50)
          .height(50)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            WhaleStore.get().playPrevious();
          })

          Button({ type: ButtonType.Circle }) {
            if (this.isBuffering) {
              LoadingProgress().width(30).height(30).color('#FFFFFF')
            } else {
              SymbolGlyph(this.isPlaying ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
                .fontSize(34)
                .fontColor(['#FFFFFF'])
            }
          }
          .width(72)
          .height(72)
          .backgroundColor('#28FFFFFF')
          .onClick(() => {
            WhaleStore.get().togglePlayPause();
          })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.forward_end_fill'))
              .fontSize(26)
              .fontColor(['#FFFFFF'])
          }
          .width(50)
          .height(50)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            WhaleStore.get().playNext();
          })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)

        // 底部功能条：循环模式 / 歌词切换 / 加入歌单 / 下载
        Row() {
          Button({ type: ButtonType.Normal }) {
            Row({ space: 4 }) {
              SymbolGlyph(this.loopIcon())
                .fontSize(16)
                .fontColor(['#D9FFFFFF'])
              Text(this.loopLabel())
                .fontSize(11)
                .fontColor('#D9FFFFFF')
            }
          }
          .height(34)
          .padding({ left: 10, right: 10 })
          .backgroundColor('#1CFFFFFF')
          .borderRadius(17)
          .onClick(() => {
            WhaleStore.get().cycleLoopMode();
          })

          Blank()

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.waveform'))
              .fontSize(18)
              .fontColor([this.showLyricsTab ? '#3B9EFF' : '#D9FFFFFF'])
          }
          .width(38)
          .height(38)
          .backgroundColor(this.showLyricsTab ? '#28FFFFFF' : Color.Transparent)
          .onClick(() => {
            this.modeIndexes = this.showLyricsTab ? [0] : [1];
          })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.music_note_list'))
              .fontSize(18)
              .fontColor(['#D9FFFFFF'])
          }
          .width(38)
          .height(38)
          .backgroundColor(Color.Transparent)
          .bindMenu(this.PlaylistAddMenu())

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.circle_and_arrow_down'))
              .fontSize(18)
              .fontColor(['#D9FFFFFF'])
          }
          .width(38)
          .height(38)
          .backgroundColor(Color.Transparent)
          .onClick(async () => {
            if (this.currentTrack !== null) {
              try {
                await WhaleCoreBridge.enqueueDownload([this.currentTrack], this.qualityPref);
                WhaleStore.get().refreshDownloads();
                this.feedbackMsg = `已加入下载队列：${this.currentTrack.title}`;
              } catch (err) {
                this.feedbackMsg = err instanceof Error ? err.message : String(err);
              }
            }
          })
        }
        .width('100%')
        .padding({ bottom: 16 })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 22, right: 22, top: 8, bottom: 10 })
    }
    .width('100%')
    .height('100%')
  }
}
