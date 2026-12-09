import { AppMaterialComponentKey, WhaleTheme } from '../../theme/WhaleTheme';

export type SettingsSectionKey =
  | 'platforms'
  | 'lx_sources'
  | 'playback'
  | 'download'
  | 'cache'
  | 'lan_sync'
  | 'backup'
  | 'appearance'
  | 'about';

export interface SettingsNavParam {
  initialTab?: number;
}

export interface SettingsSectionParam {
  section: SettingsSectionKey;
  title: string;
}

export interface AppearanceComponentParam {
  componentKey: AppMaterialComponentKey;
  title: string;
}

/**
 * 独立设置项行组件：使用 `@Prop` 按组件属性传递文案，确保选中菜单项后响应式刷新右侧当前值；
 * 外层统一提供 `accessibilityGroup(true)` 以合并语音朗读焦点的标题与值文本。
 */
@Component
export struct SettingMenuRowView {
  @Prop title: string = '';
  @Prop valueText: string = '';
  @Prop subtitle: string = '';

  build() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(WhaleTheme.BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(WhaleTheme.TEXT_PRIMARY)
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(WhaleTheme.BODY_S)
            .fontColor(WhaleTheme.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Row({ space: 4 }) {
        Text(this.valueText)
          .fontSize(WhaleTheme.BODY_M)
          .fontColor(WhaleTheme.TEXT_SECONDARY)
          .maxLines(1)
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([WhaleTheme.TEXT_MUTED])
          .accessibilityLevel('no')
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 54 })
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    .accessibilityGroup(true)
    .accessibilityText(this.valueText.length > 0 ? `${this.title}，${this.valueText}` : this.title)
  }
}
