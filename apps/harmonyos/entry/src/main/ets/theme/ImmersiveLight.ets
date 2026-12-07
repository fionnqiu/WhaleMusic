import { curves, uiMaterial } from '@kit.ArkUI';

/**
 * HarmonyOS 7 (API 26) Immersive Light Design System & Motion Presets.
 *
 * Follows the HarmonyOS 7 design tokens:
 * - Native `uiMaterial.ImmersiveMaterial` guarded by `isImmersiveMaterialSupported()`.
 * - Critically damped springs (`dampingFraction = 1`) for crisp, zero-overshoot motion.
 * - G2 continuous rounded corners paired with `.clip(true)`.
 */
export class ImmersiveLight {
  // Primary oceanic brand accents
  static readonly ACCENT_PRIMARY: string = '#0A59F7';
  static readonly ACCENT_SECONDARY: string = '#3B82F6';
  static readonly ACCENT_CYAN: string = '#06B6D4';
  static readonly ACCENT_AMBER: string = '#F59E0B';
  static readonly ACCENT_EMERALD: string = '#10B981';
  static readonly ACCENT_ROSE: string = '#F43F5E';

  // Neutral adaptive surfaces (fallback when material is unavailable or on reading surfaces)
  static readonly SURFACE_BG_LIGHT: string = '#F3F6FB';
  static readonly SURFACE_CARD_LIGHT: string = '#FFFFFF';
  static readonly SURFACE_TINT_LIGHT: string = '#EBF2FF';
  static readonly TEXT_PRIMARY: string = '#111827';
  static readonly TEXT_SECONDARY: string = '#5B6475';
  static readonly TEXT_MUTED: string = '#8E97A8';
  static readonly BORDER_SUBTLE: string = '#14000000';

  // G2 continuous corner radius hierarchy
  static readonly RADIUS_SMALL: number = 12;
  static readonly RADIUS_ARTWORK: number = 16;
  static readonly RADIUS_CARD: number = 20;
  static readonly RADIUS_PILL: number = 26;
  static readonly RADIUS_SHEET: number = 28;

  // Critically damped spring presets (damping = 1)
  static readonly SPRING_TRANSITION: curves.ICurve = curves.springMotion(0.4, 1);
  static readonly SPRING_GESTURE: curves.ICurve = curves.responsiveSpringMotion(0.3, 1);

  /**
   * Checks device support for API 26 Immersive System Material once safely.
   */
  static isSupported(): boolean {
    try {
      return uiMaterial.isImmersiveMaterialSupported();
    } catch (_err) {
      return false;
    }
  }

  static createUltraThinMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    if (!ImmersiveLight.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
      colorInvert: true,
      applyShadow: false
    });
  }

  static createThinMaterial(interactive: boolean = false): uiMaterial.ImmersiveMaterial | undefined {
    if (!ImmersiveLight.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THIN,
      colorInvert: true,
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
      applyShadow: true
    });
  }

  static createUltraThickMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    if (!ImmersiveLight.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.ULTRA_THICK,
      applyShadow: true
    });
  }

  /**
   * Derives a rich halo gradient color from track metadata so NowPlayingSheet
   * exhibits an adaptive album color aura without blocking UI threads.
   */
  static deriveHaloColor(seedText: string): string {
    const palette: string[] = [
      '#1D4ED8',
      '#0E7490',
      '#6D28D9',
      '#BE185D',
      '#0F766E',
      '#B45309',
      '#3730A3',
      '#1E40AF'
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
        return 'Standard 128k';
      case 'standard':
        return 'HQ 192k';
      case 'high':
        return 'Super 320k';
      case 'super':
        return 'Lossless FLAC';
      default:
        return quality.toUpperCase();
    }
  }

  static qualityShortBadge(quality: string): string {
    switch (quality) {
      case 'low':
        return 'LOW';
      case 'standard':
        return 'STD';
      case 'high':
        return 'HQ';
      case 'super':
        return 'SQ';
      default:
        return quality.toUpperCase();
    }
  }
}
