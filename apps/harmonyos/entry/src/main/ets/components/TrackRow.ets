import { curves } from '@kit.ArkUI';
import { AudioQuality, Playlist, Track, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { SmoothCorner } from '../theme/SmoothCorner';
import { WhaleStore } from '../state/WhaleStore';
import { PlatformLogo } from './PlatformLogo';
import { G2Artwork } from './G2Container';

/**
 * HarmonyOS 7 内容型歌曲列表项：
 * - 行高 >= 64vp，左侧 48x48 G2 平滑圆角封面（8vp），主副标题 14vp/12vp 与 2vp 纵向间距；
 * - 右侧触控热区 >= 40vp，操作菜单接入 `THICK` 沉浸光感材质。
 */
@Component
export struct TrackRow {
  @Prop track: Track = {
    uid: '',
    plugin_id: '',
    raw_id: '',
    title: '',
    artist: '',
    extra_json: '{}'
  };
  @Prop isActive: boolean = false;
  @Prop selectionMode: boolean = false;
  @Prop isSelected: boolean = false;
  @Prop showDivider: boolean = true;
  @Prop isFavorite: boolean = false;
  /** 深色背板模式：在播放队列等常驻深色浮层中固定高对比度浅色文字与柔和分隔线 */
  @Prop darkSurface: boolean = false;
  onPlay?: () => void;
  onToggleSelect?: () => void;
  onLongPress?: () => void;
  onRemoveFromPlaylist?: () => void;
  onNotify?: (msg: string) => void;
  @State private rowW: number = 0;
  @State private rowH: number = 0;

  private isFav(): boolean {
    return this.isFavorite;
  }

  /** 按需读取歌单列表，避免每行订阅全局 `@StorageProp('wm_playlists')`。 */
  private customPlaylists(): Playlist[] {
    const all = AppStorage.get<Playlist[]>('wm_playlists') ?? [];
    return all.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
  }

  private emitNotice(msg: string, isError: boolean = false): void {
    if (isError) {
      WhaleStore.get().showError(msg);
    } else {
      WhaleStore.get().showSuccess(msg);
    }
    if (this.onNotify !== undefined) {
      this.onNotify(msg);
    }
  }

  private async downloadWithQuality(quality: AudioQuality, label: string): Promise<void> {
    try {
      await WhaleCoreBridge.enqueueDownload([this.track], quality);
      WhaleStore.get().refreshDownloads();
      this.emitNotice(`已加入下载队列（${label}）：${this.track.title}`);
    } catch (err) {
      this.emitNotice(err instanceof Error ? err.message : String(err), true);
    }
  }

  @Builder
  DownloadQualitySubMenu() {
    Menu() {
      MenuItem({ content: '无损' })
        .onClick(() => {
          this.downloadWithQuality('super', '无损');
        })
      MenuItem({ content: '极高' })
        .onClick(() => {
          this.downloadWithQuality('high', '极高');
        })
      MenuItem({ content: '高品质' })
        .onClick(() => {
          this.downloadWithQuality('standard', '高品质');
        })
      MenuItem({ content: '标准' })
        .onClick(() => {
          this.downloadWithQuality('low', '标准');
        })
    }
  }

  @Builder
  TrackContextMenu() {
    Menu() {
      MenuItem({ content: '立即播放' })
        .onClick(() => {
          if (this.onPlay !== undefined) {
            this.onPlay();
          } else {
            WhaleStore.get().playTrack(this.track);
          }
        })
      MenuItem({ content: '添加到播放列表' })
        .onClick(() => {
          const added = WhaleStore.get().addTracksToQueue([this.track]);
          this.emitNotice(added > 0 ? `已添加到播放列表：${this.track.title}` : '该歌曲已在播放列表中');
        })
      MenuItem({ content: this.isFav() ? '取消收藏' : '添加到「收藏」' })
        .onClick(async () => {
          const added = await WhaleStore.get().toggleFavorite(this.track);
          this.emitNotice(added ? '已添加到「收藏」' : '已从「收藏」移除');
        })
      MenuItem({ content: '下载歌曲', builder: (): void => this.DownloadQualitySubMenu() })
      if (this.customPlaylists().length > 0) {
        MenuItem({ content: '添加到歌单', builder: (): void => this.PlaylistSubMenu() })
      }
      if (this.onRemoveFromPlaylist !== undefined) {
        MenuItem({ content: '从歌单中移除' })
          .onClick(() => {
            if (this.onRemoveFromPlaylist !== undefined) {
              this.onRemoveFromPlaylist();
            }
          })
      }
    }
  }

  @Builder
  PlaylistSubMenu() {
    Menu() {
      ForEach(this.customPlaylists(), (pl: Playlist) => {
        MenuItem({ content: pl.name })
          .onClick(async () => {
            try {
              await WhaleCoreBridge.addTracksToPlaylist(pl.id, [this.track]);
              WhaleStore.get().refreshPlaylists();
              this.emitNotice(`已添加到歌单「${pl.name}」`);
            } catch (err) {
              this.emitNotice(err instanceof Error ? err.message : String(err), true);
            }
          })
      }, (pl: Playlist) => pl.id)
    }
  }

  private isPlayingState(): boolean {
    return !this.selectionMode && this.isActive;
  }

  private isSelectedState(): boolean {
    return this.selectionMode && this.isSelected;
  }

  private accentColor(): ResourceColor {
    return this.darkSurface ? '#3B9EFF' : WhaleTheme.ACCENT_PRIMARY;
  }

  private activeBgColor(): ResourceColor {
    return this.darkSurface ? '#293B9EFF' : WhaleTheme.ACCENT_SOFT;
  }

  private primaryTextColor(): ResourceColor {
    return this.darkSurface ? '#FFFFFF' : WhaleTheme.TEXT_PRIMARY;
  }

  private secondaryTextColor(): ResourceColor {
    return this.darkSurface ? '#B3FFFFFF' : WhaleTheme.TEXT_SECONDARY;
  }

  private mutedTextColor(): ResourceColor {
    return this.darkSurface ? '#80FFFFFF' : WhaleTheme.TEXT_MUTED;
  }

  private dividerColor(): ResourceColor {
    return this.darkSurface ? '#1AFFFFFF' : WhaleTheme.DIVIDER;
  }

  private rowAccessibilityLabel(): string {
    const base = `${this.track.title}，${this.track.artist}`;
    if (this.selectionMode) {
      return `${base}，${this.isSelected ? '已选中' : '未选中'}`;
    }
    return this.isPlayingState() ? `${base}，正在播放` : base;
  }

  build() {
    Column() {
      // 外层使用 Row 替代 Button 以避免嵌套 Button 导致的无障碍焦点冲突
      Row() {
        // 使用 Stack + 水平 translate 实现进入多选时全列歌曲集体平滑向右平移，零文本重排抖动
        Stack({ alignContent: Alignment.Start }) {
          // 正在播放态左侧品牌色竖条指示器（与多选态清晰区分，仅非多选且当前在播时显示）
          Column()
            .width(3)
            .height(22)
            .borderRadius(1.5)
            .backgroundColor(this.accentColor())
            .opacity(this.isPlayingState() ? 1 : 0)
            .scale({ y: this.isPlayingState() ? 1 : 0.4 })
            .animation({ curve: curves.springMotion(0.32, 0.92) })
            .hitTestBehavior(HitTestMode.None)

          // 左侧多选圆形勾选徽章：未选为柔和细圆环，选中为主题色实心圆 + 白色对勾微弹反馈
          Row() {
            if (this.isSelected) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor([WhaleTheme.BUTTON_PRIMARY_FG])
            }
          }
          .width(22)
          .height(22)
          .borderRadius(11)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.isSelected ? WhaleTheme.ACCENT_PRIMARY : Color.Transparent)
          .border(
            this.isSelected
              ? { width: 0, color: Color.Transparent }
              : { width: 1.6, color: WhaleTheme.TEXT_MUTED }
          )
          .opacity(this.selectionMode ? (this.isSelected ? 1 : 0.78) : 0)
          .scale({
            x: this.selectionMode ? (this.isSelected ? 1.0 : 0.92) : 0.5,
            y: this.selectionMode ? (this.isSelected ? 1.0 : 0.92) : 0.5
          })
          .translate({ x: this.selectionMode ? 2 : -14 })
          .animation({ curve: curves.springMotion(0.30, 0.90) })
          .hitTestBehavior(HitTestMode.None)

          // 主曲目信息行：播放态预留 8vp 竖条呼吸间隙；进入多选时整体向右平移 32vp，退出时平滑归位
          Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
            G2Artwork({
              imageUrl: this.track.artwork_url ?? '',
              fixedSize: WhaleTheme.THUMB_SM,
              radius: WhaleTheme.RADIUS_ARTWORK,
              iconSize: 20,
              placeholderBg: this.darkSurface ? '#20FFFFFF' : WhaleTheme.ACCENT_SOFT,
              placeholderTint: this.darkSurface ? '#B3FFFFFF' : WhaleTheme.ACCENT_PRIMARY
            })
            .flexShrink(0)

            Column({ space: WhaleTheme.GAP_TEXT_V }) {
              Text(this.track.title)
                .fontSize(WhaleTheme.BODY_M)
                .fontWeight(
                  (this.isSelectedState() || this.isPlayingState())
                    ? FontWeight.Bold
                    : FontWeight.Medium
                )
                .fontColor(
                  (this.isSelectedState() || this.isPlayingState())
                    ? this.accentColor()
                    : this.primaryTextColor()
                )
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')

              Row({ space: 6 }) {
                PlatformLogo({ platformId: this.track.plugin_id, logoSize: 14 })
                Text(this.track.album
                  ? `${this.track.artist} · ${this.track.album}`
                  : this.track.artist)
                  .fontSize(WhaleTheme.BODY_S)
                  .fontColor(
                    this.isSelectedState()
                      ? this.primaryTextColor()
                      : this.secondaryTextColor()
                  )
                  .opacity(this.isSelectedState() ? 0.78 : 1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
              .width('100%')
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Text(WhaleTheme.formatDurationSec(this.track.duration_sec))
              .fontSize(WhaleTheme.CAPTION_L)
              .fontColor(
                (this.isSelectedState() || this.isPlayingState())
                  ? this.accentColor()
                  : this.mutedTextColor()
              )
              .margin({ right: 2 })
              // 多选态淡出右侧操作按钮后，时长向右柔和补位但保留充足右内边距，避免被圆角边界裁切
              .translate({ x: this.selectionMode ? 48 : 0 })
              .animation({ curve: curves.springMotion(0.34, 0.96) })

            Row({ space: 2 }) {
              Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                SymbolGlyph(this.isFav() ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
                  .fontSize(17)
                  .fontColor([this.isFav() ? WhaleTheme.ACCENT_ROSE : this.secondaryTextColor()])
              }
              .width(WhaleTheme.TOUCH_MIN)
              .height(WhaleTheme.TOUCH_MIN)
              .accessibilityText(this.isFav() ? '取消收藏' : '收藏')
              .onClick(() => {
                WhaleStore.get().toggleFavorite(this.track);
              })

              Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                SymbolGlyph($r('sys.symbol.ellipsis_circle'))
                  .fontSize(18)
                  .fontColor([this.secondaryTextColor()])
              }
              .width(WhaleTheme.TOUCH_MIN)
              .height(WhaleTheme.TOUCH_MIN)
              .accessibilityText('更多操作')
              .bindMenu(this.TrackContextMenu(), {
                placement: Placement.BottomRight,
                offset: { x: -4, y: 2 },
                systemMaterial: WhaleTheme.createThickMaterial()
              })
            }
            .opacity(this.selectionMode ? 0 : 1)
            .scale({ x: this.selectionMode ? 0.72 : 1, y: this.selectionMode ? 0.72 : 1 })
            .animation({ duration: 180, curve: Curve.EaseOut })
            .hitTestBehavior(this.selectionMode ? HitTestMode.None : HitTestMode.Default)
          }
          .width('100%')
          .constraintSize({ minHeight: WhaleTheme.LIST_ROW_MEDIA - 16 })
          .padding({ left: this.isPlayingState() ? 9 : 0 })
          .translate({ x: this.selectionMode ? 32 : 0 })
          .animation({ curve: curves.springMotion(0.34, 0.96) })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 10, right: 8, top: 8, bottom: 8 })
      .margin({ top: 1, bottom: 1 })
      .backgroundColor(
        (this.isSelectedState() || this.isPlayingState())
          ? this.activeBgColor()
          : Color.Transparent
      )
      .border(
        this.isSelectedState()
          ? { width: 0.8, color: WhaleTheme.TRACK_SELECTED_BORDER }
          : { width: 0, color: Color.Transparent }
      )
      .borderRadius(WhaleTheme.RADIUS_MD)
      .clipShape(SmoothCorner.createClipShape(this.rowW, this.rowH, WhaleTheme.RADIUS_MD))
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w = typeof newVal.width === 'number' ? newVal.width : 0;
        const h = typeof newVal.height === 'number' ? newVal.height : 0;
        if (w > 0 && h > 0 && (Math.abs(w - this.rowW) > 0.5 || Math.abs(h - this.rowH) > 0.5)) {
          this.rowW = w;
          this.rowH = h;
        }
      })
      .animation({ duration: 180, curve: Curve.EaseOut })
      .accessibilityRole(AccessibilityRoleType.BUTTON)
      .accessibilityText(this.rowAccessibilityLabel())
      .onClick(() => {
        if (this.selectionMode) {
          if (this.onToggleSelect !== undefined) {
            this.onToggleSelect();
          }
          return;
        }
        if (this.onPlay !== undefined) {
          this.onPlay();
        } else {
          WhaleStore.get().playTrack(this.track);
        }
      })
      .gesture(
        LongPressGesture({ repeat: false, duration: 400 })
          .onAction(() => {
            if (this.onLongPress !== undefined) {
              this.onLongPress();
            }
          })
      )

      if (this.showDivider) {
        Divider()
          .color(this.dividerColor())
          .strokeWidth(0.5)
          .margin({ left: this.selectionMode ? 102 : (this.isPlayingState() ? 79 : 70), right: 10 })
          .opacity((this.isSelectedState() || this.isPlayingState()) ? 0 : 1)
          .animation({ curve: curves.springMotion(0.34, 0.96) })
      }
    }
    .width('100%')
  }
}
