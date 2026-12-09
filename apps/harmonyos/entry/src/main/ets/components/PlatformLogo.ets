import { SmoothCorner } from '../theme/SmoothCorner';
import { WhaleTheme } from '../theme/WhaleTheme';

export function isBuiltinPlatformId(id: string): boolean {
  const lower = id.trim().toLowerCase();
  return lower === 'tx' || lower === 'wy' || lower === 'kg' || lower === 'kw'
    || lower === 'builtin_qq' || lower === 'builtin_netease';
}

export function platformLogoResource(id: string): Resource | null {
  switch (id.trim().toLowerCase()) {
    case 'tx':
    case 'builtin_qq':
    case 'qq':
      return $r('app.media.logo_tx');
    case 'wy':
    case 'builtin_netease':
    case 'netease':
      return $r('app.media.logo_wy');
    case 'kg':
    case 'kugou':
      return $r('app.media.logo_kg');
    case 'kw':
    case 'kuwo':
      return $r('app.media.logo_kw');
    default:
      return null;
  }
}

export function platformIconCharacter(id: string): string {
  switch (id.trim().toLowerCase()) {
    case 'tx':
      return 'Q';
    case 'wy':
      return '云';
    case 'kg':
      return '狗';
    case 'kw':
      return '我';
    default:
      return '乐';
  }
}

export function platformDisplayName(id: string): string {
  switch (id.trim().toLowerCase()) {
    case 'tx':
    case 'builtin_qq':
    case 'qq':
      return 'QQ音乐';
    case 'wy':
    case 'builtin_netease':
    case 'netease':
      return '网易云音乐';
    case 'kg':
    case 'kugou':
      return '酷狗音乐';
    case 'kw':
    case 'kuwo':
      return '酷我音乐';
    default:
      return id;
  }
}

@Component
export struct PlatformLogo {
  @Prop platformId: string = '';
  @Prop logoSize: number = 18;
  // 传 -1 时按尺寸的 22.5% 自动匹配与图标资源一致的自然曲率圆角
  @Prop radius: number = -1;

  private resolvedRadius(): number {
    return this.radius >= 0 ? this.radius : Math.max(WhaleTheme.RADIUS_XS, Math.round(this.logoSize * 0.225));
  }

  private resolvedClipShape() {
    // 小于 20vp 的紧凑角标直接沿用原生 borderRadius，避免不必要 PathShape 开销
    if (this.logoSize < 20) {
      return undefined;
    }
    return SmoothCorner.createClipShape(this.logoSize, this.logoSize, this.resolvedRadius());
  }

  build() {
    if (platformLogoResource(this.platformId) !== null) {
      Image(platformLogoResource(this.platformId) as Resource)
        .width(this.logoSize)
        .height(this.logoSize)
        .borderRadius(this.resolvedRadius())
        .objectFit(ImageFit.Cover)
        .interpolation(ImageInterpolation.Medium)
        .clip(this.logoSize < 20)
        .clipShape(this.resolvedClipShape())
        .accessibilityText(platformDisplayName(this.platformId))
    } else {
      Column() {
        Text(platformIconCharacter(this.platformId))
          .fontSize(Math.max(10, Math.round(this.logoSize * 0.55)))
          .fontWeight(FontWeight.Bold)
          .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
      }
      .width(this.logoSize)
      .height(this.logoSize)
      .borderRadius(this.resolvedRadius())
      .justifyContent(FlexAlign.Center)
      .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
      .clipShape(this.resolvedClipShape())
      .accessibilityText(platformDisplayName(this.platformId))
    }
  }
}
