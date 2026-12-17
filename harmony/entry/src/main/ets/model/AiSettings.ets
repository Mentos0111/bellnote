import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

/**
 * 识别方式 / 模型设置的 Android 3.22.0 同名偏好键与校验规则。
 * 蓝本：Prefs.kt（cloud_model_enabled / local_model_enabled / ai_allow / ai_text / ai_image /
 * cloud_base_url / deepseek_api_key / deepseek_vlm_model / local_model_id）、
 * CloudEndpoint.kt、CloudModels.kt、LocalModels.kt。
 * 仅保存设置，不包含识别调用引擎 / 模型下载器（本版本未移植）。
 */

export const AI_PREFS_NAME = 'bellnote_harmony';
export const DEFAULT_BASE_URL = 'https://api.deepseek.com';
export const DEFAULT_CLOUD_MODEL = 'deepseek-flash';
const LEGACY_DEFAULT_MODEL = 'deepseek-v4-flash-vision';
export const DEFAULT_LOCAL_MODEL_ID = 'gemma-1b';

export async function openAiPrefs(ctx: common.UIAbilityContext): Promise<preferences.Preferences> {
  return await preferences.getPreferences(ctx, { name: AI_PREFS_NAME });
}

// ---------------- CloudEndpoint.kt 逐条移植 ----------------

export class CloudEndpointCheck {
  ok: boolean = false;
  normalized: string = '';
  reason: string = '';
  cleartext: boolean = false;
}

/** NtfyEndpoint.isPrivateHost：本机、局域网、链路本地地址。用来决定能不能走明文 http。 */
export function isPrivateHost(host: string): boolean {
  let h = host.trim().toLowerCase();
  if (h.startsWith('[')) {
    h = h.substring(1);
  }
  if (h.endsWith(']')) {
    h = h.substring(0, h.length - 1);
  }
  if (h.length === 0) {
    return false;
  }
  if (h === 'localhost' || h.endsWith('.local')) {
    return true;
  }
  const parts = h.split('.');
  if (parts.length === 4) {
    const nums: number[] = [];
    for (let i = 0; i < 4; i++) {
      const p = parts[i];
      if (!/^[0-9]+$/.test(p)) {
        return false;
      }
      const n = parseInt(p, 10);
      if (isNaN(n) || n < 0 || n > 255) {
        return false;
      }
      nums.push(n);
    }
    const a = nums[0];
    const b = nums[1];
    return a === 10 || a === 127 || (a === 172 && b >= 16 && b <= 31) ||
      (a === 192 && b === 168) || (a === 169 && b === 254);
  }
  if (h === '::1') {
    return true;
  }
  return h.startsWith('fe80:') || h.startsWith('fc') || h.startsWith('fd');
}

function hostOf(url: string): string {
  let withoutScheme = url;
  const idx = url.indexOf('://');
  if (idx >= 0) {
    withoutScheme = url.substring(idx + 3);
  }
  let authority = withoutScheme;
  const slash = authority.indexOf('/');
  if (slash >= 0) {
    authority = authority.substring(0, slash);
  }
  const q = authority.indexOf('?');
  if (q >= 0) {
    authority = authority.substring(0, q);
  }
  const hash = authority.indexOf('#');
  if (hash >= 0) {
    authority = authority.substring(0, hash);
  }
  const at = authority.lastIndexOf('@');
  if (at >= 0) {
    authority = authority.substring(at + 1);
  }
  if (authority.startsWith('[')) {
    const end = authority.indexOf(']');
    if (end > 0) {
      return authority.substring(1, end);
    }
    return authority.substring(1);
  }
  const colon = authority.indexOf(':');
  if (colon >= 0) {
    return authority.substring(0, colon);
  }
  return authority;
}

const SCHEME_PREFIX = /^[a-zA-Z][a-zA-Z0-9+.\-]*:\/\//;

export function normalizeBaseUrl(raw: string): string {
  let text = raw.trim();
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  if (text.length === 0) {
    return DEFAULT_BASE_URL;
  }
  // 只写了协议头（"http://"）时 trimEnd 会削成 "http:"，别当成主机名补 https
  if (text === 'http:' || text === 'https:') {
    return raw.trim();
  }
  if (SCHEME_PREFIX.test(text)) {
    return text;
  }
  const host = hostOf(text);
  return (isPrivateHost(host) ? 'http://' : 'https://') + text;
}

export function checkBaseUrl(raw: string): CloudEndpointCheck {
  const out = new CloudEndpointCheck();
  const normalized = normalizeBaseUrl(raw);
  out.normalized = normalized;
  // Android 用 java.net.URI 解析；空白等非法字符会抛异常 →「地址写得不像一个网址」
  if (/\s/.test(normalized)) {
    out.reason = '地址写得不像一个网址';
    return out;
  }
  const m = /^([a-zA-Z][a-zA-Z0-9+.\-]*):\/\//.exec(normalized);
  const scheme = m !== null ? m[1].toLowerCase() : '';
  if (scheme !== 'http' && scheme !== 'https') {
    out.reason = '只支持 http:// 或 https://';
    return out;
  }
  const rest = normalized.substring(scheme.length + 3);
  const host = hostOf(normalized);
  if (rest.length === 0 || host.length === 0) {
    out.reason = '没认出服务器地址';
    return out;
  }
  // 主机名里出现明显不合法的字符（空格已排除）也按「不像网址」处理
  if (!/^[A-Za-z0-9._~%!$&'()*+,;=:\-\[\]]+$/.test(host)) {
    out.reason = '地址写得不像一个网址';
    return out;
  }
  if (scheme === 'http') {
    if (!isPrivateHost(host)) {
      out.reason = '公网地址必须用 https://；http:// 只允许本机或家里的局域网（127.0.0.1 / 192.168 / 10 / 172.16）';
      return out;
    }
    out.ok = true;
    out.cleartext = true;
    return out;
  }
  out.ok = true;
  return out;
}

export function modelsEndpoint(baseUrl: string): string {
  const base = normalizeBaseUrl(baseUrl);
  return base.endsWith('/models') ? base : base + '/models';
}

// ---------------- CloudModels.inspect 逐条移植 ----------------

export class CloudModelInfo {
  id: string = '';
  vision: boolean = true;
  reason: string = '';

  constructor(id: string, vision: boolean, reason: string) {
    this.id = id;
    this.vision = vision;
    this.reason = reason;
  }
}

export function inspectCloudModel(id: string): CloudModelInfo {
  const name = id.toLowerCase();
  const visionWords: string[] = [
    'vl', 'vision', 'vlm', '-v-', 'v-', '4o', 'omni', 'ocr', 'llava', 'pixtral',
    'internvl', 'minicpm-v', 'glm-4v', 'gpt-4.1', 'gemini', 'claude', 'qvq'
  ];
  const textWords: string[] = [
    'embedding', 'embed', 'tts', 'whisper', 'rerank', 'moderation',
    'deepseek-chat', 'deepseek-reasoner', 'deepseek-coder',
    'gpt-3.5', 'text-', 'davinci'
  ];
  let vision: string | null = null;
  for (let i = 0; i < visionWords.length; i++) {
    if (name.includes(visionWords[i])) {
      vision = visionWords[i];
      break;
    }
  }
  let textOnly: string | null = null;
  for (let i = 0; i < textWords.length; i++) {
    if (name.includes(textWords[i])) {
      textOnly = textWords[i];
      break;
    }
  }
  if (vision !== null) {
    return new CloudModelInfo(id, true, '看得到图（命中「' + vision + '」）');
  }
  if (textOnly !== null) {
    return new CloudModelInfo(id, false, '像是纯文本模型，看不清截图');
  }
  return new CloudModelInfo(id, true, '没在识别清单里，按「应该能看图」处理，报错时再换');
}

interface ModelListItem {
  id?: string;
}

interface ModelListBody {
  data?: ModelListItem[];
}

/** CloudModels.parseIds：从 {"data":[{"id":"..."},...]} 抠模型名，解析不了就正则兜底。 */
export function parseModelIds(body: string): string[] {
  const raw: string[] = [];
  let list: ModelListItem[] = [];
  try {
    const node = JSON.parse(body) as ModelListBody;
    if (node.data !== undefined && Array.isArray(node.data)) {
      list = node.data;
    }
  } catch (e) {
    // fall through
  }
  if (list.length === 0 && body.trim().startsWith('[')) {
    try {
      list = JSON.parse(body) as ModelListItem[];
    } catch (e) {
      // fall through to regex
    }
  }
  for (let i = 0; i < list.length; i++) {
    const id = list[i].id;
    if (id !== undefined && typeof id === 'string') {
      raw.push(id);
    }
  }
  const ids: string[] = [];
  for (let i = 0; i < raw.length; i++) {
    const id = raw[i];
    if (id.trim().length > 0 && id.length < 80 && ids.indexOf(id) < 0) {
      ids.push(id);
    }
  }
  if (ids.length > 0) {
    return ids;
  }
  const re = new RegExp('"id"\\s*:\\s*"([^"]+)"', 'g');
  let m = re.exec(body);
  while (m !== null) {
    const id = m[1];
    if (ids.indexOf(id) < 0) {
      ids.push(id);
    }
    m = re.exec(body);
  }
  return ids;
}

// ---------------- LocalModels.kt 逐条移植 ----------------

export class LocalModelDef {
  id: string = '';
  name: string = '';
  shortName: string = '';
  desc: string = '';
  fileName: string = '';
  url: string = '';
  bytes: number = 0;
  sizeMb: number = 0;

  constructor(id: string, name: string, shortName: string, desc: string, fileName: string,
    url: string, bytes: number) {
    this.id = id;
    this.name = name;
    this.shortName = shortName;
    this.desc = desc;
    this.fileName = fileName;
    this.url = url;
    this.bytes = bytes;
    this.sizeMb = Math.floor(bytes / 1024 / 1024);
  }
}

const MODELSCOPE_BASE = 'https://www.modelscope.cn/models/litert-community';

export const LOCAL_MODELS: LocalModelDef[] = [
  new LocalModelDef(
    'gemma-270m',
    'Gemma 3 270M · 轻量',
    '270M',
    '289 MB · 最快，只适合短句',
    'gemma3-270m-it-q8.task',
    MODELSCOPE_BASE + '/Gemma-3-270M-IT/resolve/master/gemma3-270m-it-q8.task',
    289900000
  ),
  new LocalModelDef(
    'qwen-0-5b',
    'Qwen2.5 0.5B · 中文',
    'Qwen 0.5B',
    '521 MB · 中文比 Gemma 小模型好',
    'qwen2.5-0.5b-instruct-q8.task',
    MODELSCOPE_BASE + '/Qwen2.5-0.5B-Instruct/resolve/master/Qwen2.5-0.5B-Instruct_multi-prefill-seq_q8_ekv1280.task',
    546600000
  ),
  new LocalModelDef(
    'gemma-1b',
    'Gemma 3 1B · 标准',
    'Gemma 1B',
    '657 MB · 理解力最好，推理约 5 秒',
    'gemma3-1b-it-q4.task',
    MODELSCOPE_BASE + '/Gemma3-1B-IT/resolve/master/Gemma3-1B-IT_multi-prefill-seq_q4_block128_ekv1280.task',
    689297398
  )
];

export function localModelById(id: string): LocalModelDef {
  for (let i = 0; i < LOCAL_MODELS.length; i++) {
    if (LOCAL_MODELS[i].id === id) {
      return LOCAL_MODELS[i];
    }
  }
  return LOCAL_MODELS[2];
}

/** 模型文件路径（Android 在 getExternalFilesDir(null)/models；本版本没有下载器，只做只读检查）。 */
export function localModelPath(ctx: common.UIAbilityContext, model: LocalModelDef): string {
  return ctx.filesDir + '/models/' + model.fileName;
}

/** 文件字节数；不存在/读不到返回 0。 */
export function localModelBytes(ctx: common.UIAbilityContext, model: LocalModelDef): number {
  try {
    const path = localModelPath(ctx, model);
    const stat = fs.statSync(path);
    return stat.size;
  } catch (e) {
    return 0;
  }
}

/** LocalModels.isReady：文件存在且大于标称大小 90%。 */
export function isLocalModelReady(ctx: common.UIAbilityContext, model: LocalModelDef): boolean {
  const size = localModelBytes(ctx, model);
  return size > Math.floor(model.bytes * 9 / 10);
}

// ---------------- Prefs.kt 同名键读取（含老版本 ocr_engine 推断） ----------------

async function hasKey(p: preferences.Preferences, key: string): Promise<boolean> {
  try {
    return await p.has(key);
  } catch (e) {
    return false;
  }
}

export async function readCloudModelEnabled(p: preferences.Preferences): Promise<boolean> {
  if (await hasKey(p, 'cloud_model_enabled')) {
    return await p.get('cloud_model_enabled', true) as boolean;
  }
  const legacy = await p.get('ocr_engine', '') as string;
  return legacy !== 'local' && legacy !== 'llm';
}

export async function readLocalModelEnabled(p: preferences.Preferences): Promise<boolean> {
  if (await hasKey(p, 'local_model_enabled')) {
    return await p.get('local_model_enabled', false) as boolean;
  }
  return (await p.get('ocr_engine', '') as string) === 'llm';
}

export async function readAiAllowed(p: preferences.Preferences): Promise<boolean> {
  return await p.get('ai_allow', true) as boolean;
}

export async function readAiTextEnabled(p: preferences.Preferences): Promise<boolean> {
  return await p.get('ai_text', false) as boolean;
}

export async function readAiImageEnabled(p: preferences.Preferences): Promise<boolean> {
  if (await hasKey(p, 'ai_image')) {
    return await p.get('ai_image', true) as boolean;
  }
  return (await readCloudModelEnabled(p)) || (await readLocalModelEnabled(p));
}

export async function readApiKey(p: preferences.Preferences): Promise<string> {
  return await p.get('deepseek_api_key', '') as string;
}

/** Prefs.model：空串或旧版写死的模型名都回默认 deepseek-flash。 */
export async function readCloudModel(p: preferences.Preferences): Promise<string> {
  const stored = (await p.get('deepseek_vlm_model', DEFAULT_CLOUD_MODEL) as string).trim();
  if (stored.length === 0 || stored === LEGACY_DEFAULT_MODEL) {
    return DEFAULT_CLOUD_MODEL;
  }
  return stored;
}

export async function readCloudBaseUrl(p: preferences.Preferences): Promise<string> {
  const stored = (await p.get('cloud_base_url', DEFAULT_BASE_URL) as string).trim();
  return stored.length === 0 ? DEFAULT_BASE_URL : stored;
}

export async function readLocalModelId(p: preferences.Preferences): Promise<string> {
  const stored = (await p.get('local_model_id', DEFAULT_LOCAL_MODEL_ID) as string).trim();
  return stored.length === 0 ? DEFAULT_LOCAL_MODEL_ID : stored;
}
