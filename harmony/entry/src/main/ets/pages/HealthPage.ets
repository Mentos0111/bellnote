/**
 * 「运行体检」页 —— Android 3.22.0 HealthActivity + activity_health.xml + item_health.xml 的对照复刻。
 *
 * 只执行鸿蒙官方 API 能真实判定的检查：日历权限、目标日历、通知权限。
 * 平台/本项目尚未具备能力、无法真实判定的检查项（截屏服务、云端模型、本地模型、自动补查、后台、自启动）
 * 一律不显示，绝不伪造「正常」。读取失败一律显示「无法判定」，不当成正常。
 */
import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { calendarManager } from '@kit.CalendarKit';
import { notificationManager } from '@kit.NotificationKit';
import { preferences } from '@kit.ArkData';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteHealth';
const PREFS_NAME = 'bellnote_harmony';
const KEY_HEALTH_CACHE = 'health_cache';
const KEY_HEALTH_AT = 'health_cached_at';

// Android 3.22.0 values/colors.xml（Ink 浅色主题）+ drawable/dot_ok|dot_warn|dot_bad + bg_card
const WINDOW_BG = '#F7F7F6';
const SURFACE = '#FFFFFF';
const CARD_STROKE = '#E6EDEB';
const PRIMARY = '#1F2321';
const PRIMARY_DARK = '#0E1110';
const TEXT_PRIMARY = '#15181A';
const TEXT_SECONDARY = '#6D7375';
const ON_PRIMARY = '#FFFFFF';
const OK_COLOR = '#34B37E';
const WARN_COLOR = '#E8A33C';
const DANGER = '#C94848';

// HealthCheck.Status（weight 一致：OK 0 / UNKNOWN 1 / WARN 2 / BAD 3）
const STATUS_OK = 0;
const STATUS_UNKNOWN = 1;
const STATUS_WARN = 2;
const STATUS_BAD = 3;

// HealthCheck.Action（鸿蒙只涉及日历与设置两个动作）
const ACTION_NONE = '';
const ACTION_CALENDAR = 'CALENDAR';
const ACTION_SETTINGS = 'SETTINGS';

// Preference 键（与 Android Prefs.kt 同名），供「最近状态」按原版 StatusLines 计算
const KEY_RECONCILE_LAST_AT = 'reconcile_last_at';
const KEY_RECONCILE_LAST_SUMMARY = 'reconcile_last_summary';
const KEY_NTFY_ENABLED = 'ntfy_enabled';
const KEY_CATCHUP_LAST_AT = 'catchup_last_at';
const KEY_CATCHUP_LAST_SUMMARY = 'catchup_last_summary';
const KEY_IGNORED = 'ignored_notices';

class HealthItem {
  id: string;
  label: string;
  status: number;
  detail: string;
  action: string;

  constructor(id: string, label: string, status: number, detail: string, action: string) {
    this.id = id;
    this.label = label;
    this.status = status;
    this.detail = detail;
    this.action = action;
  }
}

function statusText(status: number): string {
  if (status === STATUS_OK) {
    return '正常';
  }
  if (status === STATUS_WARN) {
    return '可优化';
  }
  if (status === STATUS_BAD) {
    return '需要处理';
  }
  return '无法判定';
}

function statusDotColor(status: number): string {
  if (status === STATUS_OK) {
    return OK_COLOR;
  }
  if (status === STATUS_BAD) {
    return DANGER;
  }
  // Android dotOf：WARN 与 UNKNOWN 都用 dot_warn
  return WARN_COLOR;
}

function actionText(action: string): string {
  if (action === ACTION_CALENDAR) {
    return '去处理日历';
  }
  if (action === ACTION_SETTINGS) {
    return '去设置';
  }
  return '去开启';
}

function two(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

/** Android TimeFormat.full：yyyy-MM-dd HH:mm（本地时区）。 */
function fullTime(millis: number): string {
  const d = new Date(millis);
  return d.getFullYear().toString() + '-' + two(d.getMonth() + 1) + '-' + two(d.getDate()) + ' ' +
    two(d.getHours()) + ':' + two(d.getMinutes());
}

/** 对齐 Android DeviceVendor.current().label 的厂商显示（用系统 deviceInfo 的品牌/厂商字段）。 */
function vendorLabel(): string {
  try {
    const brand: string = deviceInfo.brand.length > 0 ? deviceInfo.brand.toLowerCase() : '';
    const manufacturer: string = deviceInfo.manufacture.length > 0 ? deviceInfo.manufacture.toLowerCase() : '';
    const both = brand + ' ' + manufacturer;
    if (both.indexOf('realme') >= 0) {
      return 'realme';
    }
    if (both.indexOf('oneplus') >= 0) {
      return '一加';
    }
    if (both.indexOf('oppo') >= 0 || both.indexOf('oplus') >= 0) {
      return 'OPPO';
    }
    if (both.indexOf('redmi') >= 0) {
      return '红米';
    }
    if (both.indexOf('xiaomi') >= 0 || both.indexOf('poco') >= 0) {
      return '小米 / 红米';
    }
    if (both.indexOf('vivo') >= 0 || both.indexOf('iqoo') >= 0) {
      return 'vivo / iQOO';
    }
    if (both.indexOf('huawei') >= 0) {
      return '华为';
    }
    if (both.indexOf('honor') >= 0) {
      return '荣耀';
    }
    if (both.indexOf('samsung') >= 0) {
      return '三星';
    }
    if (both.indexOf('meizu') >= 0) {
      return '魅族';
    }
    if (both.indexOf('asus') >= 0) {
      return '华硕';
    }
    if (both.indexOf('nubia') >= 0 || both.indexOf('redmagic') >= 0) {
      return '努比亚 / 红魔';
    }
    if (both.indexOf('google') >= 0) {
      return 'Google';
    }
    return deviceInfo.brand.length > 0 ? deviceInfo.brand : '';
  } catch (e) {
    return '';
  }
}

/** 1) 日历权限：用 abilityAccessCtrl.checkAccessToken 读真实授权状态（不弹权限框）。 */
async function checkCalendarPermission(): Promise<HealthItem> {
  try {
    const at = abilityAccessCtrl.createAtManager();
    const info = await bundleManager.getBundleInfoForSelf(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    const tokenId = info.appInfo.accessTokenId;
    const readPerm: Permissions = 'ohos.permission.READ_CALENDAR';
    const writePerm: Permissions = 'ohos.permission.WRITE_CALENDAR';
    const read = await at.checkAccessToken(tokenId, readPerm);
    const write = await at.checkAccessToken(tokenId, writePerm);
    const canRead = read === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    const canWrite = write === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    if (canRead && canWrite) {
      return new HealthItem('calendar_permission', '日历权限', STATUS_OK, '已授权读写日历', ACTION_CALENDAR);
    }
    if (canWrite) {
      return new HealthItem('calendar_permission', '日历权限', STATUS_WARN,
        '只有写入权限：写待办、按账本删还行；列表/对账/改期要开「读取日历」', ACTION_CALENDAR);
    }
    return new HealthItem('calendar_permission', '日历权限', STATUS_BAD, '没有日历权限：待办写不进去',
      ACTION_CALENDAR);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'checkCalendarPermission error=%{public}s', JSON.stringify(e));
    return new HealthItem('calendar_permission', '日历权限', STATUS_UNKNOWN, '读取日历权限状态失败，请稍后重新检测',
      ACTION_NONE);
  }
}

/** 2) 目标日历：有读写权限时才查；读不到 ≠ 没有，读失败如实显示「无法判定」。 */
async function checkTargetCalendar(ctx: common.UIAbilityContext): Promise<HealthItem> {
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    let calId = 0;
    try {
      const cal = await mgr.getCalendar();
      calId = cal.id;
    } catch (eDefault) {
      // 取默认日历失败：再看已有日历；读失败（不是“空”）要如实标注
      try {
        const all = await mgr.getAllCalendars();
        if (all.length > 0) {
          calId = all[0].id;
        }
      } catch (eAll) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'checkTargetCalendar error=%{public}s', JSON.stringify(eAll));
        return new HealthItem('calendar_target', '目标日历', STATUS_UNKNOWN, '读取目标日历失败，请稍后重新检测',
          ACTION_NONE);
      }
    }
    if (calId > 0) {
      return new HealthItem('calendar_target', '目标日历', STATUS_OK, '能写入日历（id=' + calId.toString() + '）',
        ACTION_CALENDAR);
    }
    return new HealthItem('calendar_target', '目标日历', STATUS_WARN,
      '还没有可写的日历：在设置里点「创建本地日历」', ACTION_CALENDAR);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'checkTargetCalendar error=%{public}s', JSON.stringify(e));
    return new HealthItem('calendar_target', '目标日历', STATUS_UNKNOWN, '读取目标日历失败，请稍后重新检测',
      ACTION_NONE);
  }
}

/** 3) 通知权限：notificationManager.isNotificationEnabled()。 */
async function checkNotification(): Promise<HealthItem> {
  try {
    const enabled = await notificationManager.isNotificationEnabled();
    if (enabled) {
      return new HealthItem('notify', '通知权限', STATUS_OK,
        '能发提醒通知；要弹窗还得在系统里开「横幅通知 / 重要程度」', ACTION_SETTINGS);
    }
    return new HealthItem('notify', '通知权限', STATUS_WARN,
      '没允许通知：App 自己的提醒发不出来（日历事件仍由日历 App 提醒）', ACTION_SETTINGS);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'checkNotification error=%{public}s', JSON.stringify(e));
    return new HealthItem('notify', '通知权限', STATUS_UNKNOWN, '读取通知权限状态失败，请稍后重新检测', ACTION_NONE);
  }
}

/**
 * 跑一遍鸿蒙能真实判定的检查。顺序对齐 Android HealthInspector 的「普通模式」：
 * 日历权限 →（有权限时）目标日历 → 通知权限。
 * 不显示：截屏服务、云端模型、本地模型、自动补查、后台、自启动（鸿蒙没有等价能力或本项目未实现）。
 */
async function inspectHealth(ctx: common.UIAbilityContext): Promise<HealthItem[]> {
  const items: HealthItem[] = [];
  const perm = await checkCalendarPermission();
  items.push(perm);
  if (perm.status === STATUS_OK) {
    items.push(await checkTargetCalendar(ctx));
  }
  items.push(await checkNotification());
  return items;
}

@Component
export struct HealthPage {
  @State items: HealthItem[] = [];
  @State loading: boolean = true;
  @State checkedAt: number = 0;
  @State recentLines: string[] = [];
  onBack: () => void = () => {
  };
  onOpenSettings: () => void = () => {
  };
  private inspecting: boolean = false;
  private vendor: string = '';

  aboutToAppear(): void {
    this.vendor = vendorLabel();
    this.start();
  }

  private async start(): Promise<void> {
    this.loading = true;
    await this.loadCacheAndRecent();
    await this.recheck();
  }

  /** 先显示上次缓存（Android 的 Prefs health_cache / health_cached_at）+ 最近状态三行。 */
  private async loadCacheAndRecent(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
      const raw = await p.get(KEY_HEALTH_CACHE, '') as string;
      const at = await p.get(KEY_HEALTH_AT, 0) as number;
      if (raw.length > 0) {
        const arr = JSON.parse(raw) as HealthItem[];
        if (arr !== null && arr !== undefined && arr.length > 0) {
          this.items = arr;
          this.checkedAt = at;
        }
      }
    } catch (e) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'loadCache error=%{public}s', JSON.stringify(e));
    }
    try {
      const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
      this.recentLines = await this.buildRecentLines(p);
    } catch (e) {
      // 读不到就保持空；不编造「最近状态」
      this.recentLines = [];
    }
  }

  /** 对齐 Android StatusLines.recent：对账 / 补查 / 写失败三行（读同名 Preference 键）。 */
  private async buildRecentLines(p: preferences.Preferences): Promise<string[]> {
    const lines: string[] = [];
    const lastAt = await p.get(KEY_RECONCILE_LAST_AT, 0) as number;
    const summary = await p.get(KEY_RECONCILE_LAST_SUMMARY, '') as string;
    if (lastAt > 0) {
      lines.push('对账：' + summary + '（' + fullTime(lastAt) + '）');
    } else {
      lines.push('还没跑过对账，点抽屉里「对账」看清单和日历差在哪');
    }
    const ntfyOn = await p.get(KEY_NTFY_ENABLED, false) as boolean;
    if (!ntfyOn) {
      lines.push('补查：ntfy 模式关着（打开后才会去服务器拉消息）');
    } else {
      const catchAt = await p.get(KEY_CATCHUP_LAST_AT, 0) as number;
      const catchSummary = await p.get(KEY_CATCHUP_LAST_SUMMARY, '') as string;
      if (catchAt <= 0) {
        lines.push('补查：开了，还没跑过');
      } else if (catchSummary.startsWith('补查')) {
        lines.push(catchSummary);
      } else {
        lines.push('补查：' + catchSummary);
      }
    }
    const ignoredRaw = await p.get(KEY_IGNORED, '') as string;
    let ignored = 0;
    if (ignoredRaw.trim().length > 0) {
      const entries = ignoredRaw.split('\u0001');
      for (let i = 0; i < entries.length; i++) {
        if (entries[i].split('\u0002').length >= 3) {
          ignored++;
        }
      }
    }
    if (ignored > 0) {
      lines.push('有 ' + ignored.toString() + ' 条推送没写进日历（进「第三方通道 → ntfy 模式」→ 消息记录里可看原因）');
    } else {
      lines.push('最近没有写失败的推送');
    }
    return lines;
  }

  /** 重新检测：只把真实读到的结果写回界面和缓存。 */
  private async recheck(): Promise<void> {
    if (this.inspecting) {
      return;
    }
    this.inspecting = true;
    this.loading = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const list = await inspectHealth(ctx);
      const at = Date.now();
      this.items = list;
      this.checkedAt = at;
      try {
        const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
        await p.put(KEY_HEALTH_CACHE, JSON.stringify(list));
        await p.put(KEY_HEALTH_AT, at);
        await p.flush();
      } catch (eCache) {
        // 缓存写失败不影响本轮真实结果展示
        hilog.error(LOG_DOMAIN, LOG_TAG, 'saveCache error=%{public}s', JSON.stringify(eCache));
      }
      hilog.info(LOG_DOMAIN, LOG_TAG, 'health checked count=%{public}d', list.length);
    } catch (e) {
      // 整个检测异常：不写正常，保留既有结果（没有就停在「还没检测过」）
      hilog.error(LOG_DOMAIN, LOG_TAG, 'recheck error=%{public}s', JSON.stringify(e));
    } finally {
      this.inspecting = false;
      this.loading = false;
    }
  }

  private worst(): HealthItem | null {
    let w: HealthItem | null = null;
    for (let i = 0; i < this.items.length; i++) {
      if (w === null || this.items[i].status > w.status) {
        w = this.items[i];
      }
    }
    return w;
  }

  private pendingCount(): number {
    let n = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].status >= STATUS_WARN) {
        n++;
      }
    }
    return n;
  }

  private unknownCount(): number {
    let n = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].status === STATUS_UNKNOWN) {
        n++;
      }
    }
    return n;
  }

  /** Android HealthActivity.render 的三个标题 + 诚实补充的「无法判定」态（不把读失败说成「一切正常」）。 */
  private summaryTitle(): string {
    if (this.items.length === 0) {
      return this.loading ? '正在检测…' : '还没检测过';
    }
    const w = this.worst();
    if (w === null) {
      return '一切正常';
    }
    if (w.status === STATUS_BAD) {
      return '有 ' + this.pendingCount().toString() + ' 项需要处理';
    }
    if (w.status === STATUS_WARN) {
      return '一切可用，' + this.pendingCount().toString() + ' 项可优化';
    }
    if (w.status === STATUS_UNKNOWN) {
      return '有 ' + this.unknownCount().toString() + ' 项无法判定';
    }
    return '一切正常';
  }

  private summaryDetail(): string {
    if (this.items.length === 0) {
      return '点下面「重新检测」，几秒出结果';
    }
    const w = this.worst();
    return w !== null ? w.label + '：' + w.detail : '所有检查项都通过';
  }

  private summaryDotColor(): string {
    if (this.items.length === 0) {
      // Android 的空列表分支不改 summaryDot，保持 XML 默认的 dot_ok
      return OK_COLOR;
    }
    const w = this.worst();
    return statusDotColor(w !== null ? w.status : STATUS_UNKNOWN);
  }

  private checkedAtText(): string {
    if (this.checkedAt <= 0) {
      return '';
    }
    const base = '检测于 ' + fullTime(this.checkedAt);
    return this.vendor.length > 0 ? base + '\u3000·\u3000' + this.vendor : base;
  }

  // ---------------- 原版基础样式（HealthActivity / activity_health.xml / item_health.xml） ----------------

  @Builder
  topBar() {
    Row() {
      Row() {
        Text('←')
          .fontSize(26)
          .fontColor(ON_PRIMARY)
      }
      .width(44)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.onBack();
      })

      Text('运行体检')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(ON_PRIMARY)
        .margin({ left: 4 })
      Blank()
    }
    .width('100%')
    .height(56)
    .backgroundColor(PRIMARY_DARK)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  summaryCard() {
    Column() {
      Row() {
        Row()
          .width(9)
          .height(9)
          .borderRadius(4.5)
          .backgroundColor(this.summaryDotColor())
        Text(this.summaryTitle())
          .layoutWeight(1)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(TEXT_PRIMARY)
          .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.summaryDetail())
        .width('100%')
        .fontSize(12)
        .lineHeight(20)
        .fontColor(TEXT_SECONDARY)
        .margin({ top: 8 })
    }
    .width('100%')
    .padding(18)
    .backgroundColor(SURFACE)
    .borderRadius(15)
    .border({ width: 1, color: CARD_STROKE })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  itemCard(item: HealthItem) {
    Column() {
      Row() {
        Row()
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor(statusDotColor(item.status))
        Text(item.label)
          .layoutWeight(1)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(TEXT_PRIMARY)
          .margin({ left: 10 })
          .maxLines(1)
        Text(statusText(item.status))
          .fontSize(11)
          .fontColor(TEXT_SECONDARY)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(item.detail)
        .width('100%')
        .fontSize(12)
        .lineHeight(18)
        .fontColor(TEXT_SECONDARY)
        .margin({ top: 6 })

      if (item.action !== ACTION_NONE && item.status !== STATUS_OK) {
        Row() {
          Button(actionText(item.action), { type: ButtonType.Normal })
            .height(38)
            .constraintSize({ minWidth: 96 })
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(PRIMARY)
            .backgroundColor(SURFACE)
            .borderRadius(16)
            .border({ width: 1, color: CARD_STROKE })
            .padding({ left: 14, right: 14, top: 0, bottom: 0 })
            .onClick(() => {
              // Android 的 CALENDAR / SETTINGS 动作都是打开「设置」页
              this.onOpenSettings();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .margin({ top: 10 })
      }
    }
    .width('100%')
    .padding(16)
    .margin({ bottom: 10 })
    .backgroundColor(SURFACE)
    .borderRadius(15)
    .border({ width: 1, color: CARD_STROKE })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  recentCard() {
    Column() {
      Text('最近状态')
        .width('100%')
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)
      Text(this.recentLines.join('\n'))
        .width('100%')
        .fontSize(12)
        .lineHeight(20)
        .fontColor(TEXT_SECONDARY)
        .margin({ top: 8 })
    }
    .width('100%')
    .padding(16)
    .margin({ top: 12 })
    .backgroundColor(SURFACE)
    .borderRadius(15)
    .border({ width: 1, color: CARD_STROKE })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column() {
          this.summaryCard()

          Column() {
            ForEach(this.items, (item: HealthItem) => {
              this.itemCard(item)
            }, (item: HealthItem) => item.id + '|' + item.status.toString() + '|' + item.detail)
          }
          .width('100%')
          .margin({ top: 12 })

          this.recentCard()

          Button('重新检测', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(ON_PRIMARY)
            .backgroundColor(PRIMARY)
            .borderRadius(18)
            .margin({ top: 20 })
            .onClick(() => {
              this.recheck();
            })

          Text(this.checkedAtText())
            .width('100%')
            .fontSize(11)
            .fontColor(TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .margin({ top: 10 })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 10, bottom: 28 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WINDOW_BG)
  }
}
