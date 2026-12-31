/**
 * WorkScheduler 到期回调：系统拉起本 ExtensionAbility → 只读对账一轮。
 *
 * 后台只做：读设置/账本/日历 → 比对 → 写 reconcile_last_at / reconcile_last_summary →（有差异且
 * 通知开 + 系统通知权限有）发通知。**绝不自动修复**：不调 apply*、不写日历、不写账本；
 * 首次基线未建（需要写账本）和 pending 未收尾（需要收尾写盘）都按只读模式 fail-closed：
 * 本轮放弃、不发通知、不改 last_*。读失败/无权限同样不当作一致、不发假通知。
 */
import { WorkSchedulerExtensionAbility, workScheduler } from '@kit.BackgroundTasksKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';
import { runReconcile, ReconcileRunResult } from '../data/ReconcileEngine';
import { notifyReconcileDiff } from './ReconcileNotify';
import { shouldRunScheduledReconcile } from '../model/ReconcileNotifyModel';
import { RECONCILE_WORK_ID } from './ReconcileWorkSchedule';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteReconcile';
const PREFS_NAME = 'bellnote_harmony';

export default class ReconcileWorkAbility extends WorkSchedulerExtensionAbility {
  onWorkStart(work: workScheduler.WorkInfo): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile work start id=%{public}d', work.workId);
    if (work.workId !== RECONCILE_WORK_ID) {
      return;
    }
    const ctx = this.context as Object as common.UIAbilityContext;
    this.runScheduled(ctx).catch((e: Object) => {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work run rejected');
    });
  }

  private async runScheduled(ctx: common.UIAbilityContext): Promise<void> {
    // 本进程可能复用旧 preferences 缓存：先从磁盘重读（与 ntfy 后台同做法）
    try {
      await preferences.removePreferencesFromCache(ctx, { name: PREFS_NAME });
    } catch (e0) {
      // ignore
    }
    let enabled = false;
    let notifyOn = true;
    let privacy = false;
    try {
      const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
      enabled = (await p.get('reconcile_enabled', true)) === true;
      notifyOn = (await p.get('reconcile_notify', true)) === true;
      privacy = (await p.get('privacy_accepted', false)) === true;
    } catch (e1) {
      // 读设置失败：fail-closed，不跑、不写、不发
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work skipped: prefs read failed');
      return;
    }
    if (!shouldRunScheduledReconcile(enabled, privacy)) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile work skipped enabled=%{public}s privacy=%{public}s',
        enabled ? 'true' : 'false', privacy ? 'true' : 'false');
      return;
    }
    let res: ReconcileRunResult;
    try {
      // 后台只读模式：只读日历/账本 + 比对 + 写 last_*；不收尾 pending、不导基线、不修任何日历/账本
      res = await runReconcile(ctx, true);
    } catch (e2) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work run threw');
      return;
    }
    if (!res.ok || res.report === null) {
      // 读失败 / pending 未收尾 / 基线未建 / 与前台互斥未拿到：不当作一致、不发假通知
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile work not ok error=%{public}s', res.error);
      return;
    }
    const report = res.report;
    hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile work done local=%{public}d calendar=%{public}d diffs=%{public}d',
      report.localCount, report.calendarCount, report.diffs.length);
    if (report.diffs.length === 0) {
      return;
    }
    const sent = await notifyReconcileDiff(report, notifyOn);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile work notify sent=%{public}s', sent ? 'true' : 'false');
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile work stop id=%{public}d', work.workId);
  }
}
