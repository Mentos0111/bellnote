import { applySystemBars, T } from '../theme/Theme';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CalendarLoadResult, ensureCalendarAccess, loadHomeCalendarTodos } from '../data/CalendarStore';
import { durationText, timeText } from '../data/HomeEvents';
import {
  alignedNextHour, dayLabel, defaultEditStart, EXPIRED_LABEL, fullTime, groupByDay, GroupedTodos,
  humanize, isGroupCollapsed, MANUAL_DEFAULT_DURATION_MINUTES, newId, progressFraction, progressLabel,
  REPEAT_LABELS, resolveEditDuration, TodoItem, TodoRow, todayProgress, TODAY_LABEL
} from '../model/TodoModel';
import { uiState } from '../model/UiState';
import { CHANGELOG_3225 } from '../model/Changelog';
import { quickParse } from '../parser/QuickParse';
import { SettingsPage } from './SettingsPage';
import { AboutPage } from './AboutPage';
import { PrivacyPage } from './PrivacyPage';
import { OnboardingPage } from './OnboardingPage';
import { AllEventsPage } from './AllEventsPage';
import { HealthPage } from './HealthPage';
import { ReconcilePage } from './ReconcilePage';
import { SyncPage } from './SyncPage';
import { SyncConflictPage } from './SyncConflictPage';
import { ThirdPartyPage } from './ThirdPartyPage';
import { NtfyPage } from './NtfyPage';
import { CloudModelPage } from './CloudModelPage';
import { LocalModelPage } from './LocalModelPage';
import { RecognizePage } from './RecognizePage';
import { VoicePage } from './VoicePage';
import { AiTodoSpec, extractTextCloud } from '../ai/TodoAiExtractor';
import {
  openAiPrefs, readCloudModelEnabled, readCloudBaseUrl, readApiKey, readCloudModel,
  readLocalModelEnabled, localModelById, isLocalModelReady
} from '../model/AiSettings';
import { ConfigCodePage } from './ConfigCodePage';
import { FeedbackPage } from './FeedbackPage';
import { notifySyncApplied, requestAutoSync, setAutoSyncContext, setSyncAppliedListener } from '../sync/SyncAuto';
import { EventPolicyInfo, SpaceInfo, SyncEngine } from '../sync/SyncEngine';
import { SpaceDevice, roleLabel, ROLE_PENDING } from '../sync/SpaceDoc';
import { requestNtfyWorkSync } from '../ntfy/NtfyWorkSchedule';
import { refreshNtfyPrefs } from '../ntfy/NtfyReceive';
import { requestReconcileWorkSync } from '../reconcile/ReconcileWorkSchedule';
import {
  CachedHealth, ChipView, HealthItem, StatusSnapshot, LEVEL_OK, LEVEL_WARN, healthChipView, readCachedHealth,
  readStatusSnapshot, refreshHealthCache, syncChipLabelOf, syncLevelOf, syncRecentLines
} from '../data/HealthInspector';
import { OPEN_TARGET_RECONCILE } from '../model/OpenTarget';
import {
  addTodoWithLedger, deleteTodoWithLedger, recoverPendingTodoOps, updateTodoWithLedger
} from '../data/TodoOps';

// Android 3.22.0 values/colors.xml（默认 Ink 浅色主题）
const APP_VERSION_LABEL = 'v3.22.5';
const WIDE_BREAKPOINT = 720;
const UPDATE_VERSION_JSON_URL = 'https://gitee.com/Mentos0111/bellnote/releases/download/latest/version.json';
const CURRENT_VERSION_CODE = 32205;
// Android 3.22.0 PrivacyGate.kt 的 SUMMARY 原文（逐字照抄）。
const PRIVACY_GATE_SUMMARY =
  'Bellnote 是本地待办工具。待办、设置、API Key 都只存在这台手机里；' +
    '只有你主动点「识别这张图」时，截图会发给你自己配置的 DeepSeek 接口解析；' +
    '可选填 ntfy 主题时，App 每 15 分钟向该服务器拉一次消息。不收集位置、通讯录、设备标识，没有广告和统计 SDK。\n\n' +
    '点「同意」开始使用，点「查看全文」可看完整隐私政策。';

class AutoUpdateInfo {
  versionName: string = '';
  versionCode: number = 0;
  notes: string = '';
  downloadUrl: string = '';
}

function autoUpdateNotes(markdown: string): string {
  const lines: string[] = markdown.split('\n');
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    let line = lines[i].trim();
    if (line.length === 0) {
      continue;
    }
    while (line.startsWith('#')) {
      line = line.substring(1).trim();
    }
    line = line.split('**').join('').split('`').join('');
    if (line.startsWith('- ')) {
      line = '· ' + line.substring(2);
    }
    out.push(line);
  }
  return out.join('\n');
}

/**
 * Bellnote：按 Android 3.22.0 的布局/文案/颜色/交互复刻。
 * 首页（activity_main.xml + item_header.xml + item_todo.xml + 抽屉）+ 编辑页（activity_edit.xml）。
 * 本页不出现任何 Android 原版没有的控件或文案；未适配的入口保留原版外观与点击提示。
 */
@Entry
@Component
struct Index {
  @State todos: TodoItem[] = [];
  @State loaded: boolean = false;
  @State quickText: string = '';
  @State @Watch('onScreenChange') screen: string = 'home';
  // 首页两颗状态灯（Android renderHealth / updateStatus）：只读缓存与偏好；重算只写 health_cache 缓存。
  @State healthLabel: string = '检测中';
  @State healthDotColor: string = T.warn;
  @State statusLabel: string = '推送未开';
  @State statusDotColor: string = T.muted;
  @State statusLines: string[] = [];
  private healthRefreshing: boolean = false;
  /** 设置→备份→配置码页的模式：'generate' | 'import'（Android ConfigCodeActivity EXTRA_MODE）。 */
  @State configCodeMode: string = 'generate';
  @State drawerOpen: boolean = false;
  @State collapsedGroups: string[] = [];
  @State expandedGroups: string[] = [];
  // 编辑页字段（与 EditActivity 对应：etTitle / startMillis / etDuration / spRepeat / etNote）
  @State editTitle: string = '';
  @State editNote: string = '';
  @State editDurationText: string = '60';
  @State editRepeatIndex: number = 0;
  /** 正在编辑的日程是不是全天（编辑页没有全天开关：保存时原样保留，不能把全天改丢）。 */
  @State editAllDay: boolean = false;
  /** 打开编辑页时预填的时长文本（仅已有日程，新建为空）：用来判断用户是否改过时长输入框。 */
  @State editOriginalDurationText: string = '';
  @State editStartMillis: number = 0;
  @State editExistingId: string = '';
  @State widthVp: number = 0;
  @State heightVp: number = 0;
  @State showDayProgress: boolean = true;
  @State endedStyle: string = 'wash';
  /** 「✦ 让 AI 再认一次」：设置里同时开了 ai_allow + ai_text 才显示（对齐 EditActivity）。 */
  @State aiTextRetryVisible: boolean = false;
  @State aiRetryRunning: boolean = false;
  // 每条事项的「同步到其他设备」：默认不勾；同步关闭/待分配/无权限时显示但置灰。
  @State editSyncAvailable: boolean = false;
  @State editSyncCanEdit: boolean = true;
  @State editSyncRole: string = '';
  @State editSyncOn: boolean = false;
  /** 0 = 全部设备；1 = 指定设备；2 = 仅本机（等同不勾）。 */
  @State editSyncTargetMode: number = 0;
  @State editSyncDevices: SpaceDevice[] = [];
  @State editSyncSelected: string[] = [];
  @State editSyncOriginalOn: boolean = false;
  @State editSyncOriginalMode: number = 0;
  /** 换肤信号：Theme.setThemeMode / 系统深浅变化会改它的值；奇偶分支切换 = 整套页面重建（对齐 Android recreate）。 */
  @StorageLink('bellnoteThemeEpoch') themeEpoch: number = 0;
  /** 差异通知点击路由信号（EntryAbility 读写 AppStorage）：值变 reconcile 时进对账页。 */
  @StorageLink('bellnoteOpenTarget') @Watch('onOpenTargetChange') openTarget: string = '';
  private themeReady: boolean = false;
  private healthFromSettings: boolean = false;
  private reconcileFromSettings: boolean = false;
  private pendingReconcileOpen: boolean = false;
  // 首次启动的隐私同意（Android PrivacyGate）：gateReady=false 时还没读完偏好，不显示首页可操作态。
  @State privacyAccepted: boolean = true;
  @State gateReady: boolean = false;
  @State onboarded: boolean = false;
  private privacyGateMode: boolean = false;
  /** 抽屉「拍照识别」拍完后传给 RecognizePage 的图片 URI 与自动识别标记（对齐 Android ImportActivity auto=true）。 */
  private recognizeInitialUri: string = '';
  private recognizeAuto: boolean = false;
  private privacyReturnScreen: string = 'settings';
  /** 「诊断与反馈」从设置还是从「关于 Bellnote」进的：返回回原页。 */
  private feedbackReturnScreen: string = 'settings';
  private onboardingFromSettings: boolean = false;
  private mainStarted: boolean = false;

  private prefs: preferences.Preferences | null = null;
  private scroller: Scroller = new Scroller();
  private saving: boolean = false;
  private deleting: boolean = false;
  private editReturnScreen: string = '';

  aboutToAppear(): void {
    try {
      setAutoSyncContext(getContext(this) as common.UIAbilityContext);
      // Round 44：自动同步成功且有变化后，重读日历刷新首页 todos（只改 todos 列表，不动编辑右栏的标题/时间/备注字段）。
      setSyncAppliedListener(() => {
        this.refreshTodosFromCalendar();
      });
      requestAutoSync();
      requestNtfyWorkSync(getContext(this) as common.UIAbilityContext);
      requestReconcileWorkSync(getContext(this) as common.UIAbilityContext);
    } catch (e) {
      // 自动同步上下文拿不到就不自动（手动同步/同步页照旧）
    }
    this.restoreUi();
    if (this.openTarget === OPEN_TARGET_RECONCILE) {
      // 冷启动点通知：onCreate 已写进 AppStorage（@Watch 不触发初值，这里消费一次）
      this.openTarget = '';
      this.pendingReconcileOpen = true;
    }
    if (this.screen === 'edit') {
      // 旋转/重建后重新读这条的同步设置，避免把已勾选事项误存成未勾选。
      this.loadEditSyncPolicy(this.editExistingId);
    }
    this.bootstrap();
    // 冷启动首帧后补一次系统栏颜色（状态栏/导航栏跟着当前深浅）。
    try {
      setTimeout(() => {
        try {
          applySystemBars(getContext(this) as common.UIAbilityContext);
        } catch (e) {
          // ignore
        }
      }, 500);
    } catch (e) {
      // ignore
    }
  }

  /** App 回到前台（含首次进首页）：对齐 Android MainActivity.onResume 的 SyncAutoSync.request（防抖/单飞在 SyncAuto）。 */
  onPageShow(): void {
    try {
      setAutoSyncContext(getContext(this) as common.UIAbilityContext);
      requestAutoSync();
      requestNtfyWorkSync(getContext(this) as common.UIAbilityContext);
      requestReconcileWorkSync(getContext(this) as common.UIAbilityContext);
    } catch (e) {
      // ignore
    }
    this.tryOpenReconcileFromNotification();
    // 回前台：WorkScheduler 独立进程可能刚在后台写了账本/游标 → 先丢本进程 preferences 缓存，再重读首页列表
    // （之前 onPageShow 不重载，UI 还会拿着旧账本：漏后台待办 / 对账假多 / 写账本盖掉后台那行）。
    if (this.loaded) {
      this.reloadAfterForeground();
    }
  }

  private async reloadAfterForeground(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      await refreshNtfyPrefs(ctx);
      await this.loadTodos();
    } catch (e) {
      // 读失败保持现有列表
    }
    await this.refreshStatusArea();
  }

  /** 从子页返回首页（含对账/体检/设置/编辑返回）时刷新两颗灯：对齐 Android 回首页重读缓存与偏好。 */
  private onScreenChange(): void {
    if (this.screen === 'home') {
      this.refreshStatusArea();
    }
  }

  /** 同步灯：读真实键（bellnote_harmony 的对账/写失败 + bellnote_ntfy 的开关/主题/上次补查）。 */
  private async refreshStatusOnly(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      // B1：WorkScheduler 独立进程刚写的 reconcile_last_at/summary、ntfy_last_at/summary 在本进程
      // preferences 缓存里还是旧值（只有回前台那条路径清了缓存）。读灯前先清 bellnote_ntfy +
      // bellnote_harmony 两份缓存（现有 helper），读完再按 freshHarmonyPrefs 重新取 this.prefs，
      // 避免旧实例稍后 put+flush 把后台写入盖回去。
      await refreshNtfyPrefs(ctx);
      const snap: StatusSnapshot = await readStatusSnapshot(ctx);
      await this.freshHarmonyPrefs();
      this.statusLabel = syncChipLabelOf(snap);
      const level = syncLevelOf(snap);
      if (level === LEVEL_OK) {
        this.statusDotColor = T.ok;
      } else if (level === LEVEL_WARN) {
        this.statusDotColor = T.warn;
      } else {
        this.statusDotColor = T.muted;
      }
      this.statusLines = syncRecentLines(snap);
    } catch (e) {
      // 读不到状态：保守显示读取失败，绝不谎报「同步正常」
      this.statusLabel = '状态读取失败';
      this.statusDotColor = T.warn;
      this.statusLines = [];
    }
  }

  private applyHealthItems(items: HealthItem[]): void {
    const view: ChipView = healthChipView(items);
    this.healthLabel = view.label;
    if (view.dot === 'ok') {
      this.healthDotColor = T.ok;
    } else if (view.dot === 'bad') {
      this.healthDotColor = T.danger;
    } else {
      this.healthDotColor = T.warn;
    }
  }

  /** 健康灯：先读 health_cache / health_cached_at；超过 5 分钟（或没缓存）后台重算并刷新。 */
  private async refreshHealthIfStale(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      // B1：读缓存/重算前先清两文件进程缓存，否则旧 ntfy 开关/上次补查会把错误结论写进 health_cache
      await refreshNtfyPrefs(ctx);
      const cached: CachedHealth = await readCachedHealth(ctx);
      this.applyHealthItems(cached.items);
      const gap = Date.now() - cached.cachedAt;
      if (gap >= 0 && gap < 5 * 60 * 1000) {
        await this.freshHarmonyPrefs();
        return;
      }
      if (this.healthRefreshing) {
        await this.freshHarmonyPrefs();
        return;
      }
      this.healthRefreshing = true;
      try {
        const fresh: CachedHealth = await refreshHealthCache(ctx);
        this.applyHealthItems(fresh.items);
      } catch (e2) {
        // 重算失败保留既有缓存显示，不伪造正常
      } finally {
        this.healthRefreshing = false;
      }
    } catch (e) {
      // 读缓存失败保持现状（没缓存就是「检测中」）
    }
    await this.freshHarmonyPrefs();
  }

  private async refreshStatusArea(): Promise<void> {
    if (!this.mainStarted) {
      return;
    }
    await this.refreshStatusOnly();
    await this.refreshHealthIfStale();
  }

  /**
   * 点同步灯：对齐 Android showSyncDialog（标题「同步状态」+ recent 三行 + 去对账 / 知道了）。
   * 先走 refreshStatusOnly（读前清两文件进程缓存），所以点灯拿到的也是后台刚写的值。
   * ArkUI 的 primaryButton 在左、secondaryButton 在右 → 左「去对账」（安卓 neutral）右「知道了」（安卓 positive）。
   */
  private async showSyncStatus(): Promise<void> {
    await this.refreshStatusOnly();
    const message = this.statusLines.length > 0 ? this.statusLines.join('\n') : '读取同步状态失败，请稍后再试';
    AlertDialog.show({
      title: '同步状态',
      message: message,
      primaryButton: {
        value: '去对账',
        action: () => {
          this.reconcileFromSettings = false;
          uiState.reconcileFromSettings = false;
          this.screen = 'reconcile';
          this.stashUi();
        }
      },
      secondaryButton: {
        value: '知道了',
        action: () => {
        }
      }
    });
  }

  /**
   * 启动顺序（对齐 Android MainActivity.onCreate → PrivacyGate.ensure → 需要时 OnboardingActivity）：
   * 先读 privacy_accepted；没同意就只显示隐私弹窗（不读日历、不申请权限、不查更新）。
   * 同意后：没看过引导（onboarded=false）→ 自动进新手引导；看过 → 正常加载首页。
   * 两个键都是 Android 同名键（privacy_accepted / onboarded），存 Preferences bellnote_harmony。
   */
  private async bootstrap(): Promise<void> {
    let accepted = false;
    let done = false;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      this.prefs = p;
      accepted = await p.get('privacy_accepted', false) as boolean;
      done = await p.get('onboarded', false) as boolean;
      hilog.info(0x0001, 'BellnoteGate', 'bootstrap privacy_accepted=%{public}s onboarded=%{public}s',
        accepted ? 'true' : 'false', done ? 'true' : 'false');
    } catch (e) {
      hilog.error(0x0001, 'BellnoteGate', 'bootstrap read prefs failed');
    }
    this.privacyAccepted = accepted;
    this.onboarded = done;
    this.gateReady = true;
    if (!accepted) {
      // 弹窗挡着，等用户点「同意」/「查看全文」→「同意并继续」/「不同意」退出
      return;
    }
    this.afterGateAccepted();
  }

  /** 已同意隐私后的去向：引导没做完就先引导，否则正常启动首页的数据与更新检查。 */
  private afterGateAccepted(): void {
    if (!this.onboarded) {
      if (this.screen !== 'onboarding') {
        this.openOnboarding(false);
      }
      return;
    }
    this.startMain();
  }

  private startMain(): void {
    if (this.mainStarted) {
      return;
    }
    this.mainStarted = true;
    this.loadTodos();
    this.reloadDisplayPrefs();
    this.autoCheckUpdate();
    this.tryOpenReconcileFromNotification();
    this.refreshStatusArea();
  }

  /** 「同意」/「同意并继续」：写 privacy_accepted=true（Android 同键），之后不再弹。 */
  private async acceptPrivacy(): Promise<void> {
    if (this.privacyAccepted) {
      return;
    }
    this.privacyAccepted = true;
    await this.writePrivacyAccepted();
    this.afterGateAccepted();
  }

  private async writePrivacyAccepted(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      this.prefs = p;
      await p.put('privacy_accepted', true);
      await p.flush();
      hilog.info(0x0001, 'BellnoteGate', 'privacy accepted');
    } catch (e) {
      hilog.error(0x0001, 'BellnoteGate', 'privacy accepted write failed');
    }
  }

  /** 「不同意」：Android 是 activity.finishAffinity() 退出；鸿蒙用 UIAbilityContext.terminateSelf() 真退出。 */
  private declinePrivacy(): void {
    hilog.info(0x0001, 'BellnoteGate', 'privacy declined terminateSelf');
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      ctx.terminateSelf().catch(() => {
        // 退出失败也不放行首页：弹窗还在，用户可再点或自行返回桌面
      });
    } catch (e) {
      hilog.error(0x0001, 'BellnoteGate', 'privacy declined terminateSelf failed');
    }
  }

  /** 弹窗里的「查看全文」：进 PrivacyPage 的 gate 模式（按钮「同意并继续」）。 */
  private openPrivacyFromGate(): void {
    this.privacyGateMode = true;
    this.privacyReturnScreen = this.screen;
    this.screen = 'privacy';
    this.stashUi();
  }

  /** PrivacyPage（gate 模式）底部「同意并继续」：记已同意 → 回原页面 → 继续启动流程。 */
  private async acceptPrivacyFromFullText(): Promise<void> {
    this.privacyGateMode = false;
    this.screen = this.privacyReturnScreen;
    this.stashUi();
    if (this.privacyAccepted) {
      return;
    }
    this.privacyAccepted = true;
    await this.writePrivacyAccepted();
    this.afterGateAccepted();
  }

  /** PrivacyPage 返回（顶部 ← / 系统返回）：gate 模式不记同意，回到原页面后弹窗还在（对齐 Android）。 */
  private leavePrivacy(): void {
    const back = this.privacyReturnScreen;
    this.privacyGateMode = false;
    if (back === 'onboarding' || back === 'home' || back === 'settings') {
      this.screen = back;
    } else {
      this.screen = 'settings';
    }
    this.stashUi();
  }

  private openOnboarding(fromSettings: boolean): void {
    this.onboardingFromSettings = fromSettings;
    this.screen = 'onboarding';
    this.stashUi();
  }

  /** 引导结束（开始使用）→ 回首页并记 onboarded；返回/系统返回 → 回进入它的地方（设置或首页）。 */
  private leaveOnboarding(finished: boolean): void {
    const back = this.onboardingFromSettings ? 'settings' : 'home';
    this.onboardingFromSettings = false;
    if (finished) {
      this.onboarded = true;
      this.screen = 'home';
    } else {
      this.screen = back;
    }
    this.stashUi();
    if (!(back === 'settings' && !finished)) {
      this.startMain();
    }
    if (finished) {
      this.tryOpenReconcileFromNotification();
    }
  }

  /** 通知点击路由信号：EntryAbility onCreate/onNewWant 写入 AppStorage 后这里收到。 */
  private onOpenTargetChange(): void {
    if (this.openTarget === OPEN_TARGET_RECONCILE) {
      this.openTarget = '';
      this.pendingReconcileOpen = true;
      this.tryOpenReconcileFromNotification();
    }
  }

  /**
   * 点差异通知进对账页：隐私未同意 / 引导没做完时先挂起（不盖过隐私弹窗与引导），
   * 放行后由 startMain / onPageShow 再消费。用现有 screen='reconcile' 路由；返回回进入前所在页（设置或首页）。
   */
  private tryOpenReconcileFromNotification(): void {
    if (!this.pendingReconcileOpen) {
      return;
    }
    if (!this.gateReady || !this.privacyAccepted || !this.onboarded) {
      return;
    }
    if (this.screen === 'onboarding') {
      return;
    }
    this.pendingReconcileOpen = false;
    this.reconcileFromSettings = this.screen === 'settings';
    uiState.reconcileFromSettings = this.reconcileFromSettings;
    this.drawerOpen = false;
    this.screen = 'reconcile';
    this.stashUi();
  }

  /**
   * 启动时自动检查一次更新（对齐 UpdateCenter.onAppStart 的 checkInBackground/maybePromptNewVersion）：
   * 静默 GET 公开 version.json，失败不打扰；记下 run_version_code；有新版且没点过「以后再说」才弹原版文案的弹窗。
   * 目前未做「刚更新完弹更新日志」那部分。
   */
  private async autoCheckUpdate(): Promise<void> {
    let req: http.HttpRequest | null = null;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      const lastCode = await p.get('run_version_code', 0) as number;
      if (lastCode > 0 && CURRENT_VERSION_CODE > lastCode) {
        // 刚更新完（上次运行的版本号比这次小）：弹一次这一版的更新日志（UpdateCenter.maybeShowChangelog）
        // 延后到页面挂载后再弹（aboutToAppear 的异步链里立刻 show 会弹不出来——18:04 实测）
        setTimeout(() => {
          AlertDialog.show({
            title: '已更新到 3.22.5',
            message: '这一版更新了什么\n\n' + autoUpdateNotes(CHANGELOG_3225),
            confirm: {
              value: '知道了',
              action: () => {
              }
            }
          });
        }, 600);
      }
      await p.put('run_version_code', CURRENT_VERSION_CODE);
      await p.flush();
      req = http.createHttp();
      const resp = await req.request(UPDATE_VERSION_JSON_URL, {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 8000,
        header: { 'User-Agent': 'Bellnote/3.22.5' }
      });
      if (resp.responseCode !== 200 || typeof resp.result !== 'string') {
        hilog.info(0x0001, 'BellnoteUpdate', 'auto check failed code=%{public}d', resp.responseCode);
        return;
      }
      const info = JSON.parse(resp.result as string) as AutoUpdateInfo;
      if (info.versionCode === undefined) {
        return;
      }
      hilog.info(0x0001, 'BellnoteUpdate', 'auto check latestCode=%{public}d lastRun=%{public}d',
        info.versionCode, lastCode);
      await p.put('update_latest_code', info.versionCode);
      await p.put('update_latest_name', info.versionName);
      await p.put('update_latest_notes', info.notes);
      await p.put('update_latest_url', info.downloadUrl);
      await p.put('update_checked_at', Date.now());
      await p.flush();
      if (info.versionCode <= CURRENT_VERSION_CODE) {
        return;
      }
      const dismissed = await p.get('update_dismissed_code', 0) as number;
      if (dismissed === info.versionCode) {
        return;
      }
      const notes = info.notes !== undefined && info.notes.trim().length > 0
        ? autoUpdateNotes(info.notes) : '这一版主要是修问题和优化细节。';
      AlertDialog.show({
        title: '发现新版本',
        message: '3.22.5  →  ' + info.versionName + '（可以用新版了）\n\n' + notes,
        primaryButton: {
          value: '去下载',
          action: () => {
            const target = info.downloadUrl !== undefined && info.downloadUrl.length > 0
              ? info.downloadUrl
              : 'https://gitee.com/Mentos0111/bellnote/releases/download/latest/bellnote-latest.apk';
            try {
              (getContext(this) as common.UIAbilityContext).openLink(target);
            } catch (e) {
              this.toast(target);
            }
          }
        },
        secondaryButton: {
          value: '以后再说',
          action: () => {
            p.put('update_dismissed_code', info.versionCode).then(() => {
              p.flush();
            }).catch(() => {
            });
          }
        }
      });
    } catch (e) {
      hilog.info(0x0001, 'BellnoteUpdate', 'auto check error');
    } finally {
      if (req !== null) {
        try {
          await req.destroy();
        } catch (e2) {
          // ignore
        }
      }
    }
  }

  private isWide(): boolean {
    // 只有「横向宽窗」（宽≥720vp 且 宽>高）才用左右分列；竖屏/纵向分屏无论多宽都保持 Android 原版单屏布局
    return this.widthVp >= WIDE_BREAKPOINT && this.widthVp > this.heightVp;
  }

  private stashUi(): void {
    uiState.screen = this.screen;
    uiState.drawerOpen = this.drawerOpen;
    uiState.quickText = this.quickText;
    uiState.editTitle = this.editTitle;
    uiState.editNote = this.editNote;
    uiState.editDurationText = this.editDurationText;
    uiState.editRepeatIndex = this.editRepeatIndex;
    uiState.editStartMillis = this.editStartMillis;
    uiState.editExistingId = this.editExistingId;
    uiState.editAllDay = this.editAllDay;
    uiState.editOriginalDurationText = this.editOriginalDurationText;
    uiState.collapsedGroups = this.collapsedGroups.slice();
    uiState.expandedGroups = this.expandedGroups.slice();
    uiState.widthVp = this.widthVp;
    uiState.heightVp = this.heightVp;
    uiState.healthFromSettings = this.healthFromSettings;
    uiState.reconcileFromSettings = this.reconcileFromSettings;
    uiState.configCodeMode = this.configCodeMode;
  }

  private restoreUi(): void {
    this.screen = uiState.screen;
    this.drawerOpen = uiState.drawerOpen;
    this.quickText = uiState.quickText;
    this.editTitle = uiState.editTitle;
    this.editNote = uiState.editNote;
    this.editDurationText = uiState.editDurationText;
    this.editRepeatIndex = uiState.editRepeatIndex;
    this.editStartMillis = uiState.editStartMillis;
    this.editExistingId = uiState.editExistingId;
    this.editAllDay = uiState.editAllDay;
    this.editOriginalDurationText = uiState.editOriginalDurationText;
    this.collapsedGroups = uiState.collapsedGroups.slice();
    this.expandedGroups = uiState.expandedGroups.slice();
    this.widthVp = uiState.widthVp;
    this.heightVp = uiState.heightVp;
    this.healthFromSettings = uiState.healthFromSettings;
    this.reconcileFromSettings = uiState.reconcileFromSettings;
    this.configCodeMode = uiState.configCodeMode;
    if (this.editStartMillis <= 0) {
      this.editStartMillis = defaultEditStart(Date.now());
    }
  }

  /**
   * 首页读取：managed（本应用待办 ∪ 已纳入管理的项，不限时间）∪ 范围内全部可访问日历事件；
   * 窗口对齐 Android MainActivity.refresh（过去 7 天 ~ 未来 120 天）。
   */
  private async loadHomeList(): Promise<CalendarLoadResult> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const now = Date.now();
    return await loadHomeCalendarTodos(ctx, now - 7 * 86400000, now + 120 * 86400000);
  }

  private async loadTodos(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      this.prefs = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      const collapsed = await this.prefs.get('collapsedGroups', '[]') as string;
      this.collapsedGroups = JSON.parse(collapsed) as string[];
      const expanded = await this.prefs.get('expandedGroups', '[]') as string;
      this.expandedGroups = JSON.parse(expanded) as string[];
      this.showDayProgress = await this.prefs.get('day_progress_visible', true) as boolean;
      this.endedStyle = await this.prefs.get('ended_style', 'wash') as string;
    } catch (e) {
      // 读偏好失败不影响系统日历待办的读取
    }
    const granted = await ensureCalendarAccess(ctx);
    if (!granted) {
      this.todos = [];
      this.loaded = true;
      this.toast('需要日历权限才能读取待办');
      this.restoreScrollSoon();
      return;
    }
    const first = await this.loadHomeList();
    if (!first.ok) {
      this.loaded = true;
      this.toast('读取日历失败，请稍后重试');
      this.restoreScrollSoon();
      return;
    }
    let list = first.items;
    // 先把上一轮「日历写成功、账本没写成功」的 pending 收尾（幂等）；收不完就先不迁移旧数据
    const rec = await recoverPendingTodoOps(ctx);
    const pendingClean = rec.ok && rec.remaining === 0;
    if (!pendingClean) {
      hilog.warn(0x0001, 'BellnoteTodoOp', 'loadTodos pending not clean remaining=%{public}d', rec.remaining);
    } else if (rec.recovered > 0) {
      const again = await this.loadHomeList();
      if (again.ok) {
        list = again.items;
      }
    }
    // 上一轮只存在本机 Preferences 的测试待办，一次性搬进系统日历（日历+账本都成功才清掉）
    try {
      if (this.prefs !== null && pendingClean) {
        const legacyRaw = await this.prefs.get('todos', '[]') as string;
        const legacy = JSON.parse(legacyRaw) as TodoItem[];
        if (legacy !== null && legacy !== undefined && legacy.length > 0) {
          const left: TodoItem[] = [];
          for (let i = 0; i < legacy.length; i++) {
            const t = legacy[i];
            if (t === null || t === undefined) {
              continue;
            }
            const item = new TodoItem('', t.title ? t.title : '', t.startMillis ? t.startMillis : 0,
              t.durationMinutes ? t.durationMinutes : 60, t.note ? t.note : '', t.repeat ? t.repeat : '不重复');
            // 旧记录用稳定的 identifier 认领，崩溃/重试只建一条；不能按标题+时间猜（同标题同时间可以是两条合法待办）
            const legacyKey = 'bellnote-legacy-' + (t.id ? t.id : ('row' + i));
            const added = await addTodoWithLedger(ctx, item, legacyKey, 'manual', 0);
            if (!added.ok) {
              left.push(t);
            }
          }
          await this.prefs.put('todos', JSON.stringify(left));
          await this.prefs.flush();
          const reloaded = await this.loadHomeList();
          if (reloaded.ok) {
            list = reloaded.items;
          }
        }
      }
    } catch (e) {
      // 迁移失败不崩：旧数据继续留在 Preferences，下次再试
    }
    this.todos = list;
    this.loaded = true;
    this.restoreScrollSoon();
  }

  private async persistTodos(): Promise<void> {
    try {
      // 每次现取：WorkScheduler 后台进程 / 手动补查后 refreshNtfyPrefs 已把缓存清掉，长期持有的 this.prefs 是旧快照，
      // 用它 put+flush 会把旧账本/pending 写回、覆盖刚写的账本行。getPreferences 每次拿到当前缓存（无缓存时从磁盘加载）。
      const p = await this.freshHarmonyPrefs();
      if (p === null) {
        return;
      }
      await p.put('collapsedGroups', JSON.stringify(this.collapsedGroups));
      await p.put('expandedGroups', JSON.stringify(this.expandedGroups));
      await p.flush();
    } catch (e) {
      // 本机写入失败不崩；界面仍保留当前状态
    }
  }

  /** 现取 bellnote_harmony 并替换 this.prefs（refreshNtfyPrefs 清缓存后旧实例会 stale，不能再拿它 put+flush）。 */
  private async freshHarmonyPrefs(): Promise<preferences.Preferences | null> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      this.prefs = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      return this.prefs;
    } catch (e) {
      return null;
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  private restoreScrollSoon(): void {
    if (this.todos.length === 0) {
      return;
    }
    if (!this.isWide() && this.screen !== 'home') {
      return;
    }
    setTimeout(() => {
      try {
        this.scroller.scrollTo({ xOffset: 0, yOffset: uiState.scrollOffset, animation: false });
      } catch (e) {
        // ignore
      }
    }, 80);
  }

  // ---------------- 数据/交互（对齐 MainActivity + TodoAdapter） ----------------

  private rows(): TodoRow[] {
    const now = Date.now();
    const groups: GroupedTodos[] = groupByDay(this.todos, now);
    const out: TodoRow[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      const folded = isGroupCollapsed(g.label, this.collapsedGroups, this.expandedGroups);
      out.push(new TodoRow(g.label, g.items.length, folded, null));
      if (!folded) {
        for (let j = 0; j < g.items.length; j++) {
          out.push(new TodoRow(g.label, 0, false, g.items[j]));
        }
      }
    }
    return out;
  }

  private toggleGroup(label: string): void {
    const collapsed: string[] = this.collapsedGroups.slice();
    const expanded: string[] = this.expandedGroups.slice();
    const isCol = isGroupCollapsed(label, collapsed, expanded);
    if (isCol) {
      const ci = collapsed.indexOf(label);
      if (ci >= 0) {
        collapsed.splice(ci, 1);
      }
      if (expanded.indexOf(label) < 0) {
        expanded.push(label);
      }
    } else {
      const ei = expanded.indexOf(label);
      if (ei >= 0) {
        expanded.splice(ei, 1);
      }
      if (collapsed.indexOf(label) < 0) {
        collapsed.push(label);
      }
    }
    this.collapsedGroups = collapsed;
    this.expandedGroups = expanded;
    this.stashUi();
    this.persistTodos();
  }

  private submitQuick(): void {
    const text = this.quickText.trim();
    if (text.length === 0) {
      this.toast('先写一句要记的事');
      return;
    }
    const now = Date.now();
    const parsed = quickParse(text, now);
    this.quickText = '';
    uiState.quickText = '';
    if (parsed !== null) {
      this.toast('已认出：' + parsed.title + '　' + fullTime(parsed.startMillis));
      this.openEditNew(parsed.title, parsed.startMillis, parsed.durationMinutes, 0, '');
    } else {
      this.toast('没认出时间，自己点一下');
      const t = text.length > 40 ? text.substring(0, 40) : text;
      this.openEditNew(t, alignedNextHour(now), MANUAL_DEFAULT_DURATION_MINUTES, 0, '');
    }
  }

  /** 打开编辑页时读这条事项的同步设置（同步关闭/待分配/无权限 → 勾选框显示但置灰）。 */
  private async loadEditSyncPolicy(eventId: string): Promise<void> {
    this.editSyncAvailable = false;
    this.editSyncCanEdit = true;
    this.editSyncRole = '';
    this.editSyncOn = false;
    this.editSyncOriginalOn = false;
    this.editSyncTargetMode = 0;
    this.editSyncOriginalMode = 0;
    this.editSyncDevices = [];
    this.editSyncSelected = [];
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const engine = new SyncEngine(ctx);
      const info: SpaceInfo = await engine.spaceInfo();
      if (!info.enabled) {
        this.editSyncRole = ROLE_PENDING;
        return;
      }
      this.editSyncRole = info.role;
      this.editSyncAvailable = info.role !== ROLE_PENDING;
      this.editSyncDevices = info.devices;
      if (eventId.length === 0) {
        return;
      }
      const pol: EventPolicyInfo = await engine.policyForEvent(eventId);
      this.editSyncAvailable = pol.syncEnabled && pol.role !== ROLE_PENDING;
      this.editSyncCanEdit = pol.canEdit;
      this.editSyncOn = pol.enabled;
      this.editSyncOriginalOn = pol.enabled;
      if (pol.enabled) {
        if (pol.targets === null) {
          this.editSyncTargetMode = 0;
        } else {
          this.editSyncTargetMode = 1;
          this.editSyncSelected = pol.targets.slice();
        }
        this.editSyncOriginalMode = this.editSyncTargetMode;
      }
    } catch (e) {
      // 读不到同步设置：保持默认不勾 + 不可改（不猜、不误发）。
      this.editSyncAvailable = false;
      this.editSyncCanEdit = false;
    }
  }

  /** 保存待办后写同步策略；返回是否写成功（失败要如实提示，不能假装已同步）。 */
  private async saveEditSyncPolicy(ctx: common.UIAbilityContext, eventId: string): Promise<boolean> {
    if (!this.editSyncAvailable || !this.editSyncCanEdit) {
      return true;
    }
    if (eventId.length === 0) {
      return false;
    }
    const enabled = this.editSyncOn && this.editSyncTargetMode !== 2;
    let targets: string[] | null = null;
    if (enabled && this.editSyncTargetMode === 1) {
      targets = this.editSyncSelected.slice();
    }
    try {
      const engine = new SyncEngine(ctx);
      await engine.setPolicyForEvent(eventId, enabled, targets);
      return true;
    } catch (e) {
      return false;
    }
  }

  private toggleEditSync(): void {
    if (!this.editSyncAvailable || !this.editSyncCanEdit) {
      return;
    }
    this.editSyncOn = !this.editSyncOn;
    if (this.editSyncOn && this.editSyncTargetMode === 2) {
      this.editSyncTargetMode = 0;
    }
  }

  private setEditSyncMode(mode: number): void {
    if (!this.editSyncAvailable || !this.editSyncCanEdit) {
      return;
    }
    this.editSyncTargetMode = mode;
    if (mode === 2) {
      this.editSyncOn = false;
    } else {
      this.editSyncOn = true;
    }
  }

  private isEditSyncDeviceSelected(id: string): boolean {
    return this.editSyncSelected.indexOf(id) >= 0;
  }

  private toggleEditSyncDevice(id: string): void {
    const idx = this.editSyncSelected.indexOf(id);
    if (idx >= 0) {
      this.editSyncSelected.splice(idx, 1);
      this.editSyncSelected = this.editSyncSelected.slice();
    } else {
      this.editSyncSelected.push(id);
      this.editSyncSelected = this.editSyncSelected.slice();
    }
  }

  private editSyncReasonText(): string {
    if (!this.editSyncAvailable) {
      if (this.editSyncRole === ROLE_PENDING) {
        return '已加入，等域主分配角色；分配前不能同步';
      }
      return '同步未开启：先去「跨设备同步」新建或加入空间，才能勾选';
    }
    if (!this.editSyncCanEdit) {
      return '别人创建的事项：只有创建者、域主或管理者能改同步设置';
    }
    return '新建默认不同步；勾上才会发给其他设备';
  }

  private editSyncDeviceLabel(d: SpaceDevice): string {
    const n = d.name.length > 0 ? d.name : ('设备 ' + d.deviceId.substring(0, 6));
    return n + '（' + roleLabel(d.role) + '）';
  }

  private openEditNew(title: string, startMillis: number, durationMinutes: number, repeatIndex: number,
    note: string): void {
    this.screen = 'edit';
    this.drawerOpen = false;
    this.editExistingId = '';
    this.editTitle = title;
    this.editNote = note;
    this.editStartMillis = startMillis;
    this.editDurationText = durationMinutes.toString();
    this.editRepeatIndex = repeatIndex;
    this.editAllDay = false;
    this.editOriginalDurationText = '';
    this.stashUi();
    this.loadEditSyncPolicy('');
  }

  private openEditExisting(item: TodoItem): void {
    this.screen = 'edit';
    this.drawerOpen = false;
    this.editExistingId = item.id;
    this.editTitle = item.title;
    this.editNote = item.note;
    this.editStartMillis = item.startMillis;
    this.editDurationText = item.durationMinutes.toString();
    this.editOriginalDurationText = item.durationMinutes.toString();
    const idx = REPEAT_LABELS.indexOf(item.repeat);
    this.editRepeatIndex = idx >= 0 ? idx : 0;
    this.editAllDay = item.allDay;
    this.stashUi();
    this.loadEditSyncPolicy(item.id);
  }

  private backHome(): void {
    if (this.editReturnScreen === 'allEvents') {
      // 从「全部日程」点进来的编辑页：取消/返回回到全部日程，而不是首页
      this.editReturnScreen = '';
      this.screen = 'allEvents';
      this.stashUi();
      return;
    }
    if (this.isWide()) {
      // 宽屏右栏始终是编辑区：返回等于把它重置为空白「新建待办」；左侧列表原样保留
      this.editExistingId = '';
      this.editTitle = '';
      this.editNote = '';
      this.editDurationText = '60';
      this.editRepeatIndex = 0;
    this.editAllDay = false;
      this.editOriginalDurationText = '';
      this.editStartMillis = defaultEditStart(Date.now());
      this.screen = 'home';
      this.stashUi();
      return;
    }
    if (this.editReturnScreen === 'allEvents') {
      this.editReturnScreen = '';
      this.screen = 'allEvents';
    } else {
      this.screen = 'home';
    }
    this.stashUi();
  }

  private async saveEdit(): Promise<void> {
    if (this.saving || this.deleting) {
      return;
    }
    this.saving = true;
    try {
      await this.saveEditInner();
    } finally {
      this.saving = false;
    }
  }

  private async saveEditInner(): Promise<void> {
    const titleText = this.editTitle.trim();
    if (titleText.length === 0) {
      this.toast('标题不能为空');
      return;
    }
    const duration = resolveEditDuration(this.editDurationText, this.editOriginalDurationText);
    const note = this.editNote.trim();
    const repeat = REPEAT_LABELS[this.editRepeatIndex] ?? '不重复';
    const ctx = getContext(this) as common.UIAbilityContext;
    const granted = await ensureCalendarAccess(ctx);
    if (!granted) {
      this.toast('没有日历权限，写不进系统日历');
      return;
    }
    // 上一轮「日历写了、账本没写」的 pending 先收尾；没收完不写新的（否则可能重复新建）
    const rec = await recoverPendingTodoOps(ctx);
    if (!rec.ok || rec.remaining > 0) {
      this.toast('上次的修改还没收尾，稍后再试');
      return;
    }
    if (rec.recovered > 0) {
      // 上次的写操作已补记到清单：清空表单回到首页/全部日程，避免用户再点保存写第二条
      this.toast('上次的修改已补记到清单');
      this.editTitle = '';
      this.editNote = '';
      this.editExistingId = '';
      this.editDurationText = '60';
      this.editRepeatIndex = 0;
    this.editAllDay = false;
      this.editOriginalDurationText = '';
      this.editStartMillis = defaultEditStart(Date.now());
      if (this.editReturnScreen === 'allEvents') {
        this.editReturnScreen = '';
        this.screen = 'allEvents';
      } else {
        this.screen = 'home';
      }
      this.stashUi();
      const recoveredList = await this.loadHomeList();
      if (recoveredList.ok) {
        this.todos = recoveredList.items;
      }
      return;
    }
    let savedEventId = this.editExistingId;
    if (this.editExistingId.length > 0) {
        const item = new TodoItem(this.editExistingId, titleText, this.editStartMillis, duration, note, repeat,
          this.editAllDay);
      const updated = await updateTodoWithLedger(ctx, this.editExistingId, item, '', 'manual', 0);
      if (!updated.ok) {
        if (updated.error === 'conflict-pending') {
          this.toast('这条待办有同步冲突还没选，先用「跨设备同步 → 处理冲突」选一个版本');
          return;
        }
        if (updated.error === 'sync-state-unreadable') {
          this.toast('同步状态读不出来，已拒绝这次修改；请到「跨设备同步」检查一下');
          return;
        }
        if (updated.calendarWritten) {
          // 日历已改成功但账本没记上：绝不能 toast 成功；pending 留着，占账本收尾 / 阻止危险修复
          this.toast('日历已更新，但本地清单没记上，稍后再试');
        } else {
          this.toast('写入失败：这条日程所在的日历可能暂时读不到，稍后再试');
        }
        return;
      }
      savedEventId = updated.eventId.length > 0 ? updated.eventId : this.editExistingId;
      if (updated.unverified) {
        this.toast('日历已更新，但没核对成功，请稍后重新对账确认');
      } else {
        this.toast('已更新');
      }
    } else {
      const item = new TodoItem('', titleText, this.editStartMillis, duration, note, repeat, this.editAllDay);
      const added = await addTodoWithLedger(ctx, item, '', 'manual', 0);
      if (!added.ok) {
        if (added.calendarWritten) {
          this.toast('日历已写入，但本地清单没记上，稍后再试');
        } else {
          this.toast('写入失败：目标日历没选好或暂时读不到，请到设置里重选目标日历再试');
        }
        return;
      }
      savedEventId = added.eventId;
      this.toast('已写入日历，双提醒已设置');
    }
    const policyOk = await this.saveEditSyncPolicy(ctx, savedEventId);
    if (!policyOk) {
      this.toast('待办已保存，但同步设置没保存成功；请到「跨设备同步」检查后再编辑一次');
    }
    const refreshed = await this.loadHomeList();
    if (refreshed.ok) {
      this.todos = refreshed.items;
    }
    this.editTitle = '';
    this.editNote = '';
    this.editExistingId = '';
    this.editDurationText = '60';
    this.editRepeatIndex = 0;
    this.editAllDay = false;
    this.editOriginalDurationText = '';
    this.editStartMillis = defaultEditStart(Date.now());
    this.editSyncOn = false;
    this.editSyncOriginalOn = false;
    this.editSyncTargetMode = 0;
    this.editSyncOriginalMode = 0;
    this.editSyncSelected = [];
    if (this.editReturnScreen === 'allEvents') {
      this.editReturnScreen = '';
      this.screen = 'allEvents';
    } else {
      this.screen = 'home';
    }
    this.stashUi();
  }

  private async deleteTodo(id: string): Promise<void> {
    if (this.deleting || this.saving) {
      return;
    }
    this.deleting = true;
    try {
      await this.deleteTodoInner(id);
    } finally {
      this.deleting = false;
    }
  }

  private async deleteTodoInner(id: string): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    // 先把上一轮没写完的 pending 收尾，没收完不删新的
    const rec = await recoverPendingTodoOps(ctx);
    if (!rec.ok || rec.remaining > 0) {
      this.toast('上次的修改还没收尾，稍后再试');
      return;
    }
    // 首页现在显示本应用全部可访问日历里的事件（可能不止默认日历那一本），删除必须按同一范围（全部可访问日历）
    // 寻址；失败回查由 deleteTodoWithLedgerCore 用同一个 accessible 范围判断，绝不把「默认日历里查不到」当已删。
    const removed = await deleteTodoWithLedger(ctx, id, true);
    if (!removed.ok) {
      if (removed.error === 'conflict-pending') {
        this.toast('这条待办有同步冲突还没选，先用「跨设备同步 → 处理冲突」选一个版本');
        return;
      }
      if (removed.error === 'sync-state-unreadable') {
        this.toast('同步状态读不出来，已拒绝这次删除；请到「跨设备同步」检查一下');
        return;
      }
      if (removed.calendarWritten) {
        this.toast('日历已删除，但本地清单没删掉，稍后再试');
      } else {
        this.toast('删除失败');
      }
      return;
    }
    this.toast('已删除');
    const refreshed = await this.loadHomeList();
    if (refreshed.ok) {
      this.todos = refreshed.items;
    }
    if (this.screen === 'edit' && this.editExistingId === id) {
      this.editExistingId = '';
      this.editTitle = '';
      this.editNote = '';
      this.editDurationText = '60';
      this.editRepeatIndex = 0;
    this.editAllDay = false;
      this.editOriginalDurationText = '';
      this.editStartMillis = defaultEditStart(Date.now());
      if (this.editReturnScreen === 'allEvents') {
        this.editReturnScreen = '';
        this.screen = 'allEvents';
      } else {
        this.screen = 'home';
      }
    }
    this.stashUi();
  }

  private confirmDelete(item: TodoItem): void {
    AlertDialog.show({
      title: '删除待办',
      message: '确定删除「' + item.title + '」？日历里的这条事件会被删除。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: T.danger,
        action: () => {
          this.deleteTodo(item.id);
        }
      }
    });
  }

  private confirmDeleteEditing(): void {
    AlertDialog.show({
      title: '删除这条待办',
      message: '日历里的这条事件和它的提醒会一起删除。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: T.danger,
        action: () => {
          this.deleteTodo(this.editExistingId);
        }
      }
    });
  }

  private pickDate(): void {
    if (this.editStartMillis <= 0) {
      this.editStartMillis = defaultEditStart(Date.now());
    }
    const base = new Date(this.editStartMillis);
    DatePickerDialog.show({
      selected: base,
      onDateAccept: (value: Date) => {
        const cur = new Date(this.editStartMillis);
        const merged = new Date(value.getFullYear(), value.getMonth(), value.getDate(),
          cur.getHours(), cur.getMinutes(), 0, 0);
        this.editStartMillis = merged.getTime();
        this.stashUi();
      }
    });
  }

  private pickTime(): void {
    if (this.editStartMillis <= 0) {
      this.editStartMillis = defaultEditStart(Date.now());
    }
    const base = new Date(this.editStartMillis);
    TimePickerDialog.show({
      selected: base,
      useMilitaryTime: true,
      onAccept: (value: TimePickerResult) => {
        const d = new Date(this.editStartMillis);
        d.setHours(value.hour, value.minute, 0, 0);
        this.editStartMillis = d.getTime();
        this.stashUi();
      }
    });
  }

  private unimplemented(name: string): void {
    this.toast('该功能暂未适配');
  }

  /**
   * 抽屉「拍照识别」：对齐 Android MainActivity.takePhoto/takePicture —— 系统相机拍完直接进识别页并自动识别。
   * 用 CameraKit 的官方相机选择器 cameraPicker.pick（不需要 CAMERA 权限，拍照/确认/取消都在系统界面）。
   */
  private async takePhotoFromHome(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const dir = ctx.cacheDir + '/photos';
      try {
        fs.mkdirSync(dir, true);
      } catch (e2) {
        // 目录已存在
      }
      const path = dir + '/photo-' + Date.now().toString() + '.jpg';
      const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      fs.closeSync(file);
      const profile: cameraPicker.PickerProfile = {
        cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
        saveUri: fileUri.getUriFromPath(path)
      };
      const result = await cameraPicker.pick(ctx, [cameraPicker.PickerMediaType.PHOTO], profile);
      if (result.resultCode === 0 && result.resultUri !== undefined && result.resultUri.length > 0) {
        this.recognizeInitialUri = result.resultUri;
        this.recognizeAuto = true;
        this.screen = 'recognize';
        this.stashUi();
      }
    } catch (e) {
      const err = e as Error;
      const msg = err.message !== undefined && err.message.length > 0 ? err.message : '未知错误';
      this.toast('打不开相机：' + msg);
    }
  }

  private handleNav(key: string): void {
    this.drawerOpen = false;
    uiState.drawerOpen = false;
    if (key === 'add') {
      this.openEditNew('', defaultEditStart(Date.now()), MANUAL_DEFAULT_DURATION_MINUTES, 0, '');
      return;
    }
    if (key === 'quick') {
      this.stashUi();
      setTimeout(() => {
        try {
          this.getUIContext().getFocusController().requestFocus('quickInput');
        } catch (e) {
        }
      }, 120);
      return;
    }
    if (key === 'settings') {
      // SettingsActivity 每次新建都从 8 组全收起、滚动在顶部开始（setupSections，不记展开态）
      uiState.settingsExpanded = [false, false, false, false, false, false, false, false];
      uiState.settingsScrollOffset = 0;
      this.screen = 'settings';
      this.stashUi();
      return;
    }
    if (key === 'allEvents') {
      this.editReturnScreen = '';
      this.screen = 'allEvents';
      this.stashUi();
      return;
    }
    if (key === 'reconcile') {
      // 抽屉进：返回回首页；从设置「立即对账」进：返回回设置（见 openReconcileFromSettings）
      this.reconcileFromSettings = false;
      uiState.reconcileFromSettings = false;
      this.screen = 'reconcile';
      this.stashUi();
      return;
    }
    if (key === 'camera') {
      this.takePhotoFromHome();
      return;
    }
    if (key === 'voice') {
      this.screen = 'voice';
      this.stashUi();
      return;
    }
    this.unimplemented(key);
  }

  private leaveSettings(): void {
    this.screen = 'home';
    this.stashUi();
    this.reloadDisplayPrefs();
    // 同步页/设置页里可能经同步导入改了日历，回首页重读一次（对齐 Android 回首页 onResume 重读；读失败保留旧列表）
    this.refreshTodosFromCalendar();
    // 回首页 = Android MainActivity.onResume → 同步已开启就自动同步一次（防抖/单飞在 SyncAuto）
    requestAutoSync();
  }

  /** 设置页保存后回首页：重新读和首页显示有关的偏好（day_progress_visible，默认 true）。 */
  private async reloadDisplayPrefs(): Promise<void> {
    try {
      // 每次现取（回首页都会走这里）：清过缓存后 this.prefs 可能是旧实例，不能只在 null 时才取。
      const p = await this.freshHarmonyPrefs();
      if (p === null) {
        return;
      }
      this.showDayProgress = await p.get('day_progress_visible', true) as boolean;
      this.endedStyle = await p.get('ended_style', 'wash') as string;
      const aiAllow = await p.get('ai_allow', true) as boolean;
      const aiText = await p.get('ai_text', false) as boolean;
      this.aiTextRetryVisible = aiAllow && aiText;
    } catch (e) {
      // 读偏好失败保持当前值
    }
  }

  private showAiNotReady(cloudOn: boolean, hasKey: boolean, localOn: boolean, llmReady: boolean): void {
    const cloudState = !cloudOn ? '没开' : (hasKey ? '已开' : '开着，但还没填 API Key');
    const localState = !localOn ? '没开' : (llmReady ? '已就绪' : '开着，但模型还没下载');
    AlertDialog.show({
      title: 'AI 还没准备好',
      message: '两条 AI 路都没准备好：\n\n· 云端模型：' + cloudState + '\n· 本地模型：' + localState +
        '\n\n去「设置 → 识别方式」里打开任意一条，或直接按本地规则记。',
      confirm: {
        value: '知道了',
        action: () => {
        }
      }
    });
  }

  /**
   * 编辑页「✦ 让 AI 再认一次」（对齐 EditActivity.runAiRecognize 的云端路）：
   * 把标题框里的字 POST 到用户自己配置的 OpenAI 兼容 /chat/completions，认出第一条回填标题/时间/时长/备注/重复；
   * 本地模型（LocalLlm）未移植，不算可用路径。保存仍走编辑页的「保存到日历」由用户确认。
   */
  private async runAiRecognize(): Promise<void> {
    if (this.aiRetryRunning) {
      return;
    }
    const text = this.editTitle.trim();
    if (text.length === 0) {
      this.toast('先写一句要记的事');
      return;
    }
    this.aiRetryRunning = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await openAiPrefs(ctx);
      const cloudOn = await readCloudModelEnabled(p);
      const key = await readApiKey(p);
      const localOn = await readLocalModelEnabled(p);
      const localId = await p.get('local_model_id', 'gemma-1b') as string;
      const llmReady = isLocalModelReady(ctx, localModelById(localId));
      const cloudReady = cloudOn && key.trim().length > 0;
      if (!cloudReady && !(localOn && llmReady)) {
        this.aiRetryRunning = false;
        this.showAiNotReady(cloudOn, key.trim().length > 0, localOn, llmReady);
        return;
      }
      const notes: string[] = [];
      if (cloudReady) {
        const out = await extractTextCloud(key, await readCloudModel(p), text, Date.now(),
          await readCloudBaseUrl(p));
        if (out.specs.length > 0) {
          const spec: AiTodoSpec = out.specs[0];
          this.editTitle = spec.title;
          uiState.editTitle = spec.title;
          this.editStartMillis = spec.startMillis;
          uiState.editStartMillis = spec.startMillis;
          this.editDurationText = spec.durationMinutes.toString();
          uiState.editDurationText = this.editDurationText;
          this.editRepeatIndex = spec.repeatIndex;
          uiState.editRepeatIndex = spec.repeatIndex;
          if (spec.note.length > 0) {
            this.editNote = spec.note;
            uiState.editNote = spec.note;
          }
          if (out.specs.length > 1) {
            this.toast('AI 认出 ' + out.specs.length + ' 条，先填了第一条；其余的在首页分开记');
          } else {
            this.toast('已用 AI 结果更新');
          }
          return;
        }
        notes.push('云端：' + (out.error.length > 0 ? out.error : '没有结果'));
      }
      if (localOn) {
        notes.push('本地模型：未适配（本地推理未移植）');
      }
      this.toast('没认出来：' + (notes.length > 0 ? notes[0] : '没认出来，先按本地规则填着'));
    } catch (e) {
      const err = e as Error;
      this.toast('没认出来：' + (err.message !== undefined ? err.message : ''));
    } finally {
      this.aiRetryRunning = false;
    }
  }

  onBackPress(): boolean {
    if (this.screen === 'privacy' && this.privacyGateMode) {
      // 从首次同意弹窗「查看全文」进来的：返回不算同意；回到原页面后弹窗仍会挡着
      this.leavePrivacy();
      return true;
    }
    if (this.gateReady && !this.privacyAccepted) {
      // 隐私弹窗 setCancelable(false)：系统返回键不能绕过去
      return true;
    }
    if (this.screen === 'onboarding') {
      this.leaveOnboarding(false);
      return true;
    }
    if (this.drawerOpen) {
      this.drawerOpen = false;
      uiState.drawerOpen = false;
      return true;
    }
    if (this.screen === 'settings') {
      this.leaveSettings();
      return true;
    }
    if (this.screen === 'about') {
      this.screen = 'settings';
      this.stashUi();
      return true;
    }
    if (this.screen === 'feedback') {
      this.screen = this.feedbackReturnScreen;
      this.stashUi();
      return true;
    }
    if (this.screen === 'cloudModel' || this.screen === 'localModel') {
      this.screen = 'settings';
      this.stashUi();
      return true;
    }
    if (this.screen === 'recognize') {
      this.screen = 'home';
      this.stashUi();
      return true;
    }
    if (this.screen === 'voice') {
      this.screen = 'home';
      this.stashUi();
      return true;
    }
    if (this.screen === 'configCode') {
      this.screen = 'settings';
      this.stashUi();
      return true;
    }
    if (this.screen === 'sync') {
      this.screen = 'settings';
      this.stashUi();
      return true;
    }
    if (this.screen === 'syncConflict') {
      this.screen = 'sync';
      this.stashUi();
      return true;
    }
    if (this.screen === 'ntfyMode') {
      this.screen = 'thirdParty';
      this.stashUi();
      return true;
    }
    if (this.screen === 'thirdParty') {
      this.screen = 'settings';
      this.stashUi();
      return true;
    }
    if (this.screen === 'privacy') {
      this.leavePrivacy();
      return true;
    }
    if (this.screen === 'allEvents') {
      this.screen = 'home';
      this.stashUi();
      return true;
    }
    if (this.screen === 'health') {
      this.leaveHealth();
      return true;
    }
    if (this.screen === 'reconcile') {
      this.leaveReconcile();
      return true;
    }
    return false;
  }

  /** 打开「运行体检」：fromSettings 决定返回箭头/系统返回回设置还是回首页。 */
  private openHealth(fromSettings: boolean): void {
    this.healthFromSettings = fromSettings;
    uiState.healthFromSettings = fromSettings;
    this.screen = 'health';
    this.stashUi();
  }

  private leaveHealth(): void {
    this.screen = this.healthFromSettings ? 'settings' : 'home';
    this.stashUi();
  }

  /** 设置 →「立即对账」：对齐 Android SettingsActivity 的 startActivity(ReconcileActivity)，返回回设置。 */
  private openReconcileFromSettings(): void {
    this.reconcileFromSettings = true;
    uiState.reconcileFromSettings = true;
    this.screen = 'reconcile';
    this.stashUi();
  }

  private leaveReconcile(): void {
    this.screen = this.reconcileFromSettings ? 'settings' : 'home';
    this.stashUi();
    // 对账/修复可能改了日历 → 回首页前重读一次（读失败保留旧列表，不清空）
    this.refreshTodosFromCalendar();
  }

  private async refreshTodosFromCalendar(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const r = await this.loadHomeList();
      if (r.ok) {
        this.todos = r.items;
      }
    } catch (e) {
      // 读失败保持当前列表
    }
  }

  // ---------------- 首页 builders ----------------

  @Builder
  topBar() {
    Row() {
      Row() {
        Image($r('app.media.ic_menu'))
          .width(22)
          .height(22)
          .colorFilter(T.textSecondary)
      }
      .width(36)
      .height(36)
      .justifyContent(FlexAlign.Center)
      .margin({ left: -8 })
      .onClick(() => {
        this.drawerOpen = true;
        uiState.drawerOpen = true;
      })

      Blank()

      Row() {
        Text('Bellnote')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
        Text(APP_VERSION_LABEL)
          .fontSize(10)
          .fontColor(T.textSecondary)
          .margin({ left: 6 })
      }
      .alignItems(VerticalAlign.Center)
      .padding({ top: 5, bottom: 5 })
    }
    .width('100%')
    .height(52)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  quickRow() {
    Row() {
      TextInput({ placeholder: '记一条待办…', text: this.quickText })
        .key('quickInput')
        .layoutWeight(1)
        .height(44)
        .fontSize(15)
        .fontColor(T.textPrimary)
        .placeholderColor(T.textSecondary)
        .backgroundColor(T.surface)
        .borderRadius(22)
        .border({ width: 1, color: T.primary })
        .padding({ left: 16, right: 16 })
        .maxLines(1)
        .enterKeyType(EnterKeyType.Go)
        .onChange((v: string) => {
          this.quickText = v;
          uiState.quickText = v;
        })
        .onSubmit((enterKey: EnterKeyType) => {
          this.submitQuick();
        })

      Stack() {
        Image($r('app.media.ic_send'))
          .width(24)
          .height(24)
      }
      .width(42)
      .height(42)
      .borderRadius(21)
      .backgroundColor(T.primaryDark)
      .margin({ left: 10 })
      .onClick(() => {
        this.submitQuick();
      })

      Stack() {
        Image($r('app.media.ic_screenshot'))
          .width(24)
          .height(24)
          .colorFilter(T.primary)
      }
      .width(46)
      .height(46)
      .borderRadius(23)
      .backgroundColor(T.iconBg)
      .border({ width: 1, color: T.cardStroke })
      .margin({ left: 8 })
      .onClick(() => {
        this.recognizeInitialUri = '';
        this.recognizeAuto = false;
        this.screen = 'recognize';
        this.stashUi();
      })
    }
    .width('100%')
    .margin({ top: 10 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  healthChip() {
    Row() {
      Row()
        .width(8)
        .height(8)
        .borderRadius(4)
        .backgroundColor(this.healthDotColor)
      Text(this.healthLabel)
        .fontSize(11)
        .fontColor(T.textSecondary)
        .margin({ left: 4 })
        .maxLines(1)
      Image($r('app.media.ic_chevron_right'))
        .width(12)
        .height(12)
        .colorFilter(T.textSecondary)
        .margin({ left: 4 })
    }
    .height(26)
    .padding({ left: 9, right: 7, top: 4, bottom: 4 })
    .backgroundColor(T.surface)
    .borderRadius(100)
    .border({ width: 1, color: T.cardStroke })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.openHealth(false);
    })
  }

  @Builder
  statusChip() {
    Row() {
      Row()
        .width(7)
        .height(7)
        .borderRadius(3.5)
        .backgroundColor(this.statusDotColor)
      Text(this.statusLabel)
        .fontSize(11)
        .fontColor(T.textSecondary)
        .margin({ left: 4 })
        .maxLines(1)
      Image($r('app.media.ic_chevron_right'))
        .width(12)
        .height(12)
        .colorFilter(T.textSecondary)
        .margin({ left: 4 })
    }
    .height(26)
    .padding({ left: 9, right: 7, top: 4, bottom: 4 })
    .backgroundColor(T.surface)
    .borderRadius(100)
    .border({ width: 1, color: T.cardStroke })
    .alignItems(VerticalAlign.Center)
    .margin({ left: 7 })
    .onClick(() => {
      this.showSyncStatus();
    })
  }

  @Builder
  chipsRow() {
    Row() {
      this.healthChip()
      this.statusChip()
    }
    .width('100%')
    .margin({ top: 8 })
    .alignItems(VerticalAlign.Center)
  }

  private progressPercent(item: TodoItem): string {
    const f = progressFraction(item.startMillis, item.durationMinutes, Date.now());
    return (Math.round(f * 1000) / 10).toString() + '%';
  }

  private itemProgressLabel(item: TodoItem): string {
    const end = item.startMillis + item.durationMinutes * 60000;
    if (this.endedStyle === 'bar' && Date.now() >= end) {
      return '已结束';
    }
    return progressLabel(item.startMillis, item.durationMinutes, Date.now());
  }

  private todayRatio(): number {
    return todayProgress(this.todos, Date.now()).ratio();
  }

  private todayTotal(): number {
    return todayProgress(this.todos, Date.now()).total;
  }

  private todayPercent(): string {
    return (Math.round(this.todayRatio() * 1000) / 10).toString() + '%';
  }

  @Builder
  groupHeader(row: TodoRow) {
    Row() {
      Row() {
        Text(row.collapsed ? row.label + ' · ' + row.count.toString() : row.label)
          .fontSize(11)
          .fontColor(T.textSecondary)
          .letterSpacing(0.88)
        if (row.label === TODAY_LABEL && this.todayTotal() > 0 && this.showDayProgress) {
          Stack({ alignContent: Alignment.Start }) {
            Row()
              .width('100%')
              .height(3)
              .backgroundColor(T.divider)
              .borderRadius(2)
            Row()
              .width(this.todayPercent())
              .height(3)
              .backgroundColor(T.primary)
              .borderRadius(2)
          }
          .layoutWeight(1)
          .height(3)
          .margin({ left: 10, right: 10 })
          .alignContent(Alignment.Start)
        }
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)

      Image($r('app.media.ic_chevron_right'))
        .width(14)
        .height(14)
        .colorFilter(T.textSecondary)
        .rotate({ angle: row.collapsed ? 0 : 90 })
    }
    .width('100%')
    .padding({ left: 4, top: 8, right: 4, bottom: 3 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.toggleGroup(row.label);
    })
  }

  @Builder
  todoCard(it: TodoItem) {
    Stack({ alignContent: Alignment.BottomStart }) {
      Row() {
      Column() {
        Text(timeText(it))
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.primary)
          .letterSpacing(0.32)
          .maxLines(1)
        Text(durationText(it))
          .fontSize(11)
          .fontColor(T.textSecondary)
          .margin({ top: 2 })
          .maxLines(1)
        if (this.itemProgressLabel(it).length > 0) {
          Text(this.itemProgressLabel(it))
            .fontSize(10)
            .fontColor(T.textSecondary)
            .margin({ top: 4 })
            .maxLines(2)
        }
      }
      .width(66)
      .alignItems(HorizontalAlign.Start)

      Row()
        .width(1)
        .height(62)
        .backgroundColor(T.divider)
        .margin({ left: 2, right: 14 })

      Column() {
        Text(it.title)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
          .letterSpacing(0.15)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (it.note.trim().length > 0) {
          Text(it.note)
            .fontSize(12)
            .fontColor(T.textSecondary)
            .lineHeight(18)
            .margin({ top: 3 })
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 15, right: 15, top: 13, bottom: 13 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(T.card)
    .linearGradient({
      angle: 90,
      colors: [
        [this.washStart(it), 0.0],
        [this.washStart(it), this.progressFractionValue(it)],
        [T.primary00, this.progressFractionValue(it)],
        [T.primary00, 1.0]
      ]
    })
    .borderRadius(15)
    .border({
      width: this.isWide() && this.editExistingId === it.id ? 2 : 1,
      color: this.isWide() && this.editExistingId === it.id ? T.primary : T.cardEdge
    })
    .onClick(() => {
      this.openEditExisting(it);
    })
    .gesture(
      LongPressGesture({ repeat: false })
        .onAction(() => {
          this.confirmDelete(it);
        })
    )

      if (this.endedStyle === 'bar') {
        Row()
          .width(this.progressPercent(it))
          .height(3)
          .backgroundColor(this.barEnded(it) ? T.muted : T.primary)
          .opacity(this.barEnded(it) ? 0.55 : 0.95)
      }
    }
    .width('100%')
    .borderRadius(15)
    .clip(true)
    .shadow({ radius: 10, color: T.primary33, offsetX: 0, offsetY: 3 })
    .margin({ bottom: 10 })
  }

  private progressFractionValue(item: TodoItem): number {
    return progressFraction(item.startMillis, item.durationMinutes, Date.now());
  }

  /** 整卡铺色模式下卡片进度层的起始色；条状模式下铺色层完全透明。 */
  private washStart(item: TodoItem): string {
    return this.endedStyle === 'bar' ? T.primary00 : T.primary24;
  }

  /** 条状模式：这条待办是否已经结束（结束的文字显示「已结束」、条转弱色）。 */
  private barEnded(item: TodoItem): boolean {
    return Date.now() >= item.startMillis + item.durationMinutes * 60000;
  }

  @Builder
  homeList() {
    if (this.loaded && this.todos.length === 0) {
      Text('暂无待办\n收到推送或手动添加后会出现在这里')
        .width('100%')
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .fontSize(14)
        .lineHeight(22)
        .fontColor(T.textSecondary)
    } else {
      List({ scroller: this.scroller, space: 0 }) {
        ForEach(this.rows(), (row: TodoRow) => {
          ListItem() {
            if (row.item !== null) {
              this.todoCard(row.item)
            } else {
              this.groupHeader(row)
            }
          }
        }, (row: TodoRow) => row.item !== null
          ? 'i:' + row.item.id + ':' + row.item.startMillis.toString() + ':' + row.item.title + ':' + row.item.durationMinutes.toString() + ':' + row.item.note + ':' + row.item.repeat + ':' + (row.item.allDay ? '1' : '0')
          : 'h:' + row.label + ':' + row.count.toString() + ':' + (row.collapsed ? '1' : '0'))
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ bottom: 16 })
      .scrollBar(BarState.Auto)
      .onScroll((offset: number, state: ScrollState) => {
        uiState.scrollOffset = offset;
      })
    }
  }

  @Builder
  homePane() {
    Column() {
      this.topBar()
      this.quickRow()
      this.chipsRow()
      this.homeList()
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20 })
  }

  // ---------------- 抽屉（activity_main.xml drawerPanel） ----------------

  @Builder
  navRow(icon: Resource, label: string, navKey: string) {
    Row() {
      Row() {
        Image(icon)
          .width(18)
          .height(18)
          .colorFilter(T.textSecondary)
      }
      .width(34)
      .height(34)
      .borderRadius(11)
      .backgroundColor(T.iconBg)
      .justifyContent(FlexAlign.Center)

      Text(label)
        .fontSize(15)
        .fontColor(T.textPrimary)
        .margin({ left: 14 })
    }
    .width('100%')
    .height(50)
    .padding({ left: 8, right: 8 })
    .alignItems(VerticalAlign.Center)
    .borderRadius(14)
    .margin({ bottom: 2 })
    .onClick(() => {
      this.handleNav(navKey);
    })
  }

  @Builder
  drawerPanel() {
    Scroll() {
      Column() {
        Text('Bellnote')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
          .width('100%')
          .padding({ left: 8 })
        Text('截图 · 一句话 · 侧边栏')
          .fontSize(12)
          .fontColor(T.textSecondary)
          .letterSpacing(0.48)
          .width('100%')
          .padding({ left: 8, top: 4 })

        Row()
          .width('100%')
          .height(1)
          .backgroundColor(T.divider)
          .margin({ top: 16, bottom: 6, left: 8, right: 8 })

        Text('新建')
          .fontSize(11)
          .fontColor(T.textSecondary)
          .letterSpacing(0.88)
          .width('100%')
          .padding({ left: 14 })
          .margin({ top: 18, bottom: 6 })

        this.navRow($r('app.media.ic_nav_plus'), '新建待办', 'add')
        this.navRow($r('app.media.ic_nav_quick'), '记一条', 'quick')
        this.navRow($r('app.media.ic_nav_mic'), '语音说一条', 'voice')
        this.navRow($r('app.media.ic_nav_camera'), '拍照识别', 'camera')

        Text('管理')
          .fontSize(11)
          .fontColor(T.textSecondary)
          .letterSpacing(0.88)
          .width('100%')
          .padding({ left: 14 })
          .margin({ top: 18, bottom: 6 })

        this.navRow($r('app.media.ic_nav_list'), '全部日程', 'allEvents')
        this.navRow($r('app.media.ic_nav_check'), '对账', 'reconcile')
        this.navRow($r('app.media.ic_nav_gear'), '设置', 'settings')

        Row()
          .width('100%')
          .height(1)
          .backgroundColor(T.divider)
          .margin({ top: 14, bottom: 6, left: 8, right: 8 })

        this.navRow($r('app.media.ic_nav_help'), '帮助与引导', 'help')
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 38, bottom: 24 })
      .alignItems(HorizontalAlign.Start)
    }
    .width(286)
    .height('100%')
    .backgroundColor(T.navBg)
    .scrollBar(BarState.Off)
    .shadow({ radius: 24, color: T.textPrimary33, offsetX: 4, offsetY: 0 })
  }

  // ---------------- 编辑页（activity_edit.xml） ----------------

  @Builder
  caption(text: string) {
    Text(text)
      .fontSize(11)
      .fontColor(T.textSecondary)
      .letterSpacing(0.88)
      .width('100%')
  }

  @Builder
  tonalButton(label: string, isDate: boolean) {
    Button(label, { type: ButtonType.Normal })
      .height(44)
      .layoutWeight(1)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.primary)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .onClick(() => {
        if (isDate) {
          this.pickDate();
        } else {
          this.pickTime();
        }
      })
  }

  @Builder
  editTopBar() {
    Row() {
      Row() {
        Text('←')
          .fontSize(26)
          .fontColor(T.actionBarText)
      }
      .width(44)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.backHome();
      })

      Text(this.editExistingId.length > 0 ? '编辑待办' : '新建待办')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.actionBarText)
        .margin({ left: 4 })
      Blank()
    }
    .width('100%')
    .height(56)
    .backgroundColor(T.primaryDark)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  editSyncTargetRow(label: string, mode: number, hint: string) {
    Row() {
      Stack() {
        if (this.editSyncOn && this.editSyncTargetMode === mode) {
          Row()
            .width(8)
            .height(8)
            .borderRadius(4)
            .backgroundColor(T.accent)
        }
      }
      .width(18)
      .height(18)
      .borderRadius(9)
      .border({ width: 1.5, color: (this.editSyncOn && this.editSyncTargetMode === mode) ? T.accent : T.textSecondary })
      .margin({ right: 8 })

      Column() {
        Text(label)
          .fontSize(14)
          .fontColor(T.textPrimary)
        Text(hint)
          .fontSize(11)
          .fontColor(T.textSecondary)
          .margin({ top: 1 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.setEditSyncMode(mode);
    })
  }

  @Builder
  editSyncCard() {
    Column() {
      Row() {
        Stack() {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(this.editSyncOn ? T.accent : Color.Transparent)
            .border({ width: 1.5, color: this.editSyncOn ? T.accent : T.textSecondary })
          if (this.editSyncOn) {
            Text('✓')
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(T.onPrimary)
          }
        }
        .width(24)
        .height(24)

        Text('同步到其他设备')
          .fontSize(15)
          .fontColor((this.editSyncAvailable && this.editSyncCanEdit) ? T.textPrimary : T.textSecondary)
          .margin({ left: 8 })
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.toggleEditSync();
      })

      Text(this.editSyncReasonText())
        .width('100%')
        .fontSize(12)
        .lineHeight(18)
        .fontColor(T.textSecondary)
        .margin({ top: 6 })

      if (this.editSyncAvailable && this.editSyncCanEdit && this.editSyncOn) {
        this.editSyncTargetRow('全部设备', 0, '现在及以后分配到角色的设备都发')
        this.editSyncTargetRow('指定设备', 1, '只发给下面勾选的设备')
        this.editSyncTargetRow('仅本机', 2, '等同不勾选，只留在本机')
        if (this.editSyncTargetMode === 1) {
          Text('发给这些设备：')
            .width('100%')
            .fontSize(12)
            .fontColor(T.textSecondary)
            .margin({ top: 6, bottom: 2 })
          ForEach(this.editSyncDevices, (d: SpaceDevice) => {
            if (d.role !== ROLE_PENDING) {
              Row() {
                Stack() {
                  Row()
                    .width(18)
                    .height(18)
                    .borderRadius(3)
                    .backgroundColor(this.isEditSyncDeviceSelected(d.deviceId) ? T.accent : Color.Transparent)
                    .border({ width: 1.5, color: this.isEditSyncDeviceSelected(d.deviceId) ? T.accent : T.textSecondary })
                  if (this.isEditSyncDeviceSelected(d.deviceId)) {
                    Text('✓')
                      .fontSize(12)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(T.onPrimary)
                  }
                }
                .width(22)
                .height(22)

                Text(this.editSyncDeviceLabel(d))
                  .fontSize(13)
                  .fontColor(T.textPrimary)
                  .margin({ left: 8 })
                  .layoutWeight(1)
              }
              .width('100%')
              .padding({ top: 5, bottom: 5 })
              .alignItems(VerticalAlign.Center)
              .onClick(() => {
                this.toggleEditSyncDevice(d.deviceId);
              })
            }
          }, (d: SpaceDevice) => d.deviceId)
        }
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(T.card)
    .borderRadius(15)
    .border({ width: 1, color: T.cardEdge })
    .margin({ top: 12 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  editBody() {
    Column() {
      this.editTopBar()
      Scroll() {
        Column() {
          // 标题：不画框，直接当大标题输入（activity_edit.xml etTitle）
          TextInput({ placeholder: '标题', text: this.editTitle })
            .width('100%')
            .height(60)
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.textPrimary)
            .placeholderColor(T.textSecondary)
            .backgroundColor(Color.Transparent)
            .borderRadius(0)
            .borderWidth(0)
            .padding({ left: 0, right: 0, top: 10, bottom: 12 })
            .onChange((v: string) => {
              this.editTitle = v;
              uiState.editTitle = v;
            })

          Row()
            .width('100%')
            .height(1)
            .backgroundColor(T.divider)

          if (this.aiTextRetryVisible) {
            Text(this.aiRetryRunning ? '✦ 正在认…' : '✦ 让 AI 再认一次')
              .fontSize(14)
              .fontColor(T.primary)
              .padding({ top: 8, bottom: 8, right: 10 })
              .margin({ top: 8 })
              .opacity(this.aiRetryRunning ? 0.55 : 1)
              .onClick(() => {
                this.runAiRecognize();
              })
          }

          // 时间卡：大字时间 + 选日期/选时间
          Column() {
            this.caption('时间')
            Text(fullTime(this.editStartMillis))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(T.textPrimary)
              .margin({ top: 6 })
              .width('100%')
            Row({ space: 12 }) {
              this.tonalButton('选日期', true)
              this.tonalButton('选时间', false)
            }
            .width('100%')
            .margin({ top: 16 })
          }
          .width('100%')
          .padding(16)
          .backgroundColor(T.card)
          .borderRadius(15)
          .border({ width: 1, color: T.cardEdge })
          .margin({ top: 16 })

          // 时长 + 重复：一行两列，中间细线
          Row() {
            Column() {
              this.caption('时长（分钟）')
              TextInput({ text: this.editDurationText })
                .type(InputType.Number)
                .height(36)
                .fontSize(18)
                .fontColor(T.textPrimary)
                .backgroundColor(Color.Transparent)
                .borderRadius(0)
                .borderWidth(0)
                .padding({ left: 0, right: 0, top: 4, bottom: 0 })
                .onChange((v: string) => {
                  this.editDurationText = v;
                  uiState.editDurationText = v;
                })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Row()
              .width(1)
              .height(58)
              .backgroundColor(T.divider)
              .margin({ left: 16, right: 16 })

            Column() {
              this.caption('重复')
              Select([{ value: '不重复' }, { value: '每天' }, { value: '每周' }, { value: '每月' }, { value: '每年' }])
                .selected(this.editRepeatIndex)
                .value(REPEAT_LABELS[this.editRepeatIndex] ?? '不重复')
                .font({ size: 18, weight: FontWeight.Normal })
                .fontColor(T.textPrimary)
                .backgroundColor(Color.Transparent)
                .margin({ top: 2 })
                .onSelect((index: number) => {
                  this.editRepeatIndex = index;
                  uiState.editRepeatIndex = index;
                })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 16, bottom: 16 })
          .backgroundColor(T.card)
          .borderRadius(15)
          .border({ width: 1, color: T.cardEdge })
          .margin({ top: 12 })

          // 备注
          Column() {
            this.caption('备注')
            TextArea({ placeholder: '补充说明（可留空）', text: this.editNote })
              .width('100%')
              .height(112)
              .fontSize(15)
              .fontColor(T.textPrimary)
              .placeholderColor(T.textSecondary)
              .backgroundColor(Color.Transparent)
              .borderRadius(0)
              .borderWidth(0)
              .padding({ left: 0, right: 0, top: 6, bottom: 0 })
              .margin({ top: 6 })
              .onChange((v: string) => {
                this.editNote = v;
                uiState.editNote = v;
              })
          }
          .width('100%')
          .padding(16)
          .backgroundColor(T.card)
          .borderRadius(15)
          .border({ width: 1, color: T.cardEdge })
          .margin({ top: 12 })

          this.editSyncCard()

          Button('保存到日历', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.onPrimary)
            .backgroundColor(T.primary)
            .borderRadius(18)
            .margin({ top: 16 })
            .onClick(() => {
              this.saveEdit();
            })

          if (this.editExistingId.length > 0) {
            Button('删除这条待办', { type: ButtonType.Normal })
              .width('100%')
              .height(44)
              .fontSize(15)
              .fontColor(T.danger)
              .backgroundColor(Color.Transparent)
              .margin({ top: 10 })
              .onClick(() => {
                this.confirmDeleteEditing();
              })
          }
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 8, bottom: 28 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(T.windowBg)
  }

  /**
   * 首次启动的隐私同意弹窗（Android PrivacyGate.ensure 的 AlertDialog，标题/正文/三个按钮逐字照抄）：
   * 「同意」= 记 privacy_accepted 并继续；「查看全文」= 进 PrivacyPage gate 模式（底部「同意并继续」）；
   * 「不同意」= 退出 App（Android finishAffinity → 这里 terminateSelf）。setCancelable(false)：返回键/点外面都不关。
   */
  @Builder
  privacyGateOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
        })

      Column() {
        Text('隐私与数据')
          .width('100%')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)

        Scroll() {
          Text(PRIVACY_GATE_SUMMARY)
            .width('100%')
            .fontSize(15)
            .fontColor(T.textPrimary)
            .lineHeight(24)
        }
        .width('100%')
        .constraintSize({ maxHeight: 340 })
        .margin({ top: 12 })
        .scrollBar(BarState.Off)
        .align(Alignment.Top)

        Row() {
          Button('查看全文', { type: ButtonType.Normal })
            .height(40)
            .padding({ left: 12, right: 12, top: 0, bottom: 0 })
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(Color.Transparent)
            .onClick(() => {
              this.openPrivacyFromGate();
            })
          Button('不同意', { type: ButtonType.Normal })
            .height(40)
            .padding({ left: 12, right: 12, top: 0, bottom: 0 })
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(Color.Transparent)
            .margin({ left: 4 })
            .onClick(() => {
              this.declinePrivacy();
            })
          Button('同意', { type: ButtonType.Normal })
            .height(40)
            .padding({ left: 12, right: 12, top: 0, bottom: 0 })
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(Color.Transparent)
            .margin({ left: 4 })
            .onClick(() => {
              this.acceptPrivacy();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(VerticalAlign.Center)
        .margin({ top: 10 })
      }
      .width('88%')
      .constraintSize({ maxWidth: 480 })
      .backgroundColor(T.card)
      .borderRadius(20)
      .padding({ left: 24, right: 24, top: 24, bottom: 14 })
      .alignItems(HorizontalAlign.Start)
      .onClick(() => {
      })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  appShell() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.screen === 'settings') {
        // 设置是独立原版页面：竖屏/宽屏都保持 activity_settings.xml 的单列顺序与 20dp 留白，不套用首页的左右分栏。
        SettingsPage({
          onBack: () => {
            this.leaveSettings();
          },
          onOpenAbout: () => {
            this.screen = 'about';
            this.stashUi();
          },
          onOpenPrivacy: () => {
            this.privacyGateMode = false;
            this.privacyReturnScreen = 'settings';
            this.screen = 'privacy';
            this.stashUi();
          },
          onOpenHealth: () => {
            this.openHealth(true);
          },
          onOpenReconcile: () => {
            this.openReconcileFromSettings();
          },
          onOpenOnboarding: () => {
            this.openOnboarding(true);
          },
          onOpenSync: () => {
            this.screen = 'sync';
            this.stashUi();
          },
          onOpenThirdParty: () => {
            this.screen = 'thirdParty';
            this.stashUi();
          },
          onOpenCloudModel: () => {
            this.screen = 'cloudModel';
            this.stashUi();
          },
          onOpenLocalModel: () => {
            this.screen = 'localModel';
            this.stashUi();
          },
          onOpenConfigCode: (mode: string) => {
            this.configCodeMode = mode;
            this.screen = 'configCode';
            this.stashUi();
          },
          onOpenFeedback: () => {
            this.feedbackReturnScreen = 'settings';
            this.screen = 'feedback';
            this.stashUi();
          }
        })
      } else if (this.screen === 'feedback') {
        FeedbackPage({
          onBack: () => {
            this.screen = this.feedbackReturnScreen;
            this.stashUi();
          }
        })
      } else if (this.screen === 'configCode') {
        ConfigCodePage({
          mode: this.configCodeMode,
          onBack: () => {
            this.screen = 'settings';
            this.stashUi();
          }
        })
      } else if (this.screen === 'cloudModel') {
        CloudModelPage({
          onBack: () => {
            this.screen = 'settings';
            this.stashUi();
          }
        })
      } else if (this.screen === 'localModel') {
        LocalModelPage({
          onBack: () => {
            this.screen = 'settings';
            this.stashUi();
          }
        })
      } else if (this.screen === 'recognize') {
        RecognizePage({
          initialUri: this.recognizeInitialUri,
          autoRecognize: this.recognizeAuto,
          onBack: () => {
            this.screen = 'home';
            this.stashUi();
          },
          onRecognized: (spec: AiTodoSpec) => {
            this.editReturnScreen = '';
            this.openEditNew(spec.title, spec.startMillis, spec.durationMinutes, spec.repeatIndex, spec.note);
          },
          onBatchSaved: (written: number, failed: number) => {
            // 批量写入成功后回首页并重读日历/账本，让刚写入的多条马上出现
            this.screen = 'home';
            this.stashUi();
            this.loadTodos();
          }
        })
      } else if (this.screen === 'voice') {
        VoicePage({
          onBack: () => {
            this.screen = 'home';
            this.stashUi();
          },
          onRecognized: (text: string) => {
            // 对齐 Android：etQuick.setText(spoken) → submitQuick()（现有本地解析 → 编辑页确认保存）
            this.screen = 'home';
            this.quickText = text;
            uiState.quickText = text;
            this.submitQuick();
          }
        })
      } else if (this.screen === 'sync') {
        SyncPage({
          onBack: () => {
            this.screen = 'settings';
            this.stashUi();
          },
          onOpenConflicts: () => {
            this.screen = 'syncConflict';
            this.stashUi();
          }
        })
      } else if (this.screen === 'syncConflict') {
        SyncConflictPage({
          onBack: () => {
            this.screen = 'sync';
            this.stashUi();
          }
        })
      } else if (this.screen === 'thirdParty') {
        ThirdPartyPage({
          onBack: () => {
            this.screen = 'settings';
            this.stashUi();
          },
          onOpenNtfy: () => {
            this.screen = 'ntfyMode';
            this.stashUi();
          }
        })
      } else if (this.screen === 'ntfyMode') {
        NtfyPage({
          onBack: () => {
            this.screen = 'thirdParty';
            this.stashUi();
          }
        })
      } else if (this.screen === 'reconcile') {
        ReconcilePage({
          onBack: () => {
            this.leaveReconcile();
          }
        })
      } else if (this.screen === 'health') {
        HealthPage({
          onBack: () => {
            this.leaveHealth();
          },
          onOpenSettings: () => {
            // Android 的 CALENDAR / SETTINGS 动作是新建 SettingsActivity（8 组从全收起、滚动回顶开始）
            uiState.settingsExpanded = [false, false, false, false, false, false, false, false];
            uiState.settingsScrollOffset = 0;
            this.screen = 'settings';
            this.stashUi();
          }
        })
      } else if (this.screen === 'about') {
        AboutPage({
          onBack: () => {
            this.screen = 'settings';
            this.stashUi();
          },
          onOpenFeedback: () => {
            this.feedbackReturnScreen = 'about';
            this.screen = 'feedback';
            this.stashUi();
          }
        })
      } else if (this.screen === 'privacy') {
        PrivacyPage({
          gate: this.privacyGateMode,
          onBack: () => {
            this.leavePrivacy();
          },
          onAccept: () => {
            this.acceptPrivacyFromFullText();
          }
        })
      } else if (this.screen === 'onboarding') {
        OnboardingPage({
          onBack: () => {
            this.leaveOnboarding(false);
          },
          onFinish: () => {
            this.leaveOnboarding(true);
          }
        })
      } else if (this.screen === 'allEvents') {
        AllEventsPage({
          onBack: () => {
            this.screen = 'home';
            this.stashUi();
            // 首页现在显示全部可访问日历事件；在「全部日程」里纳入/删过之后回来要重读（读失败保留旧列表）
            this.refreshTodosFromCalendar();
          },
          onEdit: (item: TodoItem) => {
            this.editReturnScreen = 'allEvents';
            this.openEditExisting(item);
          },
          onAdopted: () => {
            // 纳入成功只写了账本：后台按合并口径重读首页，回首页立刻能认到这条
            this.refreshTodosFromCalendar();
          }
        })
      } else if (this.isWide()) {
        // 横屏/宽窗（vp ≥ 720）：左列 = 原版首页（顶栏/快速记/状态灯/分组列表），右列 = 原版编辑页表单常驻，
        // 同样控件/文案/颜色/尺寸，只做左右分列的响应式排布；竖屏仍是 Android 原版单屏顺序。
        Column() {
          Row() {
            Column() {
              this.homePane()
            }
            .width('46%')
            .height('100%')

            // 明显一点的左右分界线（宽屏双栏）
            Row()
              .width(1)
              .height('100%')
              .backgroundColor(T.wideDivider)
              .margin({ left: 8, right: 8 })

            Column() {
              this.editBody()
            }
            .layoutWeight(1)
            .height('100%')
          }
          .width('100%')
          .height('100%')
          .constraintSize({ maxWidth: 1180 })
          .alignItems(VerticalAlign.Top)
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(T.windowBg)
      } else if (this.screen === 'edit') {
        Column() {
          this.editBody()
        }
        .width('100%')
        .height('100%')
        .backgroundColor(T.windowBg)
      } else {
        this.homePane()
      }

      if (this.drawerOpen) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#66000000')
          .onClick(() => {
            this.drawerOpen = false;
            uiState.drawerOpen = false;
          })
        this.drawerPanel()
      }

      if (this.gateReady && !this.privacyAccepted && !(this.screen === 'privacy' && this.privacyGateMode)) {
        // 「查看全文」进政策页时先让弹窗让位；从政策页返回若还没同意，下面这个条件会再次把弹窗挡回来。
        this.privacyGateOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(T.windowBg)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      const w = parseFloat(newValue.width.toString());
      const h = parseFloat(newValue.height.toString());
      let changed = false;
      if (!isNaN(w) && Math.abs(w - this.widthVp) > 1) {
        this.widthVp = w;
        uiState.widthVp = w;
        changed = true;
      }
      if (!isNaN(h) && Math.abs(h - this.heightVp) > 1) {
        this.heightVp = h;
        uiState.heightVp = h;
      }
      if (changed) {
        this.stashUi();
        this.restoreScrollSoon();
      }
    })
  }

  build() {
    Stack() {
      if (this.themeEpoch % 2 === 0) {
        this.appShell()
      } else {
        this.appShell()
      }
    }
    .width('100%')
    .height('100%')
    // 根容器自己也要有底色，否则扩出去的只是透明层；只铺背景，不改内容安全区。
    .backgroundColor(T.windowBg)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
