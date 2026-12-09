import { OperationType, SubHeader } from '@kit.ArkUI';
import {
  DownloadTask,
  LocalTrack,
  MusicSheet,
  PlatformAccountInfo,
  Playlist,
  PluginMeta,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { SmoothCorner } from '../theme/SmoothCorner';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { WhaleStore } from '../state/WhaleStore';
import { SheetNavParam } from '../components/SheetDetailView';
import { MusicSheetDataSource } from '../components/SheetDataSource';
import { PlatformLoginSheet } from '../components/PlatformLoginSheet';
import { PlatformLogo } from '../components/PlatformLogo';
import { G2Artwork, G2Card, G2ClipBox } from '../components/G2Container';
import { LibraryCategoryParam, LibraryCategoryType } from './LibraryCategoryView';
import { LocalDownloadsParam } from './LocalDownloadsView';

/**
 * 「我的」一级主页面（HarmonyOS 7 沉浸光感 + G2 连续圆角重设计）：
 * - 顶部账号卡片（`G2Card`）：整合原顶栏平台登录/切换下拉菜单（`THICK` 沉浸光感菜单）；
 * - 紧凑单行 4 入口卡：「收藏」「本地」「下载」「最近播放」，G2 平滑圆角 + 32vp 图标徽章；
 * - 中部「云端歌单」：外层固定边距裁剪盒 + 无外盒 120% 放大横滑 G2 封面卡片，严格只读；
 * - 下方「自定义歌单」：去掉外盒与副标题，与云端歌单左右完全齐边，响应式 3/4/5 列网格。
 */
@Component
export struct LibraryView {
  scroller: Scroller = new Scroller();

  @StorageProp('wm_plugins') @Watch('onPluginsChanged') plugins: PluginMeta[] = [];
  @StorageProp('wm_platformAccounts') @Watch('onAccountStateChanged') platformAccounts: PlatformAccountInfo[] = [];
  @StorageLink('wm_mineActivePlatform') @Watch('onActivePlatformChanged') mineActivePlatform: string = '';
  @StorageLink('wm_mineLoginRequest') @Watch('onLoginRequestChanged') mineLoginRequest: string = '';

  @StorageProp('wm_favorites') favorites: Track[] = [];
  @StorageProp('wm_playlists') @Watch('onPlaylistsChanged') playlists: Playlist[] = [];
  @StorageProp('wm_history') history: Track[] = [];
  @StorageProp('wm_localTracks') localTracks: LocalTrack[] = [];
  @StorageProp('wm_downloads') downloads: DownloadTask[] = [];
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('windowWidthVp') windowWidthVp: number = 390;
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private cloudSheets: MusicSheet[] = [];
  @State private cachedCustomPlaylists: Playlist[] = [];
  @State private loadingCloud: boolean = false;
  @State private loadedForKey: string = '';
  @State private avatarLoadFailed: boolean = false;

  @State private loginPlugin: PluginMeta | null = null;
  @State private showLoginSheet: boolean = false;
  /** 实测可排布宽度，用于让横滑云端歌单与 3/4/5 列网格自定义歌单保持精确一致的封面边长与左右齐边 */
  @State private playlistContainerWidth: number = 0;
  private readonly PLAYLIST_GAP: number = 10;
  private cloudSheetDataSource: MusicSheetDataSource = new MusicSheetDataSource();

  aboutToAppear(): void {
    this.cachedCustomPlaylists = this.playlists.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
    this.ensureActivePlatformEnabled();
    this.syncCloudForCurrentSelection(false);
    if (this.mineLoginRequest.length > 0) {
      this.onLoginRequestChanged();
    }
  }

  onPlaylistsChanged(): void {
    this.cachedCustomPlaylists = this.playlists.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
  }

  onPluginsChanged(): void {
    this.ensureActivePlatformEnabled();
  }

  private ensureActivePlatformEnabled(): void {
    const supported = this.loginSupportedPlatforms();
    if (this.mineActivePlatform.length > 0 && !supported.some((p: PluginMeta) => p.id === this.mineActivePlatform)) {
      const next = supported.find((p: PluginMeta) => this.isPlatformLoggedIn(p.id));
      this.mineActivePlatform = next !== undefined ? next.id : '';
      if (this.mineActivePlatform.length === 0) {
        this.cloudSheets = [];
        this.loadedForKey = '';
      }
    }
  }

  onAccountStateChanged(): void {
    this.avatarLoadFailed = false;
    this.ensureActivePlatformEnabled();
    this.syncCloudForCurrentSelection(false);
  }

  onActivePlatformChanged(): void {
    this.avatarLoadFailed = false;
    const supported = this.loginSupportedPlatforms();
    if (this.mineActivePlatform.length > 0 && !supported.some((p: PluginMeta) => p.id === this.mineActivePlatform)) {
      this.mineActivePlatform = '';
      this.cloudSheets = [];
      this.cloudSheetDataSource.replaceAll([]);
      this.loadedForKey = '';
      WhaleStore.get().releaseCloudPlaylistCache();
      return;
    }
    this.syncCloudForCurrentSelection(false);
  }

  onLoginRequestChanged(): void {
    const req = this.mineLoginRequest.trim();
    if (req.length === 0) {
      return;
    }
    const colonIdx = req.indexOf(':');
    const pid = colonIdx >= 0 ? req.substring(0, colonIdx) : req;
    if (pid === 'kg') {
      WhaleStore.get().showToast('酷狗音乐暂不支持账号登录');
      AppStorage.setOrCreate<string>('wm_mineLoginRequest', '');
      return;
    }
    const matched = this.loginSupportedPlatforms().find((p: PluginMeta) => p.id === pid) ?? null;
    if (matched !== null) {
      this.loginPlugin = matched;
      this.showLoginSheet = true;
    } else {
      WhaleStore.get().showToast('该平台已在设置中关闭');
    }
    AppStorage.setOrCreate<string>('wm_mineLoginRequest', '');
  }

  private builtinPlatforms(): PluginMeta[] {
    return this.plugins.filter((p: PluginMeta) => p.source_kind === 'builtin_platform');
  }

  private loginSupportedPlatforms(): PluginMeta[] {
    return this.builtinPlatforms().filter((p: PluginMeta) => p.enabled && p.id !== 'kg');
  }

  private accountFor(id: string): PlatformAccountInfo | null {
    return this.platformAccounts.find((a: PlatformAccountInfo) => a.platform_id === id) ?? null;
  }

  private isPlatformLoggedIn(id: string): boolean {
    return this.accountFor(id)?.logged_in ?? false;
  }

  private currentAccount(): PlatformAccountInfo | null {
    if (this.mineActivePlatform.length === 0) {
      return null;
    }
    return this.accountFor(this.mineActivePlatform);
  }

  private isActivePlatformLoggedIn(): boolean {
    return this.currentAccount()?.logged_in ?? false;
  }

  private async logoutPlatform(pid: string): Promise<void> {
    const plugin = this.plugins.find((p: PluginMeta) => p.id === pid);
    if (plugin === undefined) {
      return;
    }
    const varsObj: Record<string, string> = {};
    const keys = Object.keys(plugin.user_vars_values);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      varsObj[k] = plugin.user_vars_values[k];
    }
    varsObj['cookie'] = '';
    try {
      await WhaleCoreBridge.setPluginUserVars(pid, varsObj);
      WhaleStore.get().releaseCloudPlaylistCache();
      this.cloudSheets = [];
      this.loadedForKey = '';
      await WhaleStore.get().refreshPlugins();
      await WhaleStore.get().refreshPlatformAccounts();
      WhaleStore.get().showToast('已退出当前平台登录');
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  /** 压缩右侧状态文案为简短单行标签，确保平台菜单在最大宽度约束下永不换行。 */
  private platformMenuLabel(pid: string): string {
    return this.isPlatformLoggedIn(pid) ? '已登录' : '未登录';
  }

  /** 胶囊按钮内展示紧凑短名，避免窄屏下挤压左侧头像与昵称/VIP 标签。 */
  private activePlatformShortName(): string {
    switch (this.mineActivePlatform.trim().toLowerCase()) {
      case 'tx':
      case 'builtin_qq':
      case 'qq':
        return 'QQ音乐';
      case 'wy':
      case 'builtin_netease':
      case 'netease':
        return '网易云';
      case 'kw':
      case 'kuwo':
        return '酷我';
      case 'kg':
      case 'kugou':
        return '酷狗';
      default:
        return this.mineActivePlatform.length > 0 ? this.mineActivePlatform : '平台';
    }
  }

  private entrySubtitle(kind: 'favorites' | 'local' | 'downloads' | 'history'): string {
    if (kind === 'favorites') {
      return `${this.favorites.length} 首`;
    }
    if (kind === 'local') {
      return `${this.localTracks.length} 首`;
    }
    if (kind === 'downloads') {
      return `${this.downloads.length} 首`;
    }
    return `${this.history.length} 首`;
  }

  @Builder
  PlatformMenuItemRow(p: PluginMeta) {
    Row({ space: 10 }) {
      PlatformLogo({ platformId: p.id, logoSize: 22 })

      Text(p.name)
        .fontSize(WhaleTheme.BODY_M)
        .fontWeight(this.mineActivePlatform === p.id ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.mineActivePlatform === p.id ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_PRIMARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      Text(this.platformMenuLabel(p.id))
        .fontSize(WhaleTheme.CAPTION_L)
        .fontWeight(this.isPlatformLoggedIn(p.id) ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.isPlatformLoggedIn(p.id) ? WhaleTheme.ACCENT_EMERALD : WhaleTheme.TEXT_MUTED)
        .maxLines(1)

      if (this.mineActivePlatform === p.id) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(14)
          .fontColor([WhaleTheme.ACCENT_PRIMARY])
      }
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  PlatformLoginMenuBuilder() {
    Menu() {
      if (this.loginSupportedPlatforms().length === 0) {
        MenuItem({ content: '暂无已启用的平台（请在设置 → 平台开启）' })
          .enabled(false)
      } else {
        ForEach(this.loginSupportedPlatforms(), (p: PluginMeta) => {
          MenuItem((): void => this.PlatformMenuItemRow(p))
            .onClick(() => {
              const loggedIn = this.isPlatformLoggedIn(p.id);
              this.mineActivePlatform = p.id;
              if (!loggedIn) {
                AppStorage.setOrCreate<string>('wm_mineLoginRequest', `${p.id}:${Date.now()}`);
              }
            })
        }, (p: PluginMeta) => `${p.id}_${this.mineActivePlatform}_${this.isPlatformLoggedIn(p.id)}_${this.accountFor(p.id)?.nickname ?? ''}`)

        if (this.mineActivePlatform.length > 0 && this.isPlatformLoggedIn(this.mineActivePlatform)) {
          // 去掉多余分组标题，保留原生分隔并约束最大宽度对齐鸿蒙菜单规范（224~260vp，全项单行不换行）
          MenuItemGroup() {
            MenuItem({ content: '重新登录 / 更换凭证' })
              .contentFontColor(WhaleTheme.TEXT_PRIMARY)
              .onClick(() => {
                AppStorage.setOrCreate<string>('wm_mineLoginRequest', `${this.mineActivePlatform}:${Date.now()}`);
              })
            MenuItem({ content: '退出当前平台登录' })
              .contentFontColor(WhaleTheme.ACCENT_ROSE)
              .onClick(() => {
                this.logoutPlatform(this.mineActivePlatform);
              })
          }
        }
      }
    }
    .constraintSize({ minWidth: 224, maxWidth: 260 })
  }

  private sortLikedCloudFirst(sheets: MusicSheet[]): MusicSheet[] {
    const likedList: MusicSheet[] = [];
    const restList: MusicSheet[] = [];
    for (let i = 0; i < sheets.length; i++) {
      const s = sheets[i];
      if (s.title.includes('我喜欢') || s.title.includes('喜欢的音乐')) {
        likedList.push(s);
      } else {
        restList.push(s);
      }
    }
    return likedList.concat(restList);
  }

  private async syncCloudForCurrentSelection(forceReload: boolean): Promise<void> {
    const acct = this.currentAccount();
    if (this.mineActivePlatform.length === 0 || acct === null || !acct.logged_in) {
      this.cloudSheets = [];
      this.cloudSheetDataSource.replaceAll([]);
      this.loadedForKey = '';
      this.loadingCloud = false;
      return;
    }
    const uid = acct.user_id ?? '';
    const key = `${this.mineActivePlatform}_${uid}`;
    if (!forceReload && this.loadedForKey === key && this.cloudSheets.length > 0) {
      return;
    }

    // 若命中同平台同账号本地缓存且非手动强制刷新，直接本地加载不再重复请求网络
    if (!forceReload) {
      const cached = WhaleStore.get().getCachedCloudPlaylists(this.mineActivePlatform, uid);
      if (cached !== null) {
        const sortedCached = this.sortLikedCloudFirst(cached);
        this.cloudSheets = sortedCached;
        this.cloudSheetDataSource.replaceAll(sortedCached);
        this.loadedForKey = key;
        this.loadingCloud = false;
        return;
      }
    }

    // 切换平台（或手动刷新）时先释放旧平台内存与磁盘缓存，再拉取并缓存新平台歌单
    WhaleStore.get().releaseCloudPlaylistCache();
    this.cloudSheets = [];
    this.cloudSheetDataSource.replaceAll([]);
    this.loadingCloud = true;
    try {
      const sheets = await WhaleCoreBridge.listPlatformAccountPlaylists(this.mineActivePlatform);
      const sorted = this.sortLikedCloudFirst(sheets);
      this.cloudSheets = sorted;
      this.cloudSheetDataSource.replaceAll(sorted);
      this.loadedForKey = key;
      WhaleStore.get().saveCachedCloudPlaylists(this.mineActivePlatform, uid, sorted);
    } catch (err) {
      this.cloudSheets = [];
      this.cloudSheetDataSource.replaceAll([]);
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.loadingCloud = false;
    }
  }

  private customPlaylists(): Playlist[] {
    return this.cachedCustomPlaylists;
  }

  private playlistColumns(): number {
    if (this.breakpoint === 'lg') {
      return 5;
    }
    if (this.breakpoint === 'md') {
      return 4;
    }
    return 3;
  }

  private playlistColumnsTemplate(): string {
    if (this.breakpoint === 'lg') {
      return '1fr 1fr 1fr 1fr 1fr';
    }
    if (this.breakpoint === 'md') {
      return '1fr 1fr 1fr 1fr';
    }
    return '1fr 1fr 1fr';
  }

  private playlistCoverSize(): number {
    const cols = this.playlistColumns();
    const usable = this.playlistContainerWidth > 0
      ? this.playlistContainerWidth
      : Math.max(280, this.windowWidthVp - WhaleTheme.pageMargin(this.breakpoint) * 2);
    // 无外盒包裹后直接使用列宽计算封面边长，3 列手机端约 113vp（相当于此前带内边距小卡的 ~120%）
    return Math.max(96, (usable - this.PLAYLIST_GAP * (cols - 1)) / cols);
  }

  @Builder
  PlaylistCompactCard(coverUrl: string, title: string, onAction: () => void) {
    // 去掉外层 G2Card 盒子与副标题，仅展示无框大封面 + 歌单名称
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: 6 }) {
        G2Artwork({
          imageUrl: coverUrl,
          fixedSize: 0,
          radius: 12,
          placeholderIcon: $r('sys.symbol.music_note_list'),
          iconSize: 30
        })

        Text(title)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .lineHeight(18)
          .fontColor(WhaleTheme.TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(0)
    .backgroundColor(Color.Transparent)
    .borderRadius(12)
    .accessibilityText(title)
    .onClick(onAction)
  }

  private openCategory(category: LibraryCategoryType, title: string): void {
    const param: LibraryCategoryParam = { category: category, title: title };
    this.navPathStack.pushPath({ name: 'LibraryCategory', param: param });
  }

  private openLocalDownloads(tab: number = 0, title?: string): void {
    const param: LocalDownloadsParam = {
      initialTab: tab,
      title: title ?? (tab === 1 ? '下载' : '本地'),
      dedicated: true
    };
    this.navPathStack.pushPath({ name: 'LocalDownloads', param: param });
  }

  private openReadOnlyCloudSheet(sheet: MusicSheet): void {
    const navParam: SheetNavParam = {
      pluginId: this.mineActivePlatform,
      title: sheet.title,
      coverUrl: sheet.cover_url,
      extraJson: sheet.extra_json,
      isTopList: false,
      detailKind: 'sheet'
    };
    this.navPathStack.pushPath({ name: 'SheetDetail', param: navParam });
  }

  private async openCustomPlaylist(pl: Playlist): Promise<void> {
    try {
      const tracks = await WhaleCoreBridge.getPlaylistTracks(pl.id);
      const param: SheetNavParam = {
        pluginId: 'library',
        title: pl.name,
        coverUrl: pl.cover_url,
        extraJson: '{}',
        isTopList: false,
        preloadedSheet: {
          plugin_id: 'library',
          raw_id: pl.id,
          title: pl.name,
          cover_url: pl.cover_url,
          tracks: tracks,
          extra_json: '{}'
        }
      };
      this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async saveCapturedCookie(plugin: PluginMeta, cookie: string): Promise<void> {
    const varsObj: Record<string, string> = {};
    const keys = Object.keys(plugin.user_vars_values);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      varsObj[k] = plugin.user_vars_values[k];
    }
    varsObj['cookie'] = cookie;
    try {
      await WhaleCoreBridge.setPluginUserVars(plugin.id, varsObj);
      await WhaleStore.get().refreshPlugins();
      await WhaleStore.get().refreshPlatformAccounts();
      this.mineActivePlatform = plugin.id;
      this.showLoginSheet = false;
      this.loginPlugin = null;
      await this.syncCloudForCurrentSelection(true);
      WhaleStore.get().showSuccess('登录成功，已同步账号资料与云端歌单');
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
      this.showLoginSheet = false;
      this.loginPlugin = null;
    }
  }

  @Builder
  PlatformLoginSheetBuilder() {
    PlatformLoginSheet({
      plugin: this.loginPlugin,
      onSuccess: async (cookie: string) => {
        if (this.loginPlugin !== null) {
          await this.saveCapturedCookie(this.loginPlugin, cookie);
        }
      },
      onClose: () => {
        this.showLoginSheet = false;
        this.loginPlugin = null;
      }
    })
  }

  /** 紧凑单行四项快捷入口卡（收藏 / 本地 / 下载 / 最近播放），缩小内边距与图标以适配单行四列布局 */
  @Builder
  TopEntryCard(
    icon: Resource,
    iconTint: string | Resource,
    badgeBg: Resource,
    title: string,
    kind: 'favorites' | 'local' | 'downloads' | 'history',
    onAction: () => void
  ) {
    Column() {
      G2Card({
        radius: 14,
        cardPadding: { left: 6, right: 6, top: 10, bottom: 10 },
        clickable: true,
        onCardClick: onAction
      }) {
        Column({ space: 6 }) {
          Column() {
            SymbolGlyph(icon)
              .fontSize(17)
              .fontColor([iconTint])
          }
          .width(32)
          .height(32)
          .borderRadius(9)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(badgeBg)
          .clipShape(SmoothCorner.createClipShape(32, 32, 9))

          Text(title)
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(WhaleTheme.TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.entrySubtitle(kind))
            .fontSize(11)
            .fontColor(WhaleTheme.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      }
    }
    .width('100%')
    .accessibilityGroup(true)
    .accessibilityText(`${title}，${this.entrySubtitle(kind)}`)
  }

  @Builder
  PlatformSwitcherButton(loggedIn: boolean) {
    // 32vp 紧凑全胶囊配 40vp 纵向触控热区，去除大块蓝底改为柔和中性表面 + 微边，避免挤压左侧昵称与 VIP 标签
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Row({ space: 6 }) {
        if (this.mineActivePlatform.length > 0) {
          PlatformLogo({ platformId: this.mineActivePlatform, logoSize: 18 })
        } else {
          SymbolGlyph($r('sys.symbol.person_fill'))
            .fontSize(14)
            .fontColor([loggedIn ? WhaleTheme.TEXT_PRIMARY : WhaleTheme.ACCENT_PRIMARY])
        }

        Text(loggedIn ? this.activePlatformShortName() : '去登录')
          .fontSize(WhaleTheme.CAPTION_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(loggedIn ? WhaleTheme.TEXT_PRIMARY : WhaleTheme.ACCENT_PRIMARY)
          .maxLines(1)

        SymbolGlyph($r('sys.symbol.chevron_down'))
          .fontSize(11)
          .fontColor([loggedIn ? WhaleTheme.TEXT_SECONDARY : WhaleTheme.ACCENT_PRIMARY])
      }
      .padding({ left: 8, right: 10 })
      .alignItems(VerticalAlign.Center)
    }
    .height(32)
    .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
    .border({ width: 0.6, color: WhaleTheme.CARD_BORDER })
    .responseRegion({ x: 0, y: -4, width: '100%', height: 40 })
    .accessibilityText(loggedIn ? `切换平台，当前${this.activePlatformShortName()}` : '选择平台去登录')
    .bindMenu(this.PlatformLoginMenuBuilder(), {
      placement: Placement.BottomRight,
      offset: { x: 0, y: 6 },
      systemMaterial: WhaleTheme.createThickMaterial()
    })
  }

  @Builder
  AccountHeaderCard() {
    G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
      if (this.isActivePlatformLoggedIn()) {
        Row({ space: WhaleTheme.GAP_CARD }) {
          if ((this.currentAccount()?.avatar_url ?? '').length > 0 && !this.avatarLoadFailed) {
            Image(this.currentAccount()?.avatar_url)
              .width(52)
              .height(52)
              .borderRadius(26)
              .objectFit(ImageFit.Cover)
              .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
              .onError(() => {
                this.avatarLoadFailed = true;
              })
          } else {
            PlatformLogo({ platformId: this.mineActivePlatform, logoSize: 52 })
          }

          Column({ space: 4 }) {
            Row({ space: 6 }) {
              Text(this.currentAccount()?.nickname ?? '已登录用户')
                .fontSize(WhaleTheme.SUBTITLE_M)
                .fontWeight(FontWeight.Bold)
                .fontColor(WhaleTheme.TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(this.currentAccount()?.is_vip ? 0 : 1)

              // 仅在账号确实具备有效会员权益时展示 VIP 标签，普通账号不再显示冗余状态标签
              if (this.currentAccount()?.is_vip) {
                G2ClipBox({ radius: WhaleTheme.RADIUS_XS }) {
                  Text(this.currentAccount()?.vip_label ?? '会员')
                    .fontSize(WhaleTheme.CAPTION_M)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(WhaleTheme.BADGE_WARN_TEXT)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .backgroundColor(WhaleTheme.BADGE_WARN_BG)
                    .borderRadius(WhaleTheme.RADIUS_XS)
                }
              }
            }

            Text(
              (this.currentAccount()?.user_id ?? '').length > 0
                ? `已登录 · ID ${this.currentAccount()?.user_id}`
                : '已登录账号'
            )
              .fontSize(WhaleTheme.BODY_S)
              .fontColor(WhaleTheme.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          this.PlatformSwitcherButton(true)
        }
        .width('100%')
      } else {
        Row({ space: WhaleTheme.GAP_CARD }) {
          if (this.mineActivePlatform.length > 0) {
            PlatformLogo({ platformId: this.mineActivePlatform, logoSize: 44 })
          } else {
            Column() {
              SymbolGlyph($r('sys.symbol.person_fill'))
                .fontSize(22)
                .fontColor([WhaleTheme.ACCENT_PRIMARY])
            }
            .width(44)
            .height(44)
            .borderRadius(22)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(WhaleTheme.ACCENT_SOFT)
          }

          Column({ space: 3 }) {
            Text('登录音乐平台账号')
              .fontSize(WhaleTheme.SUBTITLE_M)
              .fontWeight(FontWeight.Bold)
              .fontColor(WhaleTheme.TEXT_PRIMARY)
            Text('选择平台登录，同步头像资料与云端歌单')
              .fontSize(WhaleTheme.BODY_S)
              .fontColor(WhaleTheme.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          this.PlatformSwitcherButton(false)
        }
        .width('100%')
      }
    }
  }

  build() {
    Scroll(this.scroller) {
      // HdsNavigation 开启了顶部 ignoreLayoutSafeArea，Scroll 起点位于屏幕顶边 y=0；
      // 必须配合 Scroll.align(Alignment.TopStart) 防止内容不足一屏时垂直居中，并与首页共享严格一致的顶部间距（topSafeVp + 56 + 8）。
      Column({ space: WhaleTheme.GAP_CARD }) {
        // 0. 顶部平台账号卡（内含原生沉浸切换菜单）
        Column() {
          this.AccountHeaderCard()
        }
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })

        // 1. 紧凑单行四入口卡：收藏 / 本地 / 下载 / 最近播放
        Grid() {
          GridItem() {
            this.TopEntryCard(
              $r('sys.symbol.heart_fill'),
              WhaleTheme.ACCENT_ROSE,
              WhaleTheme.CARD_ROSE_SOFT,
              '收藏',
              'favorites',
              () => {
                this.openCategory('favorites', '收藏');
              }
            )
          }

          GridItem() {
            this.TopEntryCard(
              $r('sys.symbol.folder_fill'),
              WhaleTheme.ACCENT_EMERALD,
              WhaleTheme.CARD_TEAL_SOFT,
              '本地',
              'local',
              () => {
                this.openLocalDownloads(0, '本地');
              }
            )
          }

          GridItem() {
            this.TopEntryCard(
              $r('sys.symbol.arrow_down_circle'),
              WhaleTheme.ACCENT_PRIMARY,
              WhaleTheme.ACCENT_SOFT,
              '下载',
              'downloads',
              () => {
                this.openLocalDownloads(1, '下载');
              }
            )
          }

          GridItem() {
            this.TopEntryCard(
              $r('sys.symbol.clock'),
              WhaleTheme.ACCENT_AMBER,
              WhaleTheme.CARD_AMBER_SOFT,
              '最近播放',
              'history',
              () => {
                this.openCategory('history', '最近播放');
              }
            )
          }
        }
        .columnsTemplate('1fr 1fr 1fr 1fr')
        .columnsGap(8)
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })

        // 2. 中部「云端歌单」（仅在当前选定平台已登录时展示，严格只读）
        if (this.isActivePlatformLoggedIn()) {
          Column({ space: WhaleTheme.GAP_MD }) {
            Row({ space: 8 }) {
              PlatformLogo({ platformId: this.mineActivePlatform, logoSize: 20 })
              Text($r('app.string.section_cloud_sheets'))
                .fontSize(WhaleTheme.SUBTITLE_L)
                .fontWeight(FontWeight.Bold)
                .fontColor(WhaleTheme.TEXT_PRIMARY)
              Blank()
              Button(this.loadingCloud ? '刷新中' : '刷新', { type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(28)
                .responseRegion({ x: -6, y: -6, width: 52, height: 40 })
                .padding({ left: 8, right: 4 })
                .fontSize(WhaleTheme.BODY_S)
                .fontWeight(FontWeight.Medium)
                .fontColor(WhaleTheme.ACCENT_PRIMARY)
                .enabled(!this.loadingCloud)
                .onClick(() => {
                  this.syncCloudForCurrentSelection(true);
                })
            }
            .width('100%')
            .padding({
              left: WhaleTheme.pageMargin(this.breakpoint),
              right: WhaleTheme.pageMargin(this.breakpoint),
              top: 4
            })

            if (this.loadingCloud && this.cloudSheets.length === 0) {
              Column() {
                G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
                  Row({ space: 10 }) {
                    LoadingProgress()
                      .width(20)
                      .height(20)
                      .color(WhaleTheme.ACCENT_PRIMARY)
                    Text('正在读取云端歌单…')
                      .fontSize(WhaleTheme.BODY_M)
                      .fontColor(WhaleTheme.TEXT_SECONDARY)
                  }
                }
              }
              .padding({
                left: WhaleTheme.pageMargin(this.breakpoint),
                right: WhaleTheme.pageMargin(this.breakpoint)
              })
            } else if (this.cloudSheets.length === 0) {
              Column() {
                G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 16 }) {
                  Text(
                    this.mineActivePlatform === 'kg'
                      ? '该平台网页端暂未开放个人歌单读取接口'
                      : '当前账号暂无可展示的云端歌单'
                  )
                    .fontSize(WhaleTheme.BODY_M)
                    .fontColor(WhaleTheme.TEXT_SECONDARY)
                }
              }
              .padding({
                left: WhaleTheme.pageMargin(this.breakpoint),
                right: WhaleTheme.pageMargin(this.breakpoint)
              })
            } else {
              // 外层按页面左右边距固定边界并开启 clip(true)，保证横向滚动绝不覆盖屏幕两侧留白，并与自定义歌单完全齐边
              Column() {
                List({ space: this.PLAYLIST_GAP }) {
                  LazyForEach(this.cloudSheetDataSource, (sheet: MusicSheet) => {
                    ListItem() {
                      this.PlaylistCompactCard(
                        sheet.cover_url ?? '',
                        sheet.title,
                        () => {
                          this.openReadOnlyCloudSheet(sheet);
                        }
                      )
                    }
                    .width(this.playlistCoverSize())
                  }, (s: MusicSheet) => `${s.plugin_id}_${s.raw_id}`)
                }
                .listDirection(Axis.Horizontal)
                .width('100%')
                .height(this.playlistCoverSize() + 46)
                .cachedCount(3)
                .clip(true)
                .scrollBar(BarState.Off)
                .edgeEffect(EdgeEffect.Spring)
              }
              .width('100%')
              .padding({
                left: WhaleTheme.pageMargin(this.breakpoint),
                right: WhaleTheme.pageMargin(this.breakpoint)
              })
              .clip(true)
              .onAreaChange((_oldVal: Area, newVal: Area) => {
                const outerW = typeof newVal.width === 'number' ? newVal.width : 0;
                const innerW = outerW - WhaleTheme.pageMargin(this.breakpoint) * 2;
                if (innerW > 0 && Math.abs(innerW - this.playlistContainerWidth) > 0.5) {
                  this.playlistContainerWidth = innerW;
                }
              })
            }
          }
        }

        // 3. 下方「自定义歌单」（唯一支持新建、导入与删除的可编辑区域）
        Column({ space: WhaleTheme.GAP_MD }) {
          SubHeader({
            primaryTitle: $r('app.string.section_custom_playlists'),
            operationType: OperationType.TEXT_ARROW,
            operationItem: [
              {
                value: '新建 / 管理',
                action: () => {
                  this.openCategory('playlists', '自定义歌单');
                }
              }
            ]
          })

          if (this.customPlaylists().length === 0) {
            Row({ space: WhaleTheme.GAP_CARD }) {
              Column() {
                G2Card({
                  radius: WhaleTheme.RADIUS_MD,
                  cardPadding: { left: 14, right: 14, top: 16, bottom: 16 },
                  clickable: true,
                  onCardClick: () => {
                    this.openCategory('playlists', '自定义歌单');
                  }
                }) {
                  Row({ space: 10 }) {
                    SymbolGlyph($r('sys.symbol.plus'))
                      .fontSize(18)
                      .fontColor([WhaleTheme.ACCENT_PRIMARY])
                    Text('创建歌单')
                      .fontSize(WhaleTheme.BODY_M)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                  }
                  .width('100%')
                  .justifyContent(FlexAlign.Center)
                }
              }
              .layoutWeight(1)

              Column() {
                G2Card({
                  radius: WhaleTheme.RADIUS_MD,
                  cardPadding: { left: 14, right: 14, top: 16, bottom: 16 },
                  clickable: true,
                  onCardClick: () => {
                    this.openCategory('playlists', '自定义歌单');
                  }
                }) {
                  Row({ space: 10 }) {
                    SymbolGlyph($r('sys.symbol.square_and_arrow_down'))
                      .fontSize(18)
                      .fontColor([WhaleTheme.ACCENT_PRIMARY])
                    Text('导入歌单')
                      .fontSize(WhaleTheme.BODY_M)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                  }
                  .width('100%')
                  .justifyContent(FlexAlign.Center)
                }
              }
              .layoutWeight(1)
            }
            .width('100%')
            .padding({
              left: WhaleTheme.pageMargin(this.breakpoint),
              right: WhaleTheme.pageMargin(this.breakpoint)
            })
          } else {
            Grid() {
              ForEach(this.customPlaylists(), (pl: Playlist) => {
                GridItem() {
                  this.PlaylistCompactCard(
                    pl.cover_url ?? '',
                    pl.name,
                    () => {
                      this.openCustomPlaylist(pl);
                    }
                  )
                }
              }, (pl: Playlist) => `${pl.id}_${pl.track_count}_${pl.cover_url ?? ''}`)
            }
            .columnsTemplate(this.playlistColumnsTemplate())
            .columnsGap(this.PLAYLIST_GAP)
            .rowsGap(14)
            .width('100%')
            .padding({
              left: WhaleTheme.pageMargin(this.breakpoint),
              right: WhaleTheme.pageMargin(this.breakpoint)
            })
            .onAreaChange((_oldVal: Area, newVal: Area) => {
              const outerW = typeof newVal.width === 'number' ? newVal.width : 0;
              const innerW = outerW - WhaleTheme.pageMargin(this.breakpoint) * 2;
              if (innerW > 0 && Math.abs(innerW - this.playlistContainerWidth) > 0.5) {
                this.playlistContainerWidth = innerW;
              }
            })
          }
        }

        Blank().height(WhaleTheme.tabContentBottomInset(this.bottomSafeVp))
      }
      .width('100%')
      // 与「首页」严格统一：状态栏 + 56vp HdsTitleBar + 8vp 间距 A
      .padding({ top: Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 8 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
    .backgroundColor(WhaleTheme.PAGE_BG)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .bindSheet($$this.showLoginSheet, this.PlatformLoginSheetBuilder(), {
      height: SheetSize.LARGE,
      dragBar: true,
      showClose: false,
      radiusRenderStrategy: RenderStrategy.OFFSCREEN,
      systemMaterial: WhaleTheme.createUltraThickMaterial(),
      onDisappear: () => {
        this.showLoginSheet = false;
        this.loginPlugin = null;
      }
    })
  }
}
