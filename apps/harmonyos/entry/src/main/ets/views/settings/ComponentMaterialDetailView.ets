import {
  AppImmersiveStyle,
  AppMaterialLevel,
  WhaleTheme
} from '../../theme/WhaleTheme';
import { AppBreakpoint } from '../../entryability/EntryAbility';
import { WhaleStore } from '../../state/WhaleStore';
import { MiniPlayerBar } from '../../components/MiniPlayerBar';
import { MultiSelectBottomDock } from '../../components/MultiSelectBars';
import { AppearanceComponentParam, SettingMenuRowView } from './SettingsMenuRows';

/**
 * 外观主题二级页：单个可调组件的沉浸光感强度与材质厚度配置 + 仅当前组件的实时预览效果。
 * 外层使用 `Scroll` 承载内容，避免横屏或小屏设备下溢出裁切。
 */
@Component
export struct ComponentMaterialDetailView {
  @Prop param: AppearanceComponentParam = {
    componentKey: 'dock',
    title: '底部播控栏'
  };

  @StorageProp('wm_materialRev') @Watch('syncFromStore') materialRev: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;

  @State private selectedLevel: AppMaterialLevel = WhaleTheme.DEFAULT_MATERIAL_LEVEL;
  @State private selectedStyle: AppImmersiveStyle = WhaleTheme.DEFAULT_IMMERSIVE_STYLE;
  @State private showPreviewSheet: boolean = false;

  private materialLevelOrder: AppMaterialLevel[] = ['exquisite', 'gentle', 'smooth', 'adaptive'];
  private immersiveStyleOrder: AppImmersiveStyle[] = ['ultra_thin', 'thin', 'regular', 'thick', 'ultra_thick'];

  aboutToAppear(): void {
    this.syncFromStore();
  }

  syncFromStore(): void {
    const cfg = WhaleTheme.getComponentConfig(this.param.componentKey);
    this.selectedLevel = cfg.materialLevel;
    this.selectedStyle = cfg.immersiveStyle;
  }

  private dropdownMenuOptions(): MenuOptions {
    return {
      placement: Placement.BottomRight,
      offset: { x: -12, y: 2 },
      systemMaterial: this.materialRev >= 0 ? WhaleTheme.createComponentMaterial('menu', true) : undefined
    };
  }

  @Builder
  MaterialLevelMenu() {
    Menu() {
      ForEach(this.materialLevelOrder, (level: AppMaterialLevel) => {
        MenuItem({ content: WhaleTheme.materialLevelLabel(level) })
          .selected(this.selectedLevel === level)
          .selectIcon(true)
          .onClick(() => {
            if (this.selectedLevel !== level) {
              this.selectedLevel = level;
              WhaleStore.get().setComponentMaterialLevel(this.param.componentKey, level);
            }
          })
      }, (level: AppMaterialLevel) => level)
    }
  }

  @Builder
  ImmersiveStyleMenu() {
    Menu() {
      ForEach(this.immersiveStyleOrder, (style: AppImmersiveStyle) => {
        MenuItem({ content: WhaleTheme.immersiveStyleLabel(style) })
          .selected(this.selectedStyle === style)
          .selectIcon(true)
          .onClick(() => {
            if (this.selectedStyle !== style) {
              this.selectedStyle = style;
              WhaleStore.get().setComponentImmersiveStyle(this.param.componentKey, style);
            }
          })
      }, (style: AppImmersiveStyle) => style)
    }
  }

  @Builder
  PreviewSampleMenu() {
    Menu() {
      MenuItem({ content: '立即播放' })
      MenuItem({ content: '添加到播放列表' })
      MenuItem({ content: '添加到「收藏」' })
      MenuItem({ content: '下载歌曲' })
    }
  }

  @Builder
  PreviewSheetContent() {
    Column({ space: 16 }) {
      Text('半模态面板')
        .fontSize(WhaleTheme.TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(WhaleTheme.TEXT_PRIMARY)

      Text('调整上方沉浸光感强度与材质厚度后，再次打开即可直观对比半模态材质变化。')
        .fontSize(WhaleTheme.BODY_M)
        .lineHeight(20)
        .fontColor(WhaleTheme.TEXT_SECONDARY)

      Button('关闭', { type: ButtonType.Capsule, stateEffect: true })
        .height(40)
        .padding({ left: 20, right: 20 })
        .fontSize(WhaleTheme.BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(WhaleTheme.ACCENT_PRIMARY)
        .backgroundColor(WhaleTheme.ACCENT_SOFT)
        .onClick(() => {
          this.showPreviewSheet = false;
        })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 20, bottom: 28 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  CurrentComponentPreview() {
    if (this.param.componentKey === 'dock') {
      MiniPlayerBar({
        showNavTabs: true,
        activeTabIndex: 1,
        previewMode: true
      })
    } else if (this.param.componentKey === 'titlebar') {
      Row({ space: 10 }) {
        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(17)
            .fontColor([WhaleTheme.TEXT_PRIMARY])
            .rotate({ angle: 180 })
        }
        .width(40)
        .height(40)
        .accessibilityText('返回示例按钮')
        .backgroundColor(Color.Transparent)
        .backgroundEffect(
          this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('titlebar', this.isDarkMode) : undefined
        )
        .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('titlebar', this.isDarkMode) : undefined)
        .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('titlebar', this.isDarkMode) : undefined)

        Text('操作按钮')
          .fontSize(WhaleTheme.TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(WhaleTheme.TEXT_PRIMARY)
          .layoutWeight(1)

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(18)
            .fontColor([WhaleTheme.TEXT_PRIMARY])
        }
        .width(40)
        .height(40)
        .accessibilityText('搜索示例按钮')
        .backgroundColor(Color.Transparent)
        .backgroundEffect(
          this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('titlebar', this.isDarkMode) : undefined
        )
        .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('titlebar', this.isDarkMode) : undefined)
        .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('titlebar', this.isDarkMode) : undefined)

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.gearshape'))
            .fontSize(18)
            .fontColor([WhaleTheme.TEXT_PRIMARY])
        }
        .width(40)
        .height(40)
        .accessibilityText('设置示例按钮')
        .backgroundColor(Color.Transparent)
        .backgroundEffect(
          this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('titlebar', this.isDarkMode) : undefined
        )
        .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('titlebar', this.isDarkMode) : undefined)
        .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('titlebar', this.isDarkMode) : undefined)
      }
      .width('100%')
      .height(WhaleTheme.TITLEBAR_HEIGHT)
      .alignItems(VerticalAlign.Center)
    } else if (this.param.componentKey === 'multiSelectBar') {
      MultiSelectBottomDock({
        selectedCount: 6,
        isCustomPlaylist: true,
        breakpoint: this.breakpoint,
        previewMode: true
      })
    } else if (this.param.componentKey === 'menu') {
      Button('打开弹出菜单', { type: ButtonType.Capsule, stateEffect: true })
        .height(44)
        .padding({ left: 20, right: 20 })
        .fontSize(WhaleTheme.BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
        .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
        .bindMenu(this.PreviewSampleMenu(), this.dropdownMenuOptions())
    } else if (this.param.componentKey === 'sheet') {
      Button('打开半模态面板', { type: ButtonType.Capsule, stateEffect: true })
        .height(44)
        .padding({ left: 20, right: 20 })
        .fontSize(WhaleTheme.BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
        .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
        .onClick(() => {
          this.showPreviewSheet = true;
        })
        .bindSheet($$this.showPreviewSheet, this.PreviewSheetContent(), {
          height: SheetSize.MEDIUM,
          dragBar: true,
          showClose: true,
          radiusRenderStrategy: RenderStrategy.OFFSCREEN,
          systemMaterial: this.materialRev >= 0 ? WhaleTheme.createComponentMaterial('sheet', true) : undefined,
          onDisappear: () => {
            this.showPreviewSheet = false;
          }
        })
    } else {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.music_note_list'))
            .fontSize(20)
            .fontColor([WhaleTheme.ACCENT_PRIMARY])
        }
        .width(44)
        .height(44)
        .borderRadius(10)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(WhaleTheme.ACCENT_SOFT)

        Column({ space: 2 }) {
          Text('夜曲')
            .fontSize(WhaleTheme.BODY_L)
            .fontWeight(FontWeight.Medium)
            .fontColor(WhaleTheme.TEXT_PRIMARY)
          Text('周杰伦 · 十一月的萧邦')
            .fontSize(WhaleTheme.BODY_S)
            .fontColor(WhaleTheme.TEXT_SECONDARY)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding(16)
      .borderRadius(WhaleTheme.RADIUS_MD)
      .backgroundColor(Color.Transparent)
      .backgroundEffect(
        this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('card', this.isDarkMode) : undefined
      )
      .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('card', this.isDarkMode) : undefined)
      .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('card', this.isDarkMode) : undefined)
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 背景内容层：柔化彩色色块，仅作为被材质折射的背景
      Row({ space: 0 }) {
        Column()
          .width(120)
          .height(120)
          .borderRadius(60)
          .backgroundColor(this.isDarkMode ? '#3B9EFF' : '#34A2FF')
          .opacity(0.8)
          .blur(24)
        Column()
          .width(110)
          .height(110)
          .borderRadius(55)
          .backgroundColor(this.isDarkMode ? '#FB7185' : '#FF8FA8')
          .opacity(0.75)
          .blur(24)
        Column()
          .width(120)
          .height(120)
          .borderRadius(60)
          .backgroundColor(this.isDarkMode ? '#34D399' : '#4FD8A8')
          .opacity(0.75)
          .blur(24)
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceAround)
      .margin({ top: WhaleTheme.contentTopInset(this.topSafeVp) + 150 })
      .hitTestBehavior(HitTestMode.None)

      Scroll() {
        Column({ space: 0 }) {
          Column() {
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              SettingMenuRowView({
                title: '沉浸光感强度',
                valueText: WhaleTheme.materialLevelLabel(this.selectedLevel)
              })
            }
            .width('100%')
            .backgroundColor(Color.Transparent)
            .bindMenu(this.MaterialLevelMenu(), this.dropdownMenuOptions())

            Divider()
              .color(WhaleTheme.DIVIDER)
              .strokeWidth(0.5)
              .margin({ left: 16, right: 16 })

            Button({ type: ButtonType.Normal, stateEffect: true }) {
              SettingMenuRowView({
                title: '材质厚度',
                valueText: WhaleTheme.immersiveStyleLabel(this.selectedStyle)
              })
            }
            .width('100%')
            .backgroundColor(Color.Transparent)
            .bindMenu(this.ImmersiveStyleMenu(), this.dropdownMenuOptions())
          }
          .width('100%')
          .padding({ top: 4, bottom: 4 })
          .borderRadius(WhaleTheme.RADIUS_MD)
          .backgroundColor(WhaleTheme.SURFACE_CARD)
          .border({ width: 0.5, color: WhaleTheme.CARD_BORDER })

          Column() {
            this.CurrentComponentPreview()
          }
          .width('100%')
          .margin({ top: 60 })
          .alignItems(HorizontalAlign.Center)
          .id(`comp_preview_${this.param.componentKey}_${this.materialRev}_${this.isDarkMode}`)
        }
        .width('100%')
        .constraintSize({ maxWidth: 960 })
        .padding({
          top: WhaleTheme.contentTopInset(this.topSafeVp),
          bottom: WhaleTheme.contentBottomInset(this.bottomSafeVp),
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WhaleTheme.PAGE_BG)
  }
}
