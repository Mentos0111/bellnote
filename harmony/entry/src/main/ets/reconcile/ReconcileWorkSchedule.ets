/**
 * 定时对账后台任务「排班」（对齐 Android ReconcileScheduler.sync / ReconcileReceiver 的 WorkScheduler 版）：
 *  - 用官方 WorkScheduler 注册周期任务（workId 4202，和 ntfy 的 4201 区分），到点系统拉起
 *    ReconcileWorkAbility 跑一轮只读对账；
 *  - 开关关 → stopWork；开着且周期变了 → stopWork 后按新周期 startWork（改间隔要重排）；
 *  - 读设置失败 → 不排（fail-closed），不按默认「开」排；失败只 hilog，返回是否达到期望状态；
 *  - 周期下限：WorkScheduler 实测最小 20 分钟（15 分钟会被系统拒绝）。15 分钟档实际按 20 分钟排，
 *    设置页的选项文字不改，页面另有平台下限说明。
 */
import { common } from '@kit.AbilityKit';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import {
  normalizeReconcileInterval, RECONCILE_ENABLED_KEY, RECONCILE_INTERVAL_KEY, reconcileWorkCycleMs
} from '../model/ReconcileSettings';

export const RECONCILE_WORK_ID: number = 4202;
export const RECONCILE_WORK_ABILITY: string = 'ReconcileWorkAbility';
export const RECONCILE_BUNDLE_NAME: string = 'com.azure.bellnote';
const PREFS_NAME = 'bellnote_harmony';
const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteReconcile';

let syncTimer: number = -1;

function workInfo(intervalMinutes: number): workScheduler.WorkInfo {
  return {
    workId: RECONCILE_WORK_ID,
    bundleName: RECONCILE_BUNDLE_NAME,
    abilityName: RECONCILE_WORK_ABILITY,
    isPersisted: true,
    isRepeat: true,
    repeatCycleTime: reconcileWorkCycleMs(intervalMinutes)
  };
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

class ReconcileWorkPrefs {
  ok: boolean = false;
  enabled: boolean = true;
  interval: number = 30;
}

async function readWorkPrefs(ctx: common.UIAbilityContext): Promise<ReconcileWorkPrefs> {
  const out = new ReconcileWorkPrefs();
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
    const enabledRaw = await p.get(RECONCILE_ENABLED_KEY, true);
    if (typeof enabledRaw !== 'boolean') {
      // 存储类型不对也算读失败（不能把坏值当「已关」去注销任务）
      out.ok = false;
      return out;
    }
    out.enabled = enabledRaw as boolean;
    const intervalRaw = await p.get(RECONCILE_INTERVAL_KEY, 30);
    if (typeof intervalRaw !== 'number') {
      out.ok = false;
      return out;
    }
    out.interval = normalizeReconcileInterval(intervalRaw as number);
    out.ok = true;
  } catch (e) {
    out.ok = false;
  }
  return out;
}

/**
 * 注册/注销/重排定时对账；返回是否达到期望状态（关掉时确认已不存在也算成功）。
 * B1 返工：读设置失败 ≠ 定时对账已关——任何 obtainAllWorks/stopWork/startWork 之前直接返回 false，
 * 既有 4202 任务原样保留不动（不能因一次 I/O 抖动/偏好损坏静默注销用户没关的任务，也不能报成功）。
 */
export async function syncReconcileWork(ctx: common.UIAbilityContext): Promise<boolean> {
  const prefs = await readWorkPrefs(ctx);
  if (!prefs.ok) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work prefs read failed; keep existing work unchanged');
    return false;
  }
  const should = prefs.enabled;
  const desired = workInfo(prefs.interval);
  let present: workScheduler.WorkInfo | null = null;
  let obtainOk = false;
  try {
    const all = await workScheduler.obtainAllWorks();
    for (let i = 0; i < all.length; i++) {
      if (all[i].workId === RECONCILE_WORK_ID) {
        present = all[i];
        break;
      }
    }
    obtainOk = true;
  } catch (e0) {
    present = null;
  }
  try {
    if (should) {
      if (present !== null) {
        const curCycle: number = present.repeatCycleTime !== undefined ? present.repeatCycleTime : -1;
        if (curCycle === desired.repeatCycleTime && present.isRepeat === true) {
          return true;
        }
        // 间隔改了：先撤掉旧任务再按新周期重排（startWork 对同 workId 会报 already added）
        try {
          workScheduler.stopWork(present, true);
        } catch (eStop) {
          const bs = eStop as BusinessError;
          if (bs.code !== 9700004) {
            hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work stop-before-reschedule failed code=%{public}d',
              bs.code ? bs.code : -1);
          }
        }
        await sleep(120);
      }
      let started = false;
      let lastCode = -1;
      for (let tries = 0; tries < 3 && !started; tries++) {
        try {
          workScheduler.startWork(desired);
          started = true;
        } catch (eStart) {
          const bs = eStart as BusinessError;
          lastCode = bs.code ? bs.code : -1;
          if (lastCode === 9700005) {
            // 刚 stop 还没落完时可能报 already added：再撤一次、稍等重试
            try {
              workScheduler.stopWork(desired, true);
            } catch (eStop2) {
              // ignore
            }
            await sleep(200);
          } else {
            break;
          }
        }
      }
      if (started) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile work scheduled id=%{public}d minutes=%{public}d',
          RECONCILE_WORK_ID, Math.floor(desired.repeatCycleTime ? desired.repeatCycleTime / 60000 : 0));
        return true;
      }
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work start failed code=%{public}d', lastCode);
      return false;
    } else {
      // 查过且确认没注册 → 不用 stopWork（重复 stop 会报 9700004）
      if (present === null && obtainOk) {
        return true;
      }
      try {
        workScheduler.stopWork(present !== null ? present : desired, true);
      } catch (eStop3) {
        const bs = eStop3 as BusinessError;
        if (bs.code === 9700004) {
          return true; // 已经不在了 = 达到「注销」的期望状态
        }
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work stop failed code=%{public}d', bs.code ? bs.code : -1);
        return false;
      }
      hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile work stopped id=%{public}d', RECONCILE_WORK_ID);
      return true;
    }
  } catch (e2) {
    const be = e2 as BusinessError;
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work schedule failed id=%{public}d code=%{public}d msg=%{public}s',
      RECONCILE_WORK_ID, be.code ? be.code : -1, be.message ? be.message : '');
    return false;
  }
}

/** 启动 / 回前台时（防抖 800ms）按当前设置补注册或注销，参考 ntfy 同步做法。 */
export function requestReconcileWorkSync(ctx: common.UIAbilityContext): void {
  if (syncTimer >= 0) {
    clearTimeout(syncTimer);
  }
  syncTimer = setTimeout(() => {
    syncTimer = -1;
    syncReconcileWork(ctx);
  }, 800);
}

/** 当前系统里有没有我们这条任务（诊断/自检用）。 */
export async function queryReconcileWorkRegistered(): Promise<boolean> {
  try {
    const all = await workScheduler.obtainAllWorks();
    for (let i = 0; i < all.length; i++) {
      if (all[i].workId === RECONCILE_WORK_ID) {
        return true;
      }
    }
    return false;
  } catch (e) {
    return false;
  }
}
