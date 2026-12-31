import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { calendarManager } from '@kit.CalendarKit';
import { notificationManager } from '@kit.NotificationKit';
import { preferences } from '@kit.ArkData';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  inspectCloudModel, isLocalModelReady, localModelById, readApiKey, readCloudModel,
  readCloudModelEnabled, readLocalModelEnabled, readLocalModelId
} from '../model/AiSettings';
import { CalendarListResult, getTargetCalendarId, listAccessibleCalendars } from './CalendarStore';

/**
 * 运行体检 + 首页两颗状态灯的数据层（只读状态；唯一写入 = health_cache / health_cached_at 两个缓存键）。
 *
 * 蓝本：
 *  - Android HealthCheck.kt（indicator / pending / visible）、HealthInspector.kt（检查项顺序与文案）；
 *  - Android StatusLines.kt（对账 / 补查 / 写失败三行 + 同步灯 level/chipLabel）；
 *  - Android MainActivity.renderHealth / refreshHealthIfStale / updateStatus / showSyncDialog。
 *
 * 跨偏好文件：对账与写失败记录在 bellnote_harmony；ntfy 开关/主题/上次补查在 bellnote_ntfy
 * （键名照 NtfyReceive.ets：ntfy_enabled / ntfy_topic / ntfy_last_at / ntfy_last_summary）。
 * 跨文件读取失败一律保守：不谎报「同步正常」，也不把读不到当成正常。
 */

export const HEALTH_PREFS_NAME = 'bellnote_harmony';
export const NTFY_PREFS_NAME = 'bellnote_ntfy';
export const KEY_HEALTH_CACHE = 'health_cache';
export const KEY_HEALTH_AT = 'health_cached_at';
export const KEY_RECONCILE_LAST_AT = 'reconcile_last_at';
export const KEY_RECONCILE_LAST_SUMMARY = 'reconcile_last_summary';
export const KEY_IGNORED = 'ignored_notices';
const KEY_NTFY_ENABLED = 'ntfy_enabled';
const KEY_NTFY_TOPIC = 'ntfy_topic';
const KEY_NTFY_LAST_AT = 'ntfy_last_at';
const KEY_NTFY_LAST_SUMMARY = 'ntfy_last_summary';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteHealth';

// HealthCheck.Status（weight 一致：OK 0 / UNKNOWN 1 / WARN 2 / BAD 3）
export const STATUS_OK = 0;
export const STATUS_UNKNOWN = 1;
export const STATUS_WARN = 2;
export const STATUS_BAD = 3;

// HealthCheck.Action（鸿蒙只涉及日历与设置两个动作；Android 的 BATTERY 等平台做不到，不产生）
export const ACTION_NONE = '';
export const ACTION_CALENDAR = 'CALENDAR';
export const ACTION_SETTINGS = 'SETTINGS';

// StatusLines.Level
export const LEVEL_OK = 'OK';
export const LEVEL_WARN = 'WARN';
export const LEVEL_IDLE = 'IDLE';

// Android HealthCheck.NTFY_ONLY_IDS（ntfy 关着时缓存里的这些旧项必须滤掉）
const NTFY_ONLY_IDS: string[] = ['ntfy_poll', 'battery', 'autostart'];
// 鸿蒙没有对应能力、永远不该显示的检查项（旧缓存残留也滤掉，绝不伪造「正常」）
const UNSUPPORTED_IDS: string[] = ['a11y', 'battery', 'autostart'];

export class HealthItem {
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

/** 首页健康灯：文案 + 圆点语义（ok / warn / bad；颜色由界面映射主题色）。 */
export class ChipView {
  label: string;
  dot: string;

  constructor(label: string, dot: string) {
    this.label = label;
    this.dot = dot;
  }
}

/** 同步灯/最近状态用到的全部只读值。harmonyOk/ntfyOk=false 表示对应偏好读取失败（保守处理）。 */
export class StatusSnapshot {
  harmonyOk: boolean = true;
  reconcileAt: number = 0;
  reconcileSummary: string = '';
  ignoredCount: number = 0;
  ntfyOk: boolean = true;
  ntfyEnabled: boolean = false;
  ntfyTopic: string = '';
  catchAt: number = 0;
  catchSummary: string = '';
}

/** bellnote_ntfy 的只读快照。ok=false 表示跨文件读取失败。 */
export class NtfyState {
  ok: boolean = true;
  enabled: boolean = false;
  topic: string = '';
  lastAt: number = 0;
  lastSummary: string = '';
}

export class CachedHealth {
  items: HealthItem[] = [];
  cachedAt: number = 0;
}

function two(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

/** Android TimeFormat.full：yyyy-MM-dd HH:mm（本地时区）。 */
export function healthFullTime(millis: number): string {
  const d = new Date(millis);
  return d.getFullYear().toString() + '-' + two(d.getMonth() + 1) + '-' + two(d.getDate()) + ' ' +
    two(d.getHours()) + ':' + two(d.getMinutes());
}

/** Android Prefs.ignoredNotices 的条数解析（鸿蒙目前没有消息记录、不写这个键 → 恒为 0）。 */
export function parseIgnoredCount(raw: string): number {
  if (raw.trim().length === 0) {
    return 0;
  }
  const entries = raw.split('\u0001');
  let n = 0;
  for (let i = 0; i < entries.length; i++) {
    if (entries[i].split('\u0002').length >= 3) {
      n++;
    }
  }
  return n;
}

// ---------------- 纯规则（对齐 Android HealthCheck / StatusLines） ----------------

/** 按当前模式 + 平台能力过滤：ntfy 关着藏补查；电池白名单/自启动/截屏服务永远不显示。 */
export function visible(items: HealthItem[], ntfyOn: boolean): HealthItem[] {
  const out: HealthItem[] = [];
  for (let i = 0; i < items.length; i++) {
    const it = items[i];
    if (UNSUPPORTED_IDS.indexOf(it.id) >= 0) {
      continue;
    }
    if (NTFY_ONLY_IDS.indexOf(it.id) >= 0 && !ntfyOn) {
      continue;
    }
    out.push(it);
  }
  return out;
}

/**
 * 首页/体检展示用的 ntfy 过滤（与 Android 的 visible 等价，另补鸿蒙跨文件读失败的诚实分支）：
 * - 平台做不到的 a11y/battery/autostart 永远不显示；
 * - ntfy 读得到且关着 → 隐藏补查项（旧缓存残留也滤掉）；
 * - ntfy 读失败 → 不假装「关着」，统一给一条 UNKNOWN「读取推送设置失败，暂时无法判定」；
 * - ntfy 读得到且开着 → 保留缓存/本轮结果里的补查项。
 * addUnknownWhenUnreadable=false 用于「根本没有健康缓存」时保持空列表 → 首页显示「检测中」。
 */
export function filterForDisplay(items: HealthItem[], ntfyOk: boolean, ntfyOn: boolean,
  addUnknownWhenUnreadable: boolean): HealthItem[] {
  const out = visible(items, ntfyOk && ntfyOn);
  if (!ntfyOk && addUnknownWhenUnreadable) {
    out.push(new HealthItem('ntfy_poll', '自动补查', STATUS_UNKNOWN, '读取推送设置失败，暂时无法判定', ACTION_NONE));
  }
  return out;
}

/** 取最严重的那一项（weight 越大越严重）—— 首页的灯只显示它。 */
export function indicator(items: HealthItem[]): HealthItem | null {
  let worst: HealthItem | null = null;
  for (let i = 0; i < items.length; i++) {
    if (worst === null || items[i].status > worst.status) {
      worst = items[i];
    }
  }
  return worst;
}

/** 需要用户处理的项（WARN 及以上）。 */
export function pending(items: HealthItem[]): HealthItem[] {
  const out: HealthItem[] = [];
  for (let i = 0; i < items.length; i++) {
    if (items[i].status >= STATUS_WARN) {
      out.push(items[i]);
    }
  }
  return out;
}

/**
 * 首页健康灯（Android MainActivity.renderHealth）：
 * 空缓存 → 黄点「检测中」；最严重 OK → 绿点「状态正常」；
 * BAD → 红点、其它非 OK（WARN/UNKNOWN）→ 琥珀点，文案都是「N 项可优化」（pending 只数 WARN 及以上，照 Android）。
 */
export function healthChipView(items: HealthItem[]): ChipView {
  const worst = indicator(items);
  if (worst === null) {
    return new ChipView('检测中', 'warn');
  }
  if (worst.status === STATUS_OK) {
    return new ChipView('状态正常', 'ok');
  }
  const dot = worst.status === STATUS_BAD ? 'bad' : 'warn';
  return new ChipView(pending(items).length.toString() + ' 项可优化', dot);
}

/**
 * Android StatusLines.level：写失败/对账有差 → WARN；ntfy 关/主题空 → IDLE；否则 OK。
 * 鸿蒙补充：主偏好读失败 → WARN；ntfy 跨文件读失败 → WARN（状态未知，不能算 IDLE 也不能算 OK）。
 */
export function syncLevelOf(s: StatusSnapshot): string {
  if (!s.harmonyOk) {
    return LEVEL_WARN;
  }
  if (s.ignoredCount > 0) {
    return LEVEL_WARN;
  }
  if (s.reconcileAt > 0 && s.reconcileSummary !== '一致') {
    return LEVEL_WARN;
  }
  if (!s.ntfyOk) {
    // 读不到推送设置 ≠ 推送未开：给 WARN（未知），比 IDLE / OK 都保守
    return LEVEL_WARN;
  }
  if (!s.ntfyEnabled || s.ntfyTopic.trim().length === 0) {
    return LEVEL_IDLE;
  }
  return LEVEL_OK;
}

/**
 * Android StatusLines.chipLabel（逐字）；读取失败给保守文案，绝不落到「同步正常」：
 * 主偏好读失败「状态读取失败」；ntfy 跨文件读失败「推送状态未知」（不再假称「推送未开」）。
 */
export function syncChipLabelOf(s: StatusSnapshot): string {
  if (!s.harmonyOk) {
    return '状态读取失败';
  }
  if (s.ignoredCount > 0) {
    return s.ignoredCount.toString() + ' 条未写入';
  }
  if (s.reconcileAt > 0 && s.reconcileSummary !== '一致') {
    return '对账有差';
  }
  if (!s.ntfyOk) {
    return '推送状态未知';
  }
  if (!s.ntfyEnabled) {
    return '推送未开';
  }
  if (s.ntfyTopic.trim().length === 0) {
    return '补查未开';
  }
  return '同步正常';
}

/** Android StatusLines.recent 三行（对账 / 补查 / 写失败）；键用鸿蒙实际存在的。 */
export function syncRecentLines(s: StatusSnapshot): string[] {
  const lines: string[] = [];
  if (!s.harmonyOk) {
    lines.push('对账：读取状态失败，暂时无法判定');
  } else if (s.reconcileAt > 0) {
    lines.push('对账：' + s.reconcileSummary + '（' + healthFullTime(s.reconcileAt) + '）');
  } else {
    lines.push('还没跑过对账，点抽屉里「对账」看清单和日历差在哪');
  }

  if (!s.ntfyOk) {
    lines.push('补查：读取推送设置失败，暂时无法判定');
  } else if (!s.ntfyEnabled) {
    lines.push('补查：ntfy 模式关着（打开后才会去服务器拉消息）');
  } else if (s.ntfyTopic.trim().length === 0) {
    lines.push('补查：没填主题（设置 → 输入渠道 → 其他入口 → 第三方通道里填）');
  } else if (s.catchAt <= 0) {
    lines.push('补查：开了，还没跑过');
  } else if (s.catchSummary.startsWith('补查')) {
    // summary 本身已经带「补查：」前缀，别再叠一层
    lines.push(s.catchSummary);
  } else {
    lines.push('补查：' + s.catchSummary);
  }

  if (!s.harmonyOk) {
    // 主偏好没读到：ignored_notices 同样未知，不能写「没有写失败的推送」
    lines.push('写失败的推送：读取状态失败，暂时无法判定');
  } else if (s.ignoredCount > 0) {
    lines.push('有 ' + s.ignoredCount.toString() + ' 条推送没写进日历（进「第三方通道 → ntfy 模式」→ 消息记录里可看原因）');
  } else {
    lines.push('最近没有写失败的推送');
  }
  return lines;
}

// ---------------- 体检检查项（纯构造函数，文案逐条照 Android HealthInspector 普通模式） ----------------

/** 云端模型：关 → OK；开但没 Key → WARN；模型看不了图 → WARN；否则 OK。 */
export function buildCloudItem(cloudOn: boolean, hasKey: boolean, modelId: string): HealthItem {
  if (!cloudOn) {
    return new HealthItem('cloud_model', '云端模型', STATUS_OK,
      '关着：识别只用本地规则或本地模型', ACTION_SETTINGS);
  }
  if (!hasKey) {
    return new HealthItem('cloud_model', '云端模型', STATUS_WARN,
      '开着但没填 API Key，现在不会调用云端', ACTION_SETTINGS);
  }
  const info = inspectCloudModel(modelId);
  if (!info.vision) {
    return new HealthItem('cloud_model', '云端模型', STATUS_WARN,
      '当前模型 ' + modelId + ' 看着像纯文本模型，看不清截图', ACTION_SETTINGS);
  }
  return new HealthItem('cloud_model', '云端模型', STATUS_OK,
    '已开：' + modelId, ACTION_SETTINGS);
}

/** 本地模型：关 → OK；开但文件未就绪 → WARN；就绪 → OK。 */
export function buildLocalItem(localOn: boolean, modelName: string, sizeMb: number, ready: boolean): HealthItem {
  if (!localOn) {
    return new HealthItem('local_model', '本地模型', STATUS_OK,
      '关着：不占空间；需要离线理解口语时再开', ACTION_SETTINGS);
  }
  if (!ready) {
    return new HealthItem('local_model', '本地模型', STATUS_WARN,
      '开着但 ' + modelName + ' 没下载完，这一路会被跳过', ACTION_SETTINGS);
  }
  return new HealthItem('local_model', '本地模型', STATUS_OK,
    '已就绪：' + modelName + '（' + sizeMb.toString() + ' MB）', ACTION_SETTINGS);
}

/**
 * 自动补查（仅 ntfy 模式开着时出现）：
 * 主题空 / 没成功拉过 / 超过 6 小时 → WARN；否则 OK。
 * 鸿蒙实测后台周期下限 20 分钟，OK 文案按鸿蒙实际写（Android 原文是 15）。
 * 动作统一为「设置」（鸿蒙没有 Android 的 BATTERY 专属跳转）。
 */
export function buildNtfyPollItem(topic: string, lastAt: number, now: number): HealthItem {
  if (topic.trim().length === 0) {
    return new HealthItem('ntfy_poll', '自动补查', STATUS_WARN,
      'ntfy 模式开着但没填主题：进「第三方通道 → ntfy 模式」填一个主题才会开始拉取', ACTION_SETTINGS);
  }
  if (lastAt <= 0) {
    return new HealthItem('ntfy_poll', '自动补查', STATUS_WARN,
      '配了主题但还没成功拉过：检查网络，或在推送页点「立即补查」', ACTION_SETTINGS);
  }
  const hours = Math.floor((now - lastAt) / 3600000);
  if (hours > 6) {
    return new HealthItem('ntfy_poll', '自动补查', STATUS_WARN,
      '上次补查是 ' + hours.toString() + ' 小时前：可能被系统限制了后台，把电池白名单打开', ACTION_SETTINGS);
  }
  return new HealthItem('ntfy_poll', '自动补查', STATUS_OK,
    '每 20 分钟主动拉一次，不依赖任何人的通知权限', ACTION_SETTINGS);
}

// ---------------- 缓存序列化（与旧 HealthPage 的 JSON 数组格式兼容） ----------------

export function parseHealth(raw: string): HealthItem[] {
  if (raw === null || raw === undefined || raw.trim().length === 0) {
    return [];
  }
  try {
    const arr = JSON.parse(raw) as HealthItem[];
    if (arr === null || arr === undefined || !Array.isArray(arr)) {
      return [];
    }
    const out: HealthItem[] = [];
    for (let i = 0; i < arr.length; i++) {
      const it = arr[i];
      if (it === null || it === undefined) {
        continue;
      }
      if (typeof it.id !== 'string' || typeof it.label !== 'string' || typeof it.detail !== 'string') {
        continue;
      }
      let st = typeof it.status === 'number' ? it.status as number : STATUS_UNKNOWN;
      if (st !== STATUS_OK && st !== STATUS_UNKNOWN && st !== STATUS_WARN && st !== STATUS_BAD) {
        st = STATUS_UNKNOWN;
      }
      const action = typeof it.action === 'string' ? it.action as string : ACTION_NONE;
      out.push(new HealthItem(it.id, it.label, st, it.detail, action));
    }
    return out;
  } catch (e) {
    return [];
  }
}

// ---------------- 真实检查（只读，不弹权限框、不写用户数据） ----------------

/** 1) 日历权限：checkAccessToken 读真实授权状态。 */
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

/**
 * 2) 目标日历：按设置里真实的 calendar_id / 可访问日历列表选中项核对；
 * 读失败/无法判定如实 UNKNOWN/WARN，不拿默认日历冒充目标；只有真实目标确认在可访问列表里才 OK。
 */
async function checkTargetCalendar(ctx: common.UIAbilityContext): Promise<HealthItem> {
  try {
    const targetId = await getTargetCalendarId(ctx);
    if (targetId < 0) {
      return new HealthItem('calendar_target', '目标日历', STATUS_UNKNOWN,
        '读取目标日历设置失败，无法判定；请稍后重新检测，或到设置里重新选择目标日历', ACTION_NONE);
    }
    let res: CalendarListResult;
    try {
      res = await listAccessibleCalendars(ctx);
    } catch (eList) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'checkTargetCalendar list error=%{public}s', JSON.stringify(eList));
      return new HealthItem('calendar_target', '目标日历', STATUS_UNKNOWN, '读取可访问日历失败，无法判定目标日历',
        ACTION_NONE);
    }
    if (!res.ok) {
      return new HealthItem('calendar_target', '目标日历', STATUS_UNKNOWN, '读取可访问日历失败，无法判定目标日历',
        ACTION_NONE);
    }
    if (targetId > 0) {
      const idx = res.ids.indexOf(targetId);
      if (idx < 0) {
        return new HealthItem('calendar_target', '目标日历', STATUS_WARN,
          '设置里选的目标日历已不存在，请在设置里重新选择目标日历', ACTION_CALENDAR);
      }
      if (res.selectedId !== targetId) {
        return new HealthItem('calendar_target', '目标日历', STATUS_UNKNOWN,
          '目标日历设置刚刚变化或读不出来，请稍后重新检测', ACTION_NONE);
      }
      const name = idx < res.labels.length && res.labels[idx].length > 0
        ? res.labels[idx] : ('id=' + targetId.toString());
      return new HealthItem('calendar_target', '目标日历', STATUS_OK, '目标日历可写：' + name, ACTION_CALENDAR);
    }
    // targetId === 0：从未单独设置过 → 新待办按原逻辑用默认日历（列表里选中的默认项）。
    if (!res.targetOk) {
      return new HealthItem('calendar_target', '目标日历', STATUS_UNKNOWN,
        '读取目标日历设置失败，无法判定；请到设置里重新选择目标日历', ACTION_NONE);
    }
    if (res.selectedId > 0) {
      const idx = res.ids.indexOf(res.selectedId);
      const name = idx >= 0 && idx < res.labels.length && res.labels[idx].length > 0
        ? res.labels[idx] : ('id=' + res.selectedId.toString());
      return new HealthItem('calendar_target', '目标日历', STATUS_OK, '未单独选择目标日历，将用默认日历：' + name,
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

/** 3) 通知权限：isNotificationEnabled()。 */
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
 * 跨进程 preferences 缓存刷新（沿用 NtfyReceive.refreshNtfyPrefs 的做法）：
 * WorkScheduler 扩展进程会写 bellnote_harmony 的 reconcile_last_at/summary、todo 账本与
 * bellnote_ntfy 的 ntfy_last_at/summary；UI 进程的 preferences 内存缓存不丢就会读到旧值，
 * 甚至把旧结论写进 health_cache。首页灯/弹窗/体检页的每个读取入口在 getPreferences 前都先清这两份缓存。
 */
async function clearStatusPrefsCache(ctx: common.UIAbilityContext): Promise<void> {
  try {
    await preferences.removePreferencesFromCache(ctx, { name: NTFY_PREFS_NAME });
  } catch (e) {
    // ignore
  }
  try {
    await preferences.removePreferencesFromCache(ctx, { name: HEALTH_PREFS_NAME });
  } catch (e2) {
    // ignore
  }
}

/**
 * 读 bellnote_ntfy 的开关/主题/上次补查；失败返回 ok=false（保守）。
 * 公开入口先清两文件进程缓存（调用方不要在同一轮里先读主偏好再调它，否则清缓存会把先读的值变旧）。
 */
export async function readNtfyState(ctx: common.UIAbilityContext): Promise<NtfyState> {
  await clearStatusPrefsCache(ctx);
  return await readNtfyStateNow(ctx);
}

/** 不清缓存、直接读 bellnote_ntfy（仅供已先清过缓存的同一轮读取内部使用）。 */
async function readNtfyStateNow(ctx: common.UIAbilityContext): Promise<NtfyState> {
  const st = new NtfyState();
  try {
    const q = await preferences.getPreferences(ctx, { name: NTFY_PREFS_NAME });
    const en = await q.get(KEY_NTFY_ENABLED, false);
    const tp = await q.get(KEY_NTFY_TOPIC, '');
    const la = await q.get(KEY_NTFY_LAST_AT, 0);
    const ls = await q.get(KEY_NTFY_LAST_SUMMARY, '');
    st.enabled = en === true;
    st.topic = typeof tp === 'string' ? tp as string : '';
    st.lastAt = typeof la === 'number' ? la as number : 0;
    st.lastSummary = typeof ls === 'string' ? ls as string : '';
    st.ok = true;
  } catch (e) {
    st.ok = false;
    st.enabled = false;
    st.topic = '';
    st.lastAt = 0;
    st.lastSummary = '';
  }
  return st;
}

/** 读首页同步灯/最近状态所需的全部只读值（bellnote_harmony + bellnote_ntfy）。 */
export async function readStatusSnapshot(ctx: common.UIAbilityContext): Promise<StatusSnapshot> {
  const snap = new StatusSnapshot();
  // 先清两份进程缓存，再读主偏好与 ntfy（清完再读，保证两项来自同一时刻的磁盘值）
  await clearStatusPrefsCache(ctx);
  try {
    const p = await preferences.getPreferences(ctx, { name: HEALTH_PREFS_NAME });
    const at = await p.get(KEY_RECONCILE_LAST_AT, 0);
    const sm = await p.get(KEY_RECONCILE_LAST_SUMMARY, '');
    const raw = await p.get(KEY_IGNORED, '');
    snap.reconcileAt = typeof at === 'number' ? at as number : 0;
    snap.reconcileSummary = typeof sm === 'string' ? sm as string : '';
    snap.ignoredCount = parseIgnoredCount(typeof raw === 'string' ? raw as string : '');
    snap.harmonyOk = true;
  } catch (e) {
    snap.harmonyOk = false;
    snap.reconcileAt = 0;
    snap.reconcileSummary = '';
    snap.ignoredCount = 0;
  }
  const ntfy = await readNtfyStateNow(ctx);
  snap.ntfyOk = ntfy.ok;
  snap.ntfyEnabled = ntfy.enabled;
  snap.ntfyTopic = ntfy.topic;
  snap.catchAt = ntfy.lastAt;
  snap.catchSummary = ntfy.lastSummary;
  return snap;
}

/**
 * 跑一遍鸿蒙能真实判定的检查。顺序对齐 Android HealthInspector 普通模式：
 * 日历权限 →（有权限时）目标日历 → 通知权限 → 云端模型 → 本地模型 →（ntfy 开着时）自动补查。
 * 不显示：截屏服务/无障碍、后台电池白名单、自启动（平台做不到，绝不伪造「正常」）。
 */
export async function inspectHealth(ctx: common.UIAbilityContext): Promise<HealthItem[]> {
  const items: HealthItem[] = [];
  const perm = await checkCalendarPermission();
  items.push(perm);
  if (perm.status === STATUS_OK) {
    items.push(await checkTargetCalendar(ctx));
  }
  items.push(await checkNotification());

  // 4) 云端模型 5) 本地模型（bellnote_harmony，键名照 AiSettings.ets；读失败 → UNKNOWN，不当成正常）
  // 读前先清两文件进程缓存：后台 WorkScheduler 可能刚写过账本/设置/ntfy 状态
  await clearStatusPrefsCache(ctx);
  try {
    const p = await preferences.getPreferences(ctx, { name: HEALTH_PREFS_NAME });
    const cloudOn = await readCloudModelEnabled(p);
    const hasKey = (await readApiKey(p)).trim().length > 0;
    const cloudModel = await readCloudModel(p);
    const localOn = await readLocalModelEnabled(p);
    const localId = await readLocalModelId(p);
    const model = localModelById(localId);
    const ready = isLocalModelReady(ctx, model);
    items.push(buildCloudItem(cloudOn, hasKey, cloudModel));
    items.push(buildLocalItem(localOn, model.name, model.sizeMb, ready));
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'inspect models error=%{public}s', JSON.stringify(e));
    items.push(new HealthItem('cloud_model', '云端模型', STATUS_UNKNOWN, '读取模型设置失败，暂时无法判定', ACTION_NONE));
    items.push(new HealthItem('local_model', '本地模型', STATUS_UNKNOWN, '读取模型设置失败，暂时无法判定', ACTION_NONE));
  }

  // 6) 自动补查：仅 ntfy 模式开着才出现；跨文件读失败 → 诚实标 UNKNOWN（不隐藏成正常）
  const mode = await readNtfyStateNow(ctx);
  if (!mode.ok) {
    items.push(new HealthItem('ntfy_poll', '自动补查', STATUS_UNKNOWN, '读取推送设置失败，暂时无法判定', ACTION_NONE));
  } else if (mode.enabled) {
    items.push(buildNtfyPollItem(mode.topic, mode.lastAt, Date.now()));
  }
  return items;
}

/** 读首页健康灯用的缓存（health_cache / health_cached_at），按当前 ntfy 模式滤掉旧残留。 */
export async function readCachedHealth(ctx: common.UIAbilityContext): Promise<CachedHealth> {
  const out = new CachedHealth();
  // 先清两文件进程缓存：health_cache 可能刚被别的页面写新，ntfy 开关/上次补查也可能刚被后台改
  await clearStatusPrefsCache(ctx);
  try {
    const p = await preferences.getPreferences(ctx, { name: HEALTH_PREFS_NAME });
    const raw = await p.get(KEY_HEALTH_CACHE, '');
    const at = await p.get(KEY_HEALTH_AT, 0);
    out.cachedAt = typeof at === 'number' ? at as number : 0;
    const parsed = parseHealth(typeof raw === 'string' ? raw as string : '');
    const mode = await readNtfyStateNow(ctx);
    // ntfy 关：藏掉补查项；ntfy 读失败：有缓存时统一给一条 UNKNOWN（不假装关着，也不沿用旧缓存里的 OK）
    out.items = filterForDisplay(parsed, mode.ok, mode.enabled, mode.ok === false && parsed.length > 0);
  } catch (e) {
    out.items = [];
    out.cachedAt = 0;
  }
  return out;
}

/** 只写 health_cache / health_cached_at（与旧 HealthPage 行为一致；不写任何用户数据）。 */
export async function saveHealthCache(ctx: common.UIAbilityContext, items: HealthItem[], at: number): Promise<void> {
  const p = await preferences.getPreferences(ctx, { name: HEALTH_PREFS_NAME });
  await p.put(KEY_HEALTH_CACHE, JSON.stringify(items));
  await p.put(KEY_HEALTH_AT, at);
  await p.flush();
}

/** 首页过期重算：跑真实检查 → 写缓存（写失败不影响本轮展示）→ 返回本轮结果。 */
export async function refreshHealthCache(ctx: common.UIAbilityContext): Promise<CachedHealth> {
  const items = await inspectHealth(ctx);
  const at = Date.now();
  // inspectHealth 内已清过缓存并读过 ntfy；这里再取一次当前 ntfy 模式，用于把本轮结果按同一口径过滤后再给界面
  // （缓存里仍存完整 items，读缓存时按 readCachedHealth 的同一过滤规则处理，保证首页两条路径结论一致）
  const mode = await readNtfyState(ctx);
  try {
    await saveHealthCache(ctx, items, at);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'saveCache error=%{public}s', JSON.stringify(e));
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'health checked count=%{public}d', items.length);
  const out = new CachedHealth();
  out.items = filterForDisplay(items, mode.ok, mode.enabled, !mode.ok);
  out.cachedAt = at;
  return out;
}

/** 机厂商显示名（HealthPage 用；保留原实现）。 */
export function healthVendorLabel(): string {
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
