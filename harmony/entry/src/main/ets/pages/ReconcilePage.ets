import { T } from '../theme/Theme';
/**
 * 「日历对账」页 —— Android 3.22.0 ReconcileActivity + activity_reconcile.xml + item_diff.xml 的对照复刻。
 *
 * 比较的是两份真实数据：Preferences 里的本地账本（todo_ledger）vs 系统日历里本应用写进去的事件。
 * 读失败（日历 / 账本）一律不当成「日历没有」，不给出修复按钮；所有修复都要手动点、点后重新读两边再报告。
 * 本页做手动对账与手动修复；定时对账与差异通知由后台 WorkScheduler（reconcile/ReconcileWorkAbility）走
 * ReconcileEngine.runReconcile 的只读模式，后台绝不自动修复；差异通知点击后会路由到本页。
 */
import { common } from '@kit.AbilityKit';
import { requestAutoSync } from '../sync/SyncAuto';
import { hasCalendarAccess } from '../data/CalendarStore';
import {
  applyChanged, applyExtra, applyMissing, applyRemoved, RepairResult, runReconcile
} from '../data/ReconcileEngine';
import {
  DIFF_CHANGED, DIFF_EXTRA, DIFF_MISSING, DIFF_REMOVED, DiffItem, diffBadge, diffColor, diffInk, ReconcileReport
} from '../model/ReconcileModel';
import { fullTime } from '../model/TodoModel';

// Android 3.22.0 values/colors.xml（Ink 浅色主题）+ bg_card / bg_button_tonal

@Component
export struct ReconcilePage {
  @State summary: string = '清单 0 条 · 日历 0 条';
  @State detail: string = '正在对账…';
  @State emptyText: string = '正在对账…';
  @State diffs: DiffItem[] = [];
  @State busy: boolean = false;
  onBack: () => void = () => {
  };
  private lastReport: ReconcileReport | null = null;

  aboutToAppear(): void {
    this.refresh();
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  private hasKind(kind: number): boolean {
    for (let i = 0; i < this.diffs.length; i++) {
      if (this.diffs[i].kind === kind) {
        return true;
      }
    }
    return false;
  }

  private enabledFor(kind: number): boolean {
    return !this.busy && this.hasKind(kind);
  }

  private targetsOf(kind: number): DiffItem[] {
    const out: DiffItem[] = [];
    for (let i = 0; i < this.diffs.length; i++) {
      if (this.diffs[i].kind === kind) {
        out.push(this.diffs[i]);
      }
    }
    return out;
  }

  private render(report: ReconcileReport): void {
    this.lastReport = report;
    this.summary = '清单 ' + report.localCount.toString() + ' 条 · 日历 ' + report.calendarCount.toString() + ' 条';
    const lines: string[] = [];
    lines.push(report.consistent() ? '一致 ✅ 没有发现差异' : '差异：' + report.summary());
    if (report.baselineImported > 0) {
      lines.push('首次对账：已把日历里现有 ' + report.baselineImported.toString() + ' 条待办收进本地清单当基线');
    }
    if (report.checkedAt > 0) {
      lines.push('刚对完 · ' + fullTime(report.checkedAt));
    }
    this.detail = lines.join('\n');
    this.diffs = report.diffs.slice();
    this.emptyText = report.diffs.length === 0 ? '日历和待办清单完全对得上，不用管' : '';
  }

  /** 读失败态：清空旧差异/旧按钮（绝不能拿旧差异去修或删）。 */
  private clearOnFailure(detail: string): void {
    this.lastReport = null;
    this.summary = '对账失败';
    this.diffs = [];
    this.emptyText = '';
    this.detail = detail;
  }

  private errorText(code: string): string {
    if (code === 'ledger') {
      return '对账失败：读账本出错了，稍后再点一次';
    }
    if (code === 'pending') {
      return '对账失败：上次的修改还没记进本地清单，稍后再点一次';
    }
    if (code === 'baseline') {
      return '对账失败：读本地记录出错了，稍后再点一次';
    }
    if (code === 'busy') {
      return '对账失败：有一轮对账或补查还在进行，稍后再点一次';
    }
    return '对账失败：读日历出错了，稍后再点一次';
  }

  /**
   * 查权限（只查不弹框）→ 读日历/账本 → 首次基线导入 → 比对 → 渲染。
   * 返回 null 表示这一轮没跑成（状态已切到失败/缺权限态，按钮不可用）。
   */
  private async reconcileAndRender(): Promise<ReconcileReport | null> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const granted = await hasCalendarAccess(ctx);
    if (!granted) {
      // Android ReconcileActivity.refresh 的缺权限态：不给旧差异、不给修复按钮
      this.lastReport = null;
      this.summary = '读不到日历';
      this.detail = '先给日历读写权限，再回来对账';
      this.emptyText = '缺少日历权限';
      this.diffs = [];
      return null;
    }
    this.detail = '正在对账…';
    const res = await runReconcile(ctx);
    if (!res.ok || res.report === null) {
      this.clearOnFailure(this.errorText(res.error));
      return null;
    }
    this.render(res.report);
    return res.report;
  }

  /** 重新对账。 */
  private async refresh(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.reconcileAndRender();
    } catch (e) {
      this.clearOnFailure('对账失败：读日历出错了，稍后再点一次');
    } finally {
      this.busy = false;
    }
  }

  /**
   * 修复：点之前先重新对账（不用点击前缓存的旧差异），只修这一轮新算出来的同类差异。
   * 部分失败按 done/failed 如实提示。
   */
  private async repair(label: string, kind: number): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    let targets: DiffItem[] = [];
    let result: RepairResult | null = null;
    let threw = false;
    try {
      let report: ReconcileReport | null = null;
      try {
        report = await this.reconcileAndRender();
      } catch (e) {
        this.clearOnFailure('对账失败：读日历出错了，稍后再点一次');
        report = null;
      }
      if (report === null) {
        this.toast('对账失败，先不修复');
        return;
      }
      // reconcileAndRender 刚把 this.diffs 换成最新一轮的差异 → 用最新目标，不用旧缓存
      targets = this.targetsOf(kind);
      if (targets.length === 0) {
        this.toast('没有要处理的条目');
        return;
      }
      this.detail = '正在处理 ' + targets.length.toString() + ' 条…';
      const ctx = getContext(this) as common.UIAbilityContext;
      if (kind === DIFF_MISSING) {
        result = await applyMissing(ctx, targets);
      } else if (kind === DIFF_EXTRA) {
        result = await applyExtra(ctx, targets);
      } else if (kind === DIFF_CHANGED) {
        result = await applyChanged(ctx, targets);
      } else if (kind === DIFF_REMOVED) {
        result = await applyRemoved(ctx, targets);
      }
    } catch (e) {
      threw = true;
    } finally {
      this.busy = false;
    }
    if (result !== null && result.done > 0) {
      requestAutoSync();
    }
    if (threw || result === null) {
      this.toast(label + ' 失败：没有改完，稍后再点一次');
    } else if (result.error === 'conflict-pending') {
      this.toast('有同步冲突待处理，先到「跨设备同步 → 处理冲突」选版本再修复（本次 ' +
        result.done.toString() + ' 条成功 / ' + result.failed.toString() + ' 条被拒）');
    } else if (result.failed > 0 || result.error.length > 0) {
      this.toast(label + ' ' + result.done.toString() + ' 条，失败 ' + result.failed.toString() + ' 条');
    } else {
      this.toast(label + ' ' + result.done.toString() + ' 条');
    }
    await this.refresh();
  }

  // ---------------- 原版基础样式（activity_reconcile.xml / item_diff.xml / BtnTonal） ----------------

  @Builder
  topBar() {
    Row() {
      Row() {
        Text('←')
          .fontSize(26)
          .fontColor(T.actionBarText)
      }
      .width(44)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.onBack();
      })

      Text('日历对账')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.actionBarText)
        .margin({ left: 4 })
      Blank()
    }
    .width('100%')
    .height(56)
    .backgroundColor(T.primaryDark)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  summaryCard() {
    Column() {
      Text(this.summary)
        .width('100%')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.textPrimary)
      Text(this.detail)
        .width('100%')
        .fontSize(13)
        .lineHeight(19)
        .fontColor(T.textSecondary)
        .margin({ top: 4 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(T.card)
    .borderRadius(15)
    .border({ width: 1, color: T.cardEdge })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  refreshButton() {
    Button('重新对账', { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.primary)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .margin({ top: 10 })
      .opacity(this.busy ? 0.4 : 1)
      .onClick(() => {
        if (this.busy) {
          return;
        }
        this.refresh();
      })
  }

  @Builder
  purgeButton() {
    Button('清掉已删', { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.primary)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .padding({ left: 4, right: 4 })
      .margin({ bottom: 8 })
      .opacity(this.enabledFor(DIFF_REMOVED) ? 1 : 0.4)
      .onClick(() => {
        if (!this.enabledFor(DIFF_REMOVED)) {
          return;
        }
        this.repair('已从清单移除', DIFF_REMOVED);
      })
  }

  @Builder
  repairButton(label: string, toastLabel: string, kind: number) {
    Button(label, { type: ButtonType.Normal })
      .layoutWeight(1)
      .height(44)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.primary)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .padding({ left: 4, right: 4 })
      .opacity(this.enabledFor(kind) ? 1 : 0.4)
      .onClick(() => {
        if (!this.enabledFor(kind)) {
          return;
        }
        this.repair(toastLabel, kind);
      })
  }

  @Builder
  diffCard(item: DiffItem) {
    Column() {
      Row() {
        Text(diffBadge(item.kind))
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(diffInk(item.kind))
          .padding({ left: 7, right: 7, top: 1, bottom: 2 })
          .backgroundColor(diffColor(item.kind))
          .borderRadius(4)
        Text(item.title)
          .layoutWeight(1)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
          .margin({ left: 8 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(fullTime(item.startMillis))
        .width('100%')
        .fontSize(13)
        .fontColor(diffColor(item.kind))
        .margin({ top: 4 })

      Text(item.detail)
        .width('100%')
        .fontSize(13)
        .fontColor(T.textSecondary)
        .margin({ top: 4 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(T.card)
    .borderRadius(15)
    .border({ width: 1, color: T.cardEdge })
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 8 })
  }

  build() {
    Column() {
      this.topBar()
      Column() {
        this.summaryCard()

        this.refreshButton()

        if (this.diffs.length > 0) {
          List() {
            ForEach(this.diffs, (item: DiffItem, index: number) => {
              ListItem() {
                this.diffCard(item)
              }
            }, (item: DiffItem, index: number) => item.kind.toString() + '|' + item.startMillis.toString() + '|' +
            item.title + '|' + item.detail + '|' + index.toString())
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ top: 10, bottom: 10 })
          .scrollBar(BarState.Off)
        } else {
          Column() {
            if (this.emptyText.length > 0) {
              Text(this.emptyText)
                .width('100%')
                .fontSize(14)
                .fontColor(T.textSecondary)
                .textAlign(TextAlign.Center)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        }

        Row() {
          this.repairButton('补齐缺失', '已补齐', DIFF_MISSING)
          this.repairButton('清理多余', '已清理', DIFF_EXTRA)
          this.repairButton('修正不一致', '已修正', DIFF_CHANGED)
        }
        .width('100%')
        .padding({ bottom: 4 })

        this.purgeButton()
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 14, right: 14, top: 12 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(T.windowBg)
  }
}
