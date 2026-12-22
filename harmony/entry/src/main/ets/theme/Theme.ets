/**
 * 配色主题 + 明暗（Android 3.22.0 蓝本，round 21–22）。
 *
 * 色值来源（逐条照抄，不自创）：
 *  - `app/src/main/res/values/themes_palettes.xml` 六套 ThemeOverlay.Bellnote.*（浅色）
 *  - `app/src/main/res/values-night/themes_palettes.xml` 六套 ThemeOverlay.Bellnote.*（深色）
 *  - `ThemeManager.kt` palettes：ink「墨黑（默认）」/ indigo「靛蓝」/ teal「青绿」/ sand「暖沙」/ pink「胭脂」/ sakura「樱粉」
 *  - `ThemeManager.kt` nightModes：system「跟随系统」/ light「浅色」/ dark「深色」
 *  - `Prefs.kt`：键 `theme_palette`（默认 ink）与 `theme_mode`（默认 system）
 *  - `SettingsActivity.setupThemeSpinner`：选中写 Prefs.theme → scheduleLauncherIcon → toast「已换成「<label>」」→ recreate
 *  - `SettingsActivity.setupThemeModeSpinner`：选中写 Prefs.theme_mode → applyNightMode → toast「外观：<label>」
 *
 * 换肤方式：页面颜色读 `T.<字段>`；Index 用 `bellnoteThemeEpoch` 奇偶分支整套重建（≈ AppCompat recreate）。
 * 每个主题都有浅/深两份；当前 = 选中的 palette × 当前生效的 dark（明暗=跟随系统时跟 configuration.colorMode）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteTheme';

export const THEME_PREF_FILE = 'bellnote_harmony';
/** Android Prefs.kt KEY_THEME_MODE，同名同默认值。 */
export const THEME_KEY = 'theme_mode';
/** Android Prefs.kt KEY_THEME（theme_palette），默认 "ink"。 */
export const THEME_PALETTE_KEY = 'theme_palette';
/** AppStorage 里的换肤信号：值每变一次，Index 就把当前页面整套重建一次（对齐 Android recreate）。 */
export const THEME_EPOCH_KEY = 'bellnoteThemeEpoch';

export const THEME_MODE_SYSTEM = 'system';
export const THEME_MODE_LIGHT = 'light';
export const THEME_MODE_DARK = 'dark';

export const THEME_PALETTE_DEFAULT = 'ink';

/** Android ThemeManager.palettes（顺序、id、显示名逐字照抄）。 */
export class PaletteDef {
  id: string = '';
  label: string = '';

  constructor(id: string, label: string) {
    this.id = id;
    this.label = label;
  }
}

export const PALETTES: PaletteDef[] = [
  new PaletteDef('ink', '墨黑（默认）'),
  new PaletteDef('indigo', '靛蓝'),
  new PaletteDef('teal', '青绿'),
  new PaletteDef('sand', '暖沙'),
  new PaletteDef('pink', '胭脂'),
  new PaletteDef('sakura', '樱粉')
];

/** 页面实际读取的颜色表；Theme 切换时会被原地改值，重建后的页面读到新值。 */
export class ThemeColors {
  /** 这套颜色来自哪套 palette 的哪一色（"ink" 等；供 Theme 判断是否变了）。 */
  id: string = 'ink';
  /** 当前是否深色（供图标等非颜色逻辑判断）。 */
  dark: boolean = false;

  // ---- ThemeOverlay.Bellnote.*（values / values-night）----
  primary: string = '#1F2321';
  primaryDark: string = '#0E1110';
  onPrimary: string = '#FFFFFF';
  accent: string = '#9A7B2E';
  windowBg: string = '#F7F7F6';
  /** bg_input / bg_button_tonal / bg_status_pill 的底色。 */
  surface: string = '#FFFFFF';
  /** bg_card / bg_card_active / bg_card_on / bg_dialog 的底色（bnCard）。 */
  card: string = '#FFFFFF';
  /** bg_input / bg_button_tonal 的描边（bnCardStroke）。 */
  cardStroke: string = '#E5E6E5';
  /** bg_card / bg_card_on / bg_dialog 的描边（bnCardEdge）。 */
  cardEdge: string = '#E5E6E5';
  divider: string = '#EDEEED';
  textPrimary: string = '#15181A';
  textSecondary: string = '#6D7375';
  chipBg: string = '#F0F1F0';
  iconBg: string = '#F2F3F2';
  danger: string = '#C94848';
  ok: string = '#34B37E';
  warn: string = '#E8A33C';
  muted: string = '#9AA5A0';
  navBg: string = '#FFFFFF';
  ripple: string = '#2E1F2321';

  // ---- 由上面的颜色派生（与原 Harmony 浅色写死值一一对应）----
  /** primary 的 00/24/33 透明层（原 #001F2321 / #241F2321 / #331F2321）。 */
  primary00: string = '#001F2321';
  primary24: string = '#241F2321';
  primary33: string = '#331F2321';
  /** textPrimary 的 33 透明层（原 #3315181A 抽屉阴影）。 */
  textPrimary33: string = '#3315181A';
  /** chipBg 的 00 透明层（原 #00F0F1F0 引导页渐变起点）。 */
  chipBg00: string = '#00F0F1F0';
  /** ActionBar 标题/返回箭头：Android 是 DayNight.DarkActionBar（深底浅字），各套都是白字。 */
  actionBarText: string = '#FFFFFF';
  /** 宽屏左右分界线（Harmony 宽屏适配用的 #D2DBD7；深色/其它主题取该主题 cardStroke）。 */
  wideDivider: string = '#D2DBD7';
}

// 每行 21 段：id | primary | primaryDark | onPrimary | accent | windowBg | surface | card |
//   cardStroke | cardEdge | divider | textPrimary | textSecondary | chipBg | iconBg | danger |
//   ok | warn | muted | navBg | ripple(ARGB)   —— 全部逐字从 themes_palettes.xml 取值。
const DAY_ROWS: string[] = [
  'ink|1F2321|0E1110|FFFFFF|9A7B2E|F7F7F6|FFFFFF|FFFFFF|E5E6E5|E5E6E5|EDEEED|15181A|6D7375|F0F1F0|F2F3F2|C94848|34B37E|E8A33C|9AA5A0|FFFFFF|2E1F2321',
  'indigo|2F55C9|1E3A8C|FFFFFF|E0A100|F6F8FD|FFFFFF|FFFFFF|E4E9F5|E4E9F5|EBEFF8|111A2E|6A7590|EDF1FC|F1F4FB|C94848|34B37E|E8A33C|9AA5A0|FFFFFF|2E2F55C9',
  'teal|0E7C6B|0A5A4D|FFFFFF|F59E0B|F6F9F8|FFFFFF|FFFFFF|E6EDEB|E6EDEB|EDF2F0|0F1A17|6B7B76|ECF6F3|F1F5F4|C94848|34B37E|E8A33C|9AA5A0|FFFFFF|2E0E7C6B',
  'sand|B2603A|8A4527|FFFFFF|3F7D6E|FBF6F0|FFFCF8|FFFDFA|EFE3D6|EFE3D6|F3E9DE|2A1F16|7C6A5B|F7EADF|F5EDE4|C94848|34B37E|E8A33C|9AA5A0|FFFCF8|2EB2603A',
  'pink|C41E3A|8E0F26|FFFFFF|D79A3C|FDF6F8|FFFFFF|FFFFFF|F3E1E8|F3E1E8|F7ECF1|241419|7C6670|FCEDF1|FAF0F3|C94848|34B37E|E8A33C|9AA5A0|FFFFFF|2EC41E3A',
  'sakura|F48FB1|D9558C|3B1522|C24B70|FFF7FA|FFFFFF|FFFFFF|F9D6E5|FFFFFF|FBEAF2|2B171D|7E6670|FDF0F6|FCF2F6|C94848|34B37E|E8A33C|9AA5A0|FFFFFF|2EF48FB1',
];

const NIGHT_ROWS: string[] = [
  'ink|E8EAE9|2A2E2C|111413|D9B65A|0A0B0B|141616|181A1A|2A2D2D|2A2D2D|212323|ECEEED|9AA0A0|242626|1E2020|FF8A8A|58D6A2|F2C066|6B7672|131515|38ECEEED',
  'indigo|7C9BFF|172452|0A1024|FFC94D|0A0D14|12151F|141826|232A3B|232A3B|1C2230|E7ECF7|93A0BD|1B2440|1A2133|FF8A8A|58D6A2|F2C066|6B7672|0E1220|38E7ECF7',
  'teal|3FCBAB|0B3A33|06231C|F7B23B|0B100F|121917|141C1A|222C29|222C29|1D2724|E9F2EF|8FA39C|1A2A26|1A2422|FF8A8A|58D6A2|F2C066|6B7672|101715|38E9F2EF',
  'sand|E0956B|4A2A1B|2A1408|6FBFA8|100C09|191310|1E1713|33281F|33281F|271F19|F3EAE1|AC9A8A|2E2118|241C16|FF8A8A|58D6A2|F2C066|6B7672|14100C|38F3EAE1',
  'pink|FF8397|6E1F2A|2A0E14|F2B65C|120A0D|1A1115|1E1418|33202A|33202A|271720|F4E7EC|B79AA5|2E1B22|24181E|FF8A8A|58D6A2|F2C066|6B7672|150D11|38F4E7EC',
  'sakura|F7B0CA|6B3550|33141E|EFB27E|140F12|1C1519|20181D|362830|362830|291F24|F6E9EE|BEA3AD|2E2128|261C22|FF8A8A|58D6A2|F2C066|6B7672|171114|38F6E9EE',
];

function alpha(hex: string, a: string): string {
  // hex 形如 '#RRGGBB'，拼成 '#AARRGGBB'
  return '#' + a + hex.substring(1);
}

function makeColors(row: string, dark: boolean): ThemeColors {
  const p: string[] = row.split('|');
  const c: ThemeColors = new ThemeColors();
  c.id = p[0];
  c.dark = dark;
  c.primary = '#' + p[1];
  c.primaryDark = '#' + p[2];
  c.onPrimary = '#' + p[3];
  c.accent = '#' + p[4];
  c.windowBg = '#' + p[5];
  c.surface = '#' + p[6];
  c.card = '#' + p[7];
  c.cardStroke = '#' + p[8];
  c.cardEdge = '#' + p[9];
  c.divider = '#' + p[10];
  c.textPrimary = '#' + p[11];
  c.textSecondary = '#' + p[12];
  c.chipBg = '#' + p[13];
  c.iconBg = '#' + p[14];
  c.danger = '#' + p[15];
  c.ok = '#' + p[16];
  c.warn = '#' + p[17];
  c.muted = '#' + p[18];
  c.navBg = '#' + p[19];
  c.ripple = '#' + p[20];
  c.primary00 = alpha(c.primary, '00');
  c.primary24 = alpha(c.primary, '24');
  c.primary33 = alpha(c.primary, '33');
  c.textPrimary33 = alpha(c.textPrimary, '33');
  c.chipBg00 = alpha(c.chipBg, '00');
  c.actionBarText = '#FFFFFF';
  if (dark) {
    c.wideDivider = c.cardStroke;
  } else {
    c.wideDivider = p[0] === 'ink' ? '#D2DBD7' : c.cardStroke;
  }
  return c;
}

const PALETTE_DAY: ThemeColors[] = [];
const PALETTE_NIGHT: ThemeColors[] = [];

for (let i = 0; i < DAY_ROWS.length; i++) {
  PALETTE_DAY.push(makeColors(DAY_ROWS[i], false));
}
for (let i = 0; i < NIGHT_ROWS.length; i++) {
  PALETTE_NIGHT.push(makeColors(NIGHT_ROWS[i], true));
}

function findColors(id: string, dark: boolean): ThemeColors {
  const arr: ThemeColors[] = dark ? PALETTE_NIGHT : PALETTE_DAY;
  for (let i = 0; i < arr.length; i++) {
    if (arr[i].id === id) {
      return arr[i];
    }
  }
  return arr[0];
}

/** 把 src 的颜色（含派生透明色）拷进可变的 dst。 */
function copyColors(dst: ThemeColors, src: ThemeColors): void {
  dst.id = src.id;
  dst.dark = src.dark;
  dst.primary = src.primary;
  dst.primaryDark = src.primaryDark;
  dst.onPrimary = src.onPrimary;
  dst.accent = src.accent;
  dst.windowBg = src.windowBg;
  dst.surface = src.surface;
  dst.card = src.card;
  dst.cardStroke = src.cardStroke;
  dst.cardEdge = src.cardEdge;
  dst.divider = src.divider;
  dst.textPrimary = src.textPrimary;
  dst.textSecondary = src.textSecondary;
  dst.chipBg = src.chipBg;
  dst.iconBg = src.iconBg;
  dst.danger = src.danger;
  dst.ok = src.ok;
  dst.warn = src.warn;
  dst.muted = src.muted;
  dst.navBg = src.navBg;
  dst.ripple = src.ripple;
  dst.primary00 = src.primary00;
  dst.primary24 = src.primary24;
  dst.primary33 = src.primary33;
  dst.textPrimary33 = src.textPrimary33;
  dst.chipBg00 = src.chipBg00;
  dst.wideDivider = src.wideDivider;
  dst.actionBarText = src.actionBarText;
}

class ThemeRuntime {
  mode: string = THEME_MODE_SYSTEM;
  palette: string = THEME_PALETTE_DEFAULT;
  colors: ThemeColors = makeColors(DAY_ROWS[0], false);
  epoch: number = 0;
  booted: boolean = false;
}

const RT: ThemeRuntime = new ThemeRuntime();

/** 页面读这个对象（不是常量）：Theme 切换时字段原地更新。 */
export const T: ThemeColors = RT.colors;

/** Android ThemeManager.nightModes 原文案。 */
export function nightModeLabel(mode: string): string {
  if (mode === THEME_MODE_LIGHT) {
    return '浅色';
  }
  if (mode === THEME_MODE_DARK) {
    return '深色';
  }
  return '跟随系统';
}

/** 非法/空值按 Android Prefs.themeMode 的 `ifBlank { "system" }` 思路退回默认。 */
export function normalizeThemeMode(value: string): string {
  if (value === THEME_MODE_LIGHT || value === THEME_MODE_DARK) {
    return value;
  }
  return THEME_MODE_SYSTEM;
}

/** Android ThemeManager.labelOf：找不到就回第一套「墨黑（默认）」。 */
export function themePaletteLabel(id: string): string {
  for (let i = 0; i < PALETTES.length; i++) {
    if (PALETTES[i].id === id) {
      return PALETTES[i].label;
    }
  }
  return PALETTES[0].label;
}

/** 非法/空值按 Android Prefs.theme 的 `ifBlank { "ink" }` 与 labelOf 的兜底退回墨黑。 */
export function normalizeThemePalette(value: string): string {
  for (let i = 0; i < PALETTES.length; i++) {
    if (PALETTES[i].id === value) {
      return value;
    }
  }
  return THEME_PALETTE_DEFAULT;
}

function bumpEpoch(): void {
  RT.epoch = RT.epoch + 1;
  try {
    AppStorage.setOrCreate<number>(THEME_EPOCH_KEY, RT.epoch);
  } catch (e) {
    // 极早期（还没有 UI）也可能调用；页面加载后会读到 RT.epoch 的当前值
  }
}

function isDarkConfig(colorMode: number | undefined): boolean {
  return colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
}

/** 套用 palette × dark 的目标组合；只有 id 或 dark 真的变了才通知页面重建。 */
function applyColors(target: ThemeColors): void {
  if (RT.colors.id === target.id && RT.colors.dark === target.dark) {
    return;
  }
  copyColors(RT.colors, target);
  bumpEpoch();
  hilog.info(LOG_DOMAIN, LOG_TAG, 'apply palette=%{public}s dark=%{public}s epoch=%{public}d',
    target.id, target.dark ? 'true' : 'false', RT.epoch);
}

/** 设置生效深浅（保持当前 palette）；palette 未变、深浅也未变时什么也不做。 */
function setEffective(dark: boolean): void {
  applyColors(findColors(RT.palette, dark));
}

/** 当前系统（或应用）配置是不是深色。 */
function configDark(ctx: common.UIAbilityContext): boolean {
  try {
    return isDarkConfig(ctx.config.colorMode);
  } catch (e) {
    return false;
  }
}

function logMode(where: string, ctx: common.UIAbilityContext): void {
  try {
    hilog.info(LOG_DOMAIN, LOG_TAG,
      '%{public}s mode=%{public}s palette=%{public}s configColorMode=%{public}d dark=%{public}s',
      where, RT.mode, RT.palette, ctx.config.colorMode as number, RT.colors.dark ? 'true' : 'false');
  } catch (e) {
    // ignore
  }
}

/** EntryAbility.onCreate 调一次：同步读 Preferences 的 theme_mode + theme_palette + 当前配置的 colorMode，首帧前定好颜色。 */
export function bootTheme(ctx: common.UIAbilityContext): void {
  let mode: string = THEME_MODE_SYSTEM;
  let palette: string = THEME_PALETTE_DEFAULT;
  try {
    const p = preferences.getPreferencesSync(ctx, { name: THEME_PREF_FILE });
    mode = normalizeThemeMode(p.getSync(THEME_KEY, THEME_MODE_SYSTEM) as string);
    palette = normalizeThemePalette(p.getSync(THEME_PALETTE_KEY, THEME_PALETTE_DEFAULT) as string);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'read theme prefs failed');
  }
  RT.mode = mode;
  RT.palette = palette;
  RT.booted = true;
  let dark = false;
  if (mode === THEME_MODE_DARK) {
    dark = true;
  } else if (mode === THEME_MODE_LIGHT) {
    dark = false;
  } else {
    dark = configDark(ctx);
  }
  // 强制深/浅时把应用级色彩模式也设上（系统弹窗、系统控件跟着变）；跟随系统交还系统。
  try {
    if (mode === THEME_MODE_DARK) {
      ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } else if (mode === THEME_MODE_LIGHT) {
      ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
    } else {
      ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    }
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'boot setColorMode failed');
  }
  setEffective(dark);
  logMode('boot', ctx);
  applySystemBars(ctx);
}

/** 设置里选「明暗」：立即套用（Android setupThemeModeSpinner：写 theme_mode → applyNightMode → toast）。 */
export function setThemeMode(ctx: common.UIAbilityContext, mode: string): void {
  const m = normalizeThemeMode(mode);
  RT.mode = m;
  try {
    if (m === THEME_MODE_DARK) {
      ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } else if (m === THEME_MODE_LIGHT) {
      ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
    } else {
      ctx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    }
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'setColorMode failed');
  }
  if (m === THEME_MODE_DARK) {
    setEffective(true);
  } else if (m === THEME_MODE_LIGHT) {
    setEffective(false);
  } else {
    // 跟随系统：先按当前拿得到的配置走；应用级 colorMode 刚还回系统时若还没刷新，
    // onConfigurationUpdate / 下面的延时复查会把最终状态对齐。
    setEffective(configDark(ctx));
    setTimeout(() => {
      if (RT.mode === THEME_MODE_SYSTEM) {
        setEffective(configDark(ctx));
      }
    }, 300);
  }
  logMode('set', ctx);
  applySystemBars(ctx);
}

/**
 * 设置里选「配色主题」：立即套用（Android setupThemeSpinner：写 theme_palette → scheduleLauncherIcon → toast → recreate）。
 * 当前深浅不变：palette 的浅/深两份里取当前生效的那一份。
 * 没有做桌面图标换色（Harmony 没有 Android activity-alias 那套）。
 */
export function setThemePalette(ctx: common.UIAbilityContext, id: string): void {
  RT.palette = normalizeThemePalette(id);
  setEffective(RT.colors.dark);
  hilog.info(LOG_DOMAIN, LOG_TAG, 'set palette=%{public}s dark=%{public}s epoch=%{public}d',
    RT.palette, RT.colors.dark ? 'true' : 'false', RT.epoch);
  applySystemBars(ctx);
}

/** EntryAbility.onConfigurationUpdate：系统/应用配置变化。 */
export function onConfigurationUpdate(colorMode: number): void {
  hilog.info(LOG_DOMAIN, LOG_TAG, 'config update colorMode=%{public}d mode=%{public}s palette=%{public}s',
    colorMode, RT.mode, RT.palette);
  if (RT.mode === THEME_MODE_SYSTEM) {
    if (colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
      setEffective(true);
    } else if (colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
      setEffective(false);
    }
  }
}

/** EntryAbility.onForeground：应用在后台时系统切换了深浅，这里再对齐一次。 */
export function refreshFromContext(ctx: common.UIAbilityContext): void {
  if (RT.mode === THEME_MODE_SYSTEM) {
    setEffective(configDark(ctx));
  }
  logMode('foreground', ctx);
  applySystemBars(ctx);
}

/** 状态栏/导航栏内容颜色跟着深浅走（浅色底用深字，深色底用浅字），底色=页面底色。 */
export function applySystemBars(ctx: common.UIAbilityContext): void {
  const dark = RT.colors.dark;
  const bg = RT.colors.windowBg;
  hilog.info(LOG_DOMAIN, LOG_TAG, 'bars request dark=%{public}s bg=%{public}s', dark ? 'true' : 'false', bg);
  try {
    window.getLastWindow(ctx).then((win: window.Window) => {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'bars got window');
      try {
        // 全面屏手势导航条区域不吃 navigationBarColor，露的是窗口底色：一并设成页面底色。
        win.setWindowBackgroundColor(bg);
        hilog.info(LOG_DOMAIN, LOG_TAG, 'window background set %{public}s', bg);
        win.setWindowSystemBarProperties({
          statusBarColor: bg,
          statusBarContentColor: dark ? '#FFFFFF' : '#000000',
          navigationBarColor: bg,
          navigationBarContentColor: dark ? '#FFFFFF' : '#000000'
        }).then(() => {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'bars set ok dark=%{public}s', dark ? 'true' : 'false');
        }).catch((e: Object) => {
          hilog.error(LOG_DOMAIN, LOG_TAG, 'setWindowSystemBarProperties failed %{public}s', JSON.stringify(e));
        });
      } catch (e) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'setWindowSystemBarProperties throw');
      }
    }).catch((e: Object) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'getLastWindow failed %{public}s', JSON.stringify(e));
    });
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'applySystemBars throw');
  }
}
