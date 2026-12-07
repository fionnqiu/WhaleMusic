import { curves, uiMaterial } from '@kit.ArkUI';

/**
 * HarmonyOS 7 (API 26) 沉浸光感 + 深海鲸蓝统一视觉系统与动效预设。
 *
 * 关键对比度保障：
 * - 所有前景色、背景色与卡片柔光底色均绑定 `$r('app.color.*')` 自适应深浅色语义资源。
 * - `ImmersiveMaterial` 不启用 `colorInvert: true`，防止浅色背景上文字反白导致白底白字不可见。
 */
export class ImmersiveLight {
  // 多端统一主色：深海鲸蓝（浅色 #0A66FF / 深色 #3B9EFF）及衍生语义卡片色
  static readonly ACCENT_PRIMARY: Resource = $r('app.color.accent_primary');
  static readonly ACCENT_SOFT: Resource = $r('app.color.accent_soft');
  static readonly CARD_ROSE_SOFT: Resource = $r('app.color.card_rose_soft');
  static readonly CARD_TEAL_SOFT: Resource = $r('app.color.card_teal_soft');
  static readonly CARD_AMBER_SOFT: Resource = $r('app.color.card_amber_soft');
  static readonly CARD_EMERALD_SOFT: Resource = $r('app.color.card_emerald_soft');

  static readonly ACCENT_CYAN: string = '#0EA5E9';
  static readonly ACCENT_EMERALD: string = '#10B981';
  static readonly ACCENT_ROSE: string = '#F43F5E';
  static readonly ACCENT_AMBER: string = '#F59E0B';

  // 自适应深浅色表面与文本语义令牌
  static readonly PAGE_BG: Resource = $r('app.color.page_bg');
  static readonly SURFACE_ELEVATED: Resource = $r('app.color.surface_elevated');
  static readonly SURFACE_CARD: Resource = $r('app.color.surface_card');
  static readonly SURFACE_FLOATING: Resource = $r('app.color.surface_floating');
  static readonly SURFACE_INPUT: Resource = $r('app.color.surface_input');
  static readonly TEXT_PRIMARY: Resource = $r('app.color.text_primary');
  static readonly TEXT_SECONDARY: Resource = $r('app.color.text_secondary');
  static readonly TEXT_MUTED: Resource = $r('app.color.text_muted');
  static readonly DIVIDER: Resource = $r('app.color.divider');
  static readonly BADGE_WARN_BG: Resource = $r('app.color.badge_warn_bg');
  static readonly BADGE_WARN_TEXT: Resource = $r('app.color.badge_warn_text');

  // G2 连续圆角层级
  static readonly RADIUS_SMALL: number = 10;
  static readonly RADIUS_ARTWORK: number = 14;
  static readonly RADIUS_CARD: number = 18;
  static readonly RADIUS_PILL: number = 22;
  static readonly RADIUS_SHEET: number = 28;

  // 阻尼比 = 1 的临界阻尼弹簧曲线（页面过渡 / 一镜到底 / 交互跟手）
  static readonly SPRING_TRANSITION: curves.ICurve = curves.springMotion(0.4, 1);
  static readonly SPRING_GESTURE: curves.ICurve = curves.responsiveSpringMotion(0.3, 1);

  static isSupported(): boolean {
    try {
      return uiMaterial.isImmersiveMaterialSupported();
    } catch (_err) {
      return false;
    }
  }

  // 不设置 colorInvert: true，避免系统在浅色背板上反白文本
  static createUltraThinMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    if (!ImmersiveLight.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
      colorInvert: false,
      applyShadow: false
    });
  }

  static createThinMaterial(interactive: boolean = false): uiMaterial.ImmersiveMaterial | undefined {
    if (!ImmersiveLight.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THIN,
      colorInvert: false,
      applyShadow: true,
      interactive: interactive
    });
  }

  static createRegularMaterial(interactive: boolean = false): uiMaterial.ImmersiveMaterial | undefined {
    if (!ImmersiveLight.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.REGULAR,
      colorInvert: false,
      applyShadow: true,
      interactive: interactive
    });
  }

  static createThickMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    if (!ImmersiveLight.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THICK,
      colorInvert: false,
      applyShadow: true
    });
  }

  static createUltraThickMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    if (!ImmersiveLight.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.ULTRA_THICK,
      colorInvert: false,
      applyShadow: true
    });
  }

  /**
   * 为播放详情页派生深邃饱满的海洋/宝石色调专辑氛围光晕，保证白色歌词与控制图标高对比可读。
   */
  static deriveHaloColor(seedText: string): string {
    const palette: string[] = [
      '#0A2E6E',
      '#123D6A',
      '#1C2B66',
      '#0D4652',
      '#1F345E',
      '#242B5E',
      '#14404A',
      '#0E325C'
    ];
    let hash = 0;
    for (let i = 0; i < seedText.length; i++) {
      hash = ((hash << 5) - hash + seedText.charCodeAt(i)) | 0;
    }
    const idx = Math.abs(hash) % palette.length;
    return palette[idx];
  }

  static formatDurationMs(ms: number): string {
    const safeMs = ms > 0 ? ms : 0;
    const totalSec = Math.floor(safeMs / 1000);
    const min = Math.floor(totalSec / 60);
    const sec = totalSec % 60;
    const minStr = min < 10 ? `0${min}` : `${min}`;
    const secStr = sec < 10 ? `0${sec}` : `${sec}`;
    return `${minStr}:${secStr}`;
  }

  static formatDurationSec(secValue?: number): string {
    if (secValue === undefined || secValue <= 0) {
      return '--:--';
    }
    return ImmersiveLight.formatDurationMs(secValue * 1000);
  }

  static formatBytes(bytes: number): string {
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    if (bytes < 1024 * 1024) {
      return `${(bytes / 1024).toFixed(1)} KB`;
    }
    if (bytes < 1024 * 1024 * 1024) {
      return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
    }
    return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
  }

  static qualityLabel(quality: string): string {
    switch (quality) {
      case 'low':
        return '标准 128k';
      case 'standard':
        return '高品 192k';
      case 'high':
        return '极高 320k';
      case 'super':
        return '无损 FLAC';
      default:
        return quality.toUpperCase();
    }
  }

  static qualityShortBadge(quality: string): string {
    switch (quality) {
      case 'low':
        return '标准';
      case 'standard':
        return '高品';
      case 'high':
        return '极高';
      case 'super':
        return '无损';
      default:
        return quality.toUpperCase();
    }
  }
}
