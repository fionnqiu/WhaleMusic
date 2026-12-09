import { curves, uiMaterial } from '@kit.ArkUI';
import { hdsMaterial } from '@kit.UIDesignKit';

export interface HdsMaterialEffectConfig {
  materialType: hdsMaterial.MaterialType;
  materialLevel: hdsMaterial.MaterialLevel;
}

export type AppThemeMode = 'system' | 'light' | 'dark';
export type AppMaterialLevel = 'adaptive' | 'exquisite' | 'gentle' | 'smooth';
export type AppImmersiveStyle = 'ultra_thin' | 'thin' | 'regular' | 'thick' | 'ultra_thick';
export type AppMaterialComponentKey =
  | 'titlebar'
  | 'dock'
  | 'multiSelectBar'
  | 'menu'
  | 'sheet'
  | 'card';

export interface ComponentMaterialConfig {
  materialLevel: AppMaterialLevel;
  immersiveStyle: AppImmersiveStyle;
}

/** 播控区音质选择按钮的档位专属视觉配置（不同音质档位展示专属短标与配色）。 */
export interface QualityIconVisual {
  badge: string;
  fgColor: string;
  borderColor: string;
  bgColor: string;
  fontSize: number;
}

/**
 * HarmonyOS 7 (API 26) 设计规范落地令牌表。
 *
 * 所有数值均取自华为官方《应用设计》文档（本地镜像见 ~/.claude/skills/harmonyos7-design/references/doccenter）：
 * - 圆角：corner-radius-parameter-0000002556468705.md（5 档通用圆角 + level1~level18 Token）
 * - 间隔：interval-parameter-0000002562577161.md（屏幕边距 / 元素间 / 文本间）
 * - 排版：typography-0000002622688363.md（Title / Subtitle / Body / Caption 五类）
 * - 色彩：color-0000001776857164.md（font/icon 四级透明度 + comp_* 容器色）
 * - 页签：bottomtab-0000001956787789.md（悬浮式 56vp / 图标 24vp / 2 枚固定宽度）
 * - 标题栏：titlebar-0000001929628982.md（单行 56vp / 强调型 112vp）
 * - 沉浸光感：immersivelight-0000002612101053.md（顶部 ULTRA_THIN / 底部 THIN / 弹层 THICK / 半模态 ULTRA_THICK）
 * - 列表：list-0000001929853910.md（内容型行高 64~120vp / 1:1 预览图 48~96vp / 右侧 12vp）
 * - 触控热区：ux-guidelines-general-0000001760708152.md（推荐 ≥48vp，必须 ≥40vp）
 *
 * 关键对比度保障（dark-mode-0000001823255497.md）：
 * - 文本与图标统一使用 `$r('app.color.*')` 自适应资源，浅色/深色分别对应官方 font_primary~font_fourth 透明度层级。
 * - `ImmersiveMaterial` 不启用 `colorInvert: true`，避免浅色背板上文字反白导致白底白字不可读。
 */
export class WhaleTheme {
  // ───────────────────────── 圆角（官方 5 档通用圆角 + Token 层级） ─────────────────────────

  /** 4vp：标签、角标、小型状态标识、迷你图标背景 */
  static readonly RADIUS_XS: number = 4;
  /** 8vp：各类图片、图标、小尺寸容器、列表内模块（系统基础圆角，使用频率最高） */
  static readonly RADIUS_SM: number = 8;
  /** 16vp：通知卡片、普通卡片、内容容器、中型功能面板 */
  static readonly RADIUS_MD: number = 16;
  /** 20vp：按钮、菜单、选项卡、功能入口、常用交互控件 */
  static readonly RADIUS_LG: number = 20;
  /** 32vp：半模态弹窗、大型弹出框、顶层浮层 */
  static readonly RADIUS_XL: number = 32;

  // 封面与头像沿用 8vp 基础圆角（图片类）；独立歌单/详情大封面用 16vp；播放页大封面用 20vp
  static readonly RADIUS_ARTWORK: number = 8;
  static readonly RADIUS_CARD: number = 16;
  static readonly RADIUS_COVER: number = 16;
  static readonly RADIUS_HERO_COVER: number = 20;

  // ───────────────────────── 间隔（官方 Padding Token 体系） ─────────────────────────

  /** 卡片之间的间隔 12vp */
  static readonly GAP_CARD: number = 12;
  /** 控件间较大间隔（有明显边界）16vp */
  static readonly GAP_LG: number = 16;
  /** 控件间普通间隔（无明显边界）8vp */
  static readonly GAP_MD: number = 8;
  /** 主次文本上下间隔 2vp */
  static readonly GAP_TEXT_V: number = 2;
  /** 主次文本左右间隔 8vp */
  static readonly GAP_TEXT_H: number = 8;

  /** 屏幕左右边距：手机 16vp / 折叠屏 24vp / 平板 32vp */
  static pageMargin(breakpoint: string): number {
    if (breakpoint === 'lg') {
      return 32;
    }
    if (breakpoint === 'md') {
      return 24;
    }
    return 16;
  }

  // ───────────────────────── 排版（官方五类字阶，字号单位 vp） ─────────────────────────

  // 标题文本 Title（Bold）
  static readonly TITLE_L: number = 30;
  static readonly TITLE_M: number = 24;
  static readonly TITLE_S: number = 20;
  // 副标题文本 Subtitle（Medium）
  static readonly SUBTITLE_L: number = 18;
  static readonly SUBTITLE_M: number = 16;
  static readonly SUBTITLE_S: number = 14;
  // 正文文本 Body
  static readonly BODY_L: number = 16;
  static readonly BODY_M: number = 14;
  static readonly BODY_S: number = 12;
  // 说明文本 Caption（Medium）
  static readonly CAPTION_L: number = 12;
  static readonly CAPTION_M: number = 10;

  // ───────────────────────── 控件规格 ─────────────────────────

  /** 标题栏单行默认高度 56vp */
  static readonly TITLEBAR_HEIGHT: number = 56;
  /** 悬浮式底部页签高度 56vp */
  static readonly TABBAR_HEIGHT: number = 56;
  /** 页签图标 24×24vp */
  static readonly TABBAR_ICON: number = 24;
  /** 悬浮式页签固定宽度：<600 断点 2 枚 = 168vp；≥600 断点 2 枚 = 184vp */
  static tabBarWidth(breakpoint: string): number {
    return breakpoint === 'sm' ? 168 : 184;
  }

  /** 内容型列表（图片+文本混排）行高，官方通用高度 64 / 72 / 80 / 96 / 120vp */
  static readonly LIST_ROW_MEDIA: number = 64;
  static readonly LIST_ROW_MEDIA_LARGE: number = 72;
  /** 效率型列表（纯文本+图标）行高，官方通用高度 48 / 56 / 64 / 72 / 96vp */
  static readonly LIST_ROW_TEXT: number = 56;

  /** 列表左侧 1:1 预览图：官方支持 48 / 56 / 72 / 96vp */
  static readonly THUMB_SM: number = 48;
  static readonly THUMB_MD: number = 56;
  static readonly THUMB_LG: number = 72;

  /** 列表右侧元素与中间内容保持 12vp 间隔 */
  static readonly LIST_TRAILING_GAP: number = 12;

  /** 触控热区：推荐 ≥48vp，必须 ≥40vp */
  static readonly TOUCH_MIN: number = 40;
  static readonly TOUCH_RECOMMENDED: number = 48;

  /** 分割线默认 1px 高度（1vp 等效），颜色取 comp_divider 20% 不透明度 */
  static readonly DIVIDER_WIDTH: number = 1;

  /** 即时反馈最大宽度 400vp；单行高度 36vp；距底部 80vp */
  static readonly TOAST_MAX_WIDTH: number = 400;
  static readonly TOAST_ROW_HEIGHT: number = 36;
  static readonly TOAST_BOTTOM_OFFSET: number = 80;

  /** 标题栏渐变模糊层较标题栏最底边高 32vp；底部页签渐变颜色层较内容顶边高 16vp */
  static readonly TITLEBAR_BLUR_EXTENSION: number = 32;
  static readonly TABBAR_MASK_EXTENSION: number = 16;

  // ───────────────────────── 色彩（自适应深浅色语义资源） ─────────────────────────

  // 多端统一品牌色：深海鲸蓝（浅色 #0A66FF / 深色 #3B9EFF）
  static readonly ACCENT_PRIMARY: Resource = $r('app.color.accent_primary');
  static readonly ACCENT_SOFT: Resource = $r('app.color.accent_soft');
  static readonly CARD_ROSE_SOFT: Resource = $r('app.color.card_rose_soft');
  static readonly CARD_TEAL_SOFT: Resource = $r('app.color.card_teal_soft');
  static readonly CARD_AMBER_SOFT: Resource = $r('app.color.card_amber_soft');
  static readonly CARD_EMERALD_SOFT: Resource = $r('app.color.card_emerald_soft');

  // 语义色（已全部收敛至 base/dark color.json 以适配深浅色明度分层）
  static readonly ACCENT_CYAN: Resource = $r('app.color.accent_cyan');
  static readonly ACCENT_EMERALD: Resource = $r('app.color.accent_emerald');
  static readonly ACCENT_ROSE: Resource = $r('app.color.accent_rose');
  static readonly ACCENT_AMBER: Resource = $r('app.color.accent_amber');
  static readonly BUTTON_PRIMARY_BG: Resource = $r('app.color.button_primary_bg');
  static readonly BUTTON_PRIMARY_FG: Resource = $r('app.color.button_primary_fg');
  static readonly TRACK_SELECTED_BORDER: Resource = $r('app.color.track_selected_border');
  static readonly REFRESH_SHADOW: Resource = $r('app.color.refresh_shadow');

  // 文本与图标四级（对应官方 font_primary/secondary/tertiary，浅色 90%/60%/40%，深色同）
  static readonly TEXT_PRIMARY: Resource = $r('app.color.text_primary');
  static readonly TEXT_SECONDARY: Resource = $r('app.color.text_secondary');
  static readonly TEXT_MUTED: Resource = $r('app.color.text_muted');

  // 容器与表面（对应官方 background_primary / comp_background_*）
  static readonly PAGE_BG: Resource = $r('app.color.page_bg');
  static readonly SURFACE_ELEVATED: Resource = $r('app.color.surface_elevated');
  static readonly SURFACE_CARD: Resource = $r('app.color.surface_card');
  static readonly SURFACE_FLOATING: Resource = $r('app.color.surface_floating');
  static readonly DOCK_GLASS: Resource = $r('app.color.dock_glass');
  static readonly DOCK_BORDER: Resource = $r('app.color.dock_border');
  static readonly DOCK_HIGHLIGHT: Resource = $r('app.color.dock_highlight');
  static readonly SURFACE_SHEET_CARD: Resource = $r('app.color.surface_sheet_card');
  static readonly SURFACE_INPUT: Resource = $r('app.color.surface_input');
  static readonly DIVIDER: Resource = $r('app.color.divider');
  static readonly CARD_BORDER: Resource = $r('app.color.card_border');
  static readonly BADGE_WARN_BG: Resource = $r('app.color.badge_warn_bg');
  static readonly BADGE_WARN_TEXT: Resource = $r('app.color.badge_warn_text');
  /** 底部页签渐变颜色蒙层，须与页面背景色保持一致 */
  static readonly TABBAR_MASK_START: Resource = $r('app.color.tabbar_mask_start');
  static readonly TABBAR_MASK: Resource = $r('app.color.tabbar_mask');

  // ───────────────────────── 动效（阻尼比 = 1 的临界阻尼弹簧） ─────────────────────────

  /**
   * 常规过渡：curves.springMotion(0.38~0.45, 1)。
   * 官方动效属性文档推荐「长距离 ≤350ms、短距离 ≤250ms、较短动画 ≤150ms」，
   * 弹性曲线由响应参数自然决定时长，无需显式指定。
   */
  static readonly SPRING_TRANSITION: curves.ICurve = curves.springMotion(0.4, 1);
  /** 跟手交互：curves.responsiveSpringMotion(0.28~0.32, 1)，继承松手速度 */
  static readonly SPRING_GESTURE: curves.ICurve = curves.responsiveSpringMotion(0.3, 1);

  /**
   * 底部抽屉统一转场：展开时从屏幕底边临界阻尼弹性拉起，收起时干脆压回屏幕底边之外。
   * 不叠加密集透明度闪烁，保持实体面板自下而上的物理抽拉感。
   */
  static bottomDrawerTransition(): TransitionEffect {
    return TransitionEffect.asymmetric(
      TransitionEffect.move(TransitionEdge.BOTTOM)
        .animation({ curve: curves.springMotion(0.36, 1.0) }),
      TransitionEffect.move(TransitionEdge.BOTTOM)
        .animation({ curve: curves.springMotion(0.30, 1.0) })
    );
  }

  /** 底部抽屉背后深色遮罩转场：随抽屉拉起/压回同步淡入淡出。 */
  static bottomDrawerScrimTransition(): TransitionEffect {
    return TransitionEffect.asymmetric(
      TransitionEffect.OPACITY.animation({ duration: 240, curve: Curve.EaseOut }),
      TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseIn })
    );
  }

  // ───────────────────────── 沉浸光感材质（按官方场景规范映射） ─────────────────────────

  static isSupported(): boolean {
    try {
      return uiMaterial.isImmersiveMaterialSupported();
    } catch (_err) {
      return false;
    }
  }

  /**
   * 顶部悬浮组件（标题栏及其耦合的搜索框/分段按钮）→ ULTRA_THIN。
   * 不设置 colorInvert: true，避免系统在浅色背板上反白文本。
   */
  static createUltraThinMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    if (!WhaleTheme.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
      colorInvert: false,
      applyShadow: false,
      lightEffect: null
    });
  }

  /** 沉浸式滚动容器顶部安全内边距（避让状态栏与 HdsNavigation 标题栏） */
  static contentTopInset(topSafeVp: number): number {
    return Math.max(0, topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 8;
  }

  /** 一级 Tab 页底部安全内边距（底部已整合为单条 56vp 一体式居中 Dock，与二级页一致仅预留单行高度） */
  static tabContentBottomInset(bottomSafeVp: number): number {
    return Math.max(WhaleTheme.GAP_MD, bottomSafeVp) + WhaleTheme.TABBAR_HEIGHT + 28;
  }

  /** 二级内容页底部安全内边距（避让悬浮 MiniBar 与系统导航条） */
  static contentBottomInset(bottomSafeVp: number): number {
    return Math.max(WhaleTheme.GAP_MD, bottomSafeVp) + WhaleTheme.TABBAR_HEIGHT + 28;
  }

  /** 底部悬浮组件（底部页签、迷你播控栏）→ THIN；显式禁用中间高光效果 */
  static createThinMaterial(_interactive: boolean = false, materialColor?: ResourceColor): uiMaterial.ImmersiveMaterial | undefined {
    if (!WhaleTheme.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THIN,
      colorInvert: false,
      applyShadow: true,
      interactive: false,
      lightEffect: null,
      materialColor: materialColor
    });
  }

  /** 常驻内容层之上的普通浮层 → REGULAR；显式禁用中间高光效果 */
  static createRegularMaterial(_interactive: boolean = false, materialColor?: ResourceColor): uiMaterial.ImmersiveMaterial | undefined {
    if (!WhaleTheme.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.REGULAR,
      colorInvert: false,
      applyShadow: true,
      interactive: false,
      lightEffect: null,
      materialColor: materialColor
    });
  }

  /** 底部可交互悬浮胶囊快捷预设（THIN + 形变 + 触控光感） */
  static createInteractiveThinMaterial(materialColor?: ResourceColor): uiMaterial.ImmersiveMaterial | undefined {
    return WhaleTheme.createThinMaterial(true, materialColor);
  }

  /** 普通浮层可交互快捷预设（REGULAR + 形变 + 触控光感） */
  static createInteractiveRegularMaterial(materialColor?: ResourceColor): uiMaterial.ImmersiveMaterial | undefined {
    return WhaleTheme.createRegularMaterial(true, materialColor);
  }

  /** 默认沉浸光感强度：跟随系统自适应（符合 PC/2in1 与多档算力设备推荐）；默认材质厚度：常规 */
  static readonly DEFAULT_MATERIAL_LEVEL: AppMaterialLevel = 'adaptive';
  static readonly DEFAULT_IMMERSIVE_STYLE: AppImmersiveStyle = 'regular';
  private static cachedSupportsImmersiveHds: boolean | null = null;

  /** 查询设备是否支持 HDS IMMERSIVE 材质（按官方指南在自定义档位前调用，结果进程级缓存）。 */
  static supportsHdsImmersive(): boolean {
    if (WhaleTheme.cachedSupportsImmersiveHds !== null) {
      return WhaleTheme.cachedSupportsImmersiveHds;
    }
    try {
      const types: Array<hdsMaterial.MaterialType> = hdsMaterial.getSystemMaterialTypes();
      WhaleTheme.cachedSupportsImmersiveHds = types.indexOf(hdsMaterial.MaterialType.IMMERSIVE) >= 0;
    } catch (_err) {
      WhaleTheme.cachedSupportsImmersiveHds = false;
    }
    return WhaleTheme.cachedSupportsImmersiveHds;
  }

  /** 解析 HdsNavigation/HdsNavDestination 标题栏沉浸光感参数，自动做设备能力校验与降级。 */
  static resolveHdsMaterialEffect(level: AppMaterialLevel): HdsMaterialEffectConfig {
    if (level === 'adaptive') {
      return {
        materialType: hdsMaterial.MaterialType.ADAPTIVE,
        materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
      };
    }
    if (!WhaleTheme.supportsHdsImmersive()) {
      return {
        materialType: hdsMaterial.MaterialType.ADAPTIVE,
        materialLevel: hdsMaterial.MaterialLevel.SMOOTH
      };
    }
    if (level === 'exquisite') {
      return {
        materialType: hdsMaterial.MaterialType.IMMERSIVE,
        materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
      };
    }
    if (level === 'smooth') {
      return {
        materialType: hdsMaterial.MaterialType.IMMERSIVE,
        materialLevel: hdsMaterial.MaterialLevel.SMOOTH
      };
    }
    return {
      materialType: hdsMaterial.MaterialType.IMMERSIVE,
      materialLevel: hdsMaterial.MaterialLevel.GENTLE
    };
  }
  static readonly MATERIAL_COMPONENT_KEYS: AppMaterialComponentKey[] = [
    'dock',
    'titlebar',
    'multiSelectBar',
    'menu',
    'sheet',
    'card'
  ];
  /** 前端外观主题列表中展示的可调组件键（包含内容卡片在内的全部 6 类组件）。 */
  static readonly VISIBLE_MATERIAL_COMPONENT_KEYS: AppMaterialComponentKey[] = [
    'dock',
    'titlebar',
    'multiSelectBar',
    'menu',
    'sheet',
    'card'
  ];

  static defaultComponentMaterials(): Record<string, ComponentMaterialConfig> {
    const map: Record<string, ComponentMaterialConfig> = {};
    for (let i = 0; i < WhaleTheme.MATERIAL_COMPONENT_KEYS.length; i++) {
      const k = WhaleTheme.MATERIAL_COMPONENT_KEYS[i];
      map[k] = {
        materialLevel: WhaleTheme.DEFAULT_MATERIAL_LEVEL,
        immersiveStyle: WhaleTheme.DEFAULT_IMMERSIVE_STYLE
      };
    }
    return map;
  }

  static componentMaterialLabel(key: AppMaterialComponentKey): string {
    switch (key) {
      case 'titlebar':
        return '操作按钮';
      case 'dock':
        return '底部播控栏';
      case 'multiSelectBar':
        return '多选操作栏';
      case 'menu':
        return '弹出菜单';
      case 'sheet':
        return '半模态面板';
      case 'card':
        return '内容卡片';
    }
  }

  static componentTierSummary(key: AppMaterialComponentKey): string {
    const cfg = WhaleTheme.getComponentConfig(key);
    const levelShort = WhaleTheme.materialLevelLabel(cfg.materialLevel);
    const styleShort = WhaleTheme.immersiveStyleLabel(cfg.immersiveStyle);
    return `${levelShort} · ${styleShort}`;
  }

  static getComponentConfig(key: AppMaterialComponentKey): ComponentMaterialConfig {
    const stored = AppStorage.get<Record<string, ComponentMaterialConfig>>('wm_componentMaterials');
    if (stored !== undefined && stored !== null) {
      const entry = stored[key];
      if (entry !== undefined && entry !== null) {
        return entry;
      }
    }
    return {
      materialLevel: WhaleTheme.DEFAULT_MATERIAL_LEVEL,
      immersiveStyle: WhaleTheme.DEFAULT_IMMERSIVE_STYLE
    };
  }

  static createComponentMaterial(
    key: AppMaterialComponentKey,
    applyShadow: boolean = true
  ): uiMaterial.ImmersiveMaterial | undefined {
    const cfg = WhaleTheme.getComponentConfig(key);
    return WhaleTheme.createMaterialForStyle(cfg.immersiveStyle, applyShadow);
  }

  /**
   * HarmonyOS 7（API 26）原生 `.systemMaterial(ImmersiveMaterial)` 仅对弹窗类（Menu/Sheet/Dialog）、
   * 基础交互控件（Slider/Toggle/Select）及系统 Navigation.titleBar / Tabs.TabBar 生效，
   * 挂在普通自定义容器（Row/Column/Stack/Button）上不仅无效，还会清空原有底色、边框与阴影。
   * 因此自定义悬浮/卡片组件统一由下述 GPU `backgroundEffect` + 描边 + 阴影驱动，确保两项参数均真实可见且实时响应。
   */
  private static resolveEffectiveMaterialLevel(level: AppMaterialLevel): 'exquisite' | 'gentle' | 'smooth' {
    if (level === 'exquisite' || level === 'gentle' || level === 'smooth') {
      return level;
    }
    try {
      const globalLevel = uiMaterial.getGlobalMaterialLevel();
      if (globalLevel === uiMaterial.MaterialLevel.EXQUISITE) {
        return 'exquisite';
      }
      if (globalLevel === uiMaterial.MaterialLevel.SMOOTH) {
        return 'smooth';
      }
    } catch (_err) {
      // ignore fallback to gentle
    }
    return 'gentle';
  }

  private static hexWithAlpha(alpha: number, rgbHex: string): string {
    const clamped = Math.max(0.05, Math.min(0.98, alpha));
    const byteVal = Math.round(clamped * 255);
    const hex = byteVal.toString(16).toUpperCase().padStart(2, '0');
    return `#${hex}${rgbHex}`;
  }

  static createComponentBackgroundEffect(
    key: AppMaterialComponentKey,
    isDarkMode: boolean
  ): BackgroundEffectOptions {
    const cfg = WhaleTheme.getComponentConfig(key);
    const lvl = WhaleTheme.resolveEffectiveMaterialLevel(cfg.materialLevel);

    let radius = 34;
    let baseAlphaLight = 0.72;
    let baseAlphaDark = 0.66;
    switch (cfg.immersiveStyle) {
      case 'ultra_thin':
        radius = 12;
        baseAlphaLight = 0.40;
        baseAlphaDark = 0.34;
        break;
      case 'thin':
        radius = 22;
        baseAlphaLight = 0.56;
        baseAlphaDark = 0.50;
        break;
      case 'thick':
        radius = 48;
        baseAlphaLight = 0.84;
        baseAlphaDark = 0.80;
        break;
      case 'ultra_thick':
        radius = 64;
        baseAlphaLight = 0.93;
        baseAlphaDark = 0.91;
        break;
      case 'regular':
      default:
        radius = 34;
        baseAlphaLight = 0.72;
        baseAlphaDark = 0.66;
        break;
    }

    let alphaDelta = 0;
    let saturation = isDarkMode ? 1.20 : 1.24;
    let brightness = isDarkMode ? 0.95 : 1.03;
    if (lvl === 'exquisite') {
      alphaDelta = -0.07;
      saturation = isDarkMode ? 1.42 : 1.50;
      brightness = isDarkMode ? 0.96 : 1.06;
    } else if (lvl === 'smooth') {
      alphaDelta = 0.08;
      saturation = 1.02;
      brightness = isDarkMode ? 0.94 : 1.00;
    }

    const finalAlpha = (isDarkMode ? baseAlphaDark : baseAlphaLight) + alphaDelta;
    const rgbHex = isDarkMode ? '1E2024' : 'FFFFFF';
    return {
      radius: radius,
      saturation: saturation,
      brightness: brightness,
      color: WhaleTheme.hexWithAlpha(finalAlpha, rgbHex),
      // 跟随窗口激活态开关实时模糊，避免平板/2in1 失焦窗口持续全帧模糊耗电
      policy: BlurStyleActivePolicy.FOLLOWS_WINDOW_ACTIVE_STATE
    };
  }

  static createComponentBorder(
    key: AppMaterialComponentKey,
    isDarkMode: boolean
  ): BorderOptions {
    const cfg = WhaleTheme.getComponentConfig(key);
    const lvl = WhaleTheme.resolveEffectiveMaterialLevel(cfg.materialLevel);
    if (isDarkMode) {
      if (lvl === 'exquisite') {
        return { width: 1.0, color: '#3BFFFFFF' };
      }
      if (lvl === 'smooth') {
        return { width: 0.5, color: '#14FFFFFF' };
      }
      return { width: 0.75, color: '#24FFFFFF' };
    }
    if (lvl === 'exquisite') {
      return { width: 1.0, color: '#24000000' };
    }
    if (lvl === 'smooth') {
      return { width: 0.5, color: '#0F000000' };
    }
    return { width: 0.75, color: '#17000000' };
  }

  static createComponentShadow(
    key: AppMaterialComponentKey,
    isDarkMode: boolean
  ): ShadowOptions {
    const cfg = WhaleTheme.getComponentConfig(key);
    const lvl = WhaleTheme.resolveEffectiveMaterialLevel(cfg.materialLevel);

    let baseRadius = 18;
    let baseOffsetY = 6;
    switch (cfg.immersiveStyle) {
      case 'ultra_thin':
        baseRadius = 10;
        baseOffsetY = 3;
        break;
      case 'thin':
        baseRadius = 14;
        baseOffsetY = 5;
        break;
      case 'thick':
        baseRadius = 22;
        baseOffsetY = 8;
        break;
      case 'ultra_thick':
        baseRadius = 26;
        baseOffsetY = 10;
        break;
      case 'regular':
      default:
        baseRadius = 18;
        baseOffsetY = 6;
        break;
    }

    let scale = 1.0;
    let color: string = isDarkMode ? '#58000000' : '#18000000';
    if (lvl === 'exquisite') {
      scale = 1.15;
      color = isDarkMode ? '#78000000' : '#24000000';
    } else if (lvl === 'smooth') {
      scale = 0.65;
      color = isDarkMode ? '#38000000' : '#10000000';
    }

    return {
      radius: Math.round(baseRadius * scale),
      color: color,
      offsetY: Math.round(baseOffsetY * scale)
    };
  }

  /** 非常驻、可能在任意位置弹出（菜单、气泡）→ 读取「弹出菜单」组件独立材质配置 */
  static createThickMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    return WhaleTheme.createComponentMaterial('menu', true);
  }

  /** 按用户配置的材质样式构造原生 ImmersiveMaterial，用于设置预览与动态切换。 */
  static toUiImmersiveStyle(style: AppImmersiveStyle): uiMaterial.ImmersiveStyle {
    switch (style) {
      case 'ultra_thin':
        return uiMaterial.ImmersiveStyle.ULTRA_THIN;
      case 'regular':
        return uiMaterial.ImmersiveStyle.REGULAR;
      case 'thick':
        return uiMaterial.ImmersiveStyle.THICK;
      case 'ultra_thick':
        return uiMaterial.ImmersiveStyle.ULTRA_THICK;
      case 'thin':
      default:
        return uiMaterial.ImmersiveStyle.THIN;
    }
  }

  static createMaterialForStyle(
    style: AppImmersiveStyle,
    applyShadow: boolean = true
  ): uiMaterial.ImmersiveMaterial | undefined {
    if (!WhaleTheme.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: WhaleTheme.toUiImmersiveStyle(style),
      colorInvert: false,
      applyShadow: applyShadow,
      lightEffect: null
    });
  }

  /** 半模态、弹出框（面积大、内容丰富）→ 读取「半模态面板」组件独立材质配置 */
  static createUltraThickMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    return WhaleTheme.createComponentMaterial('sheet', true);
  }

  // ───────────────────────── 工具方法 ─────────────────────────

  /**
   * 为播放详情页派生深邃饱满的海洋/宝石色调专辑氛围光晕。
   * 官方未提供「播放页背景」规范（本地镜像无 now-playing 章节），此处为项目自定方案：
   * 固定深色背板可保证白色歌词与控制图标在系统浅色/深色模式下均满足 ≥5:1 对比度。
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
    return WhaleTheme.formatDurationMs(secValue * 1000);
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
    switch (quality.trim().toLowerCase()) {
      case 'master':
        return '臻品母带';
      case 'atmos_plus':
      case 'atmosplus':
        return '臻品全景声';
      case 'atmos':
      case 'spatial':
        return '全景声';
      case 'hires':
      case 'hi-res':
        return 'Hi-Res';
      case 'flac24bit':
        return 'Hi-Res 24bit';
      case 'flac':
        return '无损 FLAC';
      case '320k':
        return '极高 320k';
      case '192k':
        return '高品质 192k';
      case '128k':
        return '标准 128k';
      case 'local':
        return '本地无损';
      case 'low':
        return '标准';
      case 'standard':
        return '高品质';
      case 'high':
        return '极高';
      case 'super':
        return '无损';
      default:
        return quality.toUpperCase();
    }
  }

  static themeModeLabel(mode: AppThemeMode): string {
    switch (mode) {
      case 'light':
        return '浅色模式';
      case 'dark':
        return '深色模式';
      default:
        return '跟随系统';
    }
  }

  static materialLevelLabel(level: AppMaterialLevel): string {
    switch (level) {
      case 'exquisite':
        return '强档';
      case 'gentle':
        return '均衡档';
      case 'smooth':
        return '弱档';
      default:
        return '跟随系统';
    }
  }

  static immersiveStyleLabel(style: AppImmersiveStyle): string {
    switch (style) {
      case 'ultra_thin':
        return '超薄';
      case 'regular':
        return '常规';
      case 'thick':
        return '较厚';
      case 'ultra_thick':
        return '超厚';
      case 'thin':
      default:
        return '轻薄';
    }
  }

  static qualityShortBadge(quality: string): string {
    switch (quality.trim().toLowerCase()) {
      case 'master':
        return '母带';
      case 'atmos_plus':
      case 'atmosplus':
        return '臻品全景声';
      case 'atmos':
      case 'spatial':
        return '全景声';
      case 'hires':
      case 'hi-res':
        return 'Hi-Res';
      case 'flac24bit':
        return '24bit';
      case 'flac':
        return 'FLAC';
      case '320k':
        return '320k';
      case '192k':
        return '192k';
      case '128k':
        return '128k';
      case 'local':
        return '本地';
      case 'low':
        return '标准';
      case 'standard':
        return '高品质';
      case 'high':
        return '极高';
      case 'super':
        return '无损';
      default:
        return quality.toUpperCase();
    }
  }

  static resolvedQualityBadge(
    qualityLabel?: string,
    qualityId?: string,
    coarseQuality?: string
  ): string {
    if (qualityLabel !== undefined && qualityLabel.trim().length > 0) {
      return qualityLabel.trim();
    }
    if (qualityId !== undefined && qualityId.trim().length > 0) {
      return WhaleTheme.qualityLabel(qualityId);
    }
    if (coarseQuality !== undefined && coarseQuality.trim().length > 0) {
      return WhaleTheme.qualityLabel(coarseQuality);
    }
    return '自动识别';
  }

  /**
   * 将当前实际生效音质映射为播放页底部按钮的专属视觉徽章（文字 + 深浅色自适应色彩层级），
   * 使母带 / 全景声 / Hi-Res / 24bit / SQ / HQ / 高品 / 标准 / 本地一眼可辨。
   */
  static qualityIconVisual(
    qualityId?: string,
    coarseQuality?: string,
    isLocal: boolean = false,
    isDark: boolean = true
  ): QualityIconVisual {
    // 真实音质优先：即使命中流缓存或已下载本地文件，也优先展示真实音质档位；仅在无有效档位时兜底显示「本地」。
    const rawId = (qualityId ?? '').trim().toLowerCase();
    const key = (rawId.length > 0 && rawId !== 'local')
      ? rawId
      : (coarseQuality ?? '').trim().toLowerCase();

    switch (key) {
      case 'master':
        return isDark
          ? { badge: '母带', fgColor: '#F6C85F', borderColor: '#E0F6C85F', bgColor: '#26F6C85F', fontSize: 10 }
          : { badge: '母带', fgColor: '#B45309', borderColor: '#C8B45309', bgColor: '#1FB45309', fontSize: 10 };
      case 'atmos_plus':
      case 'atmosplus':
        return isDark
          ? { badge: '全景+', fgColor: '#93C5FD', borderColor: '#E093C5FD', bgColor: '#2693C5FD', fontSize: 10 }
          : { badge: '全景+', fgColor: '#1D4ED8', borderColor: '#C81D4ED8', bgColor: '#1A1D4ED8', fontSize: 10 };
      case 'atmos':
      case 'atmos_2':
      case 'spatial':
        return isDark
          ? { badge: '全景', fgColor: '#67E8F9', borderColor: '#D967E8F9', bgColor: '#2267E8F9', fontSize: 10 }
          : { badge: '全景', fgColor: '#0369A1', borderColor: '#C80369A1', bgColor: '#1A0369A1', fontSize: 10 };
      case 'hires':
      case 'hi-res':
      case 'hi_res':
        return isDark
          ? { badge: 'HR', fgColor: '#FBBF24', borderColor: '#E0FBBF24', bgColor: '#24FBBF24', fontSize: 10 }
          : { badge: 'HR', fgColor: '#B45309', borderColor: '#C8B45309', bgColor: '#1AB45309', fontSize: 10 };
      case 'flac24bit':
      case 'sq24':
      case 'hr':
        return isDark
          ? { badge: '24b', fgColor: '#FDE68A', borderColor: '#D9FDE68A', bgColor: '#20FDE68A', fontSize: 10 }
          : { badge: '24b', fgColor: '#92400E', borderColor: '#B892400E', bgColor: '#1A92400E', fontSize: 10 };
      case 'flac':
      case 'super':
      case 'lossless':
      case 'sq':
        return isDark
          ? { badge: 'SQ', fgColor: '#6EE7B7', borderColor: '#D96EE7B7', bgColor: '#206EE7B7', fontSize: 10 }
          : { badge: 'SQ', fgColor: '#047857', borderColor: '#C8047857', bgColor: '#18047857', fontSize: 10 };
      case '320k':
      case 'high':
      case 'hq':
        return isDark
          ? { badge: 'HQ', fgColor: '#BAE6FD', borderColor: '#CCBAE6FD', bgColor: '#1ABAE6FD', fontSize: 10 }
          : { badge: 'HQ', fgColor: '#0A66FF', borderColor: '#B80A66FF', bgColor: '#160A66FF', fontSize: 10 };
      case '192k':
      case 'standard':
        return isDark
          ? { badge: '高品', fgColor: '#E5FFFFFF', borderColor: '#B8FFFFFF', bgColor: '#14FFFFFF', fontSize: 10 }
          : { badge: '高品', fgColor: '#1F2937', borderColor: '#8C1F2937', bgColor: '#101F2937', fontSize: 10 };
      case '128k':
      case 'low':
        return isDark
          ? { badge: '标准', fgColor: '#B8FFFFFF', borderColor: '#8CFFFFFF', bgColor: '#10FFFFFF', fontSize: 10 }
          : { badge: '标准', fgColor: '#4B5563', borderColor: '#7A4B5563', bgColor: '#0E4B5563', fontSize: 10 };
      default:
        if (isLocal) {
          return isDark
            ? { badge: '本地', fgColor: '#86EFAC', borderColor: '#CC86EFAC', bgColor: '#1F86EFAC', fontSize: 10 }
            : { badge: '本地', fgColor: '#047857', borderColor: '#B8047857', bgColor: '#1A047857', fontSize: 10 };
        }
        return isDark
          ? { badge: '音质', fgColor: '#CCFFFFFF', borderColor: '#99FFFFFF', bgColor: '#12FFFFFF', fontSize: 10 }
          : { badge: '音质', fgColor: '#374151', borderColor: '#80374151', bgColor: '#0F374151', fontSize: 10 };
    }
  }
}
