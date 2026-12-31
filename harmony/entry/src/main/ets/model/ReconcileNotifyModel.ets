/**
 * 对账差异通知的纯文案/判定（对齐 Android ReconcileRunner.notifyDiff、ReconcileReceiver 的开关判定）：
 *  - 标题「日历和待办清单对不上：<summary>」；
 *  - 正文首行「清单 N 条 · 日历 M 条」，前 5 条「〔徽章〕标题　说明」，超过 5 条才加
 *    「…还有 N 条，点开看全部」，末行「点这里去补齐或清理」；
 *  - 开关/权限/本轮成功/确有差异四个条件全满足才发（一致不发、读失败不发）。
 */
import { DiffItem, diffBadge } from './ReconcileModel';

export const RECONCILE_NOTIFY_ID: number = 1002;

/** 通知标题（Android ReconcileRunner 原文）。 */
export function reconcileNotifyTitle(summary: string): string {
  return '日历和待办清单对不上：' + summary;
}

/** 通知正文（Android ReconcileRunner.notifyDiff 原文）。 */
export function reconcileNotifyBody(localCount: number, calendarCount: number, diffs: DiffItem[]): string {
  const lines: string[] = [];
  lines.push('清单 ' + localCount.toString() + ' 条 · 日历 ' + calendarCount.toString() + ' 条');
  const take = diffs.length < 5 ? diffs.length : 5;
  for (let i = 0; i < take; i++) {
    const diff = diffs[i];
    lines.push('〔' + diffBadge(diff.kind) + '〕' + diff.title + '　' + diff.detail);
  }
  const rest = diffs.length - 5;
  if (rest > 0) {
    lines.push('…还有 ' + rest.toString() + ' 条，点开看全部');
  }
  lines.push('点这里去补齐或清理');
  return lines.join('\n');
}

/** 后台到期该不该跑：定时对账开关开 + 已同意隐私（读设置失败由调用方按 false 处理）。 */
export function shouldRunScheduledReconcile(enabled: boolean, privacyAccepted: boolean): boolean {
  return enabled && privacyAccepted;
}

/** 该不该发差异通知：通知开关开 + 系统通知权限有 + 本轮对账成功 + 确有差异（一致不发）。 */
export function shouldNotifyReconcile(notifyOn: boolean, permissionEnabled: boolean, runOk: boolean,
  diffCount: number): boolean {
  return notifyOn && permissionEnabled && runOk && diffCount > 0;
}
