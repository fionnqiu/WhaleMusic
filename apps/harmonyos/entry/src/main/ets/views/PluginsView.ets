import {
  ChipGroup,
  ChipGroupItemOptions,
  ChipSize,
  ItemRestriction,
  OperationType,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem,
  SubHeader
} from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import {
  PluginDebugResult,
  PluginLogEntry,
  PluginMeta,
  Subscription,
  UserVariableSpec,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';
import { HarmonyFilePicker } from '../storage/HarmonyFilePicker';

/**
 * 音源中心视图（100% 鸿蒙官方原生组件，内嵌于「设置与音源」）：
 * - 顶部分段与调试方法切换使用原生 `SegmentButton`。
 * - 调试目标插件筛选使用原生 `ChipGroup`。
 * - 日志区域标题栏使用原生 `SubHeader`（`OperationType.BUTTON`）。
 */
@Component
export struct PluginsView {
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_subscriptions') subscriptions: Subscription[] = [];
  @StorageProp('wm_logs') logs: PluginLogEntry[] = [];

  @State private section: number = 0; // 0: 音源列表, 1: 订阅管理, 2: 调试台与日志
  @State @Watch('onSectionIndexesChanged') sectionIndexes: number[] = [0];

  @State private installUrl: string = '';
  @State private pasteCode: string = '';
  @State private showCodePaste: boolean = false;

  @State private subName: string = '';
  @State private subUrl: string = '';

  @State private editingPlugin: PluginMeta | null = null;
  @State private varDraftMap: Map<string, string> = new Map<string, string>();
  @State private varDraftTick: number = 0;

  @State private debugPluginId: string = '';
  @State private debugMethod: string = 'search';
  @State @Watch('onMethodIndexesChanged') methodIndexes: number[] = [0];
  @State private debugArgsJson: string = '["周杰伦", 1, "music"]';
  @State private debugResult: PluginDebugResult | null = null;
  @State private debugRunning: boolean = false;

  @State private statusMsg: string = '';
  @State private busy: boolean = false;

  private debugMethods: string[] = ['search', 'getMediaSource', 'getLyric', 'getTopLists'];

  @State private sectionSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '已装音源' },
      { text: '订阅源' },
      { text: '调试台与日志' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: ImmersiveLight.TEXT_PRIMARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 12,
    selectedFontSize: 12,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: ImmersiveLight.SURFACE_CARD,
    selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY
  });

  @State private methodSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: 'search' },
      { text: 'getMediaSource' },
      { text: 'getLyric' },
      { text: 'getTopLists' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: ImmersiveLight.TEXT_PRIMARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 10,
    selectedFontSize: 10,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: ImmersiveLight.SURFACE_ELEVATED,
    selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY
  });

  onSectionIndexesChanged(): void {
    if (this.sectionIndexes.length > 0 && this.sectionIndexes[0] !== this.section) {
      this.section = this.sectionIndexes[0];
      if (this.section === 2) {
        WhaleStore.get().refreshLogs();
      }
    }
  }

  onMethodIndexesChanged(): void {
    if (this.methodIndexes.length > 0 && this.methodIndexes[0] < this.debugMethods.length) {
      const m = this.debugMethods[this.methodIndexes[0]];
      if (m !== this.debugMethod) {
        this.debugMethod = m;
        if (m === 'search') {
          this.debugArgsJson = '["周杰伦", 1, "music"]';
        } else if (m === 'getMediaSource') {
          this.debugArgsJson = '[{"id":"1"}, "high"]';
        } else if (m === 'getLyric') {
          this.debugArgsJson = '[{"id":"1"}]';
        } else {
          this.debugArgsJson = '[]';
        }
      }
    }
  }

  private pluginChipItems(): ChipGroupItemOptions[] {
    return this.plugins.map((p: PluginMeta): ChipGroupItemOptions => {
      return { label: { text: p.name } };
    });
  }

  private selectedDebugPluginIndex(): number {
    const idx = this.plugins.findIndex((p: PluginMeta) => p.id === this.debugPluginId);
    return idx >= 0 ? idx : 0;
  }

  private openUserVarsEditor(plugin: PluginMeta): void {
    const nextMap = new Map<string, string>();
    for (let i = 0; i < plugin.user_variables.length; i++) {
      const spec = plugin.user_variables[i];
      const existingVal = plugin.user_vars_values[spec.key] ?? '';
      nextMap.set(spec.key, existingVal);
    }
    this.varDraftMap = nextMap;
    this.editingPlugin = plugin;
    this.varDraftTick++;
  }

  private async saveUserVars(): Promise<void> {
    if (this.editingPlugin === null) {
      return;
    }
    const varsObj: Record<string, string> = {};
    this.varDraftMap.forEach((val: string, key: string) => {
      varsObj[key] = val;
    });
    try {
      await WhaleCoreBridge.setPluginUserVars(this.editingPlugin.id, varsObj);
      await WhaleStore.get().refreshPlugins();
      this.statusMsg = `已保存「${this.editingPlugin.name}」的自定义参数`;
      this.editingPlugin = null;
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    }
  }

  private async handlePickPluginJs(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    try {
      const code = await HarmonyFilePicker.pickPluginJsCode(ctx);
      if (code === null || code.trim().length === 0) {
        return;
      }
      this.busy = true;
      const meta = await WhaleCoreBridge.installPluginFromCode(code);
      await WhaleStore.get().refreshPlugins();
      this.statusMsg = `已安装音源：${meta.name} (${meta.version})`;
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    } finally {
      this.busy = false;
    }
  }

  private async runDebugCall(): Promise<void> {
    const targetId = this.debugPluginId.length > 0
      ? this.debugPluginId
      : (this.plugins.length > 0 ? this.plugins[0].id : '');
    if (targetId.length === 0) {
      this.statusMsg = '请先安装或选择一个音源插件';
      return;
    }
    this.debugPluginId = targetId;
    this.debugRunning = true;
    try {
      this.debugResult = await WhaleCoreBridge.debugPlugin(targetId, this.debugMethod, this.debugArgsJson);
      await WhaleStore.get().refreshLogs(targetId);
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    } finally {
      this.debugRunning = false;
    }
  }

  build() {
    Column({ space: 10 }) {
      Column() {
        SegmentButton({
          options: this.sectionSegmentOptions,
          selectedIndexes: $sectionIndexes,
          enableStateAnimation: true
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 4 })

      if (this.statusMsg.length > 0) {
        Text(this.statusMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_PRIMARY)
          .padding({ left: 16, right: 16 })
      }

      if (this.section === 0) {
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 10 }) {
              Text('导入兼容 MusicFree 音源 (.js)')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)

              Row({ space: 8 }) {
                TextInput({ text: this.installUrl, placeholder: '输入音源脚本 URL (https://.../*.js)' })
                  .layoutWeight(1)
                  .height(38)
                  .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .placeholderColor(ImmersiveLight.TEXT_MUTED)
                  .onChange((val: string) => {
                    this.installUrl = val;
                  })
                Button(this.busy ? '...' : '安装')
                  .height(38)
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .enabled(!this.busy)
                  .onClick(async () => {
                    const url = this.installUrl.trim();
                    if (url.length === 0) {
                      return;
                    }
                    this.busy = true;
                    try {
                      const meta = await WhaleCoreBridge.installPluginFromUrl(url);
                      this.installUrl = '';
                      await WhaleStore.get().refreshPlugins();
                      this.statusMsg = `已安装音源：${meta.name} (${meta.version})`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    } finally {
                      this.busy = false;
                    }
                  })
              }

              Row({ space: 8 }) {
                Button('选择本地 .js 文件')
                  .height(34)
                  .fontSize(12)
                  .layoutWeight(1)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                  .onClick(() => {
                    this.handlePickPluginJs();
                  })
                Button(this.showCodePaste ? '收起代码框' : '粘贴 JS 代码')
                  .height(34)
                  .fontSize(12)
                  .layoutWeight(1)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .backgroundColor(ImmersiveLight.SURFACE_ELEVATED)
                  .onClick(() => {
                    this.showCodePaste = !this.showCodePaste;
                  })
              }

              if (this.showCodePaste) {
                TextArea({ text: this.pasteCode, placeholder: '粘贴 MusicFree CommonJS 模块代码...' })
                  .height(110)
                  .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .placeholderColor(ImmersiveLight.TEXT_MUTED)
                  .onChange((val: string) => {
                    this.pasteCode = val;
                  })
                Button('校验并安装代码')
                  .height(36)
                  .width('100%')
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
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
                      this.statusMsg = `已安装音源：${meta.name} (${meta.version})`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
              }
            }
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .alignItems(HorizontalAlign.Start)
          }

          if (this.editingPlugin !== null) {
            ListItem() {
              Column({ space: 8 }) {
                Row() {
                  Text(`自定义变量 · ${this.editingPlugin.name}`)
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Blank()
                  Button('关闭')
                    .height(26)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    .backgroundColor(ImmersiveLight.SURFACE_ELEVATED)
                    .onClick(() => {
                      this.editingPlugin = null;
                    })
                }
                .width('100%')

                ForEach(this.editingPlugin.user_variables, (spec: UserVariableSpec) => {
                  Column({ space: 4 }) {
                    Text(`${spec.name} (${spec.key})${this.varDraftTick >= 0 ? '' : ''}`)
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    TextInput({
                      text: this.varDraftMap.get(spec.key) ?? '',
                      placeholder: spec.hint ?? spec.key
                    })
                      .type(spec.secret ? InputType.Password : InputType.Normal)
                      .height(36)
                      .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                      .placeholderColor(ImmersiveLight.TEXT_MUTED)
                      .onChange((val: string) => {
                        this.varDraftMap.set(spec.key, val);
                      })
                  }
                  .width('100%')
                  .alignItems(HorizontalAlign.Start)
                }, (spec: UserVariableSpec) => spec.key)

                Button('保存变量')
                  .height(34)
                  .width('100%')
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(() => {
                    this.saveUserVars();
                  })
              }
              .padding(14)
              .backgroundColor(ImmersiveLight.SURFACE_CARD)
              .border({ width: 1, color: ImmersiveLight.ACCENT_PRIMARY })
              .borderRadius(ImmersiveLight.RADIUS_CARD)
            }
          }

          if (this.plugins.length === 0) {
            ListItem() {
              Text('暂未安装任何音源脚本。')
                .fontSize(13)
                .fontColor(ImmersiveLight.TEXT_SECONDARY)
                .padding(16)
            }
          }

          ForEach(this.plugins, (plugin: PluginMeta) => {
            ListItem() {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(`${plugin.name} · v${plugin.version}`)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    Text(`ID: ${plugin.id}${plugin.author ? ` · 作者 ${plugin.author}` : ''}`)
                      .fontSize(11)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Toggle({ type: ToggleType.Switch, isOn: plugin.enabled })
                    .selectedColor(ImmersiveLight.ACCENT_PRIMARY)
                    .onChange(async (isOn: boolean) => {
                      await WhaleCoreBridge.setPluginEnabled(plugin.id, isOn);
                      await WhaleStore.get().refreshPlugins();
                    })
                }

                Row({ space: 8 }) {
                  if (plugin.user_variables.length > 0) {
                    Button('配置变量')
                      .height(30)
                      .fontSize(11)
                      .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                      .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                      .onClick(() => {
                        this.openUserVarsEditor(plugin);
                      })
                  }
                  Button('调试')
                    .height(30)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    .backgroundColor(ImmersiveLight.SURFACE_ELEVATED)
                    .onClick(() => {
                      this.debugPluginId = plugin.id;
                      this.sectionIndexes = [2];
                    })
                  Blank()
                  Button('删除')
                    .height(30)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.ACCENT_ROSE)
                    .backgroundColor(ImmersiveLight.CARD_ROSE_SOFT)
                    .onClick(async () => {
                      await WhaleCoreBridge.removePlugin(plugin.id);
                      await WhaleStore.get().refreshPlugins();
                    })
                }
                .width('100%')
              }
              .padding(14)
              .backgroundColor(ImmersiveLight.SURFACE_CARD)
              .borderRadius(ImmersiveLight.RADIUS_CARD)
            }
          }, (p: PluginMeta) => `${p.id}_${p.enabled}_${p.updated_at}`)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      } else if (this.section === 1) {
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 8 }) {
              Text('添加远程订阅（MusicFree JSON 格式）')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
              TextInput({ text: this.subName, placeholder: '订阅备注名称（可选）' })
                .height(38)
                .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .placeholderColor(ImmersiveLight.TEXT_MUTED)
                .onChange((val: string) => {
                  this.subName = val;
                })
              TextInput({ text: this.subUrl, placeholder: '订阅 JSON 地址 (https://.../plugins.json)' })
                .height(38)
                .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .placeholderColor(ImmersiveLight.TEXT_MUTED)
                .onChange((val: string) => {
                  this.subUrl = val;
                })
              Row({ space: 8 }) {
                Button('添加订阅')
                  .height(36)
                  .layoutWeight(1)
                  .fontColor('#FFFFFF')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(async () => {
                    if (this.subUrl.trim().length === 0) {
                      return;
                    }
                    try {
                      await WhaleCoreBridge.addSubscription(this.subName.trim(), this.subUrl.trim());
                      this.subName = '';
                      this.subUrl = '';
                      await WhaleStore.get().refreshSubscriptions();
                      this.statusMsg = '订阅已添加';
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
                Button(this.busy ? '同步中...' : '一键更新全部订阅')
                  .height(36)
                  .layoutWeight(1)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                  .enabled(!this.busy)
                  .onClick(async () => {
                    this.busy = true;
                    try {
                      const updated = await WhaleCoreBridge.syncSubscriptions();
                      await WhaleStore.get().refreshPlugins();
                      await WhaleStore.get().refreshSubscriptions();
                      this.statusMsg = `已同步更新 ${updated.length} 个音源插件`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    } finally {
                      this.busy = false;
                    }
                  })
              }
            }
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .alignItems(HorizontalAlign.Start)
          }

          ForEach(this.subscriptions, (sub: Subscription) => {
            ListItem() {
              Row({ space: 10 }) {
                Column({ space: 3 }) {
                  Text(sub.name)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Text(sub.url)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.trash'))
                    .fontSize(15)
                    .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                }
                .width(34)
                .height(34)
                .backgroundColor(Color.Transparent)
                .onClick(async () => {
                  await WhaleCoreBridge.removeSubscription(sub.id);
                  await WhaleStore.get().refreshSubscriptions();
                })
              }
              .padding(12)
              .backgroundColor(ImmersiveLight.SURFACE_CARD)
              .borderRadius(14)
            }
          }, (s: Subscription) => s.id)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      } else {
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 8 }) {
              Text('音源单步调试台')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)

              if (this.plugins.length > 0) {
                ChipGroup({
                  items: this.pluginChipItems(),
                  itemStyle: {
                    size: ChipSize.SMALL,
                    backgroundColor: ImmersiveLight.SURFACE_ELEVATED,
                    fontColor: ImmersiveLight.TEXT_PRIMARY,
                    selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY,
                    selectedFontColor: '#FFFFFF'
                  },
                  selectedIndexes: [this.selectedDebugPluginIndex()],
                  multiple: false,
                  chipGroupSpace: { itemSpace: 6, startSpace: 0, endSpace: 0 },
                  chipGroupPadding: { top: 2, bottom: 2 },
                  onChange: (indexes: Array<number>) => {
                    if (indexes.length > 0 && indexes[0] < this.plugins.length) {
                      this.debugPluginId = this.plugins[indexes[0]].id;
                    }
                  }
                })
              }

              SegmentButton({
                options: this.methodSegmentOptions,
                selectedIndexes: $methodIndexes,
                enableStateAnimation: true
              })

              TextArea({ text: this.debugArgsJson, placeholder: 'JSON 参数数组' })
                .height(64)
                .backgroundColor(ImmersiveLight.SURFACE_INPUT)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .placeholderColor(ImmersiveLight.TEXT_MUTED)
                .onChange((val: string) => {
                  this.debugArgsJson = val;
                })

              Button(this.debugRunning ? '正在沙箱执行...' : '运行调试方法')
                .height(36)
                .width('100%')
                .fontColor('#FFFFFF')
                .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                .enabled(!this.debugRunning)
                .onClick(() => {
                  this.runDebugCall();
                })

              if (this.debugResult !== null) {
                Column({ space: 4 }) {
                  Text(
                    `${this.debugResult.ok ? '执行成功' : '执行失败'} · 耗时 ${this.debugResult.duration_ms} ms`
                  )
                    .fontSize(12)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.debugResult.ok ? ImmersiveLight.ACCENT_EMERALD : ImmersiveLight.ACCENT_ROSE)
                  Text(this.debugResult.raw_json ?? this.debugResult.error ?? '')
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    .copyOption(CopyOptions.LocalDevice)
                    .maxLines(16)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .width('100%')
                .padding(10)
                .backgroundColor(ImmersiveLight.SURFACE_ELEVATED)
                .borderRadius(10)
                .alignItems(HorizontalAlign.Start)
              }
            }
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .alignItems(HorizontalAlign.Start)
          }

          ListItem() {
            SubHeader({
              secondaryTitle: '内核脱敏日志环（Cookie / Token 已屏蔽）',
              operationType: OperationType.BUTTON,
              operationItem: [
                {
                  value: '刷新',
                  action: () => {
                    WhaleStore.get().refreshLogs();
                  }
                }
              ]
            })
          }

          ForEach(this.logs, (entry: PluginLogEntry, idx: number) => {
            ListItem() {
              Column({ space: 2 }) {
                Text(`[${entry.level.toUpperCase()}] ${entry.plugin_id}`)
                  .fontSize(10)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(entry.level === 'error' ? ImmersiveLight.ACCENT_ROSE : ImmersiveLight.ACCENT_PRIMARY)
                Text(entry.message)
                  .fontSize(11)
                  .fontColor(ImmersiveLight.TEXT_SECONDARY)
              }
              .width('100%')
              .padding(10)
              .backgroundColor(ImmersiveLight.SURFACE_CARD)
              .borderRadius(10)
              .alignItems(HorizontalAlign.Start)
            }
          }, (e: PluginLogEntry, idx: number) => `${e.timestamp_ms}_${idx}`)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.PAGE_BG)
  }
}
