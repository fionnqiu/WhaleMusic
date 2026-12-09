import {
  SymbolGlyphModifier,
  TextModifier
} from '@kit.ArkUI';
import { HdsListItemCard, IconSize, PrefixIcon, SuffixArrow } from '@kit.UIDesignKit';
import {
  AppSettings,
  PluginMeta
} from '../bridge/WhaleCoreBridge';
import {
  AppThemeMode,
  WhaleTheme
} from '../theme/WhaleTheme';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { defaultAppSettings } from '../state/WhaleStore';
import { G2Card } from '../components/G2Container';
import {
  AppearanceComponentParam,
  SettingsNavParam,
  SettingsSectionKey,
  SettingsSectionParam
} from './settings/SettingsMenuRows';
import { SettingsSectionView } from './settings/SettingsSectionView';
import { ComponentMaterialDetailView } from './settings/ComponentMaterialDetailView';

export {
  AppearanceComponentParam,
  ComponentMaterialDetailView,
  SettingsNavParam,
  SettingsSectionKey,
  SettingsSectionParam,
  SettingsSectionView
};

interface SettingsMenuItem {
  key: SettingsSectionKey;
  title: string;
  subtitle: string;
  icon: Resource;
  tint: string | Resource;
  badgeBg: Resource;
}

/**
 * 一级「设置」菜单列表页（HarmonyOS 7 分组 G2 卡片设计）：
 * - 按鸿蒙原生设置视觉风格划分为 4 个 G2 卡片分组（音源与平台 / 播放与存储 / 数据与同步 / 关于），
 *   保留全部二级设置页面入口不变。
 */
@Component
export struct SettingsView {
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_cacheBytes') cacheBytes: number = 0;
  @StorageProp('wm_cacheTrackCount') cacheTrackCount: number = 0;
  @StorageProp('wm_settings') storedSettings: AppSettings = defaultAppSettings();
  @StorageProp('wm_engineVersion') engineVersion: string = '';
  @StorageProp('wm_themeMode') themeMode: AppThemeMode = 'system';
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Consume('navPathStack') navPathStack: NavPathStack;

  private formatCacheCapLabel(bytes: number): string {
    const mb = Math.round(bytes / (1024 * 1024));
    if (mb >= 1024) {
      return `${(mb / 1024).toFixed(mb % 1024 === 0 ? 0 : 1)} GB`;
    }
    return `${mb} MB`;
  }

  private sourceItems(): SettingsMenuItem[] {
    const builtinCount = this.plugins.filter((p: PluginMeta) => p.source_kind === 'builtin_platform' && p.enabled).length;
    const lxCount = this.plugins.filter((p: PluginMeta) => p.source_kind !== 'builtin_platform' && p.enabled).length;
    return [
      {
        key: 'platforms',
        title: '平台',
        subtitle: `已启用 ${builtinCount} 个平台`,
        icon: $r('sys.symbol.music_house_fill'),
        tint: WhaleTheme.ACCENT_PRIMARY,
        badgeBg: WhaleTheme.ACCENT_SOFT
      },
      {
        key: 'lx_sources',
        title: 'LX 音源',
        subtitle: `已启用 ${lxCount} 个音源`,
        icon: $r('sys.symbol.dot_radiowaves'),
        tint: WhaleTheme.ACCENT_EMERALD,
        badgeBg: WhaleTheme.CARD_EMERALD_SOFT
      }
    ];
  }

  private mediaItems(): SettingsMenuItem[] {
    return [
      {
        key: 'playback',
        title: '播放设置',
        subtitle: '音质、换源策略与本地优先',
        icon: $r('sys.symbol.slider_horizontal_2'),
        tint: WhaleTheme.ACCENT_PRIMARY,
        badgeBg: WhaleTheme.ACCENT_SOFT
      },
      {
        key: 'download',
        title: '下载设置',
        subtitle: '音质、目录、命名模板与歌词',
        icon: $r('sys.symbol.arrow_down_circle'),
        tint: WhaleTheme.ACCENT_AMBER,
        badgeBg: WhaleTheme.CARD_AMBER_SOFT
      },
      {
        key: 'cache',
        title: '缓存设置',
        subtitle: (this.storedSettings.stream_cache_limit_mode ?? 'bytes') === 'count'
          ? `已缓存 ${this.cacheTrackCount} 首 / 上限 ${this.storedSettings.stream_cache_max_tracks ?? 100} 首`
          : `已用 ${WhaleTheme.formatBytes(this.cacheBytes)} / 上限 ${this.formatCacheCapLabel(this.storedSettings.stream_cache_max_bytes)}`,
        icon: $r('sys.symbol.externaldrive'),
        tint: WhaleTheme.ACCENT_EMERALD,
        badgeBg: WhaleTheme.CARD_TEAL_SOFT
      }
    ];
  }

  private syncItems(): SettingsMenuItem[] {
    return [
      {
        key: 'lan_sync',
        title: '局域网同步',
        subtitle: '同 Wi-Fi 设备直连同步',
        icon: $r('sys.symbol.wifi'),
        tint: WhaleTheme.ACCENT_PRIMARY,
        badgeBg: WhaleTheme.ACCENT_SOFT
      },
      {
        key: 'backup',
        title: '离线备份',
        subtitle: '自建歌单与收藏导出恢复',
        icon: $r('sys.symbol.archivebox'),
        tint: WhaleTheme.ACCENT_AMBER,
        badgeBg: WhaleTheme.CARD_AMBER_SOFT
      }
    ];
  }

  private aboutItems(): SettingsMenuItem[] {
    return [
      {
        key: 'appearance',
        title: '外观主题',
        subtitle: `${WhaleTheme.themeModeLabel(this.themeMode)} · 组件级沉浸光感`,
        icon: $r('sys.symbol.paintbrush'),
        tint: WhaleTheme.ACCENT_PRIMARY,
        badgeBg: WhaleTheme.ACCENT_SOFT
      },
      {
        key: 'about',
        title: '关于',
        subtitle: this.engineVersion.length > 0 ? `WhaleMusic · v${this.engineVersion}` : 'WhaleMusic',
        icon: $r('sys.symbol.info_circle'),
        tint: WhaleTheme.TEXT_SECONDARY,
        badgeBg: WhaleTheme.SURFACE_ELEVATED
      }
    ];
  }

  private openSection(item: SettingsMenuItem): void {
    const param: SettingsSectionParam = {
      section: item.key,
      title: item.title
    };
    this.navPathStack.pushPath({ name: 'SettingsSection', param: param });
  }

  @Builder
  SettingsGroupCard(items: SettingsMenuItem[]) {
    G2Card({
      radius: WhaleTheme.RADIUS_MD,
      cardPadding: { left: 4, right: 4, top: 4, bottom: 4 }
    }) {
      Column() {
        ForEach(items, (item: SettingsMenuItem, idx: number) => {
          Column() {
            HdsListItemCard({
              prefixItem: new PrefixIcon({
                iconSize: IconSize.SYSTEM_ICON,
                iconValue: {
                  symbol: new SymbolGlyphModifier(item.icon).fontColor([item.tint])
                }
              }),
              textItem: {
                primaryText: {
                  text: item.title,
                  modifier: new TextModifier().fontColor(WhaleTheme.TEXT_PRIMARY)
                },
                secondaryText: {
                  text: item.subtitle,
                  modifier: new TextModifier().fontColor(WhaleTheme.TEXT_SECONDARY)
                }
              },
              suffixItem: new SuffixArrow({ color: WhaleTheme.TEXT_MUTED }),
              cardBackgroundColor: Color.Transparent,
              cardBorderRadius: WhaleTheme.RADIUS_MD,
              hoverBorderRadius: WhaleTheme.RADIUS_MD,
              onClick: () => {
                this.openSection(item);
              }
            })

            if (idx < items.length - 1) {
              Divider()
                .color(WhaleTheme.DIVIDER)
                .strokeWidth(0.5)
                .margin({ left: 56, right: 12 })
            }
          }
          .width('100%')
        }, (item: SettingsMenuItem) => `${item.key}_${item.subtitle}`)
      }
      .width('100%')
    }
  }

  build() {
    List({ space: WhaleTheme.GAP_CARD }) {
      ListItem() {
        Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
      }

      ListItem() {
        this.SettingsGroupCard(this.sourceItems())
      }

      ListItem() {
        this.SettingsGroupCard(this.mediaItems())
      }

      ListItem() {
        this.SettingsGroupCard(this.syncItems())
      }

      ListItem() {
        this.SettingsGroupCard(this.aboutItems())
      }

      ListItem() {
        Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
      }
    }
    .width('100%')
    .constraintSize({ maxWidth: 960 })
    .height('100%')
    .padding({
      left: WhaleTheme.pageMargin(this.breakpoint),
      right: WhaleTheme.pageMargin(this.breakpoint)
    })
    .backgroundColor(WhaleTheme.PAGE_BG)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }
}
