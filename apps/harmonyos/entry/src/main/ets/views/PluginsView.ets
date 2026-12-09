import { OperationType, SubHeader } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { PlatformAccountInfo, PluginMeta, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { WhaleStore } from '../state/WhaleStore';
import { HarmonyFilePicker } from '../storage/HarmonyFilePicker';
import { PlatformLogo } from '../components/PlatformLogo';
import { G2Card, G2ClipBox } from '../components/G2Container';
import { EmptyStateView } from '../components/EmptyStateView';

/**
 * 平台与 LX 音源管理子视图（HarmonyOS 7 沉浸光感 + G2 连续圆角精修）：
 * - `mode === 'platforms'`：展示 4 个内置基准平台真实应用 Logo 与启用开关；
 * - `mode === 'lx_sources'`：展示落雪（LX Music）音源导入、在线更新、恢复内置及支持平台 Logo 队列；
 * - 全页收纳于无硬框 `G2Card`，顶部/底部适配 `HdsNavDestination` 安全区与全局沉浸 `Toggle`。
 */
@Component
export struct PluginsView {
  @Prop mode: 'platforms' | 'lx_sources' = 'lx_sources';
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_platformAccounts') platformAccounts: PlatformAccountInfo[] = [];
  @StorageProp('wm_lxUpdateTick') @Watch('onHeaderUpdateTick') lxUpdateTick: number = 0;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;

  @State private installUrl: string = '';
  @State private pasteCode: string = '';
  @State private showCodePaste: boolean = false;
  @State private updatingBuiltinLx: boolean = false;
  @State private busy: boolean = false;
  private lastHandledUpdateTick: number = 0;

  aboutToAppear(): void {
    this.lastHandledUpdateTick = this.lxUpdateTick;
  }

  onHeaderUpdateTick(): void {
    if (this.mode !== 'lx_sources' || this.lxUpdateTick === this.lastHandledUpdateTick) {
      return;
    }
    this.lastHandledUpdateTick = this.lxUpdateTick;
    this.handleUpdateBuiltinLxSources();
  }

  private platformDisplayName(id: string): string {
    switch (id) {
      case 'tx':
        return 'QQ 音乐';
      case 'wy':
        return '网易云音乐';
      case 'kg':
        return '酷狗音乐';
      case 'kw':
        return '酷我音乐';
      default:
        return id;
    }
  }

  private accountForPlatform(id: string): PlatformAccountInfo | undefined {
    return this.platformAccounts.find((a: PlatformAccountInfo) => a.platform_id === id);
  }

  private hasCookie(plugin: PluginMeta): boolean {
    return (plugin.user_vars_values['cookie'] ?? '').trim().length > 0;
  }

  private isPlatformVip(id: string): boolean {
    const acc = this.accountForPlatform(id);
    return acc !== undefined && acc.logged_in && acc.is_vip;
  }

  private loginInfoText(plugin: PluginMeta): string {
    if (plugin.id === 'kg') {
      return '暂不支持账号登录';
    }
    const acc = this.accountForPlatform(plugin.id);
    if (acc !== undefined && acc.logged_in) {
      return acc.nickname && acc.nickname.trim().length > 0 ? `已登录 · ${acc.nickname}` : '已登录';
    }
    return this.hasCookie(plugin) ? '已配置凭证' : '未登录';
  }

  private builtinPlatforms(): PluginMeta[] {
    return this.plugins.filter((p: PluginMeta) => p.source_kind === 'builtin_platform');
  }

  private lxSources(): PluginMeta[] {
    return this.plugins.filter((p: PluginMeta) => p.source_kind !== 'builtin_platform');
  }

  private async handleUpdateBuiltinLxSources(): Promise<void> {
    if (this.updatingBuiltinLx) {
      return;
    }
    this.updatingBuiltinLx = true;
    AppStorage.setOrCreate<boolean>('wm_lxUpdating', true);
    try {
      const updated = await WhaleCoreBridge.updateBuiltinLxSources();
      await WhaleStore.get().refreshPlugins();
      if (updated > 0) {
        WhaleStore.get().showSuccess(`已在线更新 ${updated} 个落雪音源`);
      } else {
        WhaleStore.get().showToast('当前音源已是最新版本');
      }
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.updatingBuiltinLx = false;
      AppStorage.setOrCreate<boolean>('wm_lxUpdating', false);
    }
  }

  private async handleRestoreBuiltinLxSources(): Promise<void> {
    try {
      const restored = await WhaleCoreBridge.restoreBuiltinLxSources();
      await WhaleStore.get().refreshPlugins();
      if (restored.length > 0) {
        WhaleStore.get().showSuccess(`已恢复 ${restored.length} 个内置落雪音源`);
      } else {
        WhaleStore.get().showToast('全部内置落雪音源均已就位');
      }
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async handlePickPluginJs(): Promise<void> {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    try {
      const code = await HarmonyFilePicker.pickPluginJsCode(ctx);
      if (code === null || code.trim().length === 0) {
        return;
      }
      this.busy = true;
      const meta = await WhaleCoreBridge.installPluginFromCode(code);
      await WhaleStore.get().refreshPlugins();
      WhaleStore.get().showSuccess(`已导入落雪音源：${meta.name} (${meta.version})`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.busy = false;
    }
  }

  private async deleteLxSource(plugin: PluginMeta): Promise<void> {
    try {
      const res = await this.getUIContext().getPromptAction().showDialog({
        title: '删除音源',
        message: `确定删除落雪音源「${plugin.name}」吗？`,
        buttons: [
          { text: '取消', color: '#64748B' },
          { text: '删除', color: '#EF4444' }
        ]
      });
      if (res.index !== 1) {
        return;
      }
      await WhaleCoreBridge.removePlugin(plugin.id);
      await WhaleStore.get().refreshPlugins();
      WhaleStore.get().showToast(`已删除音源「${plugin.name}」`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  @Builder
  LxDeleteSwipeAction(plugin: PluginMeta) {
    Row() {
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Column({ space: 2 }) {
          SymbolGlyph($r('sys.symbol.trash'))
            .fontSize(18)
            .fontColor(['#FFFFFF'])
          Text('删除')
            .fontSize(11)
            .fontColor('#FFFFFF')
        }
        .justifyContent(FlexAlign.Center)
      }
      .width(68)
      .height('100%')
      .backgroundColor(WhaleTheme.ACCENT_ROSE)
      .borderRadius(WhaleTheme.RADIUS_MD)
      .onClick(() => {
        this.deleteLxSource(plugin);
      })
    }
    .padding({ left: 8 })
    .height('100%')
  }

  @Builder
  LxRowContextMenu(plugin: PluginMeta) {
    Menu() {
      MenuItem({ content: `删除「${plugin.name}」` })
        .contentFontColor(WhaleTheme.ACCENT_ROSE)
        .onClick(() => {
          this.deleteLxSource(plugin);
        })
    }
  }

  build() {
    List({ space: WhaleTheme.GAP_CARD }) {
      ListItem() {
        Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
      }

      if (this.mode === 'platforms') {
        ListItem() {
          SubHeader({
            secondaryTitle: '基准信息平台',
            operationType: OperationType.BUTTON,
            operationItem: [
              {
                value: '恢复默认',
                action: async () => {
                  try {
                    const restored: string[] = await WhaleCoreBridge.restoreBuiltinPlugins();
                    await WhaleStore.get().refreshPlugins();
                    if (restored.length > 0) {
                      WhaleStore.get().showSuccess(`已恢复 ${restored.length} 个内置平台`);
                    } else {
                      WhaleStore.get().showToast('全部内置平台均已启用');
                    }
                  } catch (err) {
                    WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                  }
                }
              }
            ]
          })
        }

        ForEach(this.builtinPlatforms(), (plugin: PluginMeta) => {
          ListItem() {
            G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 16, right: 16, top: 14, bottom: 14 } }) {
              Row({ space: WhaleTheme.GAP_CARD }) {
                PlatformLogo({ platformId: plugin.id, logoSize: 42 })

                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    Text(this.platformDisplayName(plugin.id))
                      .fontSize(WhaleTheme.SUBTITLE_M)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                    if (this.isPlatformVip(plugin.id)) {
                      G2ClipBox({ radius: WhaleTheme.RADIUS_XS }) {
                        Text('VIP')
                          .fontSize(WhaleTheme.CAPTION_M)
                          .fontWeight(FontWeight.Bold)
                          .fontColor('#FFFFFF')
                          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                          .backgroundColor(WhaleTheme.ACCENT_AMBER)
                          .borderRadius(WhaleTheme.RADIUS_XS)
                      }
                    }
                  }
                  Text(this.loginInfoText(plugin))
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(
                      this.accountForPlatform(plugin.id)?.logged_in
                        ? WhaleTheme.ACCENT_EMERALD
                        : WhaleTheme.TEXT_SECONDARY
                    )
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Toggle({ type: ToggleType.Switch, isOn: plugin.enabled })
                  .selectedColor(WhaleTheme.ACCENT_PRIMARY)
                  .accessibilityText(`启用${this.platformDisplayName(plugin.id)}`)
                  .onChange(async (isOn: boolean) => {
                    try {
                      await WhaleCoreBridge.setPluginEnabled(plugin.id, isOn);
                      await WhaleStore.get().refreshPlugins();
                    } catch (err) {
                      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                    }
                  })
              }
              .width('100%')
              .accessibilityGroup(true)
            }
          }
        }, (p: PluginMeta) => `${p.id}_${p.enabled}_${this.hasCookie(p)}_${this.accountForPlatform(p.id)?.logged_in ?? false}_${p.updated_at}`)
      } else {
        // LX 音源导入区
        ListItem() {
          G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
            Column({ space: WhaleTheme.GAP_CARD }) {
              Text('导入落雪自定义音源')
                .fontSize(WhaleTheme.SUBTITLE_M)
                .fontWeight(FontWeight.Bold)
                .fontColor(WhaleTheme.TEXT_PRIMARY)

              Row({ space: 8 }) {
                Column() {
                  G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%' }) {
                    TextInput({ text: this.installUrl, placeholder: '粘贴落雪 .js 音源链接…' })
                      .width('100%')
                      .height(42)
                      .borderRadius(WhaleTheme.RADIUS_MD)
                      .backgroundColor(WhaleTheme.SURFACE_INPUT)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                      .placeholderColor(WhaleTheme.TEXT_MUTED)
                      .onChange((val: string) => {
                        this.installUrl = val;
                      })
                  }
                }
                .layoutWeight(1)
                G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
                  Button(this.busy ? '导入中…' : '导入链接')
                    .height(42)
                    .padding({ left: 16, right: 16 })
                    .fontSize(WhaleTheme.BODY_M)
                    .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
                    .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
                    .borderRadius(WhaleTheme.RADIUS_LG)
                    .enabled(!this.busy)
                    .onClick(async () => {
                      const target = this.installUrl.trim();
                      if (target.length === 0) {
                        return;
                      }
                      this.busy = true;
                      try {
                        const meta = await WhaleCoreBridge.installPluginFromUrl(target);
                        this.installUrl = '';
                        await WhaleStore.get().refreshPlugins();
                        WhaleStore.get().showSuccess(`已导入落雪音源：${meta.name} (${meta.version})`);
                      } catch (err) {
                        WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                      } finally {
                        this.busy = false;
                      }
                    })
                }
              }
              .width('100%')

              Row({ space: 8 }) {
                Column() {
                  G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                    Button('选择本地 .js 文件')
                      .width('100%')
                      .height(WhaleTheme.TOUCH_MIN)
                      .fontSize(WhaleTheme.BODY_S)
                      .fontColor(WhaleTheme.ACCENT_PRIMARY)
                      .backgroundColor(WhaleTheme.ACCENT_SOFT)
                      .borderRadius(WhaleTheme.RADIUS_LG)
                      .onClick(() => {
                        this.handlePickPluginJs();
                      })
                  }
                }
                .layoutWeight(1)
                Column() {
                  G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                    Button(this.showCodePaste ? '收起代码框' : '粘贴 JS 代码')
                      .width('100%')
                      .height(WhaleTheme.TOUCH_MIN)
                      .fontSize(WhaleTheme.BODY_S)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                      .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                      .borderRadius(WhaleTheme.RADIUS_LG)
                      .onClick(() => {
                        this.showCodePaste = !this.showCodePaste;
                      })
                  }
                }
                .layoutWeight(1)
              }
              .width('100%')

              if (this.showCodePaste) {
                G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%' }) {
                  TextArea({ text: this.pasteCode, placeholder: '粘贴落雪 (LX Music) 自定义音源脚本代码…' })
                    .width('100%')
                    .height(116)
                    .borderRadius(WhaleTheme.RADIUS_MD)
                    .backgroundColor(WhaleTheme.SURFACE_INPUT)
                    .fontColor(WhaleTheme.TEXT_PRIMARY)
                    .placeholderColor(WhaleTheme.TEXT_MUTED)
                    .onChange((val: string) => {
                      this.pasteCode = val;
                    })
                }
                G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                  Button('校验并导入代码')
                    .height(44)
                    .width('100%')
                    .fontSize(WhaleTheme.BODY_M)
                    .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
                    .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
                    .borderRadius(WhaleTheme.RADIUS_LG)
                    .onClick(async () => {
                      const code = this.pasteCode.trim();
                      if (code.length === 0) {
                        return;
                      }
                      try {
                        const meta = await WhaleCoreBridge.installPluginFromCode(code);
                        this.pasteCode = '';
                        this.showCodePaste = false;
                        await WhaleStore.get().refreshPlugins();
                        WhaleStore.get().showSuccess(`已导入落雪音源：${meta.name} (${meta.version})`);
                      } catch (err) {
                        WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                      }
                    })
                }
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
        }

        ListItem() {
          SubHeader({
            secondaryTitle: `落雪音源（${this.lxSources().length}）`,
            operationType: OperationType.BUTTON,
            operationItem: [
              {
                value: '恢复默认',
                action: () => {
                  this.handleRestoreBuiltinLxSources();
                }
              }
            ]
          })
        }

        if (this.lxSources().length === 0) {
          ListItem() {
            G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
              EmptyStateView({
                icon: $r('sys.symbol.waveform'),
                title: '暂无落雪音源',
                subtitle: '点击「恢复默认」或从链接/本地文件导入自定义音源'
              })
            }
          }
        } else {
          ForEach(this.lxSources(), (plugin: PluginMeta) => {
            ListItem() {
              // 极简清爽列表项：仅展示名称、版本与支持平台图标；左滑或轻触弹出菜单可删除
              Column() {
                G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: { left: 16, right: 16, top: 13, bottom: 13 } }) {
                  Column({ space: 8 }) {
                    Row({ space: 8 }) {
                      Text(plugin.name)
                        .fontSize(WhaleTheme.SUBTITLE_M)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                      Text(`v${plugin.version}`)
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.TEXT_MUTED)
                    }
                    .width('100%')

                    if (plugin.lx_supported_platforms.length > 0) {
                      Row({ space: 6 }) {
                        ForEach(plugin.lx_supported_platforms, (code: string) => {
                          PlatformLogo({ platformId: code, logoSize: 16 })
                        }, (code: string) => code)
                        if (plugin.author) {
                          Text(`· ${plugin.author}`)
                            .fontSize(WhaleTheme.BODY_S)
                            .fontColor(WhaleTheme.TEXT_SECONDARY)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .layoutWeight(1)
                        }
                      }
                      .width('100%')
                      .alignItems(VerticalAlign.Center)
                    } else if (plugin.author) {
                      Text(plugin.author)
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.TEXT_SECONDARY)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                  }
                  .width('100%')
                  .alignItems(HorizontalAlign.Start)
                }
              }
              .width('100%')
              .bindMenu(this.LxRowContextMenu(plugin), {
                placement: Placement.BottomRight,
                offset: { x: -12, y: 2 },
                systemMaterial: WhaleTheme.createThickMaterial()
              })
            }
            .swipeAction({ end: this.LxDeleteSwipeAction(plugin) })
          }, (p: PluginMeta) => `${p.id}_${p.version}_${p.priority}_${p.updated_at}`)
        }
      }

      ListItem() {
        Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
      }
    }
    .width('100%')
    .height('100%')
    .constraintSize({ maxWidth: 960 })
    .padding({
      left: WhaleTheme.pageMargin(this.breakpoint),
      right: WhaleTheme.pageMargin(this.breakpoint)
    })
    .backgroundColor(WhaleTheme.PAGE_BG)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }
}
