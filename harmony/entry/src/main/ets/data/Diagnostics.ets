import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { deviceInfo } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { i18n } from '@kit.LocalizationKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import {
  themePaletteLabel, nightModeLabel, normalizeThemePalette, normalizeThemeMode
} from '../theme/Theme';
import { loadLedger } from './TodoLedger';
import { readCrashLog } from '../util/CrashLog';
import { verboseRead } from '../util/VerboseLog';
import { utf8Bytes } from '../sync/SyncModels';

/**
 * 反馈诊断包（对齐 Android 3.22.0 util/Diagnostics.kt + FeedbackBundle.kt）：
 * - 只做纯文本拼装/脱敏，不采集 logcat；默认不含待办标题与正文；
 * - API Key、ntfy 主题只报「有没有配、多少位」，任何字符都不进包；
 * - 崩溃附件只留结构化堆栈（异常类名 + at 帧 + Caused by 类名），异常消息丢弃；
 * - 详细日志默认不进包，只有用户显式勾选且 verbose.log 非空时才多一个 verbose.log；
 * - zip 用 store（不压缩）写出，含 README.txt。
 *
 * Harmony 没有 ntfy 收件 / 消息记录库，所以【最近的消息记录】按原版空态输出「（没有记录）」；
 * 设置快照里平台没有对应能力的项照原版标签写实际值或「未适配」，不伪造。
 */

export interface DiagRow {
  key: string;
  value: string;
}

export interface DiagMessage {
  at: number;
  direction: string;
  source: string;
  result: string;
  reason: string;
}

export interface DiagNotice {
  at: number;
  reason: string;
}

export interface DiagReport {
  generatedAt: number;
  appName: string;
  versionName: string;
  versionCode: number;
  packageName: string;
  device: string;
  system: string;
  locale: string;
  timezone: string;
  settings: DiagRow[];
  permissions: DiagRow[];
  stats: DiagRow[];
  messages: DiagMessage[];
  notices: DiagNotice[];
  crash: string | null;
  secrets: string[];
}

export interface ZipTextEntry {
  name: string;
  text: string;
}

export class FeedbackBundleFile {
  filePath: string;
  name: string;
  text: string;
  size: number;

  constructor(filePath: string, name: string, text: string, size: number) {
    this.filePath = filePath;
    this.name = name;
    this.text = text;
    this.size = size;
  }
}

const PREFS_NAME = 'bellnote_harmony';
const MAX_MESSAGES = 200;
const PREVIEW_CHARS = 6000;
const FEEDBACK_DIR = 'feedback';
const FEEDBACK_KEEP = 5;

function two(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

function stamp(at: number): string {
  const d = new Date(at);
  return d.getFullYear().toString() + '-' + two(d.getMonth() + 1) + '-' + two(d.getDate()) + ' ' +
    two(d.getHours()) + ':' + two(d.getMinutes()) + ':' + two(d.getSeconds());
}

/** 凭据打码：不保留任何字符，只说明「有没有配、多少位」（对齐 maskSecret）。 */
export function maskSecret(raw: string): string {
  const value = raw.trim();
  if (value.length === 0) {
    return '（未填）';
  }
  return '（已配置，共 ' + value.length.toString() + ' 位，内容不记录）';
}

/** 自由文本脱敏（对齐 redact）：先砍 URL 路径与参数，再抹真实值与常见模式串。 */
export function redact(text: string, secrets: string[]): string {
  if (text.trim().length === 0) {
    return text;
  }
  let out = text;
  out = out.replace(/\bhttps?:\/\/[^\s"'）)\]，。]+/gi, (url: string): string => {
    const idx = url.indexOf('://');
    const afterScheme = idx >= 0 ? url.substring(idx + 3) : url;
    const hostPart = afterScheme.split('/')[0].split('?')[0];
    const scheme = idx >= 0 ? url.substring(0, idx + 3) : '';
    return scheme + hostPart + '/（路径与参数已省略）';
  });
  for (let i = 0; i < secrets.length; i++) {
    const value = secrets[i].trim();
    if (value.length >= 6) {
      out = out.split(value).join('（已隐藏）');
    }
  }
  out = out.replace(/bearer\s+[A-Za-z0-9._\-]{8,}/gi, 'Bearer （已隐藏）');
  out = out.replace(/\bsk-[A-Za-z0-9._\-]{6,}/g, 'sk-（已隐藏）');
  out = out.replace(/\btodo-[A-Za-z0-9_\-]{4,}/gi, 'todo-（已隐藏）');
  out = out.replace(/\b[0-9a-f]{20,}\b/g, '（已隐藏）');
  out = out.replace(/\b(topic|key|token|password|secret)=[^\s&"'）)]+/gi, '$1=（已隐藏）');
  return out;
}

/** 崩溃附件：只保留异常类名 + at 帧 + Caused by/Suppressed 类名，过一遍 redact。 */
export function crashText(report: DiagReport, raw: string): string {
  const kept: string[] = [];
  const lines = raw.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const t = line.replace(/^\s+/, '');
    if (t.startsWith('at ') || t.startsWith('... ')) {
      kept.push(line);
    } else if (t.startsWith('Caused by:') || t.startsWith('Suppressed:')) {
      const prefix = t.split(':')[0] + ':';
      let cls = t.substring(t.indexOf(':') + 1).trim();
      cls = cls.split(':')[0].trim();
      let only = '';
      for (let j = 0; j < cls.length; j++) {
        const c = cls.charAt(j);
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c === '.' || c === '$') {
          only += c;
        } else {
          break;
        }
      }
      kept.push('    ' + prefix + ' ' + only);
    } else {
      const cls = t.split(':')[0].trim();
      if (cls.indexOf('Exception') >= 0 || cls.indexOf('Error') >= 0) {
        kept.push('    ' + cls);
      }
    }
  }
  return redact(kept.join('\n'), report.secrets);
}

function clip(text: string, max: number): string {
  const one = text.split('\r\n').join('\n').trim();
  if (one.length <= max) {
    return one;
  }
  return one.substring(0, max) + '…（已截断，原文 ' + one.length.toString() + ' 字）';
}

function addSection(out: string[], title: string, rows: DiagRow[]): void {
  if (rows.length === 0) {
    return;
  }
  out.push('');
  out.push('【' + title + '】');
  for (let i = 0; i < rows.length; i++) {
    out.push(rows[i].key + '：' + rows[i].value);
  }
}

/** 与 Android Diagnostics.render 同结构同标签；数据只来自本机真实值。 */
export function render(report: DiagReport): string {
  const out: string[] = [];
  out.push('Bellnote 反馈包');
  out.push('生成时间：' + stamp(report.generatedAt) + '（' + report.timezone + '）');
  out.push('说明：本包不含待办标题与正文；API Key 与 ntfy 主题只报配置状态；URL 已去掉路径与参数。');
  out.push('');
  out.push('【应用】');
  out.push('名称：' + report.appName);
  out.push('版本：' + report.versionName + '（versionCode ' + report.versionCode.toString() + '）');
  out.push('包名：' + report.packageName);
  out.push('设备：' + report.device);
  out.push('系统：' + report.system);
  out.push('语言：' + report.locale);

  addSection(out, '设置快照', report.settings);
  addSection(out, '权限状态', report.permissions);
  addSection(out, '统计', report.stats);

  out.push('');
  out.push('【最近的消息记录】');
  if (report.messages.length === 0) {
    out.push('（没有记录）');
  } else {
    out.push('共 ' + report.messages.length.toString() + ' 条，最新的在前（只保留结构与结果，不含标题/正文）：');
    const n = Math.min(report.messages.length, MAX_MESSAGES);
    for (let i = 0; i < n; i++) {
      const m = report.messages[i];
      const src = m.source.trim().length > 0 ? m.source : '-';
      out.push(stamp(m.at) + ' · ' + m.direction + ' · ' + src + ' · ' + m.result);
      if (m.reason.trim().length > 0) {
        out.push('    原因：' + m.reason);
      }
    }
  }

  out.push('');
  out.push('【最近没写进日历的推送】');
  if (report.notices.length === 0) {
    out.push('（没有）');
  } else {
    for (let i = 0; i < report.notices.length; i++) {
      out.push(stamp(report.notices[i].at) + ' · ' + report.notices[i].reason + '（内容不记录）');
    }
  }

  out.push('');
  out.push('【崩溃记录】');
  const crash = report.crash === null ? '' : report.crash.trim();
  if (crash.length === 0) {
    out.push('（没有崩溃记录）');
  } else {
    out.push(clip(crashText(report, crash), 18000));
  }

  out.push('');
  out.push('【日志】');
  out.push('（本包不收集系统日志；需要日志时请让开发者远程排查）');
  return out.join('\n');
}

/** 预览只显示前 6000 字，完整内容在 zip 里（对齐 previewOf）。 */
export function previewOf(full: string): string {
  if (full.length <= PREVIEW_CHARS) {
    return full;
  }
  return full.substring(0, PREVIEW_CHARS) + '\n\n……（预览只显示前 ' + PREVIEW_CHARS.toString() + ' 字，完整内容在 zip 里）';
}

function yesNo(on: boolean): string {
  return on ? '开' : '关';
}

function atText(time: number): string {
  return time <= 0 ? '从未' : stamp(time);
}

class PrefReader {
  private p: preferences.Preferences;

  constructor(p: preferences.Preferences) {
    this.p = p;
  }

  async str(key: string, def: string): Promise<string> {
    try {
      const v = await this.p.get(key, def);
      return typeof v === 'string' ? v : def;
    } catch (e) {
      return def;
    }
  }

  async bool(key: string, def: boolean): Promise<boolean> {
    try {
      const v = await this.p.get(key, def);
      return typeof v === 'boolean' ? v : def;
    } catch (e) {
      return def;
    }
  }

  async num(key: string, def: number): Promise<number> {
    try {
      const v = await this.p.get(key, def);
      return typeof v === 'number' ? v : def;
    } catch (e) {
      return def;
    }
  }
}

async function permissionRows(ctx: common.UIAbilityContext): Promise<DiagRow[]> {
  const rows: DiagRow[] = [];
  let calendarOk = false;
  try {
    const at = abilityAccessCtrl.createAtManager();
    const info = await bundleManager.getBundleInfoForSelf(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    const tokenId = info.appInfo.accessTokenId;
    const readPerm: Permissions = 'ohos.permission.READ_CALENDAR';
    const writePerm: Permissions = 'ohos.permission.WRITE_CALENDAR';
    const read = await at.checkAccessToken(tokenId, readPerm);
    const write = await at.checkAccessToken(tokenId, writePerm);
    calendarOk = read === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED &&
      write === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  } catch (e) {
    calendarOk = false;
  }
  rows.push({ key: '日历读写', value: yesNo(calendarOk) });
  rows.push({ key: '通知使用权', value: '未适配' });
  let notif = '无法判定';
  try {
    const enabled = await notificationManager.isNotificationEnabled();
    notif = yesNo(enabled);
  } catch (e) {
    notif = '无法判定';
  }
  rows.push({ key: '通知权限（POST_NOTIFICATIONS）', value: notif });
  rows.push({ key: '读取相册', value: '未适配' });
  rows.push({ key: '无障碍截屏服务', value: '未适配' });
  rows.push({ key: '电池优化白名单', value: '未适配' });
  return rows;
}

/** 采集 Report（对齐 FeedbackBundle.collect）。读不到的项如实写「读取失败/未适配」。 */
export async function collectReport(ctx: common.UIAbilityContext): Promise<DiagReport> {
  let versionName = '3.22.0';
  let versionCode = 32200;
  let packageName = 'com.azure.bellnote';
  try {
    const info = await bundleManager.getBundleInfoForSelf(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    versionName = info.versionName;
    versionCode = info.versionCode;
    packageName = info.appInfo.name;
  } catch (e) {
    // 用常量兜底
  }

  let device = '';
  let system = '';
  try {
    const model = deviceInfo.marketName.length > 0 ? deviceInfo.marketName : deviceInfo.productModel;
    device = model + ' · ' + deviceInfo.brand + ' · ' + deviceInfo.abiList;
    system = deviceInfo.osFullName;
  } catch (e) {
    device = '读取失败';
    system = '读取失败';
  }
  let locale = '';
  let timezone = '';
  try {
    locale = i18n.System.getSystemLocale();
    timezone = i18n.getTimeZone().getID();
  } catch (e) {
    locale = '';
    timezone = '';
  }

  const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
  const r = new PrefReader(p);
  const palette = normalizeThemePalette(await r.str('theme_palette', 'ink'));
  const mode = normalizeThemeMode(await r.str('theme_mode', 'system'));
  const cloudOn = await r.bool('cloud_model_enabled', true);
  const localOn = await r.bool('local_model_enabled', false);
  const apiKey = await r.str('deepseek_api_key', '');
  const vlmModelRaw = (await r.str('deepseek_vlm_model', 'deepseek-flash')).trim();
  const remindRaw = await r.str('remind_list', '1440,60');
  const remind = remindRaw.trim().length > 0 ? remindRaw : '1440,60';
  const ntfyOnRaw = await r.bool('ntfy_enabled', false);
  const ntfyTopic = await r.str('ntfy_topic', '');
  const ntfyServerRaw = (await r.str('ntfy_server', 'https://ntfy.sh')).trim();

  const settings: DiagRow[] = [
    { key: '配色', value: themePaletteLabel(palette) + '（' + palette + '）' },
    { key: '深浅色', value: nightModeLabel(mode) },
    {
      key: '识别方式',
      value: (cloudOn ? '云端模型开' : '云端模型关') + ' / ' + (localOn ? '本地模型开' : '本地模型关') +
        ' / 本地规则常亮'
    },
    { key: '视觉模型', value: vlmModelRaw.length > 0 ? vlmModelRaw : 'deepseek-flash' },
    { key: 'API Key', value: maskSecret(apiKey) },
    { key: '自动把推送写进日历', value: yesNo(await r.bool('auto_import', true)) },
    { key: '只收带时间的待办', value: yesNo(await r.bool('strict_parse', true)) },
    { key: '通知档位', value: await r.str('notify_level', 'off') },
    { key: '截图监听', value: yesNo(await r.bool('shot_watch_enabled', true)) },
    { key: '目标日历 id', value: (await r.num('calendar_id', -1)).toString() },
    { key: '默认提醒（分钟）', value: remind.split(',').join(', ') },
    { key: '定时对账', value: yesNo(await r.bool('reconcile_enabled', true)) },
    {
      key: '对账间隔（分钟）',
      value: Math.max(15, await r.num('reconcile_interval', 30)).toString()
    },
    { key: '对账有差异时发通知', value: yesNo(await r.bool('reconcile_notify', true)) },
    { key: '上次对账', value: atText(await r.num('reconcile_last_at', 0)) },
    { key: '上次对账结果', value: (await r.str('reconcile_last_summary', '')) || '（无）' },
    { key: 'ntfy 模式', value: yesNo(ntfyOnRaw || ntfyTopic.trim().length > 0) },
    { key: 'ntfy 服务器', value: ntfyServerRaw.length > 0 ? ntfyServerRaw : 'https://ntfy.sh' },
    { key: 'ntfy 主题', value: maskSecret(ntfyTopic) },
    { key: '上次补查', value: atText(await r.num('catchup_last_at', 0)) },
    { key: '上次补查结果', value: (await r.str('catchup_last_summary', '')) || '（无）' },
    { key: '首次引导已完成', value: yesNo(await r.bool('onboarded', false)) }
  ];

  const permissions = await permissionRows(ctx);
  let ledgerCount = 0;
  let ledgerOk = true;
  try {
    const items = await loadLedger(ctx);
    if (items === null) {
      ledgerOk = false;
    } else {
      ledgerCount = items.length;
    }
  } catch (e) {
    ledgerOk = false;
  }
  const crash = await readCrashLog(ctx);
  const stats: DiagRow[] = [
    { key: '本地待办账本', value: ledgerOk ? ledgerCount.toString() + ' 条' : '读取失败' },
    { key: '消息记录库', value: '未适配' },
    { key: '崩溃记录', value: crash === null ? '无' : '有（见崩溃记录）' }
  ];

  const secrets: string[] = [];
  if (apiKey.trim().length > 0) {
    secrets.push(apiKey);
  }
  if (ntfyTopic.trim().length > 0) {
    secrets.push(ntfyTopic);
  }

  return {
    generatedAt: Date.now(),
    appName: 'Bellnote',
    versionName: versionName,
    versionCode: versionCode,
    packageName: packageName,
    device: device,
    system: system,
    locale: locale,
    timezone: timezone,
    settings: settings,
    permissions: permissions,
    stats: stats,
    messages: [],
    notices: [],
    crash: crash,
    secrets: secrets
  };
}

/** zip 里除 README 外的文本条目（对齐 FeedbackBundle.zipEntries）。 */
export function zipEntries(report: DiagReport, includeVerbose: boolean, verboseText: string | null): ZipTextEntry[] {
  const base: ZipTextEntry[] = [];
  base.push({ name: 'diagnostics.txt', text: render(report) });
  if (report.crash !== null && report.crash.trim().length > 0) {
    base.push({ name: 'crash.txt', text: crashText(report, report.crash) });
  }
  if (!includeVerbose) {
    return base;
  }
  if (verboseText === null || verboseText.trim().length === 0) {
    return base;
  }
  base.push({ name: 'verbose.log', text: verboseText });
  return base;
}

/** README.txt 逐字对齐 Android FeedbackBundle.readme。 */
export function readmeText(includeVerbose: boolean): string {
  const out: string[] = [];
  out.push('Bellnote 反馈包');
  out.push('');
  out.push('diagnostics.txt  版本 / 机型 / 权限 / 设置 / 消息记录 / 崩溃（人看的）');
  out.push('crash.txt        最近一次崩溃的结构化堆栈（异常类名 + at 帧，不含异常消息）');
  out.push('');
  out.push('包里不含图片、不含待办标题与正文；API Key 与 ntfy 主题只报「有没有配、多少位」，内容不记录。');
  out.push('URL 只保留协议与主机；崩溃堆栈和日志里的密钥、主题已抹除。');
  out.push('这个包默认只给可信接收方，不要直接贴到公开 Issue。');
  if (includeVerbose) {
    out.push('verbose.log      本次手动勾选包含的详细日志（含消息标题/正文/URL），仅本机保留 24 小时');
  }
  out.push('问题描述请直接写在消息里，配合这份日志就够了。');
  return out.join('\n') + '\n';
}

// ---------------- store-only ZIP（自己写，避免依赖 zlib 压缩参数/线程） ----------------

function crc32(data: Uint8Array): number {
  let crc = 0xFFFFFFFF;
  for (let i = 0; i < data.length; i++) {
    crc = (crc ^ data[i]) >>> 0;
    for (let j = 0; j < 8; j++) {
      crc = ((crc >>> 1) ^ ((crc & 1) !== 0 ? 0xEDB88320 : 0)) >>> 0;
    }
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}

/** 生成标准 ZIP（method=0 store，文件名 UTF-8 flag 0x0800）。 */
export function buildZipBytes(entries: ZipTextEntry[], when: Date): Uint8Array {
  const names: Uint8Array[] = [];
  const datas: Uint8Array[] = [];
  const crcs: number[] = [];
  let total = 22;
  for (let i = 0; i < entries.length; i++) {
    const nb = utf8Bytes(entries[i].name);
    const db = utf8Bytes(entries[i].text);
    names.push(nb);
    datas.push(db);
    crcs.push(crc32(db));
    total += 30 + nb.length + db.length + 46 + nb.length;
  }
  const out = new Uint8Array(total);
  const dv = new DataView(out.buffer);
  const dosTime = ((when.getHours() << 11) | (when.getMinutes() << 5) | (when.getSeconds() >> 1)) & 0xFFFF;
  const dosDate = (((when.getFullYear() - 1980) << 9) | ((when.getMonth() + 1) << 5) | when.getDate()) & 0xFFFF;
  const offsets: number[] = [];
  let pos = 0;
  for (let i = 0; i < entries.length; i++) {
    offsets.push(pos);
    dv.setUint32(pos, 0x04034b50, true);
    dv.setUint16(pos + 4, 20, true);
    dv.setUint16(pos + 6, 0x0800, true);
    dv.setUint16(pos + 8, 0, true);
    dv.setUint16(pos + 10, dosTime, true);
    dv.setUint16(pos + 12, dosDate, true);
    dv.setUint32(pos + 14, crcs[i], true);
    dv.setUint32(pos + 18, datas[i].length, true);
    dv.setUint32(pos + 22, datas[i].length, true);
    dv.setUint16(pos + 26, names[i].length, true);
    dv.setUint16(pos + 28, 0, true);
    out.set(names[i], pos + 30);
    out.set(datas[i], pos + 30 + names[i].length);
    pos += 30 + names[i].length + datas[i].length;
  }
  const cdStart = pos;
  for (let i = 0; i < entries.length; i++) {
    dv.setUint32(pos, 0x02014b50, true);
    dv.setUint16(pos + 4, 20, true);
    dv.setUint16(pos + 6, 20, true);
    dv.setUint16(pos + 8, 0x0800, true);
    dv.setUint16(pos + 10, 0, true);
    dv.setUint16(pos + 12, dosTime, true);
    dv.setUint16(pos + 14, dosDate, true);
    dv.setUint32(pos + 16, crcs[i], true);
    dv.setUint32(pos + 20, datas[i].length, true);
    dv.setUint32(pos + 24, datas[i].length, true);
    dv.setUint16(pos + 28, names[i].length, true);
    dv.setUint16(pos + 30, 0, true);
    dv.setUint16(pos + 32, 0, true);
    dv.setUint16(pos + 34, 0, true);
    dv.setUint16(pos + 36, 0, true);
    dv.setUint32(pos + 38, 0, true);
    dv.setUint32(pos + 42, offsets[i], true);
    out.set(names[i], pos + 46);
    pos += 46 + names[i].length;
  }
  dv.setUint32(pos, 0x06054b50, true);
  dv.setUint16(pos + 4, 0, true);
  dv.setUint16(pos + 6, 0, true);
  dv.setUint16(pos + 8, entries.length, true);
  dv.setUint16(pos + 10, entries.length, true);
  dv.setUint32(pos + 12, pos - cdStart, true);
  dv.setUint32(pos + 16, cdStart, true);
  dv.setUint16(pos + 20, 0, true);
  return out;
}

function feedbackDir(ctx: common.UIAbilityContext): string {
  return ctx.cacheDir + '/' + FEEDBACK_DIR;
}

/** 清掉更早的包，只留最近 5 个（对齐 FeedbackBundle.prune）。 */
function pruneFeedback(ctx: common.UIAbilityContext): void {
  try {
    const dir = feedbackDir(ctx);
    if (!fs.accessSync(dir)) {
      return;
    }
    const names = fs.listFileSync(dir);
    const items: ZipTextEntry[] = [];
    const times: number[] = [];
    for (let i = 0; i < names.length; i++) {
      try {
        times.push(fs.statSync(dir + '/' + names[i]).mtime);
        items.push({ name: names[i], text: '' });
      } catch (e) {
        // skip
      }
    }
    const order: number[] = [];
    for (let i = 0; i < items.length; i++) {
      order.push(i);
    }
    order.sort((a: number, b: number): number => times[b] - times[a]);
    for (let k = FEEDBACK_KEEP; k < order.length; k++) {
      try {
        fs.unlinkSync(dir + '/' + items[order[k]].name);
      } catch (e) {
        // ignore
      }
    }
  } catch (e) {
    // prune 失败不影响打包
  }
}

function stampForFile(at: number): string {
  const d = new Date(at);
  return d.getFullYear().toString() + two(d.getMonth() + 1) + two(d.getDate()) + '-' +
    two(d.getHours()) + two(d.getMinutes());
}

/** 写文件（整块覆盖）。 */
export function writeBytes(path: string, bytes: Uint8Array): void {
  const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
  try {
    if (bytes.length > 0) {
      fs.writeSync(f.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length) as ArrayBuffer);
    }
  } finally {
    fs.closeSync(f);
  }
}

/** 预览：只采集不写文件（对齐 FeedbackBundle.preview）。 */
export async function previewFeedback(ctx: common.UIAbilityContext): Promise<string> {
  return render(await collectReport(ctx));
}

/** 生成反馈 zip 到 cacheDir/feedback（对齐 FeedbackBundle.build）。 */
export async function buildFeedback(ctx: common.UIAbilityContext, includeVerbose: boolean): Promise<FeedbackBundleFile> {
  const report = await collectReport(ctx);
  const dir = feedbackDir(ctx);
  try {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  } catch (e) {
    // 目录已存在/创建失败都在写文件时暴露
  }
  pruneFeedback(ctx);
  const now = Date.now();
  const name = 'bellnote-feedback-' + stampForFile(now) + '.zip';
  const path = dir + '/' + name;
  let verbose: string | null = null;
  if (includeVerbose) {
    verbose = await verboseRead(ctx);
  }
  const entries = zipEntries(report, includeVerbose, verbose);
  entries.push({ name: 'README.txt', text: readmeText(includeVerbose) });
  const bytes = buildZipBytes(entries, new Date(now));
  writeBytes(path, bytes);
  return new FeedbackBundleFile(path, name, render(report), bytes.length);
}
