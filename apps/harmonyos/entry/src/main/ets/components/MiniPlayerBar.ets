import { curves } from '@kit.ArkUI';
import { Track } from '../bridge/WhaleCoreBridge';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { WhaleTheme } from '../theme/WhaleTheme';
import { WhaleStore } from '../state/WhaleStore';

/**
 * 独立进度环子组件：独占 `wm_positionMs` 与 `wm_durationMs` 订阅，
 * 避免每 100~500ms 播放进度推进触发整条 `MiniPlayerBar` 重新计算与材质对象分配。
 */
@Component
struct MiniCoverProgressRing {
  @Prop ringSize: number = 36;
  @Prop isPlaying: boolean = false;
  @Prop hasTrack: boolean = false;
  @StorageProp('wm_positionMs') positionMs: number = 0;
  @StorageProp('wm_durationMs') durationMs: number = 0;

  private progressPercent(): number {
    if (this.durationMs <= 0) {
      return 0;
    }
    return Math.min(100, Math.max(0, (this.positionMs / this.durationMs) * 100));
  }

  build() {
    if (this.hasTrack) {
      Progress({ value: this.progressPercent(), total: 100, type: ProgressType.Ring })
        .width(this.ringSize)
        .height(this.ringSize)
        .style({ strokeWidth: 2 })
        .color(WhaleTheme.ACCENT_PRIMARY)
        .backgroundColor(WhaleTheme.DIVIDER)
        .opacity(this.isPlaying ? 1 : 0.55)
        .accessibilityLevel('no')
    }
  }
}

/**
 * 方案 A 一体式居中沉浸光感 Dock 暨播控胶囊：
 * - 外层唯一胶囊：仅直接挂载系统原生 `ImmersiveMaterial`（不传实色 `materialColor`、不叠人工底色/边框/阴影），
 *   完整保留鸿蒙 7 原生光学折射、边缘流光与指尖光感形变；
 * - 内部彻底扁平：无竖向分隔线、无页签底块、无播控嵌套盒子，所有元素在同一层排布：
 *   - 一级页（`showNavTabs = true`）：左「首页」· 中「封面环 + 歌名/歌手 + 单键播放/暂停」· 右「我的」；
 *   - 二级页（`showNavTabs = false`）：页签平滑隐去，居中收窄并切换为 **3 键播控（上一首 / 播放暂停 / 下一首）**；
 * - 实时上报胶囊与封面全局坐标，供 `NowPlayingSheet` 以播控台为起点与终点执行点对点一镜到底展开/收起。
 */
@Component
export struct MiniPlayerBar {
  @Prop showNavTabs: boolean = true;
  @Prop activeTabIndex: number = 0;
  /** 预览模式：在外观设置中直接渲染真实播控栏，禁止触发全局切页/切歌/坐标覆写 */
  @Prop previewMode: boolean = false;
  onSelectTab?: (index: number) => void;

  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @StorageProp('wm_queue') queue: Track[] = [];
  @StorageProp('wm_queueIndex') queueIndex: number = -1;
  @StorageProp('wm_isPlaying') isPlaying: boolean = false;
  @StorageProp('wm_isBuffering') isBuffering: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wm_materialRev') materialRev: number = 0;
  @StorageLink('wm_showNowPlaying') showNowPlaying: boolean = false;

  @State private swipeOffsetX: number = 0;
  @State private swipeViewportW: number = 186;
  @State private homeBounceTick: number = 0;
  @State private mineBounceTick: number = 0;

  /** 封面直径 30vp；环形进度 36vp，配合缩窄至 80% 的一体式悬浮胶囊 */
  private readonly COVER_SIZE: number = 30;
  private readonly RING_SIZE: number = 36;
  /** 播控滑槽左侧安全缩进，保证常驻左边缘模糊羽化绝不遮挡静止态封面图标 */
  private readonly SLOT_SAFE_INSET_LEFT: number = 10;
  private readonly SLOT_SAFE_INSET_RIGHT: number = 12;

  private normalizedArtworkUrl(track?: Track | null): string {
    const target = track !== undefined ? track : this.currentTrack;
    const raw = (target?.artwork_url ?? '').trim();
    if (raw.length === 0) {
      return '';
    }
    if (raw.startsWith('//')) {
      return `https:${raw}`;
    }
    if (raw.startsWith('http://')) {
      return `https://${raw.substring(7)}`;
    }
    return raw;
  }

  private adjacentTrack(delta: -1 | 1): Track | null {
    if (this.queue.length <= 1) {
      return null;
    }
    const baseIdx = this.queueIndex >= 0 && this.queueIndex < this.queue.length ? this.queueIndex : 0;
    const targetIdx = (baseIdx + delta + this.queue.length) % this.queue.length;
    return this.queue[targetIdx] ?? null;
  }

  private triggerTabSelect(idx: number): void {
    if (idx === 0) {
      this.homeBounceTick += 1;
    } else {
      this.mineBounceTick += 1;
    }
    if (!this.previewMode && this.onSelectTab !== undefined) {
      this.onSelectTab(idx);
    }
  }

  /**
   * 跑马灯式连续切歌结束处理：
   * - 加长切歌触发距离（>= max(54vp, 视口宽度 42%)，或快速轻甩速度 > 520vp/s 且位移超过 20vp）；
   * - 达到阈值时继续把当前曲目滑出视口、下一首/上一首曲目完整滑入中心，完成后再静默重置偏移，杜绝回弹闪跳。
   */
  private handleSwipeEnd(offsetX: number, velocityX: number): void {
    if (this.previewMode) {
      this.getUIContext().animateTo({
        curve: WhaleTheme.SPRING_GESTURE
      }, () => {
        this.swipeOffsetX = 0;
      });
      return;
    }
    const w = Math.max(120, this.swipeViewportW);
    const triggerDist = Math.max(54, w * 0.42);
    const hasNext = this.adjacentTrack(1) !== null;
    const hasPrev = this.adjacentTrack(-1) !== null;

    if ((offsetX <= -triggerDist || (offsetX < -20 && velocityX < -520)) && hasNext) {
      this.getUIContext().animateTo({
        curve: curves.springMotion(0.28, 1.0),
        onFinish: () => {
          WhaleStore.get().playNext();
          this.swipeOffsetX = 0;
        }
      }, () => {
        this.swipeOffsetX = -w;
      });
      return;
    }

    if ((offsetX >= triggerDist || (offsetX > 20 && velocityX > 520)) && hasPrev) {
      this.getUIContext().animateTo({
        curve: curves.springMotion(0.28, 1.0),
        onFinish: () => {
          WhaleStore.get().playPrevious();
          this.swipeOffsetX = 0;
        }
      }, () => {
        this.swipeOffsetX = w;
      });
      return;
    }

    this.getUIContext().animateTo({
      curve: WhaleTheme.SPRING_GESTURE
    }, () => {
      this.swipeOffsetX = 0;
    });
  }

  private updateDockBounds(area: Area): void {
    if (this.previewMode) {
      return;
    }
    const w = typeof area.width === 'number' ? area.width : 0;
    const h = typeof area.height === 'number' ? area.height : 0;
    const gx = typeof area.globalPosition.x === 'number' ? area.globalPosition.x : -1;
    const gy = typeof area.globalPosition.y === 'number' ? area.globalPosition.y : -1;
    if (w > 0 && h > 0 && gx >= 0 && gy >= 0) {
      AppStorage.setOrCreate<number>('wm_dockX', gx);
      AppStorage.setOrCreate<number>('wm_dockY', gy);
      AppStorage.setOrCreate<number>('wm_dockW', w);
      AppStorage.setOrCreate<number>('wm_dockH', h);

      // 同步计算 Dock 中间播控区域的精确坐标，作为全屏播放页漏斗展开/收起的起点与终点
      const insetH = this.showNavTabs ? 46 : 6;
      const playW = Math.max(100, w - insetH * 2);
      const playX = gx + (w - playW) / 2;
      const playY = gy + 4;
      const playH = Math.max(40, h - 8);
      AppStorage.setOrCreate<number>('wm_dockPlayX', playX);
      AppStorage.setOrCreate<number>('wm_dockPlayY', playY);
      AppStorage.setOrCreate<number>('wm_dockPlayW', playW);
      AppStorage.setOrCreate<number>('wm_dockPlayH', playH);
    }
  }

  private updateCoverBounds(area: Area): void {
    if (this.previewMode) {
      return;
    }
    const w = typeof area.width === 'number' ? area.width : 0;
    const gx = typeof area.globalPosition.x === 'number' ? area.globalPosition.x : -1;
    const gy = typeof area.globalPosition.y === 'number' ? area.globalPosition.y : -1;
    if (w > 0 && gx >= 0 && gy >= 0) {
      AppStorage.setOrCreate<number>('wm_dockCoverX', gx + (w - this.COVER_SIZE) / 2);
      AppStorage.setOrCreate<number>('wm_dockCoverY', gy + (w - this.COVER_SIZE) / 2);
      AppStorage.setOrCreate<number>('wm_dockCoverSize', this.COVER_SIZE);
    }
  }

  @Builder
  CoverDisc() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.normalizedArtworkUrl().length > 0) {
        Image(this.normalizedArtworkUrl())
          .width(this.COVER_SIZE)
          .height(this.COVER_SIZE)
          .objectFit(ImageFit.Cover)
          .borderRadius(this.COVER_SIZE / 2)
          .clip(true)
      } else {
        Column() {
          SymbolGlyph($r('sys.symbol.music_fill'))
            .fontSize(15)
            .fontColor([WhaleTheme.ACCENT_PRIMARY])
        }
        .width(this.COVER_SIZE)
        .height(this.COVER_SIZE)
        .borderRadius(this.COVER_SIZE / 2)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(WhaleTheme.ACCENT_SOFT)
        .clip(true)
      }

      if (this.isBuffering) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(this.normalizedArtworkUrl().length > 0 ? '#FFFFFF' : WhaleTheme.ACCENT_PRIMARY)
      }

      MiniCoverProgressRing({
        ringSize: this.RING_SIZE,
        isPlaying: this.isPlaying,
        hasTrack: this.currentTrack !== null
      })
    }
    .width(this.RING_SIZE)
    .height(this.RING_SIZE)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      this.updateCoverBounds(newVal);
    })
    .onClick(() => {
      if (!this.previewMode) {
        this.showNowPlaying = true;
      }
    })
  }

  @Builder
  AdjacentTrackPreviewSlot(track: Track) {
    Row({ space: 7 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.normalizedArtworkUrl(track).length > 0) {
          Image(this.normalizedArtworkUrl(track))
            .width(this.COVER_SIZE)
            .height(this.COVER_SIZE)
            .objectFit(ImageFit.Cover)
            .borderRadius(this.COVER_SIZE / 2)
            .clip(true)
        } else {
          Column() {
            SymbolGlyph($r('sys.symbol.music_fill'))
              .fontSize(15)
              .fontColor([WhaleTheme.ACCENT_PRIMARY])
          }
          .width(this.COVER_SIZE)
          .height(this.COVER_SIZE)
          .borderRadius(this.COVER_SIZE / 2)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(WhaleTheme.ACCENT_SOFT)
          .clip(true)
        }
      }
      .width(this.RING_SIZE)
      .height(this.RING_SIZE)

      Column({ space: 1 }) {
        Text(track.title)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(WhaleTheme.TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(track.artist)
          .fontSize(11)
          .fontColor(WhaleTheme.TEXT_SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .height(WhaleTheme.TOUCH_RECOMMENDED)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 1, right: 1 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: this.SLOT_SAFE_INSET_LEFT, right: this.SLOT_SAFE_INSET_RIGHT })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  DockTabItem(
    index: number,
    label: string,
    normalIcon: Resource,
    selectedIcon: Resource,
    bounceTick: number
  ) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: 1 }) {
        SymbolGlyph(this.activeTabIndex === index ? selectedIcon : normalIcon)
          .fontSize(22)
          .fontColor([this.activeTabIndex === index ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_SECONDARY])
          .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.DOWN), bounceTick)

        Text(label)
          .fontSize(11)
          .fontWeight(this.activeTabIndex === index ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.activeTabIndex === index ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_SECONDARY)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    }
    .width(42)
    .height(46)
    .padding(0)
    .backgroundColor(Color.Transparent)
    .borderRadius(21)
    .accessibilityText(label)
    .accessibilityChecked(this.activeTabIndex === index)
    .accessibilityStateDescription(this.activeTabIndex === index ? '已选中' : '未选中')
    .onClick(() => {
      this.triggerTabSelect(index);
    })
  }

  build() {
    // 直接使用鸿蒙原生 .borderRadius(28) + .backgroundEffect + .shadow，保证标准半圆胶囊与阴影轮廓完全重合、无四角重影
    Row({ space: 2 }) {
      if (this.showNavTabs) {
        this.DockTabItem(
          0,
          '首页',
          $r('sys.symbol.house'),
          $r('sys.symbol.house_fill'),
          this.homeBounceTick
        )
      }

      // 跑马灯式三槽滑动播控视口：常驻离屏 DST_IN 左右双侧模糊羽化边缘过渡；
      // 槽内左侧预留 10vp 安全缩进确保封面图标完整清晰不被左羽化遮盖，滑动时内容从两侧羽化区平滑进出。
      Stack({ alignContent: Alignment.Center }) {
        if (this.adjacentTrack(-1) !== null && this.swipeOffsetX > 0.5) {
          Column() {
            this.AdjacentTrackPreviewSlot(this.adjacentTrack(-1)!)
          }
          .width('100%')
          .height('100%')
          .translate({ x: -this.swipeViewportW + this.swipeOffsetX })
        }

        Row({ space: 7 }) {
          this.CoverDisc()

          Column({ space: 1 }) {
            Text(this.currentTrack?.title ?? '暂无播放')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(WhaleTheme.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.currentTrack !== null) {
              Text(this.currentTrack.artist)
                .fontSize(11)
                .fontColor(WhaleTheme.TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .layoutWeight(1)
          .height(WhaleTheme.TOUCH_RECOMMENDED)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 1, right: 1 })
        }
        .width('100%')
        .height('100%')
        .padding({ left: this.SLOT_SAFE_INSET_LEFT, right: this.SLOT_SAFE_INSET_RIGHT })
        .alignItems(VerticalAlign.Center)
        .translate({ x: this.swipeOffsetX })

        if (this.adjacentTrack(1) !== null && this.swipeOffsetX < -0.5) {
          Column() {
            this.AdjacentTrackPreviewSlot(this.adjacentTrack(1)!)
          }
          .width('100%')
          .height('100%')
          .translate({ x: this.swipeViewportW + this.swipeOffsetX })
        }

        // 常驻左右两侧模糊羽化渐变遮罩：左缘 0~4.5%，右缘 90~100% 柔化文本与滑切边界
        Row()
          .width('100%')
          .height('100%')
          .linearGradient({
            direction: GradientDirection.Right,
            colors: [
              ['#00FFFFFF', 0.0],
              ['#FFFFFFFF', 0.045],
              ['#FFFFFFFF', 0.90],
              ['#00FFFFFF', 1.0]
            ]
          })
          .blendMode(BlendMode.DST_IN, BlendApplyType.FAST)
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
      }
      .layoutWeight(1)
      .height(WhaleTheme.TOUCH_RECOMMENDED)
      .clip(true)
      .blendMode(BlendMode.SRC_OVER, BlendApplyType.OFFSCREEN)
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const vw = typeof newVal.width === 'number' ? newVal.width : 0;
        if (vw > 0 && Math.abs(vw - this.swipeViewportW) > 0.5) {
          this.swipeViewportW = vw;
        }
      })
      .accessibilityGroup(true)
      .accessibilityRole(AccessibilityRoleType.BUTTON)
      .accessibilityText(
        this.currentTrack !== null
          ? `${this.currentTrack.title}，${this.currentTrack.artist}`
          : '暂无播放'
      )
      .accessibilityDescription('打开全屏播放页，左右滑动切换曲目')
      .onClick(() => {
        if (!this.previewMode) {
          this.showNowPlaying = true;
        }
      })
      .gesture(
        PanGesture({ direction: PanDirection.Horizontal, distance: 10 })
          .onActionUpdate((event: GestureEvent) => {
            const w = Math.max(100, this.swipeViewportW);
            const hasPrev = this.adjacentTrack(-1) !== null;
            const hasNext = this.adjacentTrack(1) !== null;
            let raw = event.offsetX;
            if ((raw > 0 && !hasPrev) || (raw < 0 && !hasNext)) {
              // 无相邻曲目时提供温和阻尼回弹
              raw = raw * 0.25;
            }
            this.swipeOffsetX = Math.max(-w, Math.min(w, raw));
          })
          .onActionEnd((event: GestureEvent) => {
            this.handleSwipeEnd(event.offsetX, event.velocityX);
          })
          .onActionCancel(() => {
            this.getUIContext().animateTo({
              curve: WhaleTheme.SPRING_GESTURE
            }, () => {
              this.swipeOffsetX = 0;
            });
          })
      )

      // 播控按键直接放置在外层胶囊中：一级页极简单键，进入二级页自动展开为 3 键（上一首 / 播放暂停 / 下一首）
      Row({ space: 0 }) {
        if (!this.showNavTabs) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.backward_end_fill'))
              .fontSize(15)
              .fontColor([WhaleTheme.TEXT_PRIMARY])
          }
          .width(30)
          .height(30)
          .responseRegion({ x: -5, y: -5, width: 40, height: 40 })
          .backgroundColor(Color.Transparent)
          .accessibilityText('上一首')
          .onClick(() => {
            if (!this.previewMode) {
              WhaleStore.get().playPrevious();
            }
          })
        }

        Button({ type: ButtonType.Circle }) {
          if (this.isBuffering) {
            LoadingProgress()
              .width(17)
              .height(17)
              .color(WhaleTheme.ACCENT_PRIMARY)
          } else {
            SymbolGlyph(this.isPlaying ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
              .fontSize(18)
              .fontColor([WhaleTheme.TEXT_PRIMARY])
          }
        }
        .width(34)
        .height(34)
        .responseRegion({ x: -3, y: -3, width: 40, height: 40 })
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.isPlaying ? '暂停' : '播放')
        .onClick(() => {
          if (!this.previewMode) {
            WhaleStore.get().togglePlayPause();
          }
        })

        if (!this.showNavTabs) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.forward_end_fill'))
              .fontSize(15)
              .fontColor([WhaleTheme.TEXT_PRIMARY])
          }
          .width(30)
          .height(30)
          .responseRegion({ x: -5, y: -5, width: 40, height: 40 })
          .backgroundColor(Color.Transparent)
          .accessibilityText('下一首')
          .onClick(() => {
            if (!this.previewMode) {
              WhaleStore.get().playNext();
            }
          })
        }
      }
      .alignItems(VerticalAlign.Center)

      if (this.showNavTabs) {
        this.DockTabItem(
          1,
          '我的',
          $r('sys.symbol.person'),
          $r('sys.symbol.person_fill'),
          this.mineBounceTick
        )
      }
    }
    // 手机端保持 322 / 269vp 紧凑居中胶囊，平板/2in1 宽屏放宽上限
    .width(this.showNavTabs ? '86%' : '71%')
    .constraintSize({
      maxWidth: this.breakpoint === 'sm'
        ? (this.showNavTabs ? 322 : 269)
        : (this.showNavTabs ? 380 : 320)
    })
    .height(WhaleTheme.TABBAR_HEIGHT)
    .padding({ left: 8, right: 8 })
    .borderRadius(28)
    .backgroundColor(Color.Transparent)
    // 使用按组件配置的 GPU 光学模糊 + 描边 + 阴影（自定义悬浮胶囊在 API 26 不支持 .systemMaterial）
    .backgroundEffect(
      this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('dock', this.isDarkMode) : undefined
    )
    .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('dock', this.isDarkMode) : undefined)
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('dock', this.isDarkMode) : undefined)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      this.updateDockBounds(newVal);
    })
    .animation({ curve: WhaleTheme.SPRING_TRANSITION })
  }
}
