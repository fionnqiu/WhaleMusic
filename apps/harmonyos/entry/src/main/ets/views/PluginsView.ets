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
 * Plugins manager view:
 * - Install plugins via URL, local `.js` file, or pasted code
 * - Manage Subscriptions (`addSubscription`, `syncSubscriptions`, `removeSubscription`)
 * - Configure per-plugin `userVariables` (secret-masked)
 * - Plugin Debug Console (`debugPlugin`) & Redacted Logs (`listLogs`)
 */
@Component
export struct PluginsView {
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_subscriptions') subscriptions: Subscription[] = [];
  @StorageProp('wm_logs') logs: PluginLogEntry[] = [];

  @State private section: number = 0; // 0: Plugins, 1: Subscriptions, 2: Debug & Logs
  @State private installUrl: string = '';
  @State private pasteCode: string = '';
  @State private showCodePaste: boolean = false;

  @State private subName: string = '';
  @State private subUrl: string = '';

  // User variables editing state
  @State private editingPlugin: PluginMeta | null = null;
  @State private varDraftMap: Map<string, string> = new Map<string, string>();
  @State private varDraftTick: number = 0;

  // Debug console state
  @State private debugPluginId: string = '';
  @State private debugMethod: string = 'search';
  @State private debugArgsJson: string = '["jay", 1, "music"]';
  @State private debugResult: PluginDebugResult | null = null;
  @State private debugRunning: boolean = false;

  @State private statusMsg: string = '';
  @State private busy: boolean = false;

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
      this.statusMsg = `Saved variables for ${this.editingPlugin.name}`;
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
      this.statusMsg = `Installed ${meta.name} (${meta.version})`;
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
      this.statusMsg = 'Select or install a plugin first';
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
      Row({ space: 8 }) {
        ForEach(['Plugins', 'Subscriptions', 'Debug & Logs'], (label: string, idx: number) => {
          Button(label)
            .height(32)
            .fontSize(12)
            .layoutWeight(1)
            .fontColor(this.section === idx ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
            .backgroundColor(
              this.section === idx ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.SURFACE_CARD_LIGHT
            )
            .onClick(() => {
              this.section = idx;
              if (idx === 2) {
                WhaleStore.get().refreshLogs();
              }
            })
        }, (label: string) => label)
      }
      .padding({ left: 16, right: 16, top: 8 })

      if (this.statusMsg.length > 0) {
        Text(this.statusMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_PRIMARY)
          .padding({ left: 16, right: 16 })
      }

      if (this.section === 0) {
        // Installed Plugins + Installer
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 10 }) {
              Text('Install Plugin')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)

              Row({ space: 8 }) {
                TextInput({ text: this.installUrl, placeholder: 'https://.../plugin.js' })
                  .layoutWeight(1)
                  .height(38)
                  .onChange((val: string) => {
                    this.installUrl = val;
                  })
                Button(this.busy ? '...' : 'Install')
                  .height(38)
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
                      this.statusMsg = `Installed ${meta.name} v${meta.version}`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    } finally {
                      this.busy = false;
                    }
                  })
              }

              Row({ space: 8 }) {
                Button('Pick Local .js')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(12)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                  .onClick(() => {
                    this.handlePickPluginJs();
                  })
                Button(this.showCodePaste ? 'Hide Code Box' : 'Paste JS Code')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(12)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .backgroundColor('#10000000')
                  .onClick(() => {
                    this.showCodePaste = !this.showCodePaste;
                  })
              }

              if (this.showCodePaste) {
                Column({ space: 8 }) {
                  TextArea({ text: this.pasteCode, placeholder: 'Paste MusicFree plugin JS source...' })
                    .height(110)
                    .onChange((v: string) => {
                      this.pasteCode = v;
                    })
                  Button('Install Pasted Code')
                    .height(34)
                    .fontSize(12)
                    .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                    .onClick(async () => {
                      if (this.pasteCode.trim().length === 0) {
                        return;
                      }
                      try {
                        const meta = await WhaleCoreBridge.installPluginFromCode(this.pasteCode);
                        this.pasteCode = '';
                        this.showCodePaste = false;
                        await WhaleStore.get().refreshPlugins();
                        this.statusMsg = `Installed ${meta.name}`;
                      } catch (err) {
                        this.statusMsg = err instanceof Error ? err.message : String(err);
                      }
                    })
                }
              }
            }
            .width('100%')
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
          }

          if (this.editingPlugin !== null) {
            ListItem() {
              Column({ space: 10 }) {
                Row() {
                  Text(`User Variables · ${this.editingPlugin.name} (#${this.varDraftTick})`)
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Blank()
                  Button('Close')
                    .height(28)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    .backgroundColor('#10000000')
                    .onClick(() => {
                      this.editingPlugin = null;
                    })
                }
                .width('100%')

                ForEach(this.editingPlugin.user_variables, (spec: UserVariableSpec) => {
                  Column({ space: 4 }) {
                    Text(spec.secret ? `${spec.name} (Secret)` : spec.name)
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    TextInput({
                      text: this.varDraftMap.get(spec.key) ?? '',
                      placeholder: spec.hint ?? spec.key
                    })
                      .type(spec.secret ? InputType.Password : InputType.Normal)
                      .height(38)
                      .onChange((val: string) => {
                        this.varDraftMap.set(spec.key, val);
                      })
                  }
                  .width('100%')
                  .alignItems(HorizontalAlign.Start)
                }, (spec: UserVariableSpec) => spec.key)

                Button('Save Variables')
                  .height(36)
                  .width('100%')
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .onClick(() => {
                    this.saveUserVars();
                  })
              }
              .width('100%')
              .padding(14)
              .backgroundColor('#EEF4FF')
              .borderRadius(ImmersiveLight.RADIUS_CARD)
              .clip(true)
            }
          }

          ForEach(this.plugins, (plugin: PluginMeta) => {
            ListItem() {
              Column({ space: 8 }) {
                Row({ space: 10 }) {
                  Column({ space: 2 }) {
                    Text(`${plugin.name} · v${plugin.version}`)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    Text(`${plugin.id}${plugin.author ? ' · by ' + plugin.author : ''}`)
                      .fontSize(12)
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
                .width('100%')

                if (plugin.capabilities.length > 0) {
                  Text(`Capabilities: ${plugin.capabilities.join(', ')}`)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_MUTED)
                    .width('100%')
                }

                Row({ space: 8 }) {
                  if (plugin.user_variables.length > 0) {
                    Button(`Variables (${plugin.user_variables.length})`)
                      .height(30)
                      .fontSize(11)
                      .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                      .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                      .onClick(() => {
                        this.openUserVarsEditor(plugin);
                      })
                  }
                  Button('Debug')
                    .height(30)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    .backgroundColor('#10000000')
                    .onClick(() => {
                      this.debugPluginId = plugin.id;
                      this.section = 2;
                    })
                  Blank()
                  Button('Remove')
                    .height(30)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.ACCENT_ROSE)
                    .backgroundColor('#12F43F5E')
                    .onClick(async () => {
                      await WhaleCoreBridge.removePlugin(plugin.id);
                      await WhaleStore.get().refreshPlugins();
                      this.statusMsg = `Removed ${plugin.name}`;
                    })
                }
                .width('100%')
              }
              .width('100%')
              .padding(14)
              .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
              .borderRadius(ImmersiveLight.RADIUS_CARD)
              .clip(true)
            }
          }, (plugin: PluginMeta) => `${plugin.id}_${plugin.enabled}_${plugin.updated_at}`)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      } else if (this.section === 1) {
        // Subscriptions
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 8 }) {
              Text('Add Plugin Subscription')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
              TextInput({ text: this.subName, placeholder: 'Subscription name (optional)' })
                .height(38)
                .onChange((v: string) => {
                  this.subName = v;
                })
              TextInput({ text: this.subUrl, placeholder: 'https://.../plugins.json' })
                .height(38)
                .onChange((v: string) => {
                  this.subUrl = v;
                })
              Row({ space: 8 }) {
                Button('Add Subscription')
                  .layoutWeight(1)
                  .height(36)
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
                      this.statusMsg = 'Subscription added';
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
                Button('Sync All')
                  .layoutWeight(1)
                  .height(36)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                  .onClick(async () => {
                    try {
                      const synced = await WhaleCoreBridge.syncSubscriptions();
                      await WhaleStore.get().refreshPlugins();
                      await WhaleStore.get().refreshSubscriptions();
                      this.statusMsg = `Synced ${synced.length} plugins from subscriptions`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  })
              }
            }
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
          }

          ForEach(this.subscriptions, (sub: Subscription) => {
            ListItem() {
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text(sub.name.length > 0 ? sub.name : 'Subscription Feed')
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Text(sub.url)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button('Remove')
                  .height(30)
                  .fontSize(11)
                  .fontColor(ImmersiveLight.ACCENT_ROSE)
                  .backgroundColor('#12F43F5E')
                  .onClick(async () => {
                    await WhaleCoreBridge.removeSubscription(sub.id);
                    await WhaleStore.get().refreshSubscriptions();
                  })
              }
              .width('100%')
              .padding(14)
              .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
              .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
            }
          }, (sub: Subscription) => sub.id)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      } else {
        // Plugin Debug Console + Redacted Logs
        List({ space: 10 }) {
          ListItem() {
            Column({ space: 10 }) {
              Text('Plugin Debug Console')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)

              if (this.plugins.length > 0) {
                Scroll() {
                  Row({ space: 6 }) {
                    ForEach(this.plugins, (p: PluginMeta) => {
                      Button(p.id)
                        .height(28)
                        .fontSize(11)
                        .fontColor(this.debugPluginId === p.id ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
                        .backgroundColor(
                          this.debugPluginId === p.id ? ImmersiveLight.ACCENT_PRIMARY : '#10000000'
                        )
                        .onClick(() => {
                          this.debugPluginId = p.id;
                        })
                    }, (p: PluginMeta) => p.id)
                  }
                }
                .scrollable(ScrollDirection.Horizontal)
                .scrollBar(BarState.Off)
              }

              Scroll() {
                Row({ space: 6 }) {
                  ForEach(
                    ['search', 'getTopLists', 'getRecommendSheetTags', 'getRecommendSheets', 'getMediaSource', 'getLyric'],
                    (m: string) => {
                      Button(m)
                        .height(28)
                        .fontSize(11)
                        .fontColor(this.debugMethod === m ? '#FFFFFF' : ImmersiveLight.TEXT_SECONDARY)
                        .backgroundColor(
                          this.debugMethod === m ? ImmersiveLight.ACCENT_PRIMARY : '#10000000'
                        )
                        .onClick(() => {
                          this.debugMethod = m;
                          if (m === 'search') {
                            this.debugArgsJson = '["jay", 1, "music"]';
                          } else if (m === 'getTopLists' || m === 'getRecommendSheetTags') {
                            this.debugArgsJson = '[]';
                          } else if (m === 'getRecommendSheets') {
                            this.debugArgsJson = '["", 1]';
                          }
                        })
                    },
                    (m: string) => m
                  )
                }
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)

              TextArea({ text: this.debugArgsJson, placeholder: 'Method arguments JSON array [...]' })
                .height(74)
                .fontSize(12)
                .onChange((v: string) => {
                  this.debugArgsJson = v;
                })

              Row({ space: 8 }) {
                Button(this.debugRunning ? 'Running...' : 'Execute Debug Call')
                  .layoutWeight(1)
                  .height(36)
                  .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                  .enabled(!this.debugRunning)
                  .onClick(() => {
                    this.runDebugCall();
                  })
                Button('Refresh Logs')
                  .height(36)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                  .onClick(() => {
                    WhaleStore.get().refreshLogs(
                      this.debugPluginId.length > 0 ? this.debugPluginId : undefined
                    );
                  })
              }

              if (this.debugResult !== null) {
                Column({ space: 6 }) {
                  Text(
                    `${this.debugResult.ok ? 'OK' : 'ERROR'} · ${this.debugResult.duration_ms} ms`
                  )
                    .fontSize(12)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.debugResult.ok ? ImmersiveLight.ACCENT_EMERALD : ImmersiveLight.ACCENT_ROSE)
                  Text(this.debugResult.error ?? this.debugResult.raw_json ?? '')
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    .maxLines(12)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .copyOption(CopyOptions.LocalDevice)
                }
                .width('100%')
                .padding(10)
                .backgroundColor('#0A000000')
                .borderRadius(ImmersiveLight.RADIUS_SMALL)
              }
            }
            .padding(14)
            .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
          }

          ListItem() {
            Text(`Redacted Engine Logs (${this.logs.length})`)
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(ImmersiveLight.TEXT_PRIMARY)
              .padding({ left: 4, top: 4 })
          }

          ForEach(this.logs, (entry: PluginLogEntry, idx: number) => {
            ListItem() {
              Column({ space: 2 }) {
                Row() {
                  Text(`[${entry.level.toUpperCase()}] ${entry.plugin_id}`)
                    .fontSize(11)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(
                      entry.level === 'error' ? ImmersiveLight.ACCENT_ROSE : ImmersiveLight.ACCENT_PRIMARY
                    )
                  Blank()
                  Text(new Date(entry.timestamp_ms).toLocaleTimeString())
                    .fontSize(10)
                    .fontColor(ImmersiveLight.TEXT_MUTED)
                }
                .width('100%')
                Text(entry.message)
                  .fontSize(12)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .copyOption(CopyOptions.LocalDevice)
              }
              .width('100%')
              .padding(10)
              .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
              .borderRadius(ImmersiveLight.RADIUS_SMALL)
            }
          }, (entry: PluginLogEntry, idx: number) => `${entry.timestamp_ms}_${entry.plugin_id}_${idx}`)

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
  }
}
