import { fileIo } from '@kit.CoreFileKit';
import { effectKit } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';

/**
 * 播放页双缓冲柔焦流光背景：
 * - 将封面图下采样至 128×128 后通过 `effectKit` 一次性生成静态模糊 `PixelMap`；
 * - 切歌期间保持旧封面可见，待新封面生成后采用双槽乒乓（Slot A / Slot B）做 680ms 连续交叉淡入，
 *   同时兜底渐变背景色也支持平滑过渡，彻底消除切歌瞬间的黑屏/闪烁感；
 * - 过渡结束后安全释放旧 `PixelMap` 显存，避免连切泄漏或误释放。
 */
@Component
export struct NowPlayingBlurBackdrop {
  @Prop @Watch('onParamsChanged') artworkUrl: string = '';
  @Prop isDarkMode: boolean = false;
  @Prop @Watch('onHaloColorChanged') haloColor: string = '#1C3B6E';

  @State private slotAPixelMap: image.PixelMap | null = null;
  @State private slotBPixelMap: image.PixelMap | null = null;
  @State private slotAOpacity: number = 0;
  @State private slotBOpacity: number = 0;
  @State private slotAZIndex: number = 1;
  @State private slotBZIndex: number = 0;
  @State private coverLayerOpacity: number = 0;

  @State private fallbackHaloA: string = '#1C3B6E';
  @State private fallbackHaloB: string = '#1C3B6E';
  @State private fallbackBOpacity: number = 0;
  @State private fallbackZIndex: number = 1;

  private activeSlot: 'A' | 'B' | null = null;
  private activeFallbackSlot: 'A' | 'B' = 'A';
  private lastLoadedUrl: string = '';
  private loadSeq: number = 0;
  private fadeTimerId: number = -1;
  private releaseTimerId: number = -1;
  private fallbackTimerId: number = -1;

  aboutToAppear(): void {
    this.fallbackHaloA = this.haloColor;
    this.fallbackHaloB = this.haloColor;
    this.scheduleBlurLoad();
  }

  aboutToDisappear(): void {
    this.loadSeq++;
    this.clearCoverTimers();
    if (this.fallbackTimerId >= 0) {
      clearTimeout(this.fallbackTimerId);
      this.fallbackTimerId = -1;
    }
    this.releaseSlot('A');
    this.releaseSlot('B');
    this.activeSlot = null;
  }

  onParamsChanged(): void {
    const trimmed = this.artworkUrl.trim();
    if (trimmed !== this.lastLoadedUrl) {
      this.scheduleBlurLoad();
    }
  }

  onHaloColorChanged(): void {
    const nextColor = this.haloColor;
    if (this.fallbackTimerId >= 0) {
      clearTimeout(this.fallbackTimerId);
      this.fallbackTimerId = -1;
    }
    if (this.activeFallbackSlot === 'A') {
      this.fallbackHaloB = nextColor;
      this.fallbackZIndex = 2;
      this.fallbackBOpacity = 0;
      this.fallbackTimerId = setTimeout(() => {
        this.fallbackTimerId = -1;
        this.getUIContext().animateTo({ duration: 680, curve: Curve.EaseInOut }, () => {
          this.fallbackBOpacity = 1;
        });
        this.activeFallbackSlot = 'B';
      }, 16);
    } else {
      this.fallbackHaloA = nextColor;
      this.fallbackZIndex = 0;
      this.fallbackTimerId = setTimeout(() => {
        this.fallbackTimerId = -1;
        this.getUIContext().animateTo({ duration: 680, curve: Curve.EaseInOut }, () => {
          this.fallbackBOpacity = 0;
        });
        this.activeFallbackSlot = 'A';
      }, 16);
    }
  }

  private clearCoverTimers(): void {
    if (this.fadeTimerId >= 0) {
      clearTimeout(this.fadeTimerId);
      this.fadeTimerId = -1;
    }
    if (this.releaseTimerId >= 0) {
      clearTimeout(this.releaseTimerId);
      this.releaseTimerId = -1;
    }
  }

  private releasePixelMapSafe(pm: image.PixelMap | null): void {
    if (pm !== null) {
      try {
        pm.release();
      } catch (_err) {
        // 忽略已释放句柄
      }
    }
  }

  private releaseSlot(slot: 'A' | 'B'): void {
    if (slot === 'A') {
      const old = this.slotAPixelMap;
      this.slotAPixelMap = null;
      this.slotAOpacity = 0;
      this.releasePixelMapSafe(old);
    } else {
      const old = this.slotBPixelMap;
      this.slotBPixelMap = null;
      this.slotBOpacity = 0;
      this.releasePixelMapSafe(old);
    }
  }

  private scheduleBlurLoad(): void {
    const targetUrl = this.artworkUrl.trim();
    this.lastLoadedUrl = targetUrl;
    const seq = ++this.loadSeq;
    if (targetUrl.length === 0) {
      this.fadeOutCoverToFallback(seq);
      return;
    }
    void this.generateBlurredPixelMap(targetUrl, seq);
  }

  private fadeOutCoverToFallback(seq: number): void {
    this.clearCoverTimers();
    if (this.activeSlot === null && this.slotAPixelMap === null && this.slotBPixelMap === null) {
      this.coverLayerOpacity = 0;
      return;
    }
    this.getUIContext().animateTo({ duration: 680, curve: Curve.EaseInOut }, () => {
      this.coverLayerOpacity = 0;
    });
    this.releaseTimerId = setTimeout(() => {
      this.releaseTimerId = -1;
      if (seq !== this.loadSeq) {
        return;
      }
      this.releaseSlot('A');
      this.releaseSlot('B');
      this.activeSlot = null;
    }, 740);
  }

  private commitNewPixelMap(newPm: image.PixelMap, seq: number): void {
    if (seq !== this.loadSeq) {
      this.releasePixelMapSafe(newPm);
      return;
    }
    this.clearCoverTimers();

    // 首次展示直接以新图淡入；后续切歌采用双槽叠加（旧图保持不透明垫底，新图置顶 0->1 淡入）避免中段亮度塌陷
    const incomingSlot: 'A' | 'B' = this.activeSlot === 'A' ? 'B' : 'A';
    const outgoingSlot: 'A' | 'B' | null = this.activeSlot;

    if (incomingSlot === 'A') {
      const stale = this.slotAPixelMap;
      this.slotAPixelMap = newPm;
      this.releasePixelMapSafe(stale);
      this.slotAZIndex = 2;
      this.slotBZIndex = 1;
      this.slotAOpacity = 0;
      if (outgoingSlot === null) {
        this.coverLayerOpacity = 1;
      }
    } else {
      const stale = this.slotBPixelMap;
      this.slotBPixelMap = newPm;
      this.releasePixelMapSafe(stale);
      this.slotBZIndex = 2;
      this.slotAZIndex = 1;
      this.slotBOpacity = 0;
      if (outgoingSlot === null) {
        this.coverLayerOpacity = 1;
      }
    }

    this.activeSlot = incomingSlot;

    // 延迟一帧等待新 Image 节点上树后再触发透明度动画，确保首帧完整插值
    this.fadeTimerId = setTimeout(() => {
      this.fadeTimerId = -1;
      if (seq !== this.loadSeq) {
        return;
      }
      this.getUIContext().animateTo({ duration: 680, curve: Curve.EaseInOut }, () => {
        this.coverLayerOpacity = 1;
        if (incomingSlot === 'A') {
          this.slotAOpacity = 1;
        } else {
          this.slotBOpacity = 1;
        }
      });

      if (outgoingSlot !== null) {
        this.releaseTimerId = setTimeout(() => {
          this.releaseTimerId = -1;
          if (seq !== this.loadSeq || this.activeSlot !== incomingSlot) {
            return;
          }
          this.releaseSlot(outgoingSlot);
        }, 740);
      }
    }, 16);
  }

  private async loadImageBuffer(url: string): Promise<ArrayBuffer | null> {
    if (url.startsWith('http://') || url.startsWith('https://')) {
      const req = http.createHttp();
      try {
        const resp = await req.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          connectTimeout: 8000,
          readTimeout: 8000
        });
        if (resp.responseCode >= 200 && resp.responseCode < 300 && resp.result instanceof ArrayBuffer) {
          return resp.result;
        }
        return null;
      } catch (_err) {
        return null;
      } finally {
        req.destroy();
      }
    }
    // 本地封面路径（去掉 file:// 前缀）
    const localPath = url.startsWith('file://') ? url.slice(7) : url;
    let fd: fileIo.File | null = null;
    try {
      const st = await fileIo.stat(localPath);
      if (st.size <= 0 || st.size > 16 * 1024 * 1024) {
        return null;
      }
      fd = await fileIo.open(localPath, fileIo.OpenMode.READ_ONLY);
      const buf = new ArrayBuffer(st.size);
      await fileIo.read(fd.fd, buf);
      return buf;
    } catch (_err) {
      return null;
    } finally {
      if (fd !== null) {
        try {
          await fileIo.close(fd.fd);
        } catch (_e) {
          // 忽略关闭异常
        }
      }
    }
  }

  private async generateBlurredPixelMap(url: string, seq: number): Promise<void> {
    const buffer = await this.loadImageBuffer(url);
    if (seq !== this.loadSeq) {
      return;
    }
    if (buffer === null) {
      this.fadeOutCoverToFallback(seq);
      return;
    }

    let imgSource: image.ImageSource | null = null;
    let srcPm: image.PixelMap | null = null;
    try {
      imgSource = image.createImageSource(buffer);
      srcPm = await imgSource.createPixelMap({
        desiredSize: { width: 128, height: 128 }
      });
      const blurred = await effectKit.createEffect(srcPm).blur(24).getEffectPixelMap();
      if (seq !== this.loadSeq) {
        this.releasePixelMapSafe(blurred);
        return;
      }
      this.commitNewPixelMap(blurred, seq);
    } catch (_err) {
      if (seq === this.loadSeq) {
        this.fadeOutCoverToFallback(seq);
      }
    } finally {
      if (srcPm !== null) {
        this.releasePixelMapSafe(srcPm);
      }
      if (imgSource !== null) {
        try {
          await imgSource.release();
        } catch (_e) {
          // 忽略
        }
      }
    }
  }

  build() {
    Stack() {
      // 1. 兜底纯色底板
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.isDarkMode ? '#0A0C12' : '#EEF2F7')

      // 2. 双层渐变流光兜底（封面无图或加载失败时也做平滑渐变切换）
      Stack() {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 170,
            colors: this.isDarkMode
              ? [[this.fallbackHaloA, 0.0], ['#141824', 0.56], ['#090B12', 1.0]]
              : [['#DCE9FA', 0.0], ['#EEF3FA', 0.52], ['#F4F6FA', 1.0]]
          })
          .zIndex(1)

        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 170,
            colors: this.isDarkMode
              ? [[this.fallbackHaloB, 0.0], ['#141824', 0.56], ['#090B12', 1.0]]
              : [['#DCE9FA', 0.0], ['#EEF3FA', 0.52], ['#F4F6FA', 1.0]]
          })
          .opacity(this.fallbackBOpacity)
          .zIndex(this.fallbackZIndex)
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)

      // 3. 双缓冲封面模糊层：外层统一控制饱和度与整体透明度，内部双 Image 交叉淡入无亮度塌陷
      Stack() {
        if (this.slotAPixelMap !== null) {
          Image(this.slotAPixelMap)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .scale({ x: 1.35, y: 1.35 })
            .opacity(this.slotAOpacity)
            .zIndex(this.slotAZIndex)
            .hitTestBehavior(HitTestMode.None)
        }
        if (this.slotBPixelMap !== null) {
          Image(this.slotBPixelMap)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .scale({ x: 1.35, y: 1.35 })
            .opacity(this.slotBOpacity)
            .zIndex(this.slotBZIndex)
            .hitTestBehavior(HitTestMode.None)
        }
      }
      .width('100%')
      .height('100%')
      .saturate(this.isDarkMode ? 1.25 : 1.18)
      .opacity((this.isDarkMode ? 0.58 : 0.34) * this.coverLayerOpacity)
      .renderGroup(true)
      .hitTestBehavior(HitTestMode.None)

      // 4. 深浅色对比度保护柔雾层：确保任意封面亮度下文字与控件始终清晰可读
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: this.isDarkMode
            ? [['#5C0A0D14', 0.0], ['#9E0C0F18', 0.52], ['#E6090B12', 1.0]]
            : [['#94FFFFFF', 0.0], ['#C7F2F5FA', 0.52], ['#EBF2F5FA', 1.0]]
        })
        .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .accessibilityLevel('no')
  }
}
