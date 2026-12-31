/**
 * 定时对账的纯设置逻辑（对齐 Android Prefs.kt / SettingsActivity.setupIntervalSpinner / intervalLabel）：
 *  - 偏好键名与安卓同名：reconcile_enabled / reconcile_interval / reconcile_notify；
 *  - 默认开、默认 30 分钟、最小 15 分钟；
 *  - 预设 15/30/45/60/90/120/180/1440，当前值不在列表里时补进去（不动用户已有设置）；
 *  - 标签照安卓：每天一次（N 天）/ N 小时 / N 分钟；
 *  - 后台调度（WorkScheduler）周期下限 20 分钟（API 26 实测）：选 15 分钟时选项文字不变、实际按 20 分钟排。
 */

export const RECONCILE_ENABLED_KEY: string = 'reconcile_enabled';
export const RECONCILE_INTERVAL_KEY: string = 'reconcile_interval';
export const RECONCILE_NOTIFY_KEY: string = 'reconcile_notify';
export const DEFAULT_RECONCILE_INTERVAL: number = 30;
export const MIN_RECONCILE_INTERVAL: number = 15;
export const RECONCILE_INTERVAL_PRESETS: number[] = [15, 30, 45, 60, 90, 120, 180, 1440];
/** WorkScheduler 周期下限（API 26 实测 20 分钟；系统拒绝更短的周期）。 */
export const RECONCILE_WORK_MIN_MINUTES: number = 20;

/** 读到的值 → 有效间隔：非有限数回退 30；向下取整；不低于 15（对齐 Prefs.reconcileInterval 的 coerceAtLeast）。 */
export function normalizeReconcileInterval(raw: number): number {
  if (typeof raw !== 'number' || !Number.isFinite(raw)) {
    return DEFAULT_RECONCILE_INTERVAL;
  }
  const minutes = Math.floor(raw);
  return minutes < MIN_RECONCILE_INTERVAL ? MIN_RECONCILE_INTERVAL : minutes;
}

/** 选项列表：预设 + 当前值（去重、升序）。 */
export function reconcileIntervalOptions(current: number): number[] {
  const out: number[] = RECONCILE_INTERVAL_PRESETS.slice();
  if (out.indexOf(current) < 0) {
    out.push(current);
  }
  out.sort((a: number, b: number) => a - b);
  return out;
}

/** 标签（SettingsActivity.intervalLabel 原文案）。 */
export function reconcileIntervalLabel(minutes: number): string {
  if (minutes >= 1440 && minutes % 1440 === 0) {
    return '每天一次（' + (minutes / 1440).toString() + ' 天）';
  }
  if (minutes >= 60 && minutes % 60 === 0) {
    return (minutes / 60).toString() + ' 小时';
  }
  return minutes.toString() + ' 分钟';
}

/** 实际后台调度周期（分钟）：系统 WorkScheduler 下限 20，选 15 分钟时按 20 分钟排。 */
export function reconcileWorkMinutes(interval: number): number {
  const normalized = normalizeReconcileInterval(interval);
  return normalized < RECONCILE_WORK_MIN_MINUTES ? RECONCILE_WORK_MIN_MINUTES : normalized;
}

/** 实际后台调度周期（毫秒）。 */
export function reconcileWorkCycleMs(interval: number): number {
  return reconcileWorkMinutes(interval) * 60 * 1000;
}
