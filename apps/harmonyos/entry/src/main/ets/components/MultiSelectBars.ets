import { uiMaterial } from '@kit.ArkUI';
import { AudioQuality, Playlist } from '../bridge/WhaleCoreBridge';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { WhaleTheme } from '../theme/WhaleTheme';

/**
 * 多选模式顶部悬浮状态胶囊：
 * - 与底部 Dock 同源的 HarmonyOS 7 通透毛玻璃 + 高光描边，统一采用高度一半的纯半圆胶囊（48vp / r=24vp）；
 * - 左侧 `×` 退出多选，中间居中展示已选数量，右侧为「全选 / 取消全选」轻量胶囊按键。
 */
@Component
export struct MultiSelectTopPill {
  @Prop selectedCount: number = 0;
  @Prop totalCount: number = 0;
  @Prop topSafeVp: number = 36;
  @Prop breakpoint: AppBreakpoint = 'sm';
  /** 预览模式：去除贴边外边距并屏蔽退出/全选回调，仅用于外观主题内联预览 */
  @Prop previewMode: boolean = false;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wm_materialRev') materialRev: number = 0;
  // 缓存菜单材质实例，避免 build() 每次选中变更重新分配
  private thickMenuMaterial: uiMaterial.ImmersiveMaterial | undefined = WhaleTheme.createThickMaterial();
  onExit?: () => void;
  onToggleSelectAll?: () => void;

  private isAllSelected(): boolean {
    return this.totalCount > 0 && this.selectedCount >= this.totalCount;
  }

  build() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(15)
          .fontColor([WhaleTheme.TEXT_PRIMARY])
      }
      .width(34)
      .height(34)
      .responseRegion({ x: -3, y: -3, width: 40, height: 40 })
      .backgroundColor(WhaleTheme.SURFACE_INPUT)
      .accessibilityText('退出多选')
      .onClick(() => {
        if (!this.previewMode && this.onExit !== undefined) {
          this.onExit();
        }
      })

      Text(this.selectedCount > 0 ? `已选 ${this.selectedCount} 首` : '请选择歌曲')
        .fontSize(WhaleTheme.SUBTITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(WhaleTheme.TEXT_PRIMARY)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Button(this.isAllSelected() ? '取消全选' : '全选')
        .height(32)
        .responseRegion({ x: 0, y: -4, width: '100%', height: 40 })
        .padding({ left: 12, right: 12 })
        .fontSize(WhaleTheme.BODY_S)
        .fontWeight(FontWeight.Medium)
        .fontColor(WhaleTheme.ACCENT_PRIMARY)
        .backgroundColor(WhaleTheme.ACCENT_SOFT)
        .borderRadius(16)
        .onClick(() => {
          if (!this.previewMode && this.onToggleSelectAll !== undefined) {
            this.onToggleSelectAll();
          }
        })
    }
    .width('100%')
    .constraintSize({ maxWidth: 364 })
    .height(48)
    .padding({ left: 7, right: 8 })
    .borderRadius(24)
    .backgroundColor(Color.Transparent)
    .backgroundEffect(
      this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('multiSelectBar', this.isDarkMode) : undefined
    )
    .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('multiSelectBar', this.isDarkMode) : undefined)
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('multiSelectBar', this.isDarkMode) : undefined)
    .margin(
      this.previewMode
        ? 0
        : {
            top: Math.max(12, this.topSafeVp + WhaleTheme.TITLEBAR_HEIGHT + 4),
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint)
          }
    )
  }
}

/**
 * 多选模式底部居中悬浮操作栏（图标 + 简短标签单行纯半圆胶囊）：
 * - 统一主 Dock 高度 56vp / 半圆圆角 28vp（移除过小圆角 G2 裁切，保证真半圆与投影完全贴合）；
 * - 歌单/专辑/榜单详情页：收藏 · 加队列 · 加歌单 · 下载（自定义歌单额外展示「删除」）；
 * - 「收藏」页：加队列 · 加歌单 · 下载 · 取消收藏；
 * - 入退场由外层三阶段编排统一驱动。
 */
@Component
export struct MultiSelectBottomDock {
  @Prop selectedCount: number = 0;
  @Prop isFavoritesPage: boolean = false;
  @Prop isCustomPlaylist: boolean = false;
  /** 本地/下载页复用多选底栏时可关闭冗余的「下载」按钮 */
  @Prop showDownloadAction: boolean = true;
  @Prop bottomSafeVp: number = 24;
  @Prop breakpoint: AppBreakpoint = 'sm';
  @Prop customPlaylists: Playlist[] = [];
  /** 预览模式：去除贴边外边距并屏蔽批量操作回调，仅用于外观主题内联预览 */
  @Prop previewMode: boolean = false;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wm_materialRev') materialRev: number = 0;
  // 缓存菜单材质实例，避免 build() 每次选中变更重新分配
  private thickMenuMaterial: uiMaterial.ImmersiveMaterial | undefined = WhaleTheme.createThickMaterial();

  onBatchFavorite?: () => void;
  onBatchUnfavorite?: () => void;
  onBatchAddToQueue?: () => void;
  onBatchAddToPlaylist?: (pl: Playlist) => void;
  onBatchDownload?: (quality: AudioQuality, label: string) => void;
  onBatchRemoveFromPlaylist?: () => void;

  @Builder
  PlaylistPickerMenu() {
    Menu() {
      if (this.customPlaylists.length === 0) {
        MenuItem({ content: '暂无自建歌单，请先在「我的」中新建' })
          .enabled(false)
      } else {
        ForEach(this.customPlaylists, (pl: Playlist) => {
          MenuItem({ content: pl.name })
            .onClick(() => {
              if (!this.previewMode && this.onBatchAddToPlaylist !== undefined) {
                this.onBatchAddToPlaylist(pl);
              }
            })
        }, (pl: Playlist) => pl.id)
      }
    }
  }

  @Builder
  DownloadQualityMenu() {
    Menu() {
      MenuItem({ content: '无损' })
        .onClick(() => {
          if (!this.previewMode && this.onBatchDownload !== undefined) {
            this.onBatchDownload('super', '无损');
          }
        })
      MenuItem({ content: '极高' })
        .onClick(() => {
          if (!this.previewMode && this.onBatchDownload !== undefined) {
            this.onBatchDownload('high', '极高');
          }
        })
      MenuItem({ content: '高品质' })
        .onClick(() => {
          if (!this.previewMode && this.onBatchDownload !== undefined) {
            this.onBatchDownload('standard', '高品质');
          }
        })
      MenuItem({ content: '标准' })
        .onClick(() => {
          if (!this.previewMode && this.onBatchDownload !== undefined) {
            this.onBatchDownload('low', '标准');
          }
        })
    }
  }

  @Builder
  DockActionLabel(icon: Resource, label: string, tint: ResourceColor) {
    Column({ space: 2 }) {
      SymbolGlyph(icon)
        .fontSize(18)
        .fontColor([tint])
      Text(label)
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor(WhaleTheme.TEXT_PRIMARY)
        .maxLines(1)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  build() {
    Row({ space: 2 }) {
      if (!this.isFavoritesPage) {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          this.DockActionLabel(
            $r('sys.symbol.heart'),
            '收藏',
            this.selectedCount > 0 ? WhaleTheme.ACCENT_ROSE : WhaleTheme.TEXT_SECONDARY
          )
        }
        .layoutWeight(1)
        .height(46)
        .backgroundColor(Color.Transparent)
        .borderRadius(23)
        .opacity(this.selectedCount > 0 ? 1 : 0.4)
        .enabled(this.selectedCount > 0)
        .accessibilityText('批量收藏')
        .onClick(() => {
          if (!this.previewMode && this.onBatchFavorite !== undefined) {
            this.onBatchFavorite();
          }
        })
      }

      Button({ type: ButtonType.Normal, stateEffect: true }) {
        this.DockActionLabel($r('sys.symbol.list_bullet'), '加队列', WhaleTheme.TEXT_PRIMARY)
      }
      .layoutWeight(1)
      .height(46)
      .backgroundColor(Color.Transparent)
      .borderRadius(23)
      .opacity(this.selectedCount > 0 ? 1 : 0.4)
      .enabled(this.selectedCount > 0)
      .accessibilityText('添加到播放列表')
      .onClick(() => {
        if (!this.previewMode && this.onBatchAddToQueue !== undefined) {
          this.onBatchAddToQueue();
        }
      })

      Button({ type: ButtonType.Normal, stateEffect: true }) {
        this.DockActionLabel($r('sys.symbol.plus_square'), '加歌单', WhaleTheme.ACCENT_PRIMARY)
      }
      .layoutWeight(1)
      .height(46)
      .backgroundColor(Color.Transparent)
      .borderRadius(23)
      .opacity(this.selectedCount > 0 ? 1 : 0.4)
      .enabled(this.selectedCount > 0)
      .accessibilityText('添加到歌单')
      .bindMenu(this.PlaylistPickerMenu(), {
        systemMaterial: this.thickMenuMaterial
      })

      if (this.showDownloadAction) {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          this.DockActionLabel($r('sys.symbol.arrow_down_circle'), '下载', WhaleTheme.TEXT_PRIMARY)
        }
        .layoutWeight(1)
        .height(46)
        .backgroundColor(Color.Transparent)
        .borderRadius(23)
        .opacity(this.selectedCount > 0 ? 1 : 0.4)
        .enabled(this.selectedCount > 0)
        .accessibilityText('批量下载')
        .bindMenu(this.DownloadQualityMenu(), {
          systemMaterial: this.thickMenuMaterial
        })
      }

      if (this.isCustomPlaylist && !this.isFavoritesPage) {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          this.DockActionLabel($r('sys.symbol.trash'), '删除', WhaleTheme.ACCENT_ROSE)
        }
        .layoutWeight(1)
        .height(46)
        .backgroundColor(Color.Transparent)
        .borderRadius(23)
        .opacity(this.selectedCount > 0 ? 1 : 0.4)
        .enabled(this.selectedCount > 0)
        .accessibilityText('从歌单中移除')
        .onClick(() => {
          if (!this.previewMode && this.onBatchRemoveFromPlaylist !== undefined) {
            this.onBatchRemoveFromPlaylist();
          }
        })
      }

      if (this.isFavoritesPage) {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          this.DockActionLabel($r('sys.symbol.trash'), '取消收藏', WhaleTheme.ACCENT_ROSE)
        }
        .layoutWeight(1)
        .height(46)
        .backgroundColor(Color.Transparent)
        .borderRadius(23)
        .opacity(this.selectedCount > 0 ? 1 : 0.4)
        .enabled(this.selectedCount > 0)
        .accessibilityText('批量取消收藏')
        .onClick(() => {
          if (!this.previewMode && this.onBatchUnfavorite !== undefined) {
            this.onBatchUnfavorite();
          }
        })
      }
    }
    .width('100%')
    .constraintSize({ maxWidth: 364 })
    .height(WhaleTheme.TABBAR_HEIGHT)
    .padding({ left: 8, right: 8 })
    .borderRadius(28)
    .backgroundColor(Color.Transparent)
    .backgroundEffect(
      this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('multiSelectBar', this.isDarkMode) : undefined
    )
    .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('multiSelectBar', this.isDarkMode) : undefined)
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('multiSelectBar', this.isDarkMode) : undefined)
    .margin(
      this.previewMode
        ? 0
        : {
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint),
            bottom: Math.max(WhaleTheme.GAP_MD, this.bottomSafeVp)
          }
    )
  }
}
