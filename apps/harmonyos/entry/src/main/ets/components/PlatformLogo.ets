import { SmoothCorner } from '../theme/SmoothCorner';
import { WhaleTheme } from '../theme/WhaleTheme';

/**
 * 内置音乐平台应用 Logo 映射与统一图标组件：
 * 用真实应用图标（QQ 音乐、网易云音乐、酷狗音乐、酷我音乐）替代长文本名称，缩短列表与栏位间距。
 * 当尺寸 ≥ 20vp 时采用 G2 曲率连续平滑圆角 PathShape，小尺寸图标沿用圆角裁切以保持边缘锐利。
 */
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

@Component
export struct PlatformLogo {
  @Prop platformId: string = '';
  @Prop logoSize: number = 18;
  // 传 -1 时按尺寸的 22.5% 自动匹配与图标资源一致的自然曲率圆角
  @Prop radius: number = -1;

  private resolvedRadius(): number {
    return this.radius >= 0 ? this.radius : Math.max(WhaleTheme.RADIUS_XS, Math.round(this.logoSize * 0.225));
  }

  build() {
    if (platformLogoResource(this.platformId) !== null) {
      Image(platformLogoResource(this.platformId) as Resource)
        .width(this.logoSize)
        .height(this.logoSize)
        .borderRadius(this.resolvedRadius())
        .objectFit(ImageFit.Cover)
        .clip(true)
        .clipShape(SmoothCorner.createClipShape(this.logoSize, this.logoSize, this.resolvedRadius()))
    } else {
      Column() {
        Text(platformIconCharacter(this.platformId))
          .fontSize(Math.max(10, Math.round(this.logoSize * 0.55)))
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
      }
      .width(this.logoSize)
      .height(this.logoSize)
      .borderRadius(this.resolvedRadius())
      .justifyContent(FlexAlign.Center)
      .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
      .clipShape(SmoothCorner.createClipShape(this.logoSize, this.logoSize, this.resolvedRadius()))
    }
  }
}
