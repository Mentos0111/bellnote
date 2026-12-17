/**
 * ntfy 收件最小切片（Round 31）：用户填一个 ntfy 主题（+可选服务器），「立即补查」去拉
 * `<server>/<topic>/json?poll=1&since=<秒>`（NDJSON），解析 event=message 的正文：
 *   - 只认 JSON 推送（Android TodoParser 的 JSON 格式最小子集）：{"title":"…","time":"yyyy-MM-dd HH:mm",
 *     "duration":60, "note":"…"}（duration 可省=60 分钟；time 必须是未来时间，否则丢弃）；
 *   - 写进待办走 TodoOps.addTodoWithLedger（写系统日历+账本，与手动新建同一套 pending 恢复）；
 *   - 「严格识别」（默认开）：认不出标题/时间的丢弃；关掉时「有标题但没时间」按当前时间+1 小时写（Android 非严格口径）；
 *   - action=delete/move 这类命令与自然语言纯文本解析、消息记录 200 条、后台定时轮询、通知监听——本轮未实现；
 *   - 失败不写成功：HTTP 错/网络错/服务器地址不对 → 结果 ok=false + 失败摘要（写 prefs 给页面显示）。
 * 偏好放独立文件 bellnote_ntfy（不碰同步/账本偏好）；主题只进请求 URL，不写日志。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { checkEndpoint, utf8Length } from '../sync/SyncModels';
import { TodoItem } from '../model/TodoModel';
import { addTodoWithLedger, recoverPendingTodoOps } from '../data/TodoOps';

const PREFS = 'bellnote_ntfy';
export const DEFAULT_WINDOW_SECONDS = 2 * 60 * 60;
const MAX_MESSAGES = 30;

export class NtfyKeys {
  static readonly enabled: string = 'ntfy_enabled';
  static readonly server: string = 'ntfy_server';
  static readonly topic: string = 'ntfy_topic';
  static readonly autoImport: string = 'ntfy_auto_import';
  static readonly strictParse: string = 'ntfy_strict_parse';
  static readonly since: string = 'ntfy_since';
  static readonly lastSummary: string = 'ntfy_last_summary';
  static readonly lastAt: string = 'ntfy_last_at';
}

export class NtfyConfig {
  enabled: boolean = false;
  server: string = 'https://ntfy.sh';
  topic: string = '';
  autoImport: boolean = true;
  strictParse: boolean = true;
}

export class NtfyCatchUpResult {
  ok: boolean = true;
  skipped: boolean = false;
  fetched: number = 0;
  wrote: number = 0;
  dropped: number = 0;
  summary: string = '';
}

async function getPrefs(ctx: common.UIAbilityContext): Promise<preferences.Preferences> {
  return await preferences.getPreferences(ctx, { name: PREFS });
}

export async function loadNtfyConfig(ctx: common.UIAbilityContext): Promise<NtfyConfig> {
  const c = new NtfyConfig();
  try {
    const p = await getPrefs(ctx);
    c.enabled = (await p.get(NtfyKeys.enabled, false)) === true;
    const srv = await p.get(NtfyKeys.server, 'https://ntfy.sh');
    c.server = typeof srv === 'string' && srv.length > 0 ? srv as string : 'https://ntfy.sh';
    const tp = await p.get(NtfyKeys.topic, '');
    c.topic = typeof tp === 'string' ? tp as string : '';
    c.autoImport = (await p.get(NtfyKeys.autoImport, true)) === true;
    c.strictParse = (await p.get(NtfyKeys.strictParse, true)) === true;
  } catch (e) {
    // 读偏好失败：保持默认（关闭）
  }
  return c;
}

export async function saveNtfyConfig(ctx: common.UIAbilityContext, c: NtfyConfig): Promise<boolean> {
  try {
    const p = await getPrefs(ctx);
    await p.put(NtfyKeys.enabled, c.enabled);
    await p.put(NtfyKeys.server, c.server);
    await p.put(NtfyKeys.topic, c.topic);
    await p.put(NtfyKeys.autoImport, c.autoImport);
    await p.put(NtfyKeys.strictParse, c.strictParse);
    await p.flush();
    return true;
  } catch (e) {
    return false;
  }
}

/** 设置页「输入渠道」里的 tvNtfySummary：没启用返回 ''（原版 GONE 不占地方）。 */
export async function ntfySettingsSummary(ctx: common.UIAbilityContext): Promise<string> {
  const c = await loadNtfyConfig(ctx);
  if (!c.enabled) {
    return '';
  }
  return c.topic.trim().length > 0 ? '已开启：电脑上的待办会同步进日历' : '已开启，还没填主题';
}

/** 第三方通道页「ntfy 模式」行摘要（对齐 ThirdPartyActivity.renderNtfySummary）。 */
export async function ntfyRowSummary(ctx: common.UIAbilityContext): Promise<string> {
  const c = await loadNtfyConfig(ctx);
  if (!c.enabled) {
    return '未开启';
  }
  if (c.topic.trim().length === 0) {
    return '已开启，还没填主题';
  }
  return '已开启 · ' + c.topic;
}

async function readLastSummary(ctx: common.UIAbilityContext): Promise<string> {
  try {
    const p = await getPrefs(ctx);
    const v = await p.get(NtfyKeys.lastSummary, '');
    return typeof v === 'string' ? v as string : '';
  } catch (e) {
    return '';
  }
}

export async function ntfyLastSummary(ctx: common.UIAbilityContext): Promise<string> {
  return await readLastSummary(ctx);
}

function pad2(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

/** 解析 Android 推送的 "yyyy-MM-dd HH:mm"（本地时间）→ 毫秒；不合法返回 0。 */
export function parsePushTime(raw: string): number {
  const m = raw.trim().match(/^(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2})$/);
  if (m === null) {
    return 0;
  }
  const y = parseInt(m[1], 10);
  const mo = parseInt(m[2], 10);
  const d = parseInt(m[3], 10);
  const hh = parseInt(m[4], 10);
  const mi = parseInt(m[5], 10);
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || hh > 23 || mi > 59) {
    return 0;
  }
  const dt = new Date(y, mo - 1, d, hh, mi, 0, 0);
  if (dt.getFullYear() !== y || dt.getMonth() !== mo - 1 || dt.getDate() !== d) {
    return 0;
  }
  return dt.getTime();
}

interface NtfyPushJson {
  title?: string;
  time?: string;
  duration?: number;
  note?: string;
  action?: string;
}

class NtfyNdjsonLine {
  event?: string;
  id?: string;
  time?: number;
  title?: string;
  message?: string;
}

class NtfyMsg {
  id: string = '';
  timeSeconds: number = 0;
  title: string = '';
  text: string = '';
}

function parseNdjsonMessages(raw: string): NtfyMsg[] {
  const out: NtfyMsg[] = [];
  const lines = raw.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const t = lines[i].trim();
    if (t.length === 0 || t.charAt(0) !== '{') {
      continue;
    }
    let v: NtfyNdjsonLine;
    try {
      v = JSON.parse(t) as NtfyNdjsonLine;
    } catch (e) {
      continue;
    }
    const event = typeof v.event === 'string' ? v.event.trim().toLowerCase() : '';
    if (event.length > 0 && event !== 'message') {
      continue;
    }
    const text = typeof v.message === 'string' ? v.message : '';
    if (text.trim().length === 0) {
      continue;
    }
    const m = new NtfyMsg();
    m.id = typeof v.id === 'string' ? v.id : '';
    m.timeSeconds = typeof v.time === 'number' ? v.time : 0;
    m.title = typeof v.title === 'string' ? v.title : '';
    m.text = text;
    out.push(m);
  }
  return out;
}

class ParsedPush {
  ok: boolean = false;
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = 60;
  note: string = '';
}

/** 只认 JSON 推送（最小子集）；认不出/过去时间/空标题 → ok=false（丢弃，不写）。 */
export function parsePushText(text: string, now: number, strict: boolean): ParsedPush {
  let p: ParsedPush = new ParsedPush();
  let j: NtfyPushJson;
  try {
    j = JSON.parse(text.trim()) as NtfyPushJson;
  } catch (e) {
    return p;
  }
  if (j === null || j === undefined) {
    return p;
  }
  if (typeof j.action === 'string' && j.action.trim().length > 0 &&
    j.action.trim().toLowerCase() !== 'add' && j.action.trim().toLowerCase() !== 'create') {
    // 删除/移动等命令本轮不做（最小切片），按「没写」计
    return p;
  }
  const title = typeof j.title === 'string' ? j.title.trim() : '';
  if (title.length === 0) {
    return p;
  }
  let start = typeof j.time === 'string' ? parsePushTime(j.time) : 0;
  if (start <= 0) {
    if (strict) {
      return p;
    }
    start = now + 60 * 60 * 1000;
  }
  if (start <= now) {
    // Android 协议：时间必须是未来，解析不出/已过去直接丢弃
    return p;
  }
  let dur = 60;
  if (typeof j.duration === 'number' && Number.isFinite(j.duration) && j.duration > 0) {
    dur = Math.floor(j.duration);
  }
  p.ok = true;
  p.title = title;
  p.startMillis = start;
  p.durationMinutes = dur;
  p.note = typeof j.note === 'string' ? j.note : '';
  return p;
}

export async function catchUpNtfy(ctx: common.UIAbilityContext): Promise<NtfyCatchUpResult> {
  const res = new NtfyCatchUpResult();
  const cfg = await loadNtfyConfig(ctx);
  if (!cfg.enabled) {
    res.skipped = true;
    res.summary = 'ntfy 模式已关闭，跳过补查';
    return res;
  }
  const topic = cfg.topic.trim();
  if (topic.length === 0) {
    res.skipped = true;
    res.summary = '还没填 ntfy 主题，跳过补查';
    return res;
  }
  const ep = checkEndpoint(cfg.server);
  if (!ep.ok) {
    res.ok = false;
    res.summary = '补查失败：' + (ep.reason.length > 0 ? ep.reason : '服务器地址不对');
    await writeSummary(ctx, res.summary);
    return res;
  }
  // 先收尾上一轮 pending；收不完不拉（避免把写了一半的旧操作叠上来）
  try {
    const rec = await recoverPendingTodoOps(ctx);
    if (!rec.ok || rec.remaining > 0) {
      res.ok = false;
      res.summary = '补查失败：上次修改还没收尾，稍后再试';
      await writeSummary(ctx, res.summary);
      return res;
    }
  } catch (e) {
    res.ok = false;
    res.summary = '补查失败：上次修改还没收尾，稍后再试';
    await writeSummary(ctx, res.summary);
    return res;
  }
  const p = await getPrefs(ctx);
  const nowSec = Math.floor(Date.now() / 1000);
  const floor = nowSec - DEFAULT_WINDOW_SECONDS;
  const storedRaw = await p.get(NtfyKeys.since, 0);
  const stored = typeof storedRaw === 'number' ? Math.floor(storedRaw as number) : 0;
  const since = (stored >= floor && stored <= nowSec) ? stored : floor;
  const base = ep.normalized.endsWith('/') ? ep.normalized.substring(0, ep.normalized.length - 1) : ep.normalized;
  const url = base + '/' + topic + '/json?poll=1&since=' + since.toString();

  let raw = '';
  let req: http.HttpRequest | null = null;
  try {
    req = http.createHttp();
    const resp = await req.request(url, {
      method: http.RequestMethod.GET,
      connectTimeout: 10000,
      readTimeout: 10000,
      header: { 'Accept': 'application/x-ndjson' }
    });
    if (resp.responseCode !== 200) {
      res.ok = false;
      res.summary = '补查失败：ntfy 返回 HTTP ' + resp.responseCode.toString();
      await writeSummary(ctx, res.summary);
      return res;
    }
    raw = typeof resp.result === 'string' ? resp.result as string : '';
  } catch (e) {
    res.ok = false;
    res.summary = '补查失败：网络不通或服务器没响应';
    await writeSummary(ctx, res.summary);
    return res;
  } finally {
    if (req !== null) {
      try {
        await req.destroy();
      } catch (e2) {
      }
    }
  }

  const msgs = parseNdjsonMessages(raw);
  const fresh: NtfyMsg[] = [];
  for (let i = 0; i < msgs.length; i++) {
    if (stored <= 0 || msgs[i].timeSeconds > stored) {
      fresh.push(msgs[i]);
    }
  }
  const take = fresh.length > MAX_MESSAGES ? fresh.slice(fresh.length - MAX_MESSAGES) : fresh;
  const now = Date.now();
  let newest = stored;
  for (let i = 0; i < take.length; i++) {
    const msg = take[i];
    if (msg.timeSeconds > newest) {
      newest = msg.timeSeconds;
    }
    if (!cfg.autoImport) {
      res.dropped++;
      continue;
    }
    const parsed = parsePushText(msg.text, now, cfg.strictParse);
    if (!parsed.ok) {
      res.dropped++;
      continue;
    }
    try {
      const item = new TodoItem('', parsed.title, parsed.startMillis, parsed.durationMinutes, parsed.note, '不重复');
      const r = await addTodoWithLedger(ctx, item, '', 'ntfy', 0);
      if (r.ok) {
        res.wrote++;
      } else {
        res.dropped++;
      }
    } catch (e3) {
      res.dropped++;
    }
  }
  res.fetched = take.length;
  try {
    if (take.length > 0) {
      await p.put(NtfyKeys.since, newest);
    } else if (stored <= 0) {
      await p.put(NtfyKeys.since, nowSec);
    }
    await p.flush();
  } catch (e4) {
    // 游标写失败：下次会重新拉到（重复消息由时间/去重兜底），不报成功也不报失败
  }
  if (res.fetched === 0) {
    res.summary = '补查：没有新消息';
  } else {
    res.summary = '补查：拉到 ' + res.fetched.toString() + ' 条，写进日历 ' + res.wrote.toString() +
      ' 条，没写 ' + res.dropped.toString() + ' 条';
  }
  await writeSummary(ctx, res.summary);
  return res;
}

async function writeSummary(ctx: common.UIAbilityContext, text: string): Promise<void> {
  try {
    const p = await getPrefs(ctx);
    await p.put(NtfyKeys.lastSummary, text);
    await p.put(NtfyKeys.lastAt, Date.now());
    await p.flush();
  } catch (e) {
    // ignore
  }
}
