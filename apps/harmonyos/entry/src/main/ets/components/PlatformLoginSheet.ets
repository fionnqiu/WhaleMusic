import {
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { PluginMeta, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { WhaleStore } from '../state/WhaleStore';
import { GlobalToastBanner } from './GlobalToastBanner';
import { PlatformLogo } from './PlatformLogo';
import { G2Card, G2ClipBox } from './G2Container';

export interface PlatformLoginConfig {
  id: string;
  name: string;
  defaultCookieLogin: boolean;
  mobileUrl: string;
  desktopUrl: string;
  defaultDesktop: boolean;
  autoClickLogin: boolean;
  cookieUrls: string[];
  cookieTutorialHost: string;
  requiredKeysHint: string;
  tip: string;
}

interface CollectedCookies {
  header: string;
  map: Map<string, string>;
}

const MOBILE_UA = 'Mozilla/5.0 (Linux; Android 13; HarmonyOS) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';
const DESKTOP_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

export function getPlatformLoginConfig(plugin: PluginMeta | null): PlatformLoginConfig {
  const id = (plugin?.id ?? '').toLowerCase();
  switch (id) {
    case 'wy':
      return {
        id: 'wy',
        name: plugin?.name ?? '网易云音乐',
        defaultCookieLogin: false,
        mobileUrl: 'https://y.music.163.com/m/login',
        desktopUrl: 'https://music.163.com/#/login',
        defaultDesktop: false,
        autoClickLogin: false,
        cookieUrls: [
          'https://music.163.com',
          'https://y.music.163.com',
          'https://interface.music.163.com'
        ],
        cookieTutorialHost: 'music.163.com',
        requiredKeysHint: 'MUSIC_U',
        tip: '完成手机/扫码登录后将自动抓取 MUSIC_U 并回填'
      };
    case 'tx':
      return {
        id: 'tx',
        name: plugin?.name ?? 'QQ 音乐',
        defaultCookieLogin: true,
        mobileUrl: 'https://xui.ptlogin2.qq.com/cgi-bin/xlogin?daid=384&pt_no_auth=1&style=11&appid=1006102&s_url=https%3A%2F%2Fy.qq.com%2Fn%2Fryqq%2Fprofile',
        desktopUrl: 'https://y.qq.com/n/ryqq/profile',
        defaultDesktop: false,
        autoClickLogin: true,
        cookieUrls: [
          'https://y.qq.com',
          'https://u.y.qq.com',
          'https://c.y.qq.com',
          'https://ptlogin2.qq.com'
        ],
        cookieTutorialHost: 'y.qq.com',
        requiredKeysHint: 'qm_keyst（或 qqmusic_key）与 uin',
        tip: '直接登录 QQ 账号即可自动抓取；如需微信登录可切换桌面版进入官网'
      };
    case 'kg':
      return {
        id: 'kg',
        name: plugin?.name ?? '酷狗音乐',
        defaultCookieLogin: true,
        mobileUrl: 'https://m.kugou.com/',
        desktopUrl: 'https://www.kugou.com/',
        defaultDesktop: true,
        autoClickLogin: true,
        cookieUrls: [
          'https://www.kugou.com',
          'https://m.kugou.com',
          'https://wwwapi.kugou.com'
        ],
        cookieTutorialHost: 'www.kugou.com',
        requiredKeysHint: 'userid 与 t（或 token）',
        tip: '已为您拉起酷狗登录弹窗，完成扫码或账号登录后将自动回填'
      };
    case 'kw':
      return {
        id: 'kw',
        name: plugin?.name ?? '酷我音乐',
        defaultCookieLogin: true,
        mobileUrl: 'https://m.kuwo.cn/',
        desktopUrl: 'https://www.kuwo.cn/',
        defaultDesktop: true,
        autoClickLogin: true,
        cookieUrls: [
          'https://www.kuwo.cn',
          'https://m.kuwo.cn'
        ],
        cookieTutorialHost: 'www.kuwo.cn',
        requiredKeysHint: 'userid 与 websid（或 kw_token）',
        tip: '已为您拉起酷我登录弹窗，完成扫码或手机号登录后将自动回填'
      };
    default:
      return {
        id: id,
        name: plugin?.name ?? '音乐平台',
        defaultCookieLogin: false,
        mobileUrl: plugin?.src_url ?? 'https://music.163.com',
        desktopUrl: plugin?.src_url ?? 'https://music.163.com',
        defaultDesktop: false,
        autoClickLogin: false,
        cookieUrls: plugin?.src_url ? [plugin.src_url] : [],
        cookieTutorialHost: 'music.163.com',
        requiredKeysHint: '完整登录 Cookie',
        tip: '在下方完成登录后点击「提取 Cookie」即可自动回填'
      };
  }
}

function isPlatformAuthenticated(platformId: string, map: Map<string, string>): boolean {
  const val = (key: string): string => (map.get(key) ?? '').trim();
  switch (platformId) {
    case 'wy':
      return val('MUSIC_U').length > 0;
    case 'tx':
      return val('qm_keyst').length > 0 || val('qqmusic_key').length > 0;
    case 'kg': {
      const uid = val('userid');
      const kugooId = val('KugooID');
      const hasUid = (uid.length > 0 && uid !== '0') || (kugooId.length > 0 && kugooId !== '0');
      return hasUid && (val('t').length >= 16 || val('token').length > 0);
    }
    case 'kw': {
      const uid = val('userid');
      return uid.length > 0 && uid !== '0' && (val('websid').length > 0 || val('kw_token').length > 0);
    }
    default:
      return map.size > 0;
  }
}

function collectIncognitoCookies(urls: string[]): CollectedCookies {
  const merged = new Map<string, string>();
  for (let i = 0; i < urls.length; i++) {
    const targetUrl = urls[i];
    if (targetUrl.length === 0) {
      continue;
    }
    try {
      const raw = webview.WebCookieManager.fetchCookieSync(targetUrl, true);
      if (!raw || raw.trim().length === 0) {
        continue;
      }
      const pairs = raw.split(';');
      for (let j = 0; j < pairs.length; j++) {
        const piece = pairs[j].trim();
        const eqIdx = piece.indexOf('=');
        if (eqIdx > 0) {
          const name = piece.substring(0, eqIdx).trim();
          const value = piece.substring(eqIdx + 1).trim();
          if (name.length > 0 && value.length > 0) {
            merged.set(name, value);
          }
        }
      }
    } catch (_err) {
      // 忽略暂未访问域名引发的 Cookie 读取异常
    }
  }

  const keys: string[] = [];
  merged.forEach((_v: string, k: string) => {
    keys.push(k);
  });
  keys.sort();
  const entries: string[] = [];
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    entries.push(`${k}=${merged.get(k) ?? ''}`);
  }
  const result: CollectedCookies = {
    header: entries.join('; '),
    map: merged
  };
  return result;
}

/**
 * 平台账号登录半模态面板（遵循官方半模态沉浸光感规范）：
 * - 顶部透明透出半模态 `ULTRA_THICK` 沉浸材质，关闭按钮采用沉浸光感圆形图标按钮；
 * - 内部卡片采用 <60% 不透明度 `SURFACE_SHEET_CARD`（55%）+ G2 连续曲率圆角，无硬边框；
 * - 保留「Cookie 登录 + 4 步获取教程」与「网页 / 扫码登录」完整逻辑不变。
 */
@Component
export struct PlatformLoginSheet {
  @Prop plugin: PluginMeta | null = null;
  onSuccess: (cookie: string) => void = () => {};
  onClose: () => void = () => {};

  @State private loginMode: number = 0; // 0: Cookie 登录, 1: 改用扫码/网页登录
  @State @Watch('onModeIndexesChanged') modeIndexes: number[] = [0];
  @State private cookieDraft: string = '';
  @State private verifying: boolean = false;
  @State private verifyFailedAllowForce: boolean = false;

  @State private isDesktopMode: boolean = false;
  @State private isLoading: boolean = true;
  @State private statusTip: string = '';

  @State private modeSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: 'Cookie 登录' },
      { text: '改用扫码登录' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: WhaleTheme.TEXT_PRIMARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 12,
    selectedFontSize: 12,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: WhaleTheme.SURFACE_SHEET_CARD,
    selectedBackgroundColor: WhaleTheme.ACCENT_PRIMARY
  });

  private controller: webview.WebviewController = new webview.WebviewController();
  private pollTimer: number = -1;
  private hasCaptured: boolean = false;
  private autoTriggeredForUrl: string = '';
  private initialSrc: string = 'https://music.163.com';

  aboutToAppear(): void {
    const cfg = getPlatformLoginConfig(this.plugin);
    this.isDesktopMode = cfg.defaultDesktop;
    this.initialSrc = this.isDesktopMode ? cfg.desktopUrl : cfg.mobileUrl;
    this.cookieDraft = (this.plugin?.user_vars_values['cookie'] ?? '').trim();

    if (cfg.defaultCookieLogin) {
      this.loginMode = 0;
      this.modeIndexes = [0];
      this.statusTip = '推荐使用 Cookie 登录，更稳定且无需频繁扫码';
    } else {
      this.loginMode = 1;
      this.modeIndexes = [1];
      this.statusTip = cfg.tip;
      this.clearIncognitoCookies();
      this.startPollTimer();
    }
  }

  aboutToDisappear(): void {
    this.stopPollTimer();
    this.clearIncognitoCookies();
  }

  private startPollTimer(): void {
    this.stopPollTimer();
    // 定时轮询 Cookie，捕获二维码或无跳转 AJAX 登录写入的 HttpOnly 凭据
    this.pollTimer = setInterval(() => {
      this.inspectCookies(false);
    }, 1500);
  }

  private stopPollTimer(): void {
    if (this.pollTimer !== -1) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  onModeIndexesChanged(): void {
    if (this.modeIndexes.length === 0) {
      return;
    }
    const next = this.modeIndexes[0];
    if (next === this.loginMode) {
      return;
    }
    const cfg = getPlatformLoginConfig(this.plugin);
    this.loginMode = next;
    this.verifyFailedAllowForce = false;
    if (next === 1) {
      this.hasCaptured = false;
      this.autoTriggeredForUrl = '';
      this.isLoading = true;
      this.statusTip = cfg.tip;
      this.clearIncognitoCookies();
      this.startPollTimer();
    } else {
      this.stopPollTimer();
      this.statusTip = '按照下方 4 步获取官网 Cookie 后粘贴验证';
    }
  }

  private clearIncognitoCookies(): void {
    try {
      webview.WebCookieManager.clearAllCookiesSync(true);
    } catch (_err) {
      // 首次初始化时 Web 内核可能尚未完成挂载，安全忽略
    }
  }

  private applyModeAndReload(): void {
    const cfg = getPlatformLoginConfig(this.plugin);
    const ua = this.isDesktopMode ? DESKTOP_UA : MOBILE_UA;
    const url = this.isDesktopMode ? cfg.desktopUrl : cfg.mobileUrl;
    this.autoTriggeredForUrl = '';
    try {
      this.controller.setCustomUserAgent(ua);
      this.controller.loadUrl(url);
    } catch (_err) {
      // 控制器未挂载完成时忽略
    }
  }

  private async verifyAndSaveCookie(): Promise<void> {
    if (this.plugin === null || this.verifying) {
      return;
    }
    const trimmed = this.cookieDraft.trim();
    if (trimmed.length === 0) {
      WhaleStore.get().showError('请先粘贴完整 Cookie 字符串再验证');
      return;
    }
    this.verifying = true;
    this.verifyFailedAllowForce = false;
    const prevVars: Record<string, string> = {};
    const existingKeys = Object.keys(this.plugin.user_vars_values);
    for (let i = 0; i < existingKeys.length; i++) {
      const k = existingKeys[i];
      prevVars[k] = this.plugin.user_vars_values[k];
    }

    const nextVars: Record<string, string> = {};
    for (let i = 0; i < existingKeys.length; i++) {
      const k = existingKeys[i];
      nextVars[k] = this.plugin.user_vars_values[k];
    }
    nextVars['cookie'] = trimmed;

    try {
      await WhaleCoreBridge.setPluginUserVars(this.plugin.id, nextVars);
      const account = await WhaleCoreBridge.getPlatformAccountInfo(this.plugin.id);
      if (account.logged_in) {
        WhaleStore.get().showSuccess(
          account.nickname ? `验证成功：已登录「${account.nickname}」` : '验证成功：登录状态有效'
        );
        this.onSuccess(trimmed);
      } else {
        // 验证未识别到登录态时恢复原变量，由用户决定是否强制保存或改用扫码
        await WhaleCoreBridge.setPluginUserVars(this.plugin.id, prevVars);
        this.verifyFailedAllowForce = true;
        WhaleStore.get().showError('未检测到有效登录态，请检查 Cookie 或改用扫码登录');
      }
    } catch (err) {
      await WhaleCoreBridge.setPluginUserVars(this.plugin.id, prevVars);
      this.verifyFailedAllowForce = true;
      const msg = err instanceof Error ? err.message : String(err);
      WhaleStore.get().showError(`校验失败（${msg}），可重试或点击「仍要保存」`);
    } finally {
      this.verifying = false;
    }
  }

  /**
   * 对于在桌面官网首页以弹层形式承载登录框的平台（酷狗 / 酷我 / QQ 官网微信入口），
   * 在页面加载完成后自动注入点击脚本拉起登录弹窗，避免用户二次手动寻找按钮。
   */
  private triggerAutoLoginDialog(): void {
    if (this.hasCaptured || this.plugin === null) {
      return;
    }
    const cfg = getPlatformLoginConfig(this.plugin);
    if (!cfg.autoClickLogin) {
      return;
    }
    let currentUrl = '';
    try {
      currentUrl = this.controller.getUrl() ?? '';
    } catch (_err) {
      return;
    }
    if (currentUrl.length === 0 || currentUrl === this.autoTriggeredForUrl) {
      return;
    }

    let script = '';
    if (cfg.id === 'kg' && currentUrl.includes('kugou.com')) {
      script = `(function(){
        var tries=0;
        function fire(){
          var el=document.querySelector('._login')||document.querySelector('.login_btn')||document.querySelector('[class*="login"]');
          if(el && el.offsetParent!==null){ el.click(); return; }
          if(++tries<4){ setTimeout(fire,350); }
        }
        setTimeout(fire,300);
      })();`;
    } else if (cfg.id === 'kw' && currentUrl.includes('kuwo.cn')) {
      script = `(function(){
        var tries=0;
        function fire(){
          var spans=Array.from(document.querySelectorAll('.reg_login span, header span, header a, button'));
          var btn=spans.find(function(n){ return (n.textContent||'').trim()==='登录' && n.offsetParent!==null; });
          if(btn){ btn.click(); return; }
          if(++tries<4){ setTimeout(fire,350); }
        }
        setTimeout(fire,350);
      })();`;
    } else if (cfg.id === 'tx' && currentUrl.includes('y.qq.com') && !currentUrl.includes('ptlogin2.qq.com')) {
      script = `(function(){
        var tries=0;
        function fire(){
          var btn=document.querySelector('.top_login__link')||Array.from(document.querySelectorAll('a,button,span')).find(function(n){ return (n.textContent||'').trim()==='登录' && n.offsetParent!==null; });
          if(btn){ btn.click(); return; }
          if(++tries<4){ setTimeout(fire,350); }
        }
        setTimeout(fire,350);
      })();`;
    }

    if (script.length > 0) {
      this.autoTriggeredForUrl = currentUrl;
      try {
        this.controller.runJavaScript(script);
      } catch (_err) {
        // 忽略脚本注入异常
      }
    }
  }

  private inspectCookies(manual: boolean): void {
    if (this.hasCaptured || this.plugin === null) {
      return;
    }
    const cfg = getPlatformLoginConfig(this.plugin);
    const urls = cfg.cookieUrls.slice();
    try {
      const currentUrl = this.controller.getUrl();
      if (currentUrl && currentUrl.startsWith('http')) {
        urls.push(currentUrl);
      }
    } catch (_err) {
      // 忽略读取当前 URL 失败
    }

    const collected = collectIncognitoCookies(urls);
    if (isPlatformAuthenticated(cfg.id, collected.map)) {
      this.hasCaptured = true;
      this.stopPollTimer();
      this.onSuccess(collected.header);
    } else if (manual) {
      if (collected.header.length > 0) {
        this.hasCaptured = true;
        this.stopPollTimer();
        this.onSuccess(collected.header);
      } else {
        WhaleStore.get().showError('暂未检测到有效登录 Cookie，请先完成页面登录后再试');
      }
    }
  }

  @Builder
  TutorialStep(num: string, content: string) {
    Row({ space: 10 }) {
      Text(num)
        .width(22)
        .height(22)
        .borderRadius(11)
        .fontSize(WhaleTheme.CAPTION_L)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        .textAlign(TextAlign.Center)
        .backgroundColor(WhaleTheme.ACCENT_PRIMARY)

      Text(content)
        .fontSize(WhaleTheme.BODY_S)
        .lineHeight(18)
        .fontColor(WhaleTheme.TEXT_PRIMARY)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        // 顶部透明标题区：保留半模态 ULTRA_THICK 沉浸光感透出 + 40vp 圆形沉浸关闭按钮
        Row({ space: 10 }) {
          if (this.plugin !== null) {
            PlatformLogo({ platformId: this.plugin.id, logoSize: 28 })
          }
          Column({ space: 2 }) {
            Text('登录账号')
              .fontSize(WhaleTheme.SUBTITLE_L)
              .fontWeight(FontWeight.Bold)
              .fontColor(WhaleTheme.TEXT_PRIMARY)
              .maxLines(1)
            Text(this.statusTip)
              .fontSize(WhaleTheme.BODY_S)
              .fontColor(WhaleTheme.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(16)
              .fontColor([WhaleTheme.TEXT_PRIMARY])
          }
          .width(WhaleTheme.TOUCH_MIN)
          .height(WhaleTheme.TOUCH_MIN)
          .backgroundColor(WhaleTheme.SURFACE_CARD)
          .border({ width: 0.5, color: WhaleTheme.CARD_BORDER })
          .accessibilityText('关闭登录面板')
          .onClick(() => {
            this.onClose();
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 10 })

        // 登录方式切换（Cookie 登录 / 改用扫码登录）
        Column() {
          SegmentButton({
            options: this.modeSegmentOptions,
            selectedIndexes: $modeIndexes,
            enableStateAnimation: true
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 10 })

        if (this.loginMode === 0) {
          Scroll() {
            Column({ space: WhaleTheme.GAP_CARD }) {
              // 4 步 Cookie 获取教程卡片（55% 半透背板，符合官方半模态 <60% 规范）
              G2Card({
                radius: WhaleTheme.RADIUS_MD,
                bgColor: WhaleTheme.SURFACE_SHEET_CARD,
                cardPadding: 16
              }) {
                Column({ space: 12 }) {
                  Text('如何获取官网 Cookie')
                    .fontSize(WhaleTheme.SUBTITLE_S)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(WhaleTheme.TEXT_PRIMARY)

                  this.TutorialStep(
                    '1',
                    `在电脑浏览器打开 ${getPlatformLoginConfig(this.plugin).cookieTutorialHost} 并扫码或账号登录。`
                  )
                  this.TutorialStep(
                    '2',
                    '按下键盘 F12 打开开发者工具，切换到顶部的「网络 / Network」面板后刷新页面。'
                  )
                  this.TutorialStep(
                    '3',
                    `点击任意一条发往 ${getPlatformLoginConfig(this.plugin).cookieTutorialHost} 的请求，在「请求标头 / Request Headers」中复制整段 Cookie 值。`
                  )
                  this.TutorialStep(
                    '4',
                    `将内容粘贴至下方输入框并点击「验证并保存」（需包含关键字段：${getPlatformLoginConfig(this.plugin).requiredKeysHint}）。`
                  )
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              }

              // Cookie 输入区
              G2Card({
                radius: WhaleTheme.RADIUS_MD,
                bgColor: WhaleTheme.SURFACE_SHEET_CARD,
                cardPadding: 16
              }) {
                Column({ space: 10 }) {
                  Text('粘贴 Cookie')
                    .fontSize(WhaleTheme.SUBTITLE_S)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(WhaleTheme.TEXT_PRIMARY)

                  G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%' }) {
                    TextArea({
                      text: this.cookieDraft,
                      placeholder: '在此粘贴完整的 Cookie 字符串…'
                    })
                      .width('100%')
                      .height(116)
                      .fontSize(WhaleTheme.BODY_S)
                      .backgroundColor(WhaleTheme.SURFACE_INPUT)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                      .placeholderColor(WhaleTheme.TEXT_MUTED)
                      .borderRadius(WhaleTheme.RADIUS_MD)
                      .onChange((val: string) => {
                        this.cookieDraft = val;
                        this.verifyFailedAllowForce = false;
                      })
                  }
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              }

              G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                Button(this.verifying ? '正在验证登录态…' : '验证并保存')
                  .height(44)
                  .width('100%')
                  .fontSize(WhaleTheme.BODY_M)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
                  .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
                  .borderRadius(WhaleTheme.RADIUS_LG)
                  .enabled(!this.verifying)
                  .onClick(() => {
                    this.verifyAndSaveCookie();
                  })
              }

              if (this.verifyFailedAllowForce) {
                Row({ space: 10 }) {
                  Column() {
                    G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                      Button('仍要保存')
                        .width('100%')
                        .height(42)
                        .fontSize(WhaleTheme.BODY_M)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
                        .borderRadius(WhaleTheme.RADIUS_LG)
                        .onClick(() => {
                          const trimmed = this.cookieDraft.trim();
                          if (trimmed.length > 0) {
                            this.onSuccess(trimmed);
                          }
                        })
                    }
                  }
                  .layoutWeight(1)

                  Column() {
                    G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                      Button('改用扫码登录')
                        .width('100%')
                        .height(42)
                        .fontSize(WhaleTheme.BODY_M)
                        .fontColor(WhaleTheme.ACCENT_PRIMARY)
                        .backgroundColor(WhaleTheme.ACCENT_SOFT)
                        .borderRadius(WhaleTheme.RADIUS_LG)
                        .onClick(() => {
                          this.modeIndexes = [1];
                        })
                    }
                  }
                  .layoutWeight(1)
                }
                .width('100%')
              } else {
                G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                  Button('没有电脑方便操作？改用网页 / 扫码登录 ›')
                    .height(WhaleTheme.TOUCH_MIN)
                    .width('100%')
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(WhaleTheme.ACCENT_PRIMARY)
                    .backgroundColor(WhaleTheme.ACCENT_SOFT)
                    .borderRadius(WhaleTheme.RADIUS_LG)
                    .onClick(() => {
                      this.modeIndexes = [1];
                    })
                }
              }
            }
            .padding(16)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        } else {
          Row({ space: 8 }) {
            G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
              Button(this.isDesktopMode ? '切换移动版' : '切换桌面版')
                .height(WhaleTheme.TOUCH_MIN)
                .padding({ left: 14, right: 14 })
                .fontSize(WhaleTheme.BODY_S)
                .fontColor(WhaleTheme.TEXT_PRIMARY)
                .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
                .borderRadius(WhaleTheme.RADIUS_LG)
                .onClick(() => {
                  this.isDesktopMode = !this.isDesktopMode;
                  this.applyModeAndReload();
                })
            }

            Blank()

            G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
              Button('提取 Cookie')
                .height(WhaleTheme.TOUCH_MIN)
                .padding({ left: 16, right: 16 })
                .fontSize(WhaleTheme.BODY_S)
                .fontColor('#FFFFFF')
                .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
                .borderRadius(WhaleTheme.RADIUS_LG)
                .onClick(() => {
                  this.inspectCookies(true);
                })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 4, bottom: 8 })

          if (this.isLoading) {
            Progress({ value: 50, total: 100, type: ProgressType.Linear })
              .width('100%')
              .height(2)
              .color(WhaleTheme.ACCENT_PRIMARY)
          }

          Web({
            src: this.initialSrc,
            controller: this.controller,
            incognitoMode: true
          })
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .databaseAccess(true)
            .multiWindowAccess(false)
            .mixedMode(MixedMode.Compatible)
            .onControllerAttached(() => {
              try {
                this.controller.setCustomUserAgent(this.isDesktopMode ? DESKTOP_UA : MOBILE_UA);
              } catch (_err) {
                // 忽略初始化 UserAgent 异常
              }
            })
            .onPageBegin(() => {
              this.isLoading = true;
            })
            .onPageEnd(() => {
              this.isLoading = false;
              this.triggerAutoLoginDialog();
              this.inspectCookies(false);
            })
            .width('100%')
            .layoutWeight(1)
        }
      }
      .width('100%')
      .height('100%')

      GlobalToastBanner({ darkOverlay: false })
    }
    .width('100%')
    .height('100%')
  }
}
