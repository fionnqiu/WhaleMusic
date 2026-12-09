import { SmoothCorner } from '../theme/SmoothCorner';
import { WhaleTheme } from '../theme/WhaleTheme';
import { G2ClipBox } from './G2Container';

/**
 * 全端统一空状态组件：64vp G2 图标方块 + 主标题 + 辅助说明 + 可选主操作按钮。
 */
@Component
export struct EmptyStateView {
  @Prop icon: Resource = $r('sys.symbol.music_note_list');
  @Prop title: string = '暂无内容';
  @Prop subtitle: string = '';
  @Prop actionTitle: string = '';
  onAction?: () => void;

  build() {
    Column({ space: 12 }) {
      Column() {
        SymbolGlyph(this.icon)
          .fontSize(28)
          .fontColor([WhaleTheme.ACCENT_PRIMARY])
      }
      .width(64)
      .height(64)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(WhaleTheme.ACCENT_SOFT)
      .borderRadius(WhaleTheme.RADIUS_MD)
      .clipShape(SmoothCorner.createClipShape(64, 64, WhaleTheme.RADIUS_MD))
      .accessibilityLevel('no')

      Text(this.title)
        .fontSize(WhaleTheme.SUBTITLE_M)
        .fontWeight(FontWeight.Bold)
        .fontColor(WhaleTheme.TEXT_PRIMARY)
        .textAlign(TextAlign.Center)

      if (this.subtitle.length > 0) {
        Text(this.subtitle)
          .fontSize(WhaleTheme.BODY_S)
          .lineHeight(18)
          .fontColor(WhaleTheme.TEXT_SECONDARY)
          .textAlign(TextAlign.Center)
          .constraintSize({ maxWidth: 280 })
      }

      if (this.actionTitle.length > 0 && this.onAction !== undefined) {
        Column() {
          G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
            Button(this.actionTitle)
              .height(44)
              .padding({ left: 26, right: 26 })
              .fontSize(WhaleTheme.BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
              .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
              .borderRadius(WhaleTheme.RADIUS_LG)
              .onClick(() => {
                if (this.onAction !== undefined) {
                  this.onAction();
                }
              })
          }
        }
        .margin({ top: 4 })
      }
    }
    .width('100%')
    .padding(24)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }
}
