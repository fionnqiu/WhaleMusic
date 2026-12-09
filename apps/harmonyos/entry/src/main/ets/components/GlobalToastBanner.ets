import { WhaleTheme } from '../theme/WhaleTheme';
import { WhaleStore } from '../state/WhaleStore';

/**
 * 全局顶部悬浮消息胶囊（Toast 通知）：
 * - 非暗底场景优先使用 HarmonyOS 7 沉浸光感 `THICK` 材质（不在支持材质时叠边框/重复阴影）；
 * - 统一采用高度一半的纯半圆胶囊圆角（minHeight 48 -> r=24vp），与 Dock/搜索栏一致。
 */
@Component
export struct GlobalToastBanner {
  @StorageProp('wm_toastMessage') message: string = '';
  @StorageProp('wm_toastType') toastType: string = 'info';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wm_materialRev') materialRev: number = 0;
  @Prop darkOverlay: boolean = false;
  @State private bannerH: number = 48;

  private accentColor(): ResourceColor {
    if (this.toastType === 'error') {
      return WhaleTheme.ACCENT_ROSE;
    }
    if (this.toastType === 'success') {
      return WhaleTheme.ACCENT_EMERALD;
    }
    return WhaleTheme.ACCENT_PRIMARY;
  }

  private badgeGlyph(): Resource {
    if (this.toastType === 'error') {
      return $r('sys.symbol.exclamationmark_circle_fill');
    }
    if (this.toastType === 'success') {
      return $r('sys.symbol.checkmark_circle_fill');
    }
    return $r('sys.symbol.info_circle_fill');
  }

  build() {
    if (this.message.length > 0) {
      Column() {
        Stack({ alignContent: Alignment.Center }) {
          Row({ space: 10 }) {
            SymbolGlyph(this.badgeGlyph())
              .fontSize(18)
              .fontColor([this.accentColor()])

            Text(this.message)
              .fontSize(WhaleTheme.BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.darkOverlay ? '#FFFFFF' : WhaleTheme.TEXT_PRIMARY)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(13)
                .fontColor([this.darkOverlay ? '#B8FFFFFF' : WhaleTheme.TEXT_MUTED])
            }
            .width(40)
            .height(40)
            .accessibilityText('关闭提示')
            .onClick(() => {
              WhaleStore.get().clearToast();
            })
          }
          .padding({ left: 16, right: 6, top: 6, bottom: 6 })
          .backgroundColor(this.darkOverlay ? '#CC182030' : Color.Transparent)
          .backgroundEffect(
            this.darkOverlay
              ? undefined
              : (this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('menu', this.isDarkMode) : undefined)
          )
          .border(
            this.darkOverlay
              ? undefined
              : (this.materialRev >= 0 ? WhaleTheme.createComponentBorder('menu', this.isDarkMode) : undefined)
          )
          .borderRadius(Math.max(24, this.bannerH / 2))
          .constraintSize({ minHeight: 48, maxWidth: WhaleTheme.TOAST_MAX_WIDTH })
          .onAreaChange((_oldVal: Area, newVal: Area) => {
            const h = typeof newVal.height === 'number' ? newVal.height : 0;
            if (h > 0 && Math.abs(h - this.bannerH) > 0.5) {
              this.bannerH = h;
            }
          })
          .onClick(() => {
            WhaleStore.get().clearToast();
          })
        }
        .borderRadius(Math.max(24, this.bannerH / 2))
        .shadow(
          this.darkOverlay
            ? { radius: 18, color: '#26000000', offsetY: 6 }
            : (this.materialRev >= 0 ? WhaleTheme.createComponentShadow('menu', this.isDarkMode) : undefined)
        )
      }
      .width('100%')
      .padding({
        left: 16,
        right: 16,
        top: this.darkOverlay ? 16 : Math.max(12, this.topSafeVp + 6)
      })
      .hitTestBehavior(HitTestMode.Transparent)
      .transition(
        TransitionEffect.OPACITY
          .combine(TransitionEffect.translate({ y: -20 }))
          .animation({ curve: WhaleTheme.SPRING_TRANSITION })
      )
    }
  }
}
