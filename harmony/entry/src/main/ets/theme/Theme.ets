/**
 * 明暗主题（Android 3.22.0 蓝本）。
 *
 * 色值来源（逐条照抄，不自创）：
 *  - `app/src/main/res/values/themes_palettes.xml` 的 `ThemeOverlay.Bellnote.Ink`（默认配色「墨黑（默认）」的浅色）
 *  - `app/src/main/res/values-night/themes_palettes.xml` 的 `ThemeOverlay.Bellnote.Ink`（深色）
 *  - `ThemeManager.kt`：nightModes = system「跟随系统」/ light「浅色」/ dark「深色」，applyNightMode 立即生效并重建页面
 *  - `Prefs.kt`：键 `theme_mode`，默认 `system`
 *  - `StatusColors`/`colors.xml` 的语义色在 Ink overlay 中已有同名（ok/warn/danger/muted），这里取 overlay 的值
 *
 * 换肤方式：页面里原来写死的颜色常量换成读 `T.<字段>`；所有页面在 Index 里由 `bellnoteThemeEpoch`
 * 的奇偶分支整套重建（相当于 Android AppCompat 的 recreate），重建时重新读取当前调色板。
 *
 * 「跟随系统」：读 `UIAbilityContext.config.colorMode`；EntryAbility.onConfigurationUpdate 收到系统
 * 深浅切换后调用 onConfigurationUpdate()，仅在 theme_mode=system 时生效。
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
/** AppStorage 里的换肤信号：值每变一次，Index 就把当前页面整套重建一次（对齐 Android recreate）。 */
export const THEME_EPOCH_KEY = 'bellnoteThemeEpoch';

export const THEME_MODE_SYSTEM = 'system';
export const THEME_MODE_LIGHT = 'light';
export const THEME_MODE_DARK = 'dark';

/** 页面实际读取的颜色表；Theme 切换时会被原地改值，重建后的页面读到新值。 */
export class ThemeColors {
  // ---- ThemeOverlay.Bellnote.Ink（values / values-night）----
  primary: string = '#1F2321';
  primaryDark: string = '#0E1110';
  onPrimary: string = '#FFFFFF';
  accent: string = '#9A7B2E';
  windowBg: string = '#F7F7F6';
  surface: string = '#FFFFFF';
  card: string = '#FFFFFF';
  cardStroke: string = '#E5E6E5';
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
  /** ActionBar 标题/返回箭头：Android 是 DayNight.DarkActionBar（深底浅字），两套都白。 */
  actionBarText: string = '#FFFFFF';
  /** 宽屏左右分界线（Harmony 宽屏适配用的 #D2DBD7；深色取 cardStroke 同值）。 */
  wideDivider: string = '#D2DBD7';
  /** 当前是否深色（供图标等非颜色逻辑判断）。 */
  dark: boolean = false;
}

/** 浅色：ThemeOverlay.Bellnote.Ink（values/themes_palettes.xml 第 72–93 行）。 */
function buildDay(): ThemeColors {
  const c = new ThemeColors();
  c.primary = '#1F2321';
  c.primaryDark = '#0E1110';
  c.onPrimary = '#FFFFFF';
  c.accent = '#9A7B2E';
  c.windowBg = '#F7F7F6';
  c.surface = '#FFFFFF';
  c.card = '#FFFFFF';
  c.cardStroke = '#E5E6E5';
  c.divider = '#EDEEED';
  c.textPrimary = '#15181A';
  c.textSecondary = '#6D7375';
  c.chipBg = '#F0F1F0';
  c.iconBg = '#F2F3F2';
  c.danger = '#C94848';
  c.ok = '#34B37E';
  c.warn = '#E8A33C';
  c.muted = '#9AA5A0';
  c.navBg = '#FFFFFF';
  c.ripple = '#2E1F2321';
  c.wideDivider = '#D2DBD7';
  c.actionBarText = '#FFFFFF';
  c.dark = false;
  return c;
}

/** 深色：values-night/themes_palettes.xml 的 ThemeOverlay.Bellnote.Ink。 */
function buildNight(): ThemeColors {
  const c = new ThemeColors();
  c.primary = '#E8EAE9';
  c.primaryDark = '#2A2E2C';
  c.onPrimary = '#111413';
  c.accent = '#D9B65A';
  c.windowBg = '#0A0B0B';
  c.surface = '#141616';
  c.card = '#181A1A';
  c.cardStroke = '#2A2D2D';
  c.divider = '#212323';
  c.textPrimary = '#ECEEED';
  c.textSecondary = '#9AA0A0';
  c.chipBg = '#242626';
  c.iconBg = '#1E2020';
  c.danger = '#FF8A8A';
  c.ok = '#58D6A2';
  c.warn = '#F2C066';
  c.muted = '#6B7672';
  c.navBg = '#131515';
  c.ripple = '#38ECEEED';
  c.wideDivider = '#2A2D2D';
  c.actionBarText = '#FFFFFF';
  c.dark = true;
  return c;
}

const DAY: ThemeColors = buildDay();
const NIGHT: ThemeColors = buildNight();

function alpha(hex: string, a: string): string {
  // hex 形如 '#RRGGBB'，拼成 '#AARRGGBB'
  return '#' + a + hex.substring(1);
}

/** 把 src 的颜色（含派生透明色）拷进可变的 dst。 */
function copyColors(dst: ThemeColors, src: ThemeColors): void {
  dst.primary = src.primary;
  dst.primaryDark = src.primaryDark;
  dst.onPrimary = src.onPrimary;
  dst.accent = src.accent;
  dst.windowBg = src.windowBg;
  dst.surface = src.surface;
  dst.card = src.card;
  dst.cardStroke = src.cardStroke;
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
  dst.wideDivider = src.wideDivider;
  dst.actionBarText = src.actionBarText;
  dst.primary00 = alpha(src.primary, '00');
  dst.primary24 = alpha(src.primary, '24');
  dst.primary33 = alpha(src.primary, '33');
  dst.textPrimary33 = alpha(src.textPrimary, '33');
  dst.chipBg00 = alpha(src.chipBg, '00');
  dst.dark = src.dark;
}

class ThemeRuntime {
  mode: string = THEME_MODE_SYSTEM;
  colors: ThemeColors = buildDay();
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

/** 设置生效深浅；只有真的变了才通知页面重建。 */
function setEffective(dark: boolean): void {
  if (RT.colors.dark === dark) {
    return;
  }
  copyColors(RT.colors, dark ? NIGHT : DAY);
  bumpEpoch();
  hilog.info(LOG_DOMAIN, LOG_TAG, 'effective dark=%{public}s epoch=%{public}d', dark ? 'true' : 'false',
    RT.epoch);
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
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s mode=%{public}s configColorMode=%{public}d dark=%{public}s',
      where, RT.mode, ctx.config.colorMode as number, RT.colors.dark ? 'true' : 'false');
  } catch (e) {
    // ignore
  }
}

/** EntryAbility.onCreate 调一次：同步读 Preferences 的 theme_mode + 当前配置的 colorMode，首帧前就定好颜色。 */
export function bootTheme(ctx: common.UIAbilityContext): void {
  let mode: string = THEME_MODE_SYSTEM;
  try {
    const p = preferences.getPreferencesSync(ctx, { name: THEME_PREF_FILE });
    mode = normalizeThemeMode(p.getSync(THEME_KEY, THEME_MODE_SYSTEM) as string);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'read theme_mode failed');
  }
  RT.mode = mode;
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

/** EntryAbility.onConfigurationUpdate：系统/应用配置变化。 */
export function onConfigurationUpdate(colorMode: number): void {
  hilog.info(LOG_DOMAIN, LOG_TAG, 'config update colorMode=%{public}d mode=%{public}s', colorMode, RT.mode);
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
