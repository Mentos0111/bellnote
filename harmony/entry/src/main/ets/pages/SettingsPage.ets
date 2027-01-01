import {
  normalizeThemeMode, nightModeLabel, setThemeMode, normalizeThemePalette, themePaletteLabel, setThemePalette,
  PALETTES, T
} from '../theme/Theme';
import { uiState } from '../model/UiState';
import { preferences } from '@kit.ArkData';
import { common, Want } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { http } from '@kit.NetworkKit';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { loadLedger } from '../data/TodoLedger';
import { buildIcs, buildLedgerJson, stampForFile } from '../data/BackupCodec';
import { LedgerEntry } from '../model/ReconcileModel';
import { utf8Bytes } from '../sync/SyncModels';
import { syncSummaryText } from '../sync/SyncEngine';
import { ntfySettingsSummary } from '../ntfy/NtfyReceive';
import {
  readAiAllowed, readAiTextEnabled, readAiImageEnabled, readCloudModelEnabled, readApiKey,
  readCloudModel, readLocalModelEnabled, readLocalModelId, localModelById, isLocalModelReady
} from '../model/AiSettings';
import {
  verboseIsEnabled, verboseRemainingMs, verboseEnable, verboseDisable, verboseOnHint
} from '../util/VerboseLog';
import { readCrashLog, clearCrashLog } from '../util/CrashLog';
import { createLocalTodoCalendar, ensureCalendarAccess, hasCalendarAccess, listAccessibleCalendars,
  setTargetCalendar } from '../data/CalendarStore';
import {
  normalizeReconcileInterval, reconcileIntervalLabel, reconcileIntervalOptions, RECONCILE_ENABLED_KEY,
  RECONCILE_INTERVAL_KEY, RECONCILE_NOTIFY_KEY
} from '../model/ReconcileSettings';
import { syncReconcileWork } from '../reconcile/ReconcileWorkSchedule';

// Android 3.22.0 values/colors.xml + themes.xml（默认 Ink 浅色主题）

const SYNC_OFF_SUMMARY = '未开启（默认关闭）。只同步 Bellnote 自己的待办账本；开启时可选「仅 Bellnote」或「系统日历全部待办」（可写日历、今天起未结束；含参会人的只读副本不回写）。不同步日历账号、设置、AI Key、ntfy 收件设置和日志。';
const VERSION_HINT = '当前版本 3.22.5。每次打开 App 会自动查一次；这里可以手动再查。';
const VERBOSE_HINT_OFF = '默认关闭。打开后会记录消息标题、正文和请求 URL，只存本机应用私有目录，24 小时后自动清除；关掉开关立即删除。';
const VERSION_JSON_URL = 'https://gitee.com/Mentos0111/bellnote/releases/download/latest/version.json';
const CURRENT_VERSION_NAME = '3.22.5';
const CURRENT_VERSION_CODE = 32205;
const UPDATE_CHECK_FAILED = '没查到更新信息：可能是网络没通，或服务器暂时没响应。过会儿再试。';

class UpdateInfo {
  versionName: string = '';
  versionCode: number = 0;
  notes: string = '';
  downloadUrl: string = '';
}

/** UpdateChecker.prettify：去掉 Markdown 标记、列表符号换成「·」。 */
function prettifyNotes(markdown: string): string {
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
 * Android 3.22.0「设置」页（activity_settings.xml + SettingsActivity.kt）。
 * 8 个分组每次打开都从全收起开始（Kotlin setupSections 的运行时初值，覆盖 XML 里 groupEngine 可见、arrowInput rotation=90 的静态初值）。
 * 本轮只接：标题展开/收起、箭头旋转、展开后滚动定位、页面滚动、返回、4 个原版帮助弹窗。
 * 其它控件保留原版外观/顺序/文案，点击统一提示「该功能暂未适配」，不写入任何设置。
 */
@Component
export struct SettingsPage {
  @State expanded: boolean[] = [false, false, false, false, false, false, false, false];
  @State viewportHeight: number = 0;
  @State showDayProgress: boolean = true;
  @State remindText: string = '1440,60';
  @State endedStyle: string = 'wash';
  @State themeMode: string = 'system';
  @State themePalette: string = 'ink';
  @State syncSummary: string = SYNC_OFF_SUMMARY;
  @State ntfySummary: string = '';
  @State calendarTargetText: string = '（先授权日历权限）';
  @State calendarHintText: string = '读不到日历列表：先点下面的「日历读写权限」';
  // 识别方式（Android Prefs 同名键，默认值照 Prefs.kt）
  @State aiAllowed: boolean = true;
  @State aiText: boolean = false;
  @State aiImage: boolean = true;
  @State cloudOn: boolean = true;
  @State hasCloudKey: boolean = false;
  @State cloudModelName: string = 'deepseek-flash';
  @State localOn: boolean = false;
  @State localReady: boolean = false;
  @State localShort: string = 'Gemma 1B';
  // 日历对账（Android Prefs 同名键，默认值照 Prefs.kt：开 / 30 分钟 / 通知开）
  @State reconcileEnabled: boolean = true;
  @State reconcileNotify: boolean = true;
  @State reconcileInterval: number = 30;
  @State intervalOptions: number[] = [15, 30, 45, 60, 90, 120, 180, 1440];
  onBack: () => void = () => {
  };
  onOpenAbout: () => void = () => {
  };
  onOpenPrivacy: () => void = () => {
  };
  onOpenHealth: () => void = () => {
  };
  onOpenReconcile: () => void = () => {
  };
  onOpenOnboarding: () => void = () => {
  };
  onOpenSync: () => void = () => {
  };
  onOpenThirdParty: () => void = () => {
  };
  onOpenCloudModel: () => void = () => {
  };
  onOpenLocalModel: () => void = () => {
  };
  /** mode: 'generate' | 'import'（设置→备份→生成/导入配置码，打开 ConfigCodePage）。 */
  onOpenConfigCode: (mode: string) => void = () => {
  };
  /** 「诊断与反馈」页（FeedbackPage）。 */
  onOpenFeedback: () => void = () => {
  };
  private scroller: Scroller = new Scroller();
  private savingSettings: boolean = false;
  private checkingUpdate: boolean = false;
  private exporting: boolean = false;
  private verboseBusy: boolean = false;
  @State verboseOn: boolean = false;
  @State verboseHint: string = VERBOSE_HINT_OFF;
  private headTops: number[] = [0, 0, 0, 0, 0, 0, 0, 0];
  private headHeights: number[] = [54, 54, 54, 54, 54, 54, 54, 54];
  private groupHeights: number[] = [0, 0, 0, 0, 0, 0, 0, 0];

  aboutToAppear(): void {
    // 旋转/组件重建时恢复当前展开态与滚动位置；不写盘，下次从抽屉进入仍是全收起（与原版 onCreate 一致）。
    if (uiState.settingsExpanded.length === 8) {
      this.expanded = uiState.settingsExpanded.slice();
    } else {
      this.expanded = [false, false, false, false, false, false, false, false];
    }
    setTimeout(() => {
      try {
        this.scroller.scrollTo({ xOffset: 0, yOffset: uiState.settingsScrollOffset, animation: false });
      } catch (e) {
        // ignore
      }
    }, 100);
    this.loadSettings();
  }

  private async loadSettings(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      this.showDayProgress = await p.get('day_progress_visible', true) as boolean;
      const raw = await p.get('remind_list', '1440,60') as string;
      this.remindText = raw.length > 0 ? raw : '1440,60';
      this.endedStyle = await p.get('ended_style', 'wash') as string;
      this.themeMode = normalizeThemeMode(await p.get('theme_mode', 'system') as string);
      this.themePalette = normalizeThemePalette(await p.get('theme_palette', 'ink') as string);
      this.reconcileEnabled = (await p.get(RECONCILE_ENABLED_KEY, true)) === true;
      this.reconcileNotify = (await p.get(RECONCILE_NOTIFY_KEY, true)) === true;
      const reconcileRaw = await p.get(RECONCILE_INTERVAL_KEY, 30);
      const reconcileNum = typeof reconcileRaw === 'number' ? reconcileRaw as number : 30;
      this.reconcileInterval = normalizeReconcileInterval(reconcileNum);
      this.intervalOptions = reconcileIntervalOptions(this.reconcileInterval);
      this.syncSummary = await syncSummaryText(ctx);
      this.ntfySummary = await ntfySettingsSummary(ctx);
      this.aiAllowed = await readAiAllowed(p);
      this.aiText = await readAiTextEnabled(p);
      this.aiImage = await readAiImageEnabled(p);
      this.cloudOn = await readCloudModelEnabled(p);
      this.hasCloudKey = (await readApiKey(p)).trim().length > 0;
      this.cloudModelName = await readCloudModel(p);
      this.localOn = await readLocalModelEnabled(p);
      const localId = await readLocalModelId(p);
      this.localShort = localModelById(localId).shortName;
      this.localReady = isLocalModelReady(ctx, localModelById(localId));
      await this.refreshVerbose(ctx);
      await this.refreshCalendarTarget();
    } catch (e) {
      // 读偏好失败保持默认值；不崩
    }
  }

  private async toggleAiAllowed(): Promise<void> {
    const next = !this.aiAllowed;
    this.aiAllowed = next;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      await p.put('ai_allow', next);
      await p.flush();
    } catch (e) {
      this.aiAllowed = !next;
      this.toast('保存失败，请再试一次');
    }
  }

  private async toggleAiText(): Promise<void> {
    if (!this.aiAllowed) {
      return;
    }
    const next = !this.aiText;
    this.aiText = next;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      await p.put('ai_text', next);
      await p.flush();
    } catch (e) {
      this.aiText = !next;
      this.toast('保存失败，请再试一次');
    }
  }

  private async toggleAiImage(): Promise<void> {
    if (!this.aiAllowed) {
      return;
    }
    const next = !this.aiImage;
    this.aiImage = next;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      await p.put('ai_image', next);
      await p.flush();
    } catch (e) {
      this.aiImage = !next;
      this.toast('保存失败，请再试一次');
    }
  }

  private cloudStateText(): string {
    if (!this.cloudOn) {
      return '未启用';
    }
    if (!this.hasCloudKey) {
      return '已开 · 缺 Key';
    }
    return '已启用 · ' + this.cloudModelName;
  }

  private localStateText(): string {
    if (!this.localOn) {
      return '未启用';
    }
    if (!this.localReady) {
      return '已开 · 未下载';
    }
    return '已启用 · ' + this.localShort;
  }

  /** SettingsActivity.setupEngineCards：AI 总开关关着时先拦住，不让进两张卡。 */
  private openEngineCard(kind: string): void {
    if (!this.aiAllowed) {
      this.toast('先打开上面的「允许用 AI 识别」');
      return;
    }
    if (kind === 'cloud') {
      this.onOpenCloudModel();
    } else {
      this.onOpenLocalModel();
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  /**
   * 按 SettingsActivity.saveSettings 的解析规则：把输入按 , ， 空格 、 分开，取 >0 的整数、去重、最多 3 条；
   * 一条都没有就退回默认 1440,60。写 Android 的同名键 remind_list / day_progress_visible。
   */
  private async saveSettings(): Promise<void> {
    if (this.savingSettings) {
      return;
    }
    this.savingSettings = true;
    try {
      const parts = this.remindText.split(/[,，、\s]+/);
      const minutes: number[] = [];
      for (let i = 0; i < parts.length && minutes.length < 3; i++) {
        const n = parseInt(parts[i].trim(), 10);
        if (!isNaN(n) && n > 0 && minutes.indexOf(n) < 0) {
          minutes.push(n);
        }
      }
      const effective: number[] = minutes.length > 0 ? minutes : [1440, 60];
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      const interval = normalizeReconcileInterval(this.reconcileInterval);
      await p.put('remind_list', effective.join(','));
      await p.put('day_progress_visible', this.showDayProgress);
      await p.put(RECONCILE_ENABLED_KEY, this.reconcileEnabled);
      await p.put(RECONCILE_NOTIFY_KEY, this.reconcileNotify);
      await p.put(RECONCILE_INTERVAL_KEY, interval);
      await p.flush();
      this.remindText = effective.join(',');
      this.reconcileInterval = interval;
      this.intervalOptions = reconcileIntervalOptions(interval);
      // 写三个键后按当前设置重排后台定时任务：关掉→注销；改间隔→周期变了会 stop 后按新周期重排
      let scheduled = false;
      try {
        scheduled = await syncReconcileWork(ctx);
      } catch (eSched) {
        scheduled = false;
      }
      const reconcileText = this.reconcileEnabled
        ? reconcileIntervalLabel(interval) + '对账一次'
        : '定时对账已关';
      if (!scheduled) {
        // 设置已保存，但后台任务没对齐（读设置失败时不谎称「系统拒绝」，也不假装已排上/已注销）
        this.toast('设置已保存，但定时对账的后台任务没对齐（没排上或没注销掉），请稍后再点保存重试');
      } else {
        this.toast('设置已保存（提醒：' + effective.join(' / ') + ' 分钟前；' + reconcileText + '）');
      }
      this.onBack();
    } catch (e) {
      this.toast('保存失败，请再试一次');
    } finally {
      this.savingSettings = false;
    }
  }

  private async applyEndedStyle(style: string): Promise<void> {
    if (style === this.endedStyle) {
      return;
    }
    this.endedStyle = style;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      await p.put('ended_style', style);
      await p.flush();
    } catch (e) {
      this.toast('保存失败，请再试一次');
    }
  }

  /** 原版「进度条」Spinner 是选完立即生效（不复等保存）：整卡铺色 / 条状进度条。 */
  private chooseEndedStyle(): void {
    const sheets: SheetInfo[] = [
      {
        title: '整卡铺色',
        action: () => {
          this.applyEndedStyle('wash');
        }
      },
      {
        title: '条状进度条',
        action: () => {
          this.applyEndedStyle('bar');
        }
      }
    ];
    ActionSheet.show({
      title: '进度条',
      message: '',
      sheets: sheets,
      cancel: () => {
      }
    });
  }

  /** 对账间隔选项：预设 + 当前值（加载时已补入，见 loadSettings），选中只改本地状态，点保存才写盘重排。 */
  private chooseReconcileInterval(): void {
    const sheets: SheetInfo[] = [];
    for (let i = 0; i < this.intervalOptions.length; i++) {
      const minutes = this.intervalOptions[i];
      sheets.push({
        title: reconcileIntervalLabel(minutes),
        action: () => {
          this.reconcileInterval = minutes;
        }
      });
    }
    ActionSheet.show({
      title: '对账间隔',
      message: '',
      sheets: sheets,
      cancel: () => {
      }
    });
  }

  /** 明暗：跟随系统 / 浅色 / 深色（Android ThemeManager.nightModes 原文案与顺序）。选中立即生效。 */
  private chooseThemeMode(): void {
    const sheets: SheetInfo[] = [
      {
        title: '跟随系统',
        action: () => {
          this.applyThemeMode('system');
        }
      },
      {
        title: '浅色',
        action: () => {
          this.applyThemeMode('light');
        }
      },
      {
        title: '深色',
        action: () => {
          this.applyThemeMode('dark');
        }
      }
    ];
    ActionSheet.show({
      title: '明暗',
      message: '',
      sheets: sheets,
      cancel: () => {
      }
    });
  }

  /**
   * 对齐 Android setupThemeModeSpinner.onItemSelected：
   * 同一个不写；否则先写同名键 theme_mode → applyNightMode（立即生效）→ toast「外观：<label>」。
   * 选完 Index 会把当前页面整套重建（≈ Android AppCompat recreate），展开态/滚动从 uiState 恢复。
   */
  private async applyThemeMode(mode: string): Promise<void> {
    if (mode === this.themeMode) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      await p.put('theme_mode', mode);
      await p.flush();
      this.themeMode = mode;
      this.toast('外观：' + nightModeLabel(mode));
      setThemeMode(ctx, mode);
    } catch (e) {
      this.toast('保存失败，请再试一次');
    }
  }

  /** 配色主题：六套 ThemeManager.palettes 原文案与顺序（墨黑（默认）/靛蓝/青绿/暖沙/胭脂/樱粉），选中立即生效。 */
  private chooseThemePalette(): void {
    const sheets: SheetInfo[] = [];
    for (let i = 0; i < PALETTES.length; i++) {
      const id = PALETTES[i].id;
      sheets.push({
        title: PALETTES[i].label,
        action: () => {
          this.applyThemePalette(id);
        }
      });
    }
    ActionSheet.show({
      title: '配色主题',
      message: '',
      sheets: sheets,
      cancel: () => {
      }
    });
  }

  /**
   * 对齐 Android setupThemeSpinner.onItemSelected：
   * 同一个不写；否则写同名键 theme_palette → toast「已换成「<label>」」→ 立即换色并整套重建
   * （Android 那里还会 scheduleLauncherIcon 换桌面图标；Harmony 没有 activity-alias 那套，未做）。
   */
  private async applyThemePalette(id: string): Promise<void> {
    if (id === this.themePalette) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      await p.put('theme_palette', id);
      await p.flush();
      this.themePalette = id;
      this.toast('已换成「' + themePaletteLabel(id) + '」');
      setThemePalette(ctx, id);
    } catch (e) {
      this.toast('保存失败，请再试一次');
    }
  }

  private openDownload(url: string): void {
    const target = url.length > 0 ? url
      : 'https://gitee.com/Mentos0111/bellnote/releases/download/latest/bellnote-latest.apk';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      ctx.openLink(target);
    } catch (e) {
      this.toast(target);
    }
  }

  /**
   * 设置页「检查更新」（对齐 UpdateCenter.manualCheck / UpdateChecker）：
   * 只读 Gitee 固定地址 version.json 的公开 GET（UA=Bellnote/<版本>，不带设备信息、不带 Key，8 秒超时）；
   * 先 toast「正在检查更新…」；失败/已是最新都给一句 toast；有新版弹标题/副标题/说明，去下载/以后再说。
   */
  private async checkUpdate(): Promise<void> {
    if (this.checkingUpdate) {
      return;
    }
    this.checkingUpdate = true;
    this.toast('正在检查更新…');
    let req: http.HttpRequest | null = null;
    try {
      req = http.createHttp();
      const resp = await req.request(VERSION_JSON_URL, {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 8000,
        header: { 'User-Agent': 'Bellnote/' + CURRENT_VERSION_NAME }
      });
      if (resp.responseCode !== 200 || typeof resp.result !== 'string') {
        this.toast(UPDATE_CHECK_FAILED);
        return;
      }
      const info = JSON.parse(resp.result as string) as UpdateInfo;
      if (info.versionCode === undefined || info.versionCode <= CURRENT_VERSION_CODE) {
        this.toast('已是最新版（' + CURRENT_VERSION_NAME + '）');
        return;
      }
      const notes = info.notes !== undefined && info.notes.trim().length > 0
        ? prettifyNotes(info.notes) : '这一版主要是修问题和优化细节。';
      AlertDialog.show({
        title: '发现新版本',
        message: CURRENT_VERSION_NAME + '  →  ' + info.versionName + '（可以用新版了）\n\n' + notes,
        primaryButton: {
          value: '去下载',
          action: () => {
            this.openDownload(info.downloadUrl === undefined ? '' : info.downloadUrl);
          }
        },
        secondaryButton: {
          value: '以后再说',
          action: () => {
          }
        }
      });
    } catch (e) {
      this.toast(UPDATE_CHECK_FAILED);
    } finally {
      if (req !== null) {
        try {
          await req.destroy();
        } catch (e2) {
          // ignore
        }
      }
      this.checkingUpdate = false;
    }
  }

  /** 目标日历：读权限后才列本应用可访问的日历；显示当前选中的那本，其余在点开后的选单里选。 */
  private async refreshCalendarTarget(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const has = await hasCalendarAccess(ctx);
      if (!has) {
        this.calendarTargetText = '（先授权日历权限）';
        this.calendarHintText = '读不到日历列表：先点下面的「日历读写权限」';
        return;
      }
      const r = await listAccessibleCalendars(ctx);
      if (!r.ok) {
        this.calendarTargetText = '（读日历列表失败）';
        this.calendarHintText = '读不到日历列表：稍后再试，或点「日历读写权限」重查';
        return;
      }
      if (r.labels.length === 0) {
        this.calendarTargetText = '（没有可写日历）';
        this.calendarHintText = '读不到可写日历（不少系统不自带可写的日历账号）：点下面「创建本地日历」';
      } else if (!r.targetOk) {
        this.calendarTargetText = '（目标日历要重选）';
        this.calendarHintText = '原来的目标日历找不到了或设置读不出来：新待办暂时不会写入，点这里重新选一本';
      } else {
        const idx = r.ids.indexOf(r.selectedId);
        this.calendarTargetText = idx >= 0 ? r.labels[idx] : r.labels[0];
        this.calendarHintText = '共 ' + r.labels.length.toString() + ' 个本应用可访问日历，新待办写到选中的这个';
      }
    } catch (e) {
      this.calendarTargetText = '（读日历列表失败）';
      this.calendarHintText = '读不到日历列表：稍后再试，或点「日历读写权限」重查';
    }
  }

  /** 点「目标日历」行：列出本应用全部可访问日历，选中即写入 calendar_id（与安卓目标日历 Spinner 同一偏好键）。 */
  private async chooseCalendarTarget(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const r = await listAccessibleCalendars(ctx);
      if (!r.ok) {
        this.toast('读取日历列表失败，稍后再试');
        return;
      }
      if (r.labels.length === 0) {
        this.toast('没有可写日历，先点「创建本地日历」');
        return;
      }
      const sheets: SheetInfo[] = [];
      for (let i = 0; i < r.labels.length; i++) {
        const id = r.ids[i];
        const label = r.labels[i];
        sheets.push({
          title: label,
          action: () => {
            this.selectCalendarTarget(id, label);
          }
        });
      }
      ActionSheet.show({
        title: '目标日历',
        message: '',
        sheets: sheets,
        cancel: () => {
        }
      });
    } catch (e) {
      this.toast('读取日历列表失败，稍后再试');
    }
  }

  private async selectCalendarTarget(id: number, label: string): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const ok = await setTargetCalendar(ctx, id);
      if (ok) {
        this.toast('已选择「' + label + '」');
      } else {
        this.toast('保存失败，请再试一次');
      }
      await this.refreshCalendarTarget();
    } catch (e) {
      this.toast('保存失败，请再试一次');
    }
  }

  /** 「日历读写权限」：有权限按原版提示；没有就真调系统权限弹框，回来刷新目标日历行。 */
  private async requestCalendarPermission(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      if (await hasCalendarAccess(ctx)) {
        this.toast('日历权限已经有了');
        await this.refreshCalendarTarget();
        return;
      }
      const ok = await ensureCalendarAccess(ctx);
      this.toast(ok ? '日历读写权限已开启' : '没有拿到日历读写权限');
      await this.refreshCalendarTarget();
    } catch (e) {
      this.toast('申请日历权限失败');
    }
  }

  /** 「创建本地日历」：没权限先申请（原版：先给日历权限，再点一次）；有权限就查重后 createCalendar 建「待办」本地日历。 */
  private async createLocalCalendarAction(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      if (!(await hasCalendarAccess(ctx))) {
        this.toast('先给日历权限，再点一次');
        await ensureCalendarAccess(ctx);
        await this.refreshCalendarTarget();
        return;
      }
      const r = await createLocalTodoCalendar(ctx);
      this.toast(r.message);
      await this.refreshCalendarTarget();
    } catch (e) {
      this.toast('创建失败（系统拒绝了）：可装个支持本地日历的日历 App 再试');
    }
  }

  /** 「允许通知」：未授权 → notificationManager.requestEnableNotification(ctx)；已开 → 原版横幅提示。 */
  private async allowNotificationAction(): Promise<void> {
    try {
      const enabled = await notificationManager.isNotificationEnabled();
      if (enabled) {
        this.toast('把「横幅通知」打开（或重要程度调到高），截图提醒才会弹窗');
        return;
      }
      const ctx = getContext(this) as common.UIAbilityContext;
      await notificationManager.requestEnableNotification(ctx);
      let after = false;
      try {
        after = await notificationManager.isNotificationEnabled();
      } catch (e2) {
        after = false;
      }
      this.toast(after ? '通知已允许' : '还没拿到通知权限：可到 设置 → 通知 → Bellnote 里手动打开');
    } catch (e) {
      this.toast('没能弹出授权：可到 设置 → 通知 → Bellnote 里手动打开');
    }
  }

  /** 「应用详情」：拉起系统设置的应用详情页（Harmony 设置 Want：application_info_entry + pushParams 本应用包名）。 */
  private async openAppDetailsAction(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const bundle = ctx.abilityInfo.bundleName;
      const want: Want = {
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'application_info_entry',
        parameters: {
          pushParams: bundle,
          settingsParamBundleName: bundle
        }
      };
      await ctx.startAbility(want);
    } catch (e) {
      this.toast('打不开系统应用详情页，请手动到 设置 → 应用 → Bellnote');
    }
  }

  private notAvailable(): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: '该功能暂未适配', duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  /** 对齐 SettingsActivity.renderVerbose：开/关 + 提示文案（开着显示剩余分钟）。 */
  private async refreshVerbose(ctx: common.UIAbilityContext): Promise<void> {
    try {
      const on = await verboseIsEnabled(ctx);
      this.verboseOn = on;
      if (on) {
        const remain = await verboseRemainingMs(ctx);
        this.verboseHint = verboseOnHint(remain);
      } else {
        this.verboseHint = VERBOSE_HINT_OFF;
      }
    } catch (e) {
      this.verboseOn = false;
      this.verboseHint = VERBOSE_HINT_OFF;
    }
  }

  /**
   * 对齐 SettingsActivity 的 cbVerboseLog 监听：
   * 关着时点按不直接打开，先弹原版二次确认（「打开详细日志？」→ 打开/取消）；
   * 开着时点按立即关掉并删除 verbose.log，然后刷新提示。
   */
  private toggleVerbose(): void {
    if (this.verboseBusy) {
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    if (!this.verboseOn) {
      AlertDialog.show({
        title: '打开详细日志？',
        message: '会记录最近 24 小时的消息标题、正文和请求 URL，只写在本机应用私有目录，24 小时后自动清除。\n\n' +
          '打包诊断时默认仍然不含它，需要你另外勾选。',
        primaryButton: {
          value: '打开',
          action: () => {
            this.enableVerbose(ctx);
          }
        },
        secondaryButton: {
          value: '取消',
          action: () => {
          }
        }
      });
    } else {
      this.disableVerbose(ctx);
    }
  }

  private async enableVerbose(ctx: common.UIAbilityContext): Promise<void> {
    if (this.verboseBusy) {
      return;
    }
    this.verboseBusy = true;
    try {
      await verboseEnable(ctx);
      await this.refreshVerbose(ctx);
    } catch (e) {
      // 写偏好失败保持原状
    } finally {
      this.verboseBusy = false;
    }
  }

  private async disableVerbose(ctx: common.UIAbilityContext): Promise<void> {
    if (this.verboseBusy) {
      return;
    }
    this.verboseBusy = true;
    try {
      await verboseDisable(ctx);
      await this.refreshVerbose(ctx);
    } catch (e) {
      // 关失败保持原状
    } finally {
      this.verboseBusy = false;
    }
  }

  /** 对齐 SettingsActivity.showCrashLog：没有记录 toast 原文；有记录弹「最近的崩溃」+ 清空。 */
  private async showCrashLog(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const text = await readCrashLog(ctx);
    if (text === null || text.trim().length === 0) {
      this.toast('没有崩溃记录：后台被系统杀不会留痕，那种情况看首页的补查/对账状态');
      return;
    }
    AlertDialog.show({
      title: '最近的崩溃',
      message: text.substring(0, 4000),
      primaryButton: {
        value: '知道了',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        action: () => {
          clearCrashLog(ctx);
          this.toast('已清空');
        }
      }
    });
  }

  /**
   * 导出 .ics（对齐 Android SettingsActivity.exportIcs + IcsExport）：
   * 读本地账本 → 空账本 toast「账本是空的，没什么可导出」→ 否则拼 ICS → 系统文件选择器存
   * `bellnote-<yyyyMMdd-HHmm>.ics` → UTF-8 写入 → toast「已导出」。
   * 账本读失败（loadLedger 返回 null）不当空账本：如实 toast 导出失败。
   */
  private async exportIcs(): Promise<void> {
    if (this.exporting) {
      return;
    }
    this.exporting = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const items: LedgerEntry[] | null = await loadLedger(ctx);
      if (items === null) {
        this.toast('导出失败：读取账本失败');
        return;
      }
      if (items.length === 0) {
        // Android 原话
        this.toast('账本是空的，没什么可导出');
        return;
      }
      const now = Date.now();
      const content = buildIcs(items, now);
      await this.saveExportText('bellnote-' + stampForFile(now) + '.ics', content);
    } catch (e) {
      this.toast('导出失败：内部错误');
    } finally {
      this.exporting = false;
    }
  }

  /**
   * 备份账本（对齐 Android SettingsActivity.backupLedger + LedgerBackup）：
   * 与 .ics 不同，空账本也照样弹文件选择器，导出 count=0 的 JSON（原版行为）。
   * 文件名 `bellnote-ledger-<yyyyMMdd-HHmm>.json`。
   */
  private async backupLedger(): Promise<void> {
    if (this.exporting) {
      return;
    }
    this.exporting = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const items: LedgerEntry[] | null = await loadLedger(ctx);
      if (items === null) {
        this.toast('导出失败：读取账本失败');
        return;
      }
      const now = Date.now();
      const content = buildLedgerJson(items, now);
      await this.saveExportText('bellnote-ledger-' + stampForFile(now) + '.json', content);
    } catch (e) {
      this.toast('导出失败：内部错误');
    } finally {
      this.exporting = false;
    }
  }

  /**
   * 系统文件选择器存文本（Android CreateDocument → writeExport）：
   * 取消 → 什么都不提示直接返回；写入成功 toast「已导出」；失败 toast「导出失败：…」。
   */
  private async saveExportText(fileName: string, content: string): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    let uri = '';
    try {
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [fileName];
      const uris = await docPicker.save(options);
      if (uris === undefined || uris.length === 0) {
        return; // 用户取消：原版 uri==null 时直接 return
      }
      uri = uris[0];
    } catch (e) {
      this.toast('导出失败：文件打不开');
      return;
    }
    try {
      const bytes = utf8Bytes(content);
      const file = fs.openSync(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        let offset = 0;
        while (offset < bytes.length) {
          const rest = bytes.buffer.slice(bytes.byteOffset + offset, bytes.byteOffset + bytes.length) as ArrayBuffer;
          const n = fs.writeSync(file.fd, rest);
          if (n <= 0) {
            throw new Error('write failed');
          }
          offset += n;
        }
      } finally {
        fs.closeSync(file);
      }
      this.toast('已导出');
    } catch (e) {
      this.toast('导出失败：写入文件失败');
    }
  }

  private toggleSection(index: number): void {
    const next: boolean[] = this.expanded.slice();
    next[index] = !next[index];
    this.expanded = next;
    uiState.settingsExpanded = next.slice();
    if (next[index]) {
      setTimeout(() => {
        this.bringSectionIntoView(index);
      }, 200);
    }
  }

  /**
   * SettingsActivity.bringSectionIntoView：展开 200ms 后（等高度动画结束），
   * 若这一组的下半截还在屏幕外，就把标题滚到离顶部 8dp 附近。
   */
  private bringSectionIntoView(index: number): void {
    const headTop = this.headTops[index] + 8;
    const headHeight = this.headHeights[index];
    const groupHeight = this.groupHeights[index];
    let current = 0;
    try {
      current = this.scroller.currentOffset().yOffset;
    } catch (e) {
      current = uiState.settingsScrollOffset;
    }
    const visibleBelow = this.viewportHeight - (headTop - current) - headHeight;
    if (groupHeight > visibleBelow) {
      const target = Math.max(0, headTop - 8);
      this.scroller.scrollTo({ xOffset: 0, yOffset: target, animation: true });
    }
  }

  private showHelp(kind: string): void {
    let title = '其他入口';
    let message = '';
    if (kind === 'entry') {
      title = '其他入口';
      message = '除了首页输入框，还有两条更快的路：\n\n' +
        '· 侧边栏：系统侧边栏只能手动添加 App，而且只认「有桌面图标的应用」。点「加入侧边栏」会先显示出「Bellnote 截屏记」' +
        '并打开侧边栏设置，在「全部」里把它拖进去；加好后回来点「隐藏桌面入口」，桌面就不多图标，侧边栏那个入口照常能用。\n' +
        '· 通知栏：下拉通知栏点「记一条」，直接回首页并聚焦输入框。';
    } else if (kind === 'a11y') {
      title = '系统权限';
      message = '· 截屏服务（无障碍）：只用来截当前屏幕，不读输入内容；不开就不能从侧边栏点一下截屏。\n' +
        '· 通知：光有「允许通知」还不够，系统里还得开「横幅通知」（或把重要程度调高），截图提醒、待办回执才会弹窗。\n' +
        '  这个开关 App 自己改不了，点上面的「通知权限」按钮会直接跳到系统通知页。\n' +
        '· 推送不需要任何系统权限：Bellnote 自己定时去 ntfy 服务器拉。';
    } else if (kind === 'reconcile') {
      title = '对账';
      message = '定时把本地的待办清单和系统日历对一遍，' +
        '发现「清单有、日历没有」「日历被删了」「时间被改了」会提醒你。\n\n' +
        '· 通知开关：控制对账发现问题时要不要弹提醒。\n' +
        '· 立即对账：不看间隔，马上跑一次。';
    } else {
      title = '备份';
      message = '· 导出 .ics：把 Bellnote 里记的待办导成日历文件，可以导进别的日历 App。\n' +
        '· 备份账本：导出 JSON（待办 + 它们和系统日历事件的对应关系），换机或重装后拿来核对，不会自动还原。\n' +
        '· 生成 / 导入配置码：把「配色主题 + ntfy 主题」编成一串字发给朋友，她粘贴后一次设好；\n' +
        '  这串码不含 API Key，也不含任何待办。';
    }
    AlertDialog.show({
      title: title,
      message: message,
      confirm: {
        value: '知道了',
        action: () => {
        }
      }
    });
  }

  // ---------------- 原版基础样式（themes.xml / drawable） ----------------

  @Builder
  hint(text: string, marginTop: number, marginBottom: number) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .lineHeight(18)
      .fontColor(T.textSecondary)
      .margin({ top: marginTop, bottom: marginBottom })
  }

  @Builder
  formLabel(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .fontColor(T.textSecondary)
      .letterSpacing(0.24)
      .margin({ top: marginTop })
  }

  @Builder
  sectionSubLabel(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(13)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.textPrimary)
      .margin({ top: marginTop, bottom: 2 })
  }

  @Builder
  helpButton(kind: string) {
    Stack() {
      Image($r('app.media.ic_help_primary'))
        .width(18)
        .height(18)
        .colorFilter(T.primary)
    }
    .width(32)
    .height(32)
    .borderRadius(16)
    .backgroundColor(T.iconBg)
    .border({ width: 1, color: T.cardStroke })
    .onClick(() => {
      this.showHelp(kind);
    })
  }

  @Builder
  subHeadWithHelp(title: string, kind: string) {
    Row() {
      Text(title)
        .layoutWeight(1)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.textPrimary)
        .margin({ bottom: 2 })
      this.helpButton(kind)
    }
    .width('100%')
    .padding({ top: 14 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  groupHead(index: number, title: string, helpKind: string) {
    Row() {
      Row() {
        Text(title)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textSecondary)
      }
      .layoutWeight(1)
      .height(36)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.toggleSection(index);
      })

      if (helpKind.length > 0) {
        this.helpButton(helpKind)
      }

      Row() {
        Image($r('app.media.ic_chevron_right'))
          .width(20)
          .height(20)
          .colorFilter(T.textSecondary)
          .rotate({ angle: this.expanded[index] ? 90 : 0 })
          .animation({ duration: 150, curve: Curve.EaseOut })
      }
      .height(36)
      .padding({ left: 6 })
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.toggleSection(index);
      })
    }
    .width('100%')
    .height(54)
    .padding({ top: 12, bottom: 6 })
    .alignItems(VerticalAlign.Center)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      const h = parseFloat(newValue.height.toString());
      if (!isNaN(h)) {
        this.headHeights[index] = h;
      }
      if (newValue.position !== undefined && newValue.position.y !== undefined) {
        const y = parseFloat(newValue.position.y.toString());
        if (!isNaN(y)) {
          this.headTops[index] = y;
        }
      }
    })
  }

  @Builder
  tonalButton(label: string, marginTop: number) {
    Button(label, { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.primary)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .margin({ top: marginTop })
      .onClick(() => {
        this.notAvailable();
      })
  }

  /** 原版外观的 tonal 按钮，但点按打开已经复刻的页面（about / privacy）。 */
  @Builder
  tonalButtonOpen(label: string, marginTop: number, target: string) {
    Button(label, { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.primary)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .margin({ top: marginTop })
      .onClick(() => {
        if (target === 'about') {
          this.onOpenAbout();
        } else if (target === 'privacy') {
          this.onOpenPrivacy();
        } else if (target === 'checkUpdate') {
          this.checkUpdate();
        } else if (target === 'health') {
          this.onOpenHealth();
        } else if (target === 'reconcile') {
          this.onOpenReconcile();
        } else if (target === 'onboarding') {
          this.onOpenOnboarding();
        } else if (target === 'sync') {
          this.onOpenSync();
        } else if (target === 'thirdParty') {
          this.onOpenThirdParty();
        } else if (target === 'feedback') {
          this.onOpenFeedback();
        } else if (target === 'crashLog') {
          this.showCrashLog();
        } else if (target === 'notify') {
          this.allowNotificationAction();
        } else if (target === 'calendarPerm') {
          this.requestCalendarPermission();
        } else if (target === 'createCalendar') {
          this.createLocalCalendarAction();
        } else if (target === 'appDetails') {
          this.openAppDetailsAction();
        }
      })
  }

  @Builder
  checkboxRow(label: string, checked: boolean, dim: boolean, marginTop: number) {
    Row() {
      Stack() {
        if (checked) {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(T.accent)
          Image($r('app.media.ic_check_white'))
            .width(16)
            .height(16)
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .border({ width: 2, color: T.textSecondary })
        }
      }
      .width(20)
      .height(20)

      Text(label)
        .layoutWeight(1)
        .fontSize(15)
        .lineHeight(22)
        .fontColor(T.textPrimary)
        .margin({ left: 12 })
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .opacity(dim ? 0.45 : 1)
    .margin({ top: marginTop })
    .onClick(() => {
      // 静态初值只还原原版默认外观；不允许现场切换，避免假开关。
      this.notAvailable();
    })
  }

  /** 目标日历行：直接读 @State（按值传参的 @Builder 不刷新）；点开选本应用可访问的日历作为新建目标。 */
  @Builder
  calendarTargetRow() {
    Row() {
      Text(this.calendarTargetText)
        .layoutWeight(1)
        .fontSize(16)
        .fontColor(T.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(48)
    .padding({ left: 10, right: 10 })
    .backgroundColor(T.surface)
    .borderRadius(14)
    .border({ width: 1, color: T.cardStroke })
    .margin({ top: 6 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.chooseCalendarTarget();
    })
  }

  @Builder
  spinnerRow(value: string, marginTop: number) {
    Row() {
      Text(value)
        .layoutWeight(1)
        .fontSize(16)
        .fontColor(T.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(48)
    .padding({ left: 10, right: 10 })
    .backgroundColor(T.surface)
    .borderRadius(14)
    .border({ width: 1, color: T.cardStroke })
    .margin({ top: marginTop })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.notAvailable();
    })
  }

  @Builder
  checkboxRowToggle(label: string, checked: boolean, marginTop: number) {
    Row() {
      Stack() {
        if (checked) {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(T.accent)
          Image($r('app.media.ic_check_white'))
            .width(16)
            .height(16)
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .border({ width: 2, color: T.textSecondary })
        }
      }
      .width(20)
      .height(20)

      Text(label)
        .layoutWeight(1)
        .fontSize(15)
        .lineHeight(22)
        .fontColor(T.textPrimary)
        .margin({ left: 12 })
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .margin({ top: marginTop })
    .onClick(() => {
      this.showDayProgress = !this.showDayProgress;
    })
  }

  /** 「记录详细日志（24 小时）」真开关：状态来自 verbose_log_since（24h 过期），点按走二次确认。 */
  @Builder
  verboseRow() {
    Row() {
      Stack() {
        if (this.verboseOn) {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(T.accent)
          Image($r('app.media.ic_check_white'))
            .width(16)
            .height(16)
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .border({ width: 2, color: T.textSecondary })
        }
      }
      .width(20)
      .height(20)

      Text('记录详细日志（24 小时）')
        .layoutWeight(1)
        .fontSize(15)
        .lineHeight(22)
        .fontColor(T.textPrimary)
        .margin({ left: 12 })
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .margin({ top: 12 })
    .onClick(() => {
      this.toggleVerbose();
    })
  }

  /** 详细日志提示：@Builder 按值传参会停在旧值，这里直接读 @State（开关切换后要立刻变「正在记录…」）。 */
  @Builder
  verboseHintRow() {
    Text(this.verboseHint)
      .width('100%')
      .fontSize(12)
      .lineHeight(18)
      .fontColor(T.textSecondary)
  }

  /** 定时对账开关：直接读 @State（按值传参的 @Builder 不刷新）；点按只改本地状态，保存才写盘。 */
  @Builder
  reconcileEnabledRow() {
    Row() {
      Stack() {
        if (this.reconcileEnabled) {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(T.accent)
          Image($r('app.media.ic_check_white'))
            .width(16)
            .height(16)
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .border({ width: 2, color: T.textSecondary })
        }
      }
      .width(20)
      .height(20)

      Text('定时对账（本地清单 vs 手机日历）')
        .layoutWeight(1)
        .fontSize(15)
        .lineHeight(22)
        .fontColor(T.textPrimary)
        .margin({ left: 12 })
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .margin({ top: 4 })
    .onClick(() => {
      this.reconcileEnabled = !this.reconcileEnabled;
    })
  }

  /** 有差异时发通知开关：直接读 @State；点按只改本地状态，保存才写盘。 */
  @Builder
  reconcileNotifyRow() {
    Row() {
      Stack() {
        if (this.reconcileNotify) {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(T.accent)
          Image($r('app.media.ic_check_white'))
            .width(16)
            .height(16)
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .border({ width: 2, color: T.textSecondary })
        }
      }
      .width(20)
      .height(20)

      Text('有差异时发通知')
        .layoutWeight(1)
        .fontSize(15)
        .lineHeight(22)
        .fontColor(T.textPrimary)
        .margin({ left: 12 })
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .margin({ top: 12 })
    .onClick(() => {
      this.reconcileNotify = !this.reconcileNotify;
    })
  }

  /** 对账间隔 Spinner（原版外观）：显示当前选中值的标签；点按弹原版风格选项。 */
  @Builder
  reconcileIntervalSpinner() {
    Row() {
      Text(reconcileIntervalLabel(this.reconcileInterval))
        .layoutWeight(1)
        .fontSize(16)
        .fontColor(T.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(48)
    .padding({ left: 10, right: 10 })
    .backgroundColor(T.surface)
    .borderRadius(14)
    .border({ width: 1, color: T.cardStroke })
    .margin({ top: 0 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.chooseReconcileInterval();
    })
  }

  @Builder
  remindInput() {
    Row() {
      TextInput({ text: this.remindText })
        .width('100%')
        .fontSize(16)
        .fontColor(T.textPrimary)
        .backgroundColor(Color.Transparent)
        .padding(0)
        .onChange((value: string) => {
          this.remindText = value;
        })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor(T.surface)
    .borderRadius(14)
    .border({ width: 1, color: T.cardStroke })
    .margin({ top: 6 })
  }

  @Builder
  endedStyleSpinner() {
    Row() {
      Text(this.endedStyle === 'bar' ? '条状进度条' : '整卡铺色')
        .layoutWeight(1)
        .fontSize(16)
        .fontColor(T.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(48)
    .padding({ left: 10, right: 10 })
    .backgroundColor(T.surface)
    .borderRadius(14)
    .border({ width: 1, color: T.cardStroke })
    .margin({ top: 0 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.chooseEndedStyle();
    })
  }

  /** 明暗 Spinner：在 builder 里直接读 @State themeMode（按值传参的 @Builder 不刷新）。 */
  @Builder
  themeModeSpinner() {
    Row() {
      Text(nightModeLabel(this.themeMode))
        .layoutWeight(1)
        .fontSize(16)
        .fontColor(T.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(48)
    .padding({ left: 10, right: 10 })
    .backgroundColor(T.surface)
    .borderRadius(14)
    .border({ width: 1, color: T.cardStroke })
    .margin({ top: 0 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.chooseThemeMode();
    })
  }

  /** 配色主题 Spinner：在 builder 里直接读 @State themePalette（按值传参的 @Builder 不刷新）。 */
  @Builder
  themePaletteSpinner() {
    Row() {
      Text(themePaletteLabel(this.themePalette))
        .layoutWeight(1)
        .fontSize(16)
        .fontColor(T.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(48)
    .padding({ left: 10, right: 10 })
    .backgroundColor(T.surface)
    .borderRadius(14)
    .border({ width: 1, color: T.cardStroke })
    .margin({ top: 0 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.chooseThemePalette();
    })
  }

  @Builder
  inputBox(value: string, marginTop: number) {
    Row() {
      Text(value)
        .width('100%')
        .fontSize(16)
        .fontColor(T.textPrimary)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor(T.surface)
    .borderRadius(14)
    .border({ width: 1, color: T.cardStroke })
    .margin({ top: marginTop })
    .onClick(() => {
      this.notAvailable();
    })
  }

  /** 「允许用 AI 识别」总开关：直接读 @State（按值传参的 @Builder 不刷新）。 */
  @Builder
  aiMasterRow() {
    Row() {
      Stack() {
        if (this.aiAllowed) {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(T.accent)
          Image($r('app.media.ic_check_white'))
            .width(16)
            .height(16)
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .border({ width: 2, color: T.textSecondary })
        }
      }
      .width(20)
      .height(20)

      Text('允许用 AI 识别')
        .layoutWeight(1)
        .fontSize(15)
        .lineHeight(22)
        .fontColor(T.textPrimary)
        .margin({ left: 12 })
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .margin({ top: 4 })
    .onClick(() => {
      this.toggleAiAllowed();
    })
  }

  /** 「文字识别用 AI」：master 关时灰掉且不可点（对齐 CheckBox.isEnabled/alpha 0.45）。 */
  @Builder
  aiTextRow() {
    Row() {
      Stack() {
        if (this.aiText) {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(T.accent)
          Image($r('app.media.ic_check_white'))
            .width(16)
            .height(16)
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .border({ width: 2, color: T.textSecondary })
        }
      }
      .width(20)
      .height(20)

      Text('文字识别用 AI（编辑页的「让 AI 再认一次」）')
        .layoutWeight(1)
        .fontSize(15)
        .lineHeight(22)
        .fontColor(T.textPrimary)
        .margin({ left: 12 })
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .opacity(this.aiAllowed ? 1 : 0.45)
    .onClick(() => {
      this.toggleAiText();
    })
  }

  /** 「截图识别用 AI」：默认跟着两张卡（cloud || local）。 */
  @Builder
  aiImageRow() {
    Row() {
      Stack() {
        if (this.aiImage) {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .backgroundColor(T.accent)
          Image($r('app.media.ic_check_white'))
            .width(16)
            .height(16)
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(3)
            .border({ width: 2, color: T.textSecondary })
        }
      }
      .width(20)
      .height(20)

      Text('截图识别用 AI（下面两张卡里选云端 / 本地模型）')
        .layoutWeight(1)
        .fontSize(15)
        .lineHeight(22)
        .fontColor(T.textPrimary)
        .margin({ left: 12 })
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .opacity(this.aiAllowed ? 1 : 0.45)
    .onClick(() => {
      this.toggleAiImage();
    })
  }

  /** 云端模型卡：状态照 SettingsActivity.renderEngineCards（未启用 / 已开 · 缺 Key / 已启用 · 模型名）。 */
  @Builder
  engineCardCloud() {
    Column() {
      Row() {
        Text('云端模型')
          .layoutWeight(1)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.cloudOn ? T.onPrimary : T.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Image($r('app.media.ic_check_white'))
          .width(16)
          .height(16)
          .colorFilter(T.onPrimary)
          .visibility(this.cloudOn ? Visibility.Visible : Visibility.Hidden)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.cloudStateText())
        .width('100%')
        .fontSize(12)
        .fontColor(this.cloudOn ? T.onPrimary : T.textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 6 })
    }
    .layoutWeight(1)
    .height(92)
    .padding({ left: 14, right: 12 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.cloudOn ? T.primary : T.card)
    .borderRadius(15)
    .border({ width: this.cloudOn ? 0 : 1, color: T.cardEdge })
    .onClick(() => {
      this.openEngineCard('cloud');
    })
  }

  /** 本地模型卡：未启用 / 已开 · 未下载 / 已启用 · 短名。 */
  @Builder
  engineCardLocal() {
    Column() {
      Row() {
        Text('本地模型')
          .layoutWeight(1)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.localOn ? T.onPrimary : T.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Image($r('app.media.ic_check_white'))
          .width(16)
          .height(16)
          .colorFilter(T.onPrimary)
          .visibility(this.localOn ? Visibility.Visible : Visibility.Hidden)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.localStateText())
        .width('100%')
        .fontSize(12)
        .fontColor(this.localOn ? T.onPrimary : T.textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 6 })
    }
    .layoutWeight(1)
    .height(92)
    .padding({ left: 14, right: 12 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.localOn ? T.primary : T.card)
    .borderRadius(15)
    .border({ width: this.localOn ? 0 : 1, color: T.cardEdge })
    .onClick(() => {
      this.openEngineCard('local');
    })
  }

  // ---------------- 1. 识别方式（headEngine/groupEngine） ----------------

  @Builder
  sectionEngine() {
    Column() {
      this.hint('AI 是可选的增强：关着的时候只用本机规则，不联网、也不上传；开了才会把文字或图片发给模型。', 8, 4)
      this.aiMasterRow()
      this.aiTextRow()
      this.aiImageRow()
      this.hint('看图识字一直开着（本地 OCR，不联网）。两张卡决定要不要再加模型，点卡片进设置。', 2, 8)

      Row({ space: 12 }) {
        this.engineCardCloud()
        this.engineCardLocal()
      }
      .width('100%')

      this.hint('两张都亮时先试云端模型，不行再试本地模型，最后退到看图识字；两张都不亮就只用看图识字。', 8, 0)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.groupHeights[0] = parseFloat(newValue.height.toString());
    })
  }

  // ---------------- 2. 输入渠道（headInput/groupInput） ----------------

  @Builder
  sectionInput() {
    Column() {
      this.checkboxRow('截完图提醒我识别', true, false, 12)
      this.tonalButton('允许读取相册', 10)
      this.subHeadWithHelp('其他入口', 'entry')
      this.formLabel('侧边栏', 6)
      this.tonalButton('显示桌面入口', 4)
      this.tonalButton('加入侧边栏', 10)
      this.formLabel('通知栏', 16)
      this.tonalButton('添加通知栏磁贴', 4)
      this.formLabel('高级', 16)
      this.tonalButtonOpen('第三方通道', 4, 'thirdParty')
      if (this.ntfySummary.length > 0) {
        Text(this.ntfySummary)
          .width('100%')
          .fontSize(12)
          .lineHeight(18)
          .fontColor(T.textSecondary)
          .margin({ top: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.groupHeights[1] = parseFloat(newValue.height.toString());
    })
  }

  // ---------------- 3. 日历与同步（headCalendar/groupCalendar） ----------------

  @Builder
  sectionCalendar() {
    Column() {
      this.sectionSubLabel('目标日历', 4)
      this.calendarTargetRow()
      Text(this.calendarHintText)
        .width('100%')
        .fontSize(12)
        .lineHeight(18)
        .fontColor(T.textSecondary)
      this.tonalButtonOpen('创建本地日历', 10, 'createCalendar')
      this.tonalButtonOpen('日历读写权限', 10, 'calendarPerm')
      this.sectionSubLabel('提醒（分钟，逗号分隔，最多 3 条）', 14)
      this.remindInput()
      this.subHeadWithHelp('日历对账', 'reconcile')
      this.reconcileEnabledRow()
      this.formLabel('对账间隔', 16)
      this.reconcileIntervalSpinner()
      this.hint('系统后台任务最短 20 分钟一次；选 15 分钟时实际按 20 分钟对账。', 6, 0)
      this.reconcileNotifyRow()
      this.tonalButtonOpen('立即对账', 10, 'reconcile')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.groupHeights[2] = parseFloat(newValue.height.toString());
    })
  }

  // ---------------- 4. 备份（headBackup/groupBackup） ----------------

  @Builder
  sectionBackup() {
    Column() {
      this.backupButton('导出 .ics', 6, 1)
      this.backupButton('备份账本', 10, 2)
      this.backupButton('生成配置码', 10, 3)
      this.backupButton('导入配置码', 10, 4)
      this.hint('配置码只带配色主题和 ntfy 主题，方便把手机借给家人朋友用；不含 API Key，也不含待办。', 8, 0)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.groupHeights[3] = parseFloat(newValue.height.toString());
    })
  }

  /** 备份组按钮（原版 BtnTonal 外观）：1=.ics 2=账本 JSON 3=生成配置码 4=导入配置码。 */
  @Builder
  backupButton(label: string, marginTop: number, action: number) {
    Button(label, { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.primary)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .margin({ top: marginTop })
      .onClick(() => {
        if (action === 1) {
          this.exportIcs();
        } else if (action === 2) {
          this.backupLedger();
        } else if (action === 3) {
          this.onOpenConfigCode('generate');
        } else if (action === 4) {
          this.onOpenConfigCode('import');
        }
      })
  }

  // ---------------- 5. 跨设备同步（headSync/groupSync） ----------------

  /** 摘要随 @State 变化：在 builder 内直接读 state（按值传参的 @Builder 不会刷新）。 */
  @Builder
  syncSummaryHint() {
    Text(this.syncSummary)
      .width('100%')
      .fontSize(12)
      .lineHeight(18)
      .fontColor(T.textSecondary)
      .margin({ top: 8 })
  }

  @Builder
  sectionSync() {
    Column() {
      this.syncSummaryHint()
      this.tonalButtonOpen('打开跨设备同步', 10, 'sync')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.groupHeights[4] = parseFloat(newValue.height.toString());
    })
  }

  // ---------------- 6. 外观（headAppearance/groupAppearance） ----------------

  @Builder
  sectionAppearance() {
    Column() {
      this.formLabel('配色主题', 4)
      this.themePaletteSpinner()
      this.formLabel('明暗', 16)
      this.themeModeSpinner()
      this.formLabel('进度条', 16)
      this.endedStyleSpinner()
      this.checkboxRowToggle('显示今天进度条', this.showDayProgress, 12)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.groupHeights[5] = parseFloat(newValue.height.toString());
    })
  }

  // ---------------- 7. 版本信息（headVersion/groupVersion） ----------------

  @Builder
  sectionVersion() {
    Column() {
      this.tonalButtonOpen('检查更新', 10, 'checkUpdate')
      this.hint(VERSION_HINT, 6, 0)
      this.tonalButtonOpen('关于 Bellnote', 10, 'about')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.groupHeights[6] = parseFloat(newValue.height.toString());
    })
  }

  // ---------------- 8. 诊断与帮助（headDiagnostics/groupDiagnostics） ----------------

  @Builder
  sectionDiagnostics() {
    Column() {
      this.tonalButtonOpen('诊断与反馈', 10, 'feedback')
      this.hint('版本、机型、设置和运行信息，自动打成一个包', 6, 0)
      this.verboseRow()
      this.verboseHintRow()
      this.tonalButtonOpen('隐私政策', 10, 'privacy')
      this.tonalButtonOpen('新手引导', 6, 'onboarding')
      this.tonalButtonOpen('运行体检', 6, 'health')
      this.subHeadWithHelp('系统权限', 'a11y')
      this.tonalButton('开启截屏服务', 10)
      this.tonalButtonOpen('允许通知', 10, 'notify')
      this.tonalButton('电池白名单', 10)
      this.tonalButton('自启动', 10)
      this.tonalButtonOpen('崩溃日志', 10, 'crashLog')
      this.tonalButtonOpen('应用详情', 10, 'appDetails')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.groupHeights[7] = parseFloat(newValue.height.toString());
    })
  }

  // ---------------- ActionBar（Theme.NtfyCalendar 深色底 + 白返回箭头 + 标题「设置」） ----------------

  @Builder
  topBar() {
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
        this.onBack();
      })

      Text('设置')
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

  build() {
    Column() {
      this.topBar()
      Scroll(this.scroller) {
        Column() {
          this.groupHead(0, '识别方式', '')
          if (this.expanded[0]) {
            this.sectionEngine()
          }

          this.groupHead(1, '输入渠道', '')
          if (this.expanded[1]) {
            this.sectionInput()
          }

          this.groupHead(2, '日历与同步', '')
          if (this.expanded[2]) {
            this.sectionCalendar()
          }

          this.groupHead(3, '备份', 'backup')
          if (this.expanded[3]) {
            this.sectionBackup()
          }

          this.groupHead(4, '跨设备同步', '')
          if (this.expanded[4]) {
            this.sectionSync()
          }

          this.groupHead(5, '外观', '')
          if (this.expanded[5]) {
            this.sectionAppearance()
          }

          this.groupHead(6, '版本信息', '')
          if (this.expanded[6]) {
            this.sectionVersion()
          }

          this.groupHead(7, '诊断与帮助', '')
          if (this.expanded[7]) {
            this.sectionDiagnostics()
          }

          Button('保存', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.onPrimary)
            .backgroundColor(T.primary)
            .borderRadius(18)
            .margin({ top: 26 })
            .onClick(() => {
              this.saveSettings();
            })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 8, bottom: 28 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      .onAreaChange((oldValue: Area, newValue: Area) => {
        const h = parseFloat(newValue.height.toString());
        if (!isNaN(h)) {
          this.viewportHeight = h;
        }
      })
      .onDidScroll((xOffset: number, yOffset: number, scrollState: ScrollState) => {
        try {
          uiState.settingsScrollOffset = this.scroller.currentOffset().yOffset;
        } catch (e) {
          // ignore
        }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(T.windowBg)
  }
}
