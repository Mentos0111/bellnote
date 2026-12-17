/**
 * ntfy 后台定时轮询的「排班」（Round 33，对应 Android NtfyBackground 的 15 分钟 JobScheduler 退路）：
 *  - 用官方 WorkScheduler（@kit.BackgroundTasksKit / workScheduler）注册一个周期延迟任务，
 *    到点系统拉起 NtfyWorkAbility（WorkSchedulerExtensionAbility），在 onWorkStart 里调现有 catchUpNtfy；
 *  - 只在「ntfy 开关开着 + 主题非空」时注册；关掉/清空主题时 stopWork；
 *  - repeatCycleTime 见 NTFY_WORK_INTERVAL_MS（测试时临时改短过，最终 15 分钟）；
 *  - 注册失败不抛给 UI：返回 false，并 hilog 记失败（类别，不含主题/正文）。
 */
import { common } from '@kit.AbilityKit';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { isValidNtfyTopic, loadNtfyConfig } from './NtfyReceive';

export const NTFY_WORK_ID: number = 4201;
export const NTFY_WORK_ABILITY: string = 'NtfyWorkAbility';
export const NTFY_BUNDLE_NAME: string = 'com.azure.bellnote';
// 真机实测：系统 startWork 拒绝 repeatCycleTime < 20 分钟（9700005 "The repeatTime must be greater than or equal to 20 minutes"），
// 所以用系统允许的最小值 20 分钟（Android 退路是 15 分钟；这是平台频率限制，已在 REPLICA_STATUS 写明）。
export const NTFY_WORK_INTERVAL_MS: number = 20 * 60 * 1000;

let syncTimer: number = -1;

function workInfo(): workScheduler.WorkInfo {
  return {
    workId: NTFY_WORK_ID,
    bundleName: NTFY_BUNDLE_NAME,
    abilityName: NTFY_WORK_ABILITY,
    networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
    isPersisted: true,
    isRepeat: true,
    repeatCycleTime: NTFY_WORK_INTERVAL_MS
  };
}

/** 注册/取消周期任务；返回是否成功（关掉时 cancel 失败也算成功）。 */
export async function syncNtfyWork(ctx: common.UIAbilityContext): Promise<boolean> {
  let should = false;
  try {
    const cfg = await loadNtfyConfig(ctx);
    should = cfg.enabled && isValidNtfyTopic(cfg.topic.trim());
  } catch (e) {
    should = false;
  }
  // 先看系统里有没有同 workId 的任务（已经注册过的话 isPersisted 会跨重启/重装保留）
  let present = false;
  let obtainOk = false;
  try {
    const all = await workScheduler.obtainAllWorks();
    for (let i = 0; i < all.length; i++) {
      if (all[i].workId === NTFY_WORK_ID) {
        present = true;
        break;
      }
    }
    obtainOk = true;
  } catch (e0) {
    present = false;
  }
  try {
    if (should) {
      // startWork 再调会报 9700005「work has been already added」→ 有同 workId 就当成功
      // （任务参数不随设置变，主题/开关在到时读偏好）。
      if (present) {
        return true;
      }
      workScheduler.startWork(workInfo());
      hilog.info(0x0001, 'BellnoteNtfy', 'ntfy work scheduled id=%{public}d', NTFY_WORK_ID);
      return true;
    } else {
      // 查过且确认没注册 → 不用 stopWork（重复 stop 会报 9700004 The workId do not exist）。
      // 但 obtainAllWorks 抛错时不知道有没有，should=false 仍应尝试 stopWork（兜底取消）。
      if (!present && obtainOk) {
        return true;
      }
      workScheduler.stopWork(workInfo(), true);
      hilog.info(0x0001, 'BellnoteNtfy', 'ntfy work stopped id=%{public}d', NTFY_WORK_ID);
      return true;
    }
  } catch (e2) {
    const be = e2 as BusinessError;
    hilog.warn(0x0001, 'BellnoteNtfy', 'ntfy work schedule failed id=%{public}d code=%{public}d msg=%{public}s',
      NTFY_WORK_ID, be.code ? be.code : -1, be.message ? be.message : '');
    return false;
  }
}

/** 设置改动后（防抖 800ms）再对齐一次排班，避免逐字输入时频繁 startWork。 */
export function requestNtfyWorkSync(ctx: common.UIAbilityContext): void {
  if (syncTimer >= 0) {
    clearTimeout(syncTimer);
  }
  syncTimer = setTimeout(() => {
    syncTimer = -1;
    syncNtfyWork(ctx);
  }, 800);
}

/** 当前系统里有没有我们这条任务（诊断显示用）。 */
export async function queryNtfyWorkRegistered(): Promise<boolean> {
  try {
    const all = await workScheduler.obtainAllWorks();
    for (let i = 0; i < all.length; i++) {
      if (all[i].workId === NTFY_WORK_ID) {
        return true;
      }
    }
    return false;
  } catch (e) {
    return false;
  }
}
