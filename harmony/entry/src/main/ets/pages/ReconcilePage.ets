/**
 * 「日历对账」页 —— Android 3.22.0 ReconcileActivity + activity_reconcile.xml + item_diff.xml 的对照复刻。
 *
 * 比较的是两份真实数据：Preferences 里的本地账本（todo_ledger）vs 系统日历里本应用写进去的事件。
 * 读失败（日历 / 账本）一律不当成「日历没有」，不给出修复按钮；所有修复都要手动点、点后重新读两边再报告。
 * 鸿蒙未做跨设备同步 / 定时对账 / 差异通知（本页只做手动对账）。
 */
import { common } from '@kit.AbilityKit';
import { hasCalendarAccess } from '../data/CalendarStore';
import {
  applyChanged, applyExtra, applyMissing, applyRemoved, runReconcile
} from '../data/ReconcileEngine';
import {
  DIFF_CHANGED, DIFF_EXTRA, DIFF_MISSING, DIFF_REMOVED, DiffItem, diffBadge, diffColor, ReconcileReport
} from '../model/ReconcileModel';
import { fullTime } from '../model/TodoModel';

// Android 3.22.0 values/colors.xml（Ink 浅色主题）+ bg_card / bg_button_tonal
const WINDOW_BG = '#F7F7F6';
const SURFACE = '#FFFFFF';
const CARD_STROKE = '#E6EDEB';
const PRIMARY = '#1F2321';
const PRIMARY_DARK = '#0E1110';
const TEXT_PRIMARY = '#15181A';
const TEXT_SECONDARY = '#6D7375';
const ON_PRIMARY = '#FFFFFF';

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

  /** 重新对账：先查权限（只查不弹框）→ 读日历/账本 → 首次基线导入 → 比对 → 渲染。 */
  private async refresh(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const granted = await hasCalendarAccess(ctx);
      if (!granted) {
        // Android ReconcileActivity.refresh 的缺权限态：不给旧差异、不给修复按钮
        this.lastReport = null;
        this.summary = '读不到日历';
        this.detail = '先给日历读写权限，再回来对账';
        this.emptyText = '缺少日历权限';
        this.diffs = [];
        return;
      }
      this.detail = '正在对账…';
      const res = await runReconcile(ctx);
      if (!res.ok || res.report === null) {
        // 读失败：不保留旧差异/旧按钮，更不能当「日历没有」去修或删
        this.lastReport = null;
        this.diffs = [];
        this.emptyText = '';
        this.detail = res.error === 'ledger'
          ? '对账失败：读账本出错了，稍后再点一次'
          : '对账失败：读日历出错了，稍后再点一次';
        return;
      }
      this.render(res.report);
    } catch (e) {
      this.lastReport = null;
      this.diffs = [];
      this.emptyText = '';
      this.detail = '对账失败：读日历出错了，稍后再点一次';
    } finally {
      this.busy = false;
    }
  }

  private async repair(label: string, kind: number): Promise<void> {
    if (this.busy) {
      return;
    }
    const targets = this.targetsOf(kind);
    if (targets.length === 0) {
      this.toast('没有要处理的条目');
      return;
    }
    this.busy = true;
    this.detail = '正在处理 ' + targets.length.toString() + ' 条…';
    let done = -1;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      if (kind === DIFF_MISSING) {
        done = await applyMissing(ctx, targets);
      } else if (kind === DIFF_EXTRA) {
        done = await applyExtra(ctx, targets);
      } else if (kind === DIFF_CHANGED) {
        done = await applyChanged(ctx, targets);
      } else if (kind === DIFF_REMOVED) {
        done = await applyRemoved(ctx, targets);
      }
    } catch (e) {
      done = -1;
    }
    this.busy = false;
    if (done < 0) {
      this.toast(label + ' 失败：没有改完，稍后再点一次');
    } else {
      this.toast(label + ' ' + done.toString() + ' 条');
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
          .fontColor(ON_PRIMARY)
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
        .fontColor(ON_PRIMARY)
        .margin({ left: 4 })
      Blank()
    }
    .width('100%')
    .height(56)
    .backgroundColor(PRIMARY_DARK)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  summaryCard() {
    Column() {
      Text(this.summary)
        .width('100%')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)
      Text(this.detail)
        .width('100%')
        .fontSize(13)
        .lineHeight(19)
        .fontColor(TEXT_SECONDARY)
        .margin({ top: 4 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(SURFACE)
    .borderRadius(15)
    .border({ width: 1, color: CARD_STROKE })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  refreshButton() {
    Button('重新对账', { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor(PRIMARY)
      .backgroundColor(SURFACE)
      .borderRadius(16)
      .border({ width: 1, color: CARD_STROKE })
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
      .fontColor(PRIMARY)
      .backgroundColor(SURFACE)
      .borderRadius(16)
      .border({ width: 1, color: CARD_STROKE })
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
      .fontColor(PRIMARY)
      .backgroundColor(SURFACE)
      .borderRadius(16)
      .border({ width: 1, color: CARD_STROKE })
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
          .fontColor(ON_PRIMARY)
          .padding({ left: 7, right: 7, top: 1, bottom: 2 })
          .backgroundColor(diffColor(item.kind))
          .borderRadius(4)
        Text(item.title)
          .layoutWeight(1)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(TEXT_PRIMARY)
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
        .fontColor(TEXT_SECONDARY)
        .margin({ top: 4 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(SURFACE)
    .borderRadius(15)
    .border({ width: 1, color: CARD_STROKE })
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
                .fontColor(TEXT_SECONDARY)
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
    .backgroundColor(WINDOW_BG)
  }
}
