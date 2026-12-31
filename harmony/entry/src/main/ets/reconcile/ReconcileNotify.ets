/**
 * 对账差异通知（对齐 Android ReconcileRunner.notifyDiff）：
 *  - 通知开关关 / 系统通知权限没有 / 没有差异 → 不发；
 *  - 标题「日历和待办清单对不上：<summary>」+ 长文本正文；
 *  - 点击用 wantAgent 打开 EntryAbility（带参数 bellnoteOpen=reconcile），页面路由到「日历对账」；
 *  - 发布失败只 hilog、返回 false，不伪造成功；日志不含待办标题/备注正文。
 */
import { Want, WantAgent, wantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ReconcileReport } from '../model/ReconcileModel';
import {
  RECONCILE_NOTIFY_ID, reconcileNotifyBody, reconcileNotifyTitle, shouldNotifyReconcile
} from '../model/ReconcileNotifyModel';
import { OPEN_TARGET_RECONCILE } from '../model/OpenTarget';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteReconcile';
const BUNDLE_NAME = 'com.azure.bellnote';

export async function notifyReconcileDiff(report: ReconcileReport, notifyOn: boolean): Promise<boolean> {
  let permission = false;
  try {
    permission = await notificationManager.isNotificationEnabled();
  } catch (e) {
    permission = false;
  }
  if (!shouldNotifyReconcile(notifyOn, permission, true, report.diffs.length)) {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile notify skipped notifyOn=%{public}s permission=%{public}s diffs=%{public}d',
      notifyOn ? 'true' : 'false', permission ? 'true' : 'false', report.diffs.length);
    return false;
  }
  try {
    const want: Want = {
      bundleName: BUNDLE_NAME,
      abilityName: 'EntryAbility',
      parameters: { 'bellnoteOpen': OPEN_TARGET_RECONCILE }
    };
    const info: wantAgent.WantAgentInfo = {
      wants: [want],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    const agent: WantAgent = await wantAgent.getWantAgent(info);
    const summary = report.summary();
    const title = reconcileNotifyTitle(summary);
    const body = reconcileNotifyBody(report.localCount, report.calendarCount, report.diffs);
    const request: notificationManager.NotificationRequest = {
      id: RECONCILE_NOTIFY_ID,
      notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_LONG_TEXT,
        longText: {
          title: title,
          text: summary,
          longText: body,
          briefText: summary,
          expandedTitle: title
        }
      },
      wantAgent: agent,
      tapDismissed: true
    };
    await notificationManager.publish(request);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile notify published diffs=%{public}d', report.diffs.length);
    return true;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'reconcile notify publish failed');
    return false;
  }
}
