import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

/**
 * 按需详细日志（对齐 Android 3.22.0 util/VerboseLog.kt）：
 * - 默认关；打开写 Android 同名 Preference `verbose_log_since` = now；
 * - 超过 24 小时自动视为关闭，并在下次访问时删文件、清 `verbose_log_since`；
 * - 关掉开关立即删除文件；
 * - 只写本机应用私有目录 `files/diag/verbose.log`，单行最多 600 字，超过 512KB 只留最近 2000 行。
 *
 * 说明：Android 的写入点是 ntfy 拉取 / 消息入库（NtfyFetcher / TodoIngestor）。
 * 当前 Harmony 工程没有 ntfy 收件与消息入库，因此本文件只提供与 Android 相同的
 * enable/disable/isEnabled/remainingMs/read/append 逻辑，暂无调用 append 的业务点。
 */

const PREFS_NAME = 'bellnote_harmony';
const KEY_VERBOSE_SINCE = 'verbose_log_since';
const DIR_NAME = 'diag';
const FILE_NAME = 'verbose.log';
const MAX_BYTES = 512 * 1024;
const KEEP_LINES = 2000;
export const VERBOSE_TTL_MS = 24 * 60 * 60 * 1000;

function two(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

function stampOf(d: Date): string {
  return d.getFullYear().toString() + '-' + two(d.getMonth() + 1) + '-' + two(d.getDate()) + ' ' +
    two(d.getHours()) + ':' + two(d.getMinutes()) + ':' + two(d.getSeconds());
}

/** 解析行首 `yyyy-MM-dd HH:mm:ss`（本地时间）；不合法返回 0（对齐 Kotlin lineTime）。 */
function lineTime(line: string): number {
  if (line.length < 19) {
    return 0;
  }
  const s = line.substring(0, 19);
  const m = s.match(/^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})$/);
  if (m === null) {
    return 0;
  }
  const d = new Date(parseInt(m[1], 10), parseInt(m[2], 10) - 1, parseInt(m[3], 10),
    parseInt(m[4], 10), parseInt(m[5], 10), parseInt(m[6], 10));
  const t = d.getTime();
  return isNaN(t) ? 0 : t;
}

/** 纯函数：只保留 24 小时内、且首列是合法时间戳的行（对齐 keepRecent）。 */
export function keepRecent(lines: string[], now: number): string[] {
  const cutoff = now - VERBOSE_TTL_MS;
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const t = lineTime(line);
    if (t >= cutoff && t > 0 && line.trim().length > 0) {
      out.push(line);
    }
  }
  return out;
}

/** 纯函数：给定开启时刻与当前时刻，是否已超过 24 小时（对齐 isExpired）。 */
export function isExpired(since: number, now: number): boolean {
  return since > 0 && now - since > VERBOSE_TTL_MS;
}

function logFile(ctx: common.UIAbilityContext): string {
  return ctx.filesDir + '/' + DIR_NAME + '/' + FILE_NAME;
}

async function prefs(ctx: common.UIAbilityContext): Promise<preferences.Preferences> {
  return preferences.getPreferences(ctx, { name: PREFS_NAME });
}

async function sinceOf(ctx: common.UIAbilityContext): Promise<number> {
  try {
    const p = await prefs(ctx);
    const v = await p.get(KEY_VERBOSE_SINCE, 0);
    return typeof v === 'number' ? v : 0;
  } catch (e) {
    return 0;
  }
}

async function setSince(ctx: common.UIAbilityContext, at: number): Promise<void> {
  const p = await prefs(ctx);
  await p.put(KEY_VERBOSE_SINCE, at);
  await p.flush();
}

function deleteFile(ctx: common.UIAbilityContext): void {
  const path = logFile(ctx);
  try {
    if (fs.accessSync(path)) {
      fs.unlinkSync(path);
    }
  } catch (e) {
    // 删除失败不影响主流程
  }
}

/** 开关是否真正生效（开着且未超过 24 小时）。过期会顺手关掉并删文件。 */
export async function verboseIsEnabled(ctx: common.UIAbilityContext): Promise<boolean> {
  const since = await sinceOf(ctx);
  if (since <= 0) {
    return false;
  }
  if (isExpired(since, Date.now())) {
    try {
      await setSince(ctx, 0);
    } catch (e) {
      // ignore
    }
    deleteFile(ctx);
    return false;
  }
  return true;
}

/** 剩余有效时间（毫秒）；关着返回 0。 */
export async function verboseRemainingMs(ctx: common.UIAbilityContext): Promise<number> {
  if (!(await verboseIsEnabled(ctx))) {
    return 0;
  }
  const since = await sinceOf(ctx);
  return Math.max(0, since + VERBOSE_TTL_MS - Date.now());
}

export async function verboseEnable(ctx: common.UIAbilityContext): Promise<void> {
  await setSince(ctx, Date.now());
}

export async function verboseDisable(ctx: common.UIAbilityContext): Promise<void> {
  await setSince(ctx, 0);
  deleteFile(ctx);
}

/**
 * 读取当前保留的内容；未开启或过期返回 null。
 * 与 Android 的 read(context) 一致：不存在的空文件返回 null。
 */
export async function verboseRead(ctx: common.UIAbilityContext): Promise<string | null> {
  if (!(await verboseIsEnabled(ctx))) {
    return null;
  }
  const path = logFile(ctx);
  try {
    if (!fs.accessSync(path)) {
      return null;
    }
    const text = fs.readTextSync(path);
    return text.trim().length > 0 ? text : null;
  } catch (e) {
    return null;
  }
}

function writeAll(path: string, text: string): void {
  const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(f.fd, text);
  } finally {
    fs.closeSync(f);
  }
}

/** 超过 24h 的行裁掉；文件太大时只留最近 KEEP_LINES 行（对齐 prune）。 */
function prune(path: string): void {
  try {
    if (!fs.accessSync(path)) {
      return;
    }
    const size = fs.statSync(path).size;
    if (size <= MAX_BYTES) {
      const all = fs.readTextSync(path).split('\n');
      const kept = keepRecent(all, Date.now());
      if (kept.length !== all.length) {
        writeAll(path, kept.length === 0 ? '' : kept.join('\n') + '\n');
      }
      return;
    }
    const lines = fs.readTextSync(path).split('\n');
    const kept = lines.slice(Math.max(0, lines.length - KEEP_LINES));
    writeAll(path, kept.join('\n') + '\n');
  } catch (e) {
    // 详细日志写失败绝不能影响主流程
  }
}

/** 追加一行；未开启或已过期时什么都不做（对齐 append）。 */
export async function verboseAppend(ctx: common.UIAbilityContext, tag: string, text: string): Promise<void> {
  if (!(await verboseIsEnabled(ctx))) {
    return;
  }
  const message = text.split('\r').join(' ').split('\n').join(' ').trim();
  if (message.length === 0) {
    return;
  }
  const line = stampOf(new Date()) + ' [' + tag + '] ' + message.substring(0, 600);
  const path = logFile(ctx);
  try {
    const dir = ctx.filesDir + '/' + DIR_NAME;
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
    if (!fs.accessSync(path)) {
      writeAll(path, '');
    }
    const f = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.APPEND);
    try {
      fs.writeSync(f.fd, line + '\n');
    } finally {
      fs.closeSync(f);
    }
    prune(path);
  } catch (e) {
    // 详细日志写失败绝不能影响主流程
  }
}

/** 设置页提示文案（对齐 SettingsActivity.renderVerbose）。 */
export function verboseOnHint(remainingMs: number): string {
  const mins = Math.floor(remainingMs / 60000);
  return '正在记录，约 ' + mins.toString() + ' 分钟后自动清除；关掉开关会立刻删除。';
}
