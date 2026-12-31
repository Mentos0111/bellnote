import { http } from '@kit.NetworkKit';
import { checkBaseUrl } from '../model/AiSettings';

/**
 * 识别引擎的 OpenAI 兼容调用（Android 3.22.0 TextExtractor / VisionExtractor 的 HarmonyOS 移植）。
 * 只做：文字 → POST {base}/chat/completions；图片 JPEG base64 → 同一接口的 vision 消息。
 * 不含本地模型（LocalLlm 未移植）。
 */

export class AiTodoSpec {
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = 15;
  repeatIndex: number = 0;
  note: string = '';

  constructor(title: string, startMillis: number, durationMinutes: number, repeatIndex: number,
    note: string) {
    this.title = title;
    this.startMillis = startMillis;
    this.durationMinutes = durationMinutes;
    this.repeatIndex = repeatIndex;
    this.note = note;
  }
}

export class AiOutcome {
  specs: AiTodoSpec[] = [];
  error: string = '';
  raw: string = '';
}

class HttpResult {
  code: number = -1;
  body: string = '';
}

interface ChatContent {
  content?: string;
}

interface ChatChoice {
  message?: ChatContent;
}

interface ChatResponse {
  choices?: ChatChoice[];
}

interface RawSpec {
  title?: Object;
  标题?: Object;
  主题?: Object;
  题目?: Object;
  事件?: Object;
  待办?: Object;
  事项?: Object;
  name?: Object;
  subject?: Object;
  time?: Object;
  时间?: Object;
  开始?: Object;
  开始时间?: Object;
  日期?: Object;
  date?: Object;
  start?: Object;
  when?: Object;
  datetime?: Object;
  duration?: Object;
  时长?: Object;
  持续?: Object;
  持续时长?: Object;
  分钟?: Object;
  minutes?: Object;
  min?: Object;
  length?: Object;
  note?: Object;
  备注?: Object;
  内容?: Object;
  说明?: Object;
  详情?: Object;
  notes?: Object;
  desc?: Object;
  description?: Object;
  detail?: Object;
  repeat?: Object;
  重复?: Object;
  周期?: Object;
  频率?: Object;
  recurrence?: Object;
  rule?: Object;
  frequency?: Object;
}

const TITLE_KEYS: string[] = ['title', '标题', '主题', '题目', '事件', '待办', '事项', 'name', 'subject'];
const TIME_KEYS: string[] = ['time', '时间', '开始', '开始时间', '日期', 'date', 'start', 'when', 'datetime'];
const DURATION_KEYS: string[] = ['时长', '持续', '持续时长', '分钟', 'duration', 'minutes', 'min', 'length'];
const NOTE_KEYS: string[] = ['备注', '内容', '说明', '详情', 'note', 'notes', 'desc', 'description', 'detail'];
const REPEAT_KEYS: string[] = ['重复', '周期', '频率', 'repeat', 'recurrence', 'rule', 'frequency'];

const MAX_TITLE_LENGTH = 20;

function pad2(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

function stamp(now: number): string {
  const d = new Date(now);
  return d.getFullYear().toString() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' +
    pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}

function dateOnly(now: number): string {
  const d = new Date(now);
  return d.getFullYear().toString() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate());
}

function weekdayCn(now: number): string {
  const names: string[] = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
  return names[new Date(now).getDay()];
}

/** TextExtractor.systemPrompt：每字照 Android（今天是哪一天要告诉模型）。 */
export function textSystemPrompt(now: number): string {
  const exampleTime = dateOnly(now + 24 * 3600 * 1000) + ' 09:00';
  const exampleTime2 = dateOnly(now + 24 * 3600 * 1000) + ' 18:00';
  return '你负责把用户手动输入的一句话或一段文字整理成日历待办。只输出一个 JSON 数组，不要解释，不要 markdown 代码块。\n\n' +
    '现在是 ' + stamp(now) + '（' + weekdayCn(now) + '）。所有相对说法（今天 / 明天 / 后天 / 周五 / 下周 / 晚上）都以此为准算成具体日期。\n\n' +
    '怎么拆条：\n' +
    '· 每件不同的事各算一条，即使只有一件事也要用数组包起来：[{...}]\n' +
    '· 同一件事的不同要求（例如「上课」和「带错题本」）不要拆开，放进同一条的 note\n' +
    '· 只有一件明确要做的事时，数组里就只有一个对象\n\n' +
    '每个对象怎么填：\n' +
    '· title：不超过 16 个汉字，写成「动词 + 对象」。只保留最核心的那件事，去掉时间、地点、人名、客套话和语气词。\n' +
    '· time："yyyy-MM-dd HH:mm"，必须晚于上面的「现在」。\n' +
    '  · 有明确截止时间（「截止 11-29 22:00」「周五之前交」）→ 直接用这个截止时间。\n' +
    '  · 只给日期没给时刻 → 用当天 09:00。\n' +
    '  · 完全看不出日期 → 用 24 小时之后。\n' +
    '  · 绝不要输出早于「现在」的时间；算出来是过去就说明你算错了，重算。\n' +
    '· duration：整数分钟，尽量从话里推断。「两小时 / 2 小时」→120，「半小时」→30，「一节课」→45；完全没线索才用 15，不要默认成 60。\n' +
    '· 跨天 / 时间段（如「周四晚上八点去图书馆，待到周五早上四点」「今晚十点值班到明早六点」）：\n' +
    '  time 用**开始**时间，duration 用结束减开始的总分钟数（跨零点、跨天照实算：20:00 到次日 04:00 → 480，不是 15），\n' +
    '  结束时间写进 note；不要把结束时间当成 time，也不要只给默认的 15 分钟。\n' +
    '· repeat：none / daily / weekly / monthly / yearly，看不出来用 none。\n' +
    '· note：标题以外、属于同一件事的有用信息，短句、每行一条、最多 5 行。包括具体日期、地点、要带的东西、截止时间、对方强调的约束；不要重复 title，不要写「明天」这种相对说法。\n\n' +
    '示例输出（两件事）：\n' +
    '[\n' +
    '  {"title":"交实验报告","time":"' + exampleTime + '","duration":15,"repeat":"none","note":"带实验记录本"},\n' +
    '  {"title":"买电池","time":"' + exampleTime2 + '","duration":15,"repeat":"none","note":"5 号电池两节"}\n' +
    ']';
}

const VISION_USER_PROMPT = '这是聊天 / 通知 / 课表截图。把截图里**每件不同的事**各整理成一条日历待办' +
  '（可能只有一件，也可能有好几件，比如「某天上课」和「某天前交作业」）；' +
  '每一条都要能直接从截图里找到依据，不要自己编。严格按系统提示的字段规则输出 JSON 数组。';

/** VisionExtractor.systemPrompt：每字照 Android。 */
export function visionSystemPrompt(now: number): string {
  const ex = dateOnly(now + 24 * 3600 * 1000);
  return '你负责把聊天 / 通知 / 课表截图整理成日历待办。只输出一个 **JSON 数组**，不要解释，不要 markdown 代码块。\n\n' +
    '现在是 ' + stamp(now) + '（' + weekdayCn(now) + '）。所有相对说法（今天 / 明天 / 后天 / 周五 / 下周）都以此为准算成具体日期。\n\n' +
    '怎么拆条：\n' +
    '· 截图里**每件不同的事**各算一条，即使只有一件事也要用数组包起来：[{...}]\n' +
    '· 同一件事的不同要求（例如「上课」和「带错题本」）不要拆开，放进同一条的 note\n' +
    '· 只有一件明确要做的事时，数组里就只有一个对象\n\n' +
    '每个对象怎么填：\n' +
    '· title：**简略的待办标题**，不超过 16 个汉字，写成「动词 + 对象」。\n' +
    '  只保留最核心的那件事，去掉时间、地点、人名、客套话、语气词、标点。\n' +
    '  例：\n' +
    '    「收同学A的课堂笔记照片，看两色标记和错题有没有做」→「检查同学A笔记」\n' +
    '    「明天下午两点半到四点上化学课，讲勒夏特列原理」→「化学课：勒夏特列」\n' +
    '    「记得周五之前把物理卷子的错题本补完，要拍照发我」→「补物理错题本」\n' +
    '  · 标题里不要带日期、时间、星期、括号说明；这些信息放 note。\n' +
    '· time："yyyy-MM-dd HH:mm"，这条待办该做的时间，**必须晚于上面的「现在」**。\n' +
    '  · 有明确截止时间（「截止 11-29 22:00」「周五之前交」）→ time 直接用这个截止时间，\n' +
    '    给了具体时刻就用那个时刻，不要自己往前挪。\n' +
    '  · 给的是周期 / 区间（「11-16 至 11-29」）→ 用开始那天的 09:00，结束日期写进 note。\n' +
    '  · 只写到「11 月中旬 / 月底」这种粗粒度 → 用该旬第一天 09:00。\n' +
    '  · 完全看不出日期 → 用 24 小时之后。\n' +
    '  · 截图里已经写明了日期数字（如 11-12、11月12日），**照抄那一年的月日**，只需补全年份；\n' +
    '    不要把它换算成星期再倒推（换算最容易差一天甚至差一年）。\n' +
    '  · 绝对不要输出早于「现在」的时间；算出来是过去，就说明你算错了，重算。\n' +
    '· duration：整数分钟，尽量从截图推断：\n' +
    '  「2 小时 / 两小时」→120，「半小时」→30，「90 分钟」→90，「一节课」→45；\n' +
    '  如果给的是时间段（如 14:30-16:00），算两端差值；\n' +
    '  完全没有任何时长线索时才用 15（默认 15 分钟），不要默认成 60。\n' +
    '  只有「这件事要持续一阵」的明确线索（如培训周期、报名到截止）才把 duration 写大。\n' +
    '· repeat：none / daily / weekly / monthly / yearly，看不出来用 none。\n' +
    '· note：**这条标题以外、属于同一件事的有用信息**，短句、每行一条、最多 5 行。\n' +
    '  包括具体日期时间、地点、要带的东西、截止时间、对方强调的约束。\n' +
    '  不要重复 title，不要写「明天」这种相对说法，也不要写别的条目已经单独成条的内容。\n\n' +
    '示例输出（两件事）：\n' +
    '[\n' +
    '  {"title":"化学课：勒夏特列","time":"' + ex + ' 14:30","duration":90,"repeat":"none","note":"' + ex + ' 14:30-16:00 上课\\n带上次的错题本\\n提前把错题拍照发群里"},\n' +
    '  {"title":"整理物理错题本","time":"' + ex + ' 20:00","duration":60,"repeat":"none","note":"周五前完成\\n完成后拍照发群里"}\n' +
    ']';
}

class ChatMessage {
  role: string = '';
  content: Object = '';

  constructor(role: string, content: Object) {
    this.role = role;
    this.content = content;
  }
}

class ChatPayload {
  model: string = '';
  temperature: number = 0;
  max_tokens: number = 0;
  messages: ChatMessage[] = [];

  constructor(model: string, maxTokens: number, messages: ChatMessage[]) {
    this.model = model;
    this.temperature = 0;
    this.max_tokens = maxTokens;
    this.messages = messages;
  }
}

class VisionTextPart {
  type: string = 'text';
  text: string = '';

  constructor(text: string) {
    this.text = text;
  }
}

class VisionImageUrl {
  url: string = '';
}

class VisionImagePart {
  type: string = 'image_url';
  image_url: VisionImageUrl = new VisionImageUrl();

  constructor(jpegBase64: string) {
    this.image_url.url = 'data:image/jpeg;base64,' + jpegBase64;
  }
}

export function buildTextPayload(model: string, text: string, now: number): string {
  const userText = text.trim().substring(0, 2000);
  const messages: ChatMessage[] = [
    new ChatMessage('system', textSystemPrompt(now)),
    new ChatMessage('user', '用户输入：\n' + userText + '\n\n请按系统提示输出 JSON 数组。')
  ];
  return JSON.stringify(new ChatPayload(model, 1200, messages));
}

export function buildVisionPayload(model: string, jpegBase64: string, now: number): string {
  const parts: Object[] = [new VisionTextPart(VISION_USER_PROMPT), new VisionImagePart(jpegBase64)];
  const messages: ChatMessage[] = [
    new ChatMessage('system', visionSystemPrompt(now)),
    new ChatMessage('user', parts)
  ];
  return JSON.stringify(new ChatPayload(model, 2000, messages));
}

/** 和 VisionExtractor.stripFences 一样：区分数组与对象，保留外层 []。 */
export function stripFences(text: string): string {
  const arrayStart = text.indexOf('[');
  const objectStart = text.indexOf('{');
  const useArray = arrayStart >= 0 && (objectStart < 0 || arrayStart < objectStart);
  if (useArray) {
    const arrayEnd = text.lastIndexOf(']');
    if (arrayEnd > arrayStart) {
      return text.substring(arrayStart, arrayEnd + 1);
    }
  }
  if (objectStart >= 0) {
    const objectEnd = text.lastIndexOf('}');
    if (objectEnd > objectStart) {
      return text.substring(objectStart, objectEnd + 1);
    }
  }
  return text.trim();
}

function fieldText(value: Object | undefined): string {
  if (value === undefined || value === null) {
    return '';
  }
  if (typeof value === 'string') {
    return value as string;
  }
  if (typeof value === 'number' || typeof value === 'boolean') {
    return value.toString();
  }
  if (Array.isArray(value)) {
    const parts: string[] = [];
    const arr = value as Object[];
    for (let i = 0; i < arr.length; i++) {
      const t = fieldText(arr[i]);
      if (t.length > 0) {
        parts.push(t);
      }
    }
    return parts.join('\n');
  }
  return JSON.stringify(value);
}

function rawToMap(spec: RawSpec): Map<string, string> {
  const m = new Map<string, string>();
  const obj = spec as Record<string, Object>;
  const keys = Object.keys(obj);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    m.set(k.trim().toLowerCase(), fieldText(obj[k]));
  }
  return m;
}

function pick(m: Map<string, string>, keys: string[]): string {
  for (let i = 0; i < keys.length; i++) {
    const v = m.get(keys[i]);
    if (v !== undefined && v.trim().length > 0) {
      return v.trim();
    }
  }
  return '';
}

function makeLocal(y: number, mo: number, d: number, h: number, mi: number): number {
  const dt = new Date(y, mo - 1, d, h, mi, 0, 0);
  const ms = dt.getTime();
  return isNaN(ms) ? 0 : ms;
}

/** 解析模型给的 yyyy-MM-dd HH:mm（也认 11月12日 / 11-12 / 时间后缀）；认不出回 0。 */
export function parseModelTime(raw: string, now: number): number {
  const t = raw.trim();
  if (t.length === 0) {
    return 0;
  }
  let m = /(\d{4})\s*[-/年]\s*(\d{1,2})\s*[-/月]\s*(\d{1,2})\s*[日号]?(?:\s*[T ]?\s*(\d{1,2})\s*[:：时]\s*(\d{1,2}))?/.exec(t);
  if (m !== null) {
    const y = parseInt(m[1], 10);
    const mo = parseInt(m[2], 10);
    const d = parseInt(m[3], 10);
    const h = m[4] !== undefined ? parseInt(m[4], 10) : 9;
    const mi = m[5] !== undefined ? parseInt(m[5], 10) : 0;
    return makeLocal(y, mo, d, h, mi);
  }
  m = /(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]?(?:\s*(\d{1,2})\s*[:：时]\s*(\d{1,2}))?/.exec(t);
  if (m !== null) {
    const y = new Date(now).getFullYear();
    const mo = parseInt(m[1], 10);
    const d = parseInt(m[2], 10);
    const h = m[3] !== undefined ? parseInt(m[3], 10) : 9;
    const mi = m[4] !== undefined ? parseInt(m[4], 10) : 0;
    return makeLocal(y, mo, d, h, mi);
  }
  m = /(\d{1,2})[-/](\d{1,2})(?:\s+(\d{1,2})\s*[:：]\s*(\d{1,2}))?/.exec(t);
  if (m !== null) {
    const y = new Date(now).getFullYear();
    const mo = parseInt(m[1], 10);
    const d = parseInt(m[2], 10);
    const h = m[3] !== undefined ? parseInt(m[3], 10) : 9;
    const mi = m[4] !== undefined ? parseInt(m[4], 10) : 0;
    return makeLocal(y, mo, d, h, mi);
  }
  return 0;
}

/** RepeatRule.fromRaw 的常用写法映射到 Harmony 的 REPEAT_LABELS 下标。 */
export function repeatIndexFromRaw(raw: string): number {
  const r = raw.trim().toLowerCase();
  if (r.length === 0) {
    return 0;
  }
  if (r.startsWith('freq=')) {
    if (r.includes('daily')) {
      return 1;
    }
    if (r.includes('weekly')) {
      return 2;
    }
    if (r.includes('monthly')) {
      return 3;
    }
    if (r.includes('yearly')) {
      return 4;
    }
    return 0;
  }
  if (r === 'none' || r === 'no' || r === 'null' || r === '不重复' || r === '无' || r === '单次' || r === '一次' || r === 'once' || r === '-') {
    return 0;
  }
  if (r.includes('daily') || r.includes('day') || r.includes('每天') || r.includes('每日') || r === 'd') {
    return 1;
  }
  if (r.includes('weekly') || r.includes('week') || r.includes('每周') || r.includes('每星期') || r.includes('周')) {
    return 2;
  }
  if (r.includes('monthly') || r.includes('month') || r.includes('每月') || r.includes('月')) {
    return 3;
  }
  if (r.includes('yearly') || r.includes('year') || r.includes('每年') || r.includes('年')) {
    return 4;
  }
  return 0;
}

function parseDuration(raw: string): number {
  const s = raw.trim().toLowerCase();
  if (s.length === 0) {
    return 15;
  }
  const m = /(\d+(?:\.\d+)?)/.exec(s);
  if (m === null) {
    return 15;
  }
  const number = parseFloat(m[1]);
  let minutes = number;
  if (s.includes('小时') || s.includes('hour') || s.includes('h')) {
    minutes = Math.floor(number * 60);
  } else {
    minutes = Math.floor(number);
  }
  if (minutes < 5) {
    return 5;
  }
  if (minutes > 1440) {
    return 1440;
  }
  return minutes;
}

function cleanTitle(raw: string): string {
  let t = raw.trim().replace(/\s+/g, ' ');
  t = t.replace(/^(标题|待办|事项|事件)\s*[:：]\s*/, '');
  t = t.replace(/^(\d{1,2}[-/月]\d{1,2}日?|[今明后]天|周[一二三四五六日])(\s*\d{1,2}[:：]\d{2})?\s*/, '');
  t = t.trim();
  while (t.length > 0) {
    const ch = t.charAt(t.length - 1);
    if (ch === '。' || ch === '，' || ch === ',' || ch === '.' || ch === '；' || ch === ';' || ch === '：' || ch === ':') {
      t = t.substring(0, t.length - 1).trim();
    } else {
      break;
    }
  }
  return t.length > 0 ? t : raw.trim();
}

function normalizeNote(raw: string): string {
  if (raw.trim().length === 0) {
    return '';
  }
  return raw.replace(/\\r\\n/g, '\n').replace(/\\n/g, '\n').replace(/\r\n/g, '\n').trim();
}

function appendNote(note: string, extra: string): string {
  return note.trim().length === 0 ? extra : note + '\n' + extra;
}

/** VisionExtractor.tidy + repair 的主要规则。 */
function tidyAndRepair(spec: AiTodoSpec, now: number): AiTodoSpec {
  let title = cleanTitle(spec.title);
  let note = normalizeNote(spec.note);
  if (title.length > MAX_TITLE_LENGTH) {
    const overflow = title.substring(MAX_TITLE_LENGTH).trim();
    title = title.substring(0, MAX_TITLE_LENGTH - 1).trim() + '…';
    note = note.length === 0 ? overflow : overflow + '\n' + note;
  }
  if (title.trim().length === 0) {
    title = '截图待办';
  }
  let duration = spec.durationMinutes;
  if (duration < 5 || duration > 1440) {
    duration = 5;
  }
  let start = spec.startMillis;
  if (start <= 0) {
    start = now + 24 * 3600 * 1000;
  }
  const hour = 3600 * 1000;
  const day = 24 * hour;
  const year = 365 * day;
  const past = now - start;
  if (past >= hour && past <= 60 * day) {
    start = now + day;
    note = appendNote(note, '（读出来的时间已经过了，先放到明天，点进去改）');
  } else if (start < now - hour) {
    const plusYear = start + year;
    if (plusYear > now) {
      start = plusYear;
      note = appendNote(note, '（年份按今年修正）');
    } else {
      start = now + day;
      note = appendNote(note, '（时间算不准，先放到明天，点进去改）');
    }
  }
  if (start > now + 2 * year) {
    start = now + day;
    note = appendNote(note, '（时间明显不合理，已先放到明天）');
  }
  return new AiTodoSpec(title, start, duration, spec.repeatIndex, note);
}

function specFromRaw(value: RawSpec, now: number): AiTodoSpec | null {
  const fields = rawToMap(value);
  const title = pick(fields, TITLE_KEYS);
  const time = pick(fields, TIME_KEYS);
  let hasKnown = false;
  for (let i = 0; i < TITLE_KEYS.length; i++) {
    if (fields.has(TITLE_KEYS[i])) {
      hasKnown = true;
      break;
    }
  }
  if (!hasKnown) {
    for (let i = 0; i < TIME_KEYS.length; i++) {
      if (fields.has(TIME_KEYS[i])) {
        hasKnown = true;
        break;
      }
    }
  }
  if (!hasKnown || (title.length === 0 && time.length === 0)) {
    return null;
  }
  let start = parseModelTime(time, now);
  if (start <= 0) {
    start = now + 24 * 3600 * 1000;
  }
  const durationRaw = pick(fields, DURATION_KEYS);
  const note = pick(fields, NOTE_KEYS);
  const repeat = repeatIndexFromRaw(pick(fields, REPEAT_KEYS));
  return tidyAndRepair(new AiTodoSpec(title, start, parseDuration(durationRaw), repeat, note), now);
}

/** 解析模型返回的数组/对象（可以带 markdown 围栏）。 */
export function parseSpecs(clean: string, now: number): AiTodoSpec[] {
  let parsed: Object;
  try {
    parsed = JSON.parse(clean) as Object;
  } catch (e) {
    return [];
  }
  const out: AiTodoSpec[] = [];
  if (Array.isArray(parsed)) {
    const arr = parsed as RawSpec[];
    for (let i = 0; i < arr.length; i++) {
      const s = specFromRaw(arr[i], now);
      if (s !== null) {
        out.push(s);
      }
    }
  } else if (parsed !== null && typeof parsed === 'object') {
    const s = specFromRaw(parsed as RawSpec, now);
    if (s !== null) {
      out.push(s);
    }
  }
  return out;
}

function parseChatResponse(body: string, now: number, missingPrefix: string, maxBodyErr: number): AiOutcome {
  const out = new AiOutcome();
  let root: ChatResponse;
  try {
    root = JSON.parse(body) as ChatResponse;
  } catch (e) {
    out.error = '接口返回不是 JSON：' + body.substring(0, maxBodyErr);
    out.raw = body;
    return out;
  }
  let content = '';
  if (root.choices !== undefined && root.choices.length > 0) {
    const msg = root.choices[0].message;
    if (msg !== undefined && msg.content !== undefined && msg.content !== null) {
      content = msg.content;
    }
  }
  const clean = stripFences(content);
  if (!clean.includes('"title"') && !clean.includes('标题')) {
    out.error = missingPrefix + '：' + content.substring(0, 160);
    out.raw = content;
    return out;
  }
  const specs = parseSpecs(clean, now);
  if (specs.length === 0) {
    out.error = '模型返回的 JSON 里没有能用的待办：' + content.substring(0, 160);
    out.raw = content;
    return out;
  }
  out.specs = specs;
  out.raw = content;
  return out;
}

async function postOnce(url: string, apiKey: string, payload: string, readTimeoutMs: number): Promise<HttpResult> {
  const res = new HttpResult();
  let req: http.HttpRequest | null = null;
  try {
    req = http.createHttp();
    const resp = await req.request(url, {
      method: http.RequestMethod.POST,
      connectTimeout: 20000,
      readTimeout: readTimeoutMs,
      header: {
        'Content-Type': 'application/json; charset=utf-8',
        'Authorization': 'Bearer ' + apiKey
      },
      extraData: payload,
      expectDataType: http.HttpDataType.STRING
    });
    res.code = resp.responseCode;
    const raw = resp.result as string;
    res.body = raw === undefined || raw === null ? '' : raw;
    return res;
  } catch (e) {
    const err = e as Error;
    const name = err.name !== undefined && err.name.length > 0 ? err.name : 'Error';
    const msg = err.message !== undefined ? err.message : '';
    res.code = -1;
    res.body = ('请求异常：' + name + ' ' + msg).trim();
    return res;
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

/** 网络断/5xx 重试一次；4xx 不重试。 */
async function postWithRetry(url: string, apiKey: string, payload: string, readTimeoutMs: number): Promise<HttpResult> {
  let r = await postOnce(url, apiKey, payload, readTimeoutMs);
  let attempt = 1;
  while (attempt < 2 && (r.code === -1 || r.code >= 500)) {
    await new Promise<void>((resolve) => {
      setTimeout(() => {
        resolve();
      }, 1000 * attempt);
    });
    r = await postOnce(url, apiKey, payload, readTimeoutMs);
    attempt++;
  }
  return r;
}

function chatEndpoint(baseUrl: string): string {
  const base = checkBaseUrl(baseUrl).normalized;
  return base.endsWith('/chat/completions') ? base : base + '/chat/completions';
}

/** TextExtractor.extract：文字 → 待办（失败 error 带原因，specs 为空）。 */
export async function extractTextCloud(apiKey: string, model: string, text: string, now: number,
  baseUrl: string): Promise<AiOutcome> {
  const out = new AiOutcome();
  if (apiKey.trim().length === 0) {
    out.error = '还没配置云端 API Key';
    return out;
  }
  if (text.trim().length === 0) {
    out.error = '先在输入框里写一句要记的事';
    return out;
  }
  const ep = checkBaseUrl(baseUrl);
  if (!ep.ok) {
    out.error = ep.reason.length > 0 ? ep.reason : '云服务地址不合法';
    return out;
  }
  const resp = await postWithRetry(chatEndpoint(ep.normalized), apiKey, buildTextPayload(model, text, now), 60000);
  if (resp.code < 200 || resp.code > 299) {
    out.error = '接口返回 ' + resp.code + '：' + resp.body.substring(0, 300);
    out.raw = resp.body;
    return out;
  }
  return parseChatResponse(resp.body, now, '模型没有返回待办 JSON', 180);
}

function supportedModels(errorBody: string): string[] {
  const re = /[A-Za-z0-9][A-Za-z0-9._-]*/g;
  const out: string[] = [];
  let m = re.exec(errorBody);
  while (m !== null) {
    const tok = m[0];
    if (tok.toLowerCase().startsWith('deepseek') && out.indexOf(tok) < 0) {
      out.push(tok);
    }
    m = re.exec(errorBody);
  }
  return out;
}

/** VisionExtractor.extract：图片 JPEG base64 → 待办（400 模型名不支持时自动换一个平台支持的模型重试）。 */
export async function extractVisionCloud(apiKey: string, model: string, jpegBase64: string, now: number,
  baseUrl: string): Promise<AiOutcome> {
  const out = new AiOutcome();
  if (apiKey.trim().length === 0) {
    out.error = '还没配置云端 API Key';
    return out;
  }
  const ep = checkBaseUrl(baseUrl);
  if (!ep.ok) {
    out.error = ep.reason.length > 0 ? ep.reason : '云服务地址不合法';
    return out;
  }
  const url = chatEndpoint(ep.normalized);
  let resp = await postWithRetry(url, apiKey, buildVisionPayload(model, jpegBase64, now), 120000);
  let note = '';
  if (resp.code === 400 && resp.body.toLowerCase().includes('supported api model')) {
    const supported = supportedModels(resp.body);
    let alternative = '';
    for (let i = 0; i < supported.length; i++) {
      if (supported[i].toLowerCase() !== model.toLowerCase() && supported[i].toLowerCase().includes('flash')) {
        alternative = supported[i];
        break;
      }
    }
    if (alternative.length === 0) {
      for (let i = 0; i < supported.length; i++) {
        if (supported[i].toLowerCase() !== model.toLowerCase()) {
          alternative = supported[i];
          break;
        }
      }
    }
    if (alternative.length > 0) {
      resp = await postWithRetry(url, apiKey, buildVisionPayload(alternative, jpegBase64, now), 120000);
      note = '（模型名 ' + model + ' 不被支持，已自动改用 ' + alternative + '）';
    }
    if (resp.code < 200 || resp.code > 299) {
      const hint = supported.length === 0 ? '' : '平台支持：' + supported.join(' / ');
      out.error = '模型名不被支持。' + hint + '\n去设置页把「视觉模型」改成其中之一再试。' + note;
      out.raw = resp.body;
      return out;
    }
  }
  if (resp.code < 200 || resp.code > 299) {
    out.error = '接口返回 ' + resp.code + '：' + resp.body.substring(0, 400);
    out.raw = resp.body;
    return out;
  }
  const parsed = parseChatResponse(resp.body, now, '模型没有返回 JSON', 200);
  if (note.length > 0 && parsed.specs.length > 0) {
    parsed.error = note.trim();
  }
  return parsed;
}
