import { SmoothCorner } from '../theme/SmoothCorner';
import { WhaleTheme } from '../theme/WhaleTheme';

/**
 * 具备 G2 连续曲率平滑圆角的卡片容器。
 *
 * 设计要点：
 * - 依赖 `onAreaChange` 捕获实际渲染宽高（单位 vp），仅在尺寸变化 > 0.5vp 时更新以防高频列表重绘；
 * - 未获得首帧测量前以 `.borderRadius(this.radius)` 兜底，测量完成后自动切换为三次贝塞尔 `PathShape` 裁切；
 * - `clickable` 为 true 时使用原生 `Button({ type: ButtonType.Normal, stateEffect: true })` 承接按压光效与无障碍聚焦。
 */
@Component
export struct G2Card {
  @Prop radius: number = WhaleTheme.RADIUS_MD;
  @Prop bgColor: ResourceColor = WhaleTheme.SURFACE_CARD;
  @Prop cardPadding: Padding | Length = WhaleTheme.GAP_LG;
  @Prop cardWidth: Length = '100%';
  @Prop clickable: boolean = false;
  @Prop showBorder: boolean = true;
  onCardClick?: () => void;
  @BuilderParam content: () => void = this.EmptyBuilder;

  @State private boxW: number = 0;
  @State private boxH: number = 0;

  @Builder
  EmptyBuilder() {
  }

  private updateBoxSize(newArea: Area): void {
    const w = typeof newArea.width === 'number' ? newArea.width : 0;
    const h = typeof newArea.height === 'number' ? newArea.height : 0;
    if (w > 0 && h > 0 && (Math.abs(w - this.boxW) > 0.5 || Math.abs(h - this.boxH) > 0.5)) {
      this.boxW = w;
      this.boxH = h;
    }
  }

  build() {
    if (this.clickable) {
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Column() {
          this.content()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width(this.cardWidth)
      .padding(this.cardPadding)
      .backgroundColor(this.bgColor)
      .borderRadius(this.radius)
      // 浅色/深色模式下均叠加 0.5vp 柔光/极细中性描边，与系统沉浸光感控件形成统一层级质感
      .border(this.showBorder ? { width: 0.5, color: WhaleTheme.CARD_BORDER } : undefined)
      .clipShape(SmoothCorner.createClipShape(this.boxW, this.boxH, this.radius))
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        this.updateBoxSize(newVal);
      })
      .onClick(() => {
        if (this.onCardClick !== undefined) {
          this.onCardClick();
        }
      })
    } else {
      Column() {
        this.content()
      }
      .width(this.cardWidth)
      .padding(this.cardPadding)
      .backgroundColor(this.bgColor)
      .borderRadius(this.radius)
      .border(this.showBorder ? { width: 0.5, color: WhaleTheme.CARD_BORDER } : undefined)
      .clipShape(SmoothCorner.createClipShape(this.boxW, this.boxH, this.radius))
      .alignItems(HorizontalAlign.Start)
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        this.updateBoxSize(newVal);
      })
    }
  }
}

/**
 * 具备 G2 连续曲率平滑圆角的专辑/歌单封面容器。
 *
 * 阴影分层纪律：
 * - `clipShape` 不可与 `.shadow()` 放在同一节点上（否则会裁掉阴影），因此外层 `Stack` 负责阴影与尺寸，内层 `Image`/占位块负责 G2 `clipShape`。
 */
@Component
export struct G2Artwork {
  @Prop @Watch('onImageUrlChanged') imageUrl: string = '';
  /** 固定正方形边长（vp）；不传则自适应父容器宽度 `aspectRatio(1)` */
  @Prop fixedSize: number = 0;
  @Prop radius: number = WhaleTheme.RADIUS_SM;
  @Prop isCircle: boolean = false;
  @Prop placeholderIcon: Resource = $r('sys.symbol.music_fill');
  @Prop iconSize: number = 22;
  @Prop withShadow: boolean = false;
  @Prop placeholderBg: ResourceColor = WhaleTheme.ACCENT_SOFT;
  @Prop placeholderTint: ResourceColor = WhaleTheme.ACCENT_PRIMARY;

  @State private measuredSize: number = 0;
  @State private loadFailed: boolean = false;

  onImageUrlChanged(): void {
    this.loadFailed = false;
  }

  private normalizedUrl(): string {
    const trimmed = this.imageUrl.trim();
    if (trimmed.length === 0) {
      return '';
    }
    if (trimmed.startsWith('//')) {
      return `https:${trimmed}`;
    }
    if (trimmed.startsWith('http://')) {
      return `https://${trimmed.substring(7)}`;
    }
    return trimmed;
  }

  private resolvedSide(): number {
    return this.fixedSize > 0 ? this.fixedSize : this.measuredSize;
  }

  private resolvedRadius(): number {
    if (this.isCircle) {
      const side = this.resolvedSide();
      return side > 0 ? side / 2 : 999;
    }
    return this.radius;
  }

  @Builder
  ArtworkBody() {
    if (this.normalizedUrl().length > 0 && !this.loadFailed) {
      Image(this.normalizedUrl())
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)
        .interpolation(ImageInterpolation.Medium)
        .backgroundColor(this.placeholderBg)
        .borderRadius(this.resolvedRadius())
        .clip(this.isCircle || this.resolvedSide() <= 0)
        .clipShape(
          this.isCircle
            ? undefined
            : SmoothCorner.createClipShape(this.resolvedSide(), this.resolvedSide(), this.radius)
        )
        .onError(() => {
          this.loadFailed = true;
        })
    } else {
      Column() {
        SymbolGlyph(this.placeholderIcon)
          .fontSize(this.iconSize)
          .fontColor([this.placeholderTint])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.placeholderBg)
      .borderRadius(this.resolvedRadius())
      .clip(this.isCircle || this.resolvedSide() <= 0)
      .clipShape(
        this.isCircle
          ? undefined
          : SmoothCorner.createClipShape(this.resolvedSide(), this.resolvedSide(), this.radius)
      )
    }
  }

  build() {
    if (this.fixedSize > 0) {
      Stack({ alignContent: Alignment.Center }) {
        this.ArtworkBody()
      }
      .width(this.fixedSize)
      .height(this.fixedSize)
      .borderRadius(this.resolvedRadius())
      .shadow(
        this.withShadow
          ? { radius: 24, color: '#24000000', offsetY: 10 }
          : undefined
      )
    } else {
      Stack({ alignContent: Alignment.Center }) {
        this.ArtworkBody()
      }
      .width('100%')
      .aspectRatio(1)
      .borderRadius(this.resolvedRadius())
      .shadow(
        this.withShadow
          ? { radius: 24, color: '#24000000', offsetY: 10 }
          : undefined
      )
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w = typeof newVal.width === 'number' ? newVal.width : 0;
        if (w > 0 && Math.abs(w - this.measuredSize) > 0.5) {
          this.measuredSize = w;
        }
      })
    }
  }
}

/**
 * 轻量通用 G2 连续曲率圆角裁切容器：
 * - 用于为任意自适应宽高的按钮、输入框、标签、胶囊、底部抽屉统一施加 G2 连续曲率裁切；
 * - 支持 `topOnly` 模式（用于底部抽屉仅顶部双角 G2 连续圆角）；
 * - 内部维护独立的 `onAreaChange` 测量态，首帧以 `.borderRadius(...)` 兜底，无布局抖动。
 */
@Component
export struct G2ClipBox {
  @Prop radius: number = WhaleTheme.RADIUS_MD;
  @Prop topOnly: boolean = false;
  @Prop boxWidth: Length = 'auto';
  @Prop boxHeight: Length = 'auto';
  @Prop bgColor: ResourceColor = Color.Transparent;
  @Prop strokeColor: ResourceColor = WhaleTheme.CARD_BORDER;
  @Prop strokeWidth: number = 0;
  @BuilderParam content: () => void = this.EmptyBuilder;

  @State private boxW: number = 0;
  @State private boxH: number = 0;

  @Builder
  EmptyBuilder() {
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      this.content()
    }
    .width(this.boxWidth)
    .height(this.boxHeight)
    .backgroundColor(this.bgColor)
    .borderRadius(
      this.topOnly
        ? { topLeft: this.radius, topRight: this.radius }
        : this.radius
    )
    .border(this.strokeWidth > 0 ? { width: this.strokeWidth, color: this.strokeColor } : undefined)
    .clipShape(
      this.topOnly
        ? SmoothCorner.createTopClipShape(this.boxW, this.boxH, this.radius)
        : SmoothCorner.createClipShape(this.boxW, this.boxH, this.radius)
    )
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const w = typeof newVal.width === 'number' ? newVal.width : 0;
      const h = typeof newVal.height === 'number' ? newVal.height : 0;
      if (w > 0 && h > 0 && (Math.abs(w - this.boxW) > 0.5 || Math.abs(h - this.boxH) > 0.5)) {
        this.boxW = w;
        this.boxH = h;
      }
    })
  }
}
