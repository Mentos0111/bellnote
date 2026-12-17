/**
 * WorkScheduler 的延迟任务回调（Round 33）：系统到点拉起本 ExtensionAbility → 调现有 catchUpNtfy（与手动「立即补查」
 * 同一个引擎：单飞、去重、游标条件推进、失败如实摘要）。结果写 last_summary（NtfyPage「上次补查」下次打开可见），
 * 不弹任何窗口/toast（对齐 Android NtfyPollJob 只 Log）。
 */
import { WorkSchedulerExtensionAbility, workScheduler } from '@kit.BackgroundTasksKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { catchUpNtfy, NtfyCatchUpResult } from './NtfyReceive';
import { NTFY_WORK_ID } from './NtfyWorkSchedule';

export default class NtfyWorkAbility extends WorkSchedulerExtensionAbility {
  onWorkStart(work: workScheduler.WorkInfo): void {
    hilog.info(0x0001, 'BellnoteNtfy', 'ntfy work start id=%{public}d', work.workId);
    if (work.workId !== NTFY_WORK_ID) {
      return;
    }
    const ctx = this.context as Object as common.UIAbilityContext;
    try {
      catchUpNtfy(ctx).then((r: NtfyCatchUpResult) => {
        hilog.info(0x0001, 'BellnoteNtfy', 'ntfy work done ok=%{public}d skipped=%{public}d fetched=%{public}d wrote=%{public}d dropped=%{public}d',
          r.ok ? 1 : 0, r.skipped ? 1 : 0, r.fetched, r.wrote, r.dropped);
      }).catch((e: Object) => {
        hilog.warn(0x0001, 'BellnoteNtfy', 'ntfy work catch failed');
      });
    } catch (e) {
      hilog.warn(0x0001, 'BellnoteNtfy', 'ntfy work start failed');
    }
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    hilog.info(0x0001, 'BellnoteNtfy', 'ntfy work stop id=%{public}d', work.workId);
  }
}
