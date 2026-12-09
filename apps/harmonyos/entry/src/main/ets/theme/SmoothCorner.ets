import { PathShape } from '@kit.ArkUI';

/**
 * G2 曲率连续平滑圆角（Cubic Bezier Squircle）路径生成器。
 *
 * 为什么使用 PathShape + 三次贝塞尔曲线：
 * - 普通 borderRadius 在直线段与圆弧段交界处曲率由 0 跳变为 1/r（仅 G1 切线连续），在卡片与封面大尺寸下显得生硬；
 * - 本生成器通过两段对称三次贝塞尔拟合 G2 曲率连续转角，使起始点曲率严格为 0、45° 交点双侧切线与曲率连续；
 * - 注意 ArkUI `PathShape.commands` 坐标单位为 `px`（非 `vp`），必须经 `vp2px()` 转换后再生成路径。
 */
export class SmoothCorner {
  /**
   * 计算给定容器宽高与圆角半径（单位 vp）对应的 G2 连续圆角 SVG 路径指令（单位 px）。
   */
  static buildG2PathPx(widthVp: number, heightVp: number, radiusVp: number): string {
    if (widthVp <= 0 || heightVp <= 0 || radiusVp <= 0) {
      return '';
    }
    const w = vp2px(widthVp);
    const h = vp2px(heightVp);
    const r = vp2px(radiusVp);
    if (w <= 0 || h <= 0 || r <= 0) {
      return '';
    }

    // 约束有效尺度 s，确保 p = 1.52 * s 在四条边上永远不会越过中点重叠
    const s = Math.min(r, Math.min(w, h) / 3.04);
    if (s <= 0) {
      return '';
    }

    // G2 连续平滑角关键比例：直线延长段 p=1.52s、控制点 a=1.005s、对角偏移 m=0.292893s、b=2m
    const p = 1.52 * s;
    const a = 1.005 * s;
    const m = 0.292893 * s;
    const b = 2.0 * m;

    const f = (n: number): string => n.toFixed(2);

    const parts: string[] = [
      `M ${f(p)} 0`,
      `L ${f(w - p)} 0`,
      // 右上角（两段对称三次贝塞尔：0°->45° 与 45°->90°）
      `C ${f(w - a)} 0 ${f(w - b)} 0 ${f(w - m)} ${f(m)}`,
      `C ${f(w)} ${f(b)} ${f(w)} ${f(a)} ${f(w)} ${f(p)}`,
      `L ${f(w)} ${f(h - p)}`,
      // 右下角
      `C ${f(w)} ${f(h - a)} ${f(w)} ${f(h - b)} ${f(w - m)} ${f(h - m)}`,
      `C ${f(w - b)} ${f(h)} ${f(w - a)} ${f(h)} ${f(w - p)} ${f(h)}`,
      `L ${f(p)} ${f(h)}`,
      // 左下角
      `C ${f(a)} ${f(h)} ${f(b)} ${f(h)} ${f(m)} ${f(h - m)}`,
      `C 0 ${f(h - b)} 0 ${f(h - a)} 0 ${f(h - p)}`,
      `L 0 ${f(p)}`,
      // 左上角
      `C 0 ${f(a)} 0 ${f(b)} ${f(m)} ${f(m)}`,
      `C ${f(b)} 0 ${f(a)} 0 ${f(p)} 0`,
      'Z'
    ];
    return parts.join(' ');
  }

  /**
   * 仅顶部两角采用 G2 连续曲率圆角、底部保持直角的 SVG 路径指令（用于底部半模态/抽屉面板）。
   */
  static buildTopG2PathPx(widthVp: number, heightVp: number, topRadiusVp: number): string {
    if (widthVp <= 0 || heightVp <= 0 || topRadiusVp <= 0) {
      return '';
    }
    const w = vp2px(widthVp);
    const h = vp2px(heightVp);
    const r = vp2px(topRadiusVp);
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

  /**
   * 为容器创建 `.clipShape(...)` 所需的 G2 连续曲率 `PathShape`。
   * - 正圆或全半圆胶囊（半径 ≥ 短边一半）返回 `undefined`，保留 ArkUI 原生半圆/正圆精度，
   *   避免强行用 G2 方角曲线裁切导致与外层原生 `.borderRadius` 阴影轮廓不一致；
   * - 其余矩形圆角（卡片、封面、按钮、弹窗、输入框）均生成 G2 连续曲率曲线。
   */
  static createClipShape(widthVp: number, heightVp: number, radiusVp: number): PathShape | undefined {
    if (widthVp <= 0 || heightVp <= 0 || radiusVp <= 0) {
      return undefined;
    }
    if (radiusVp >= Math.min(widthVp, heightVp) / 2) {
      return undefined;
    }
    const commands = SmoothCorner.buildG2PathPx(widthVp, heightVp, radiusVp);
    if (commands.length === 0) {
      return undefined;
    }
    return new PathShape({ commands: commands });
  }

  /** 为底部抽屉/弹层创建仅顶部双角 G2 连续曲率 `PathShape`。 */
  static createTopClipShape(widthVp: number, heightVp: number, topRadiusVp: number): PathShape | undefined {
    if (widthVp <= 0 || heightVp <= 0 || topRadiusVp <= 0) {
      return undefined;
    }
    const commands = SmoothCorner.buildTopG2PathPx(widthVp, heightVp, topRadiusVp);
    if (commands.length === 0) {
      return undefined;
    }
    return new PathShape({ commands: commands });
  }
}
