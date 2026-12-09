import { PathShape } from '@kit.ArkUI';

const MAX_SHAPE_CACHE_SIZE = 256;

/**
 * G2 曲率连续平滑圆角（Cubic Bezier Squircle）路径生成器。
 *
 * 工程优化：
 * - 通过 `EntryAbility` 注入 `uiCtx.vp2px(1)` 屏幕像素密度替代 API 18 已废弃的全局 `vp2px()`；
 * - 对生成的 `PathShape` 做有界 LRU 缓存（上限 256 项），消除列表滑动与动画帧中的重复路径构造开销。
 */
export class SmoothCorner {
  private static densityPxPerVp: number = 3;
  private static shapeCache: Map<string, PathShape> = new Map<string, PathShape>();

  static setDensity(density: number): void {
    if (density > 0 && Math.abs(density - SmoothCorner.densityPxPerVp) > 0.001) {
      SmoothCorner.densityPxPerVp = density;
      SmoothCorner.shapeCache.clear();
    }
  }

  private static toPx(vpVal: number): number {
    return vpVal * SmoothCorner.densityPxPerVp;
  }

  static buildG2PathPx(widthVp: number, heightVp: number, radiusVp: number): string {
    if (widthVp <= 0 || heightVp <= 0 || radiusVp <= 0) {
      return '';
    }
    const w = SmoothCorner.toPx(widthVp);
    const h = SmoothCorner.toPx(heightVp);
    const r = SmoothCorner.toPx(radiusVp);
    if (w <= 0 || h <= 0 || r <= 0) {
      return '';
    }

    const s = Math.min(r, Math.min(w, h) / 3.04);
    if (s <= 0) {
      return '';
    }

    const p = 1.52 * s;
    const a = 1.005 * s;
    const m = 0.292893 * s;
    const b = 2.0 * m;

    const f = (n: number): string => n.toFixed(2);

    const parts: string[] = [
      `M ${f(p)} 0`,
      `L ${f(w - p)} 0`,
      `C ${f(w - a)} 0 ${f(w - b)} 0 ${f(w - m)} ${f(m)}`,
      `C ${f(w)} ${f(b)} ${f(w)} ${f(a)} ${f(w)} ${f(p)}`,
      `L ${f(w)} ${f(h - p)}`,
      `C ${f(w)} ${f(h - a)} ${f(w)} ${f(h - b)} ${f(w - m)} ${f(h - m)}`,
      `C ${f(w - b)} ${f(h)} ${f(w - a)} ${f(h)} ${f(w - p)} ${f(h)}`,
      `L ${f(p)} ${f(h)}`,
      `C ${f(a)} ${f(h)} ${f(b)} ${f(h)} ${f(m)} ${f(h - m)}`,
      `C 0 ${f(h - b)} 0 ${f(h - a)} 0 ${f(h - p)}`,
      `L 0 ${f(p)}`,
      `C 0 ${f(a)} 0 ${f(b)} ${f(m)} ${f(m)}`,
      `C ${f(b)} 0 ${f(a)} 0 ${f(p)} 0`,
      'Z'
    ];
    return parts.join(' ');
  }

  static buildTopG2PathPx(widthVp: number, heightVp: number, topRadiusVp: number): string {
    if (widthVp <= 0 || heightVp <= 0 || topRadiusVp <= 0) {
      return '';
    }
    const w = SmoothCorner.toPx(widthVp);
    const h = SmoothCorner.toPx(heightVp);
    const r = SmoothCorner.toPx(topRadiusVp);
    if (w <= 0 || h <= 0 || r <= 0) {
      return '';
    }

    const s = Math.min(r, Math.min(w / 3.04, h / 1.52));
    if (s <= 0) {
      return '';
    }

    const p = 1.52 * s;
    const a = 1.005 * s;
    const m = 0.292893 * s;
    const b = 2.0 * m;
    const f = (n: number): string => n.toFixed(2);

    const parts: string[] = [
      `M ${f(p)} 0`,
      `L ${f(w - p)} 0`,
      `C ${f(w - a)} 0 ${f(w - b)} 0 ${f(w - m)} ${f(m)}`,
      `C ${f(w)} ${f(b)} ${f(w)} ${f(a)} ${f(w)} ${f(p)}`,
      `L ${f(w)} ${f(h)}`,
      `L 0 ${f(h)}`,
      `L 0 ${f(p)}`,
      `C 0 ${f(a)} 0 ${f(b)} ${f(m)} ${f(m)}`,
      `C ${f(b)} 0 ${f(a)} 0 ${f(p)} 0`,
      'Z'
    ];
    return parts.join(' ');
  }

  private static getCachedOrBuild(
    key: string,
    buildCommands: () => string
  ): PathShape | undefined {
    const existing = SmoothCorner.shapeCache.get(key);
    if (existing !== undefined) {
      // 命中后移至末尾以维持 LRU 顺序
      SmoothCorner.shapeCache.delete(key);
      SmoothCorner.shapeCache.set(key, existing);
      return existing;
    }
    const commands = buildCommands();
    if (commands.length === 0) {
      return undefined;
    }
    const shape = new PathShape({ commands: commands });
    if (SmoothCorner.shapeCache.size >= MAX_SHAPE_CACHE_SIZE) {
      const oldest = SmoothCorner.shapeCache.keys().next();
      if (!oldest.done) {
        SmoothCorner.shapeCache.delete(oldest.value);
      }
    }
    SmoothCorner.shapeCache.set(key, shape);
    return shape;
  }

  static createClipShape(widthVp: number, heightVp: number, radiusVp: number): PathShape | undefined {
    if (widthVp <= 0 || heightVp <= 0 || radiusVp <= 0) {
      return undefined;
    }
    if (radiusVp >= Math.min(widthVp, heightVp) / 2) {
      return undefined;
    }
    const qW = Math.round(widthVp * 2) / 2;
    const qH = Math.round(heightVp * 2) / 2;
    const qR = Math.round(radiusVp * 2) / 2;
    const key = `all_${qW}_${qH}_${qR}_${SmoothCorner.densityPxPerVp.toFixed(2)}`;
    return SmoothCorner.getCachedOrBuild(key, () => SmoothCorner.buildG2PathPx(qW, qH, qR));
  }

  static createTopClipShape(widthVp: number, heightVp: number, topRadiusVp: number): PathShape | undefined {
    if (widthVp <= 0 || heightVp <= 0 || topRadiusVp <= 0) {
      return undefined;
    }
    const qW = Math.round(widthVp * 2) / 2;
    const qH = Math.round(heightVp * 2) / 2;
    const qR = Math.round(topRadiusVp * 2) / 2;
    const key = `top_${qW}_${qH}_${qR}_${SmoothCorner.densityPxPerVp.toFixed(2)}`;
    return SmoothCorner.getCachedOrBuild(key, () => SmoothCorner.buildTopG2PathPx(qW, qH, qR));
  }
}
