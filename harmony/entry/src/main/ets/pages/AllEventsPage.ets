import { T } from '../theme/Theme';
import { common } from '@kit.AbilityKit';
import {
  AllEventInfo, loadAllCalendarEvents
} from '../data/CalendarStore';
import { TodoItem } from '../model/TodoModel';
import { adoptEventWithLedger, deleteTodoWithLedger, recoverPendingTodoOps } from '../data/TodoOps';
import { MAX_NOTE_CHARS, MAX_TITLE_CHARS } from '../sync/SyncModels';

// Android 3.22.0 AllEventsActivity / AllEventsAdapter / activity_all_events.xml / item_all_event.xml / item_day_header.xml

const DAY_WEEK = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];

function pad2(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

/** TimeFormat.monthDay = "MM-dd HH:mm"。 */
function monthDayClock(millis: number): string {
  const d = new Date(millis);
  return pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}

function dayKeyOf(millis: number): string {
  const d = new Date(millis);
  return d.getFullYear().toString() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate());
}

/** TimeFormat.dayLabel（全部日程版）：今天 / 明天 / 后天 / M 月 d 日 周X（过去的日期也显示日期，不是“已过期”）。 */
function allEventsDayLabel(millis: number, now: number): string {
  const d = new Date(millis);
  const t = new Date(now);
  const todayStart = new Date(t.getFullYear(), t.getMonth(), t.getDate()).getTime();
  const dayStart = new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const diff = Math.round((dayStart - todayStart) / 86400000);
  if (diff === 0) {
    return '今天';
  }
  if (diff === 1) {
    return '明天';
  }
  if (diff === 2) {
    return '后天';
  }
  return (d.getMonth() + 1).toString() + ' 月 ' + d.getDate().toString() + ' 日 ' + DAY_WEEK[d.getDay()];
}

class AllEventRow {
  key: string = '';
  isHeader: boolean = false;
  label: string = '';
  info: AllEventInfo | null = null;

  constructor(key: string, isHeader: boolean, label: string, info: AllEventInfo | null) {
    this.key = key;
    this.isHeader = isHeader;
    this.label = label;
    this.info = info;
  }
}

/**
 * 「全部日程」页（Android AllEventsActivity）：读 [-7 天, +120 天] 的日历事件，按天分组，点卡片弹
 * 编辑 / 纳入 Bellnote 管理（非 Bellnote 写的事件）/ 删除。
 * 说明：Harmony CalendarKit 的 getAllCalendars 只返回本应用可访问的日历，读不到别家账号日历 → summary 用诚实措辞。
 * 「编辑」复用 Index 的编辑页（onEdit 回调）；返回/保存后会回到「全部日程」并重读。
 */
@Component
export struct AllEventsPage {
  onBack: () => void = () => {
  };
  onEdit: (item: TodoItem) => void = () => {
  };
  /** 纳入 Bellnote 管理成功（只写了账本、没动日历）后通知首页按合并口径重读。 */
  onAdopted: () => void = () => {
  };
  @State loading: boolean = true;
  @State failed: boolean = false;
  @State events: AllEventInfo[] = [];

  aboutToAppear(): void {
    this.reload();
  }

  private async reload(): Promise<void> {
    this.loading = true;
    this.failed = false;
    const ctx = getContext(this) as common.UIAbilityContext;
    const now = Date.now();
    const r = await loadAllCalendarEvents(ctx, now - 7 * 86400000, now + 120 * 86400000);
    if (r.ok) {
      this.events = r.items;
    } else {
      this.events = [];
      this.failed = true;
    }
    this.loading = false;
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  private summaryText(): string {
    if (this.loading) {
      return '正在读取手机日历…';
    }
    if (this.failed) {
      return '读取日历失败，请稍后重试';
    }
    // Android 原文是「来自手机所有日历」；Harmony 只能读本应用可访问的日历，这里如实改写
    return '共 ' + this.events.length.toString() + ' 条 · 来自 Bellnote 可访问的日历';
  }

  private rows(): AllEventRow[] {
    const now = Date.now();
    const sorted: AllEventInfo[] = this.events.slice();
    sorted.sort((a: AllEventInfo, b: AllEventInfo) => a.startMillis - b.startMillis);
    const out: AllEventRow[] = [];
    let lastKey = '';
    for (let i = 0; i < sorted.length; i++) {
      const ev = sorted[i];
      const key = dayKeyOf(ev.startMillis);
      if (key !== lastKey) {
        out.push(new AllEventRow('h-' + key, true, allEventsDayLabel(ev.startMillis, now), null));
        lastKey = key;
      }
      out.push(new AllEventRow('e-' + ev.id, false, '', ev));
    }
    return out;
  }

  private spanText(info: AllEventInfo): string {
    if (info.allDay) {
      return '全天';
    }
    const minutes = Math.max(0, Math.floor((info.endMillis - info.startMillis) / 60000));
    return monthDayClock(info.startMillis) + ' · ' + minutes.toString() + ' 分钟';
  }

  private metaText(info: AllEventInfo): string {
    const source = info.isOwn ? 'Bellnote' : info.calendarName;
    return source + ' · ' + info.calendarName;
  }

  private editEvent(info: AllEventInfo): void {
    // 管理日历（3.22.4）：编辑预填保留这条日程的重复规则与全天属性；时长与首页/对账同一口径（floor，至少 1 分钟）。
    const minutes = Math.max(1, Math.floor((info.endMillis - info.startMillis) / 60000));
    const item = new TodoItem(info.id, info.title, info.startMillis, minutes, info.note, info.repeat, info.allDay);
    this.onEdit(item);
  }

  /**
   * 纳入 Bellnote 管理（对齐 Android AllEventsActivity.adopt）：把事件按字段记进本地账本
   * （source='baseline'）；纳入这一步不改日历内容，之后归 Bellnote 管。同步冲突未选 / 同步状态读不出 / 待分配 / 无权限 /
   * 内容超限时拒绝并提示，不写入。
   */
  private async adoptEvent(info: AllEventInfo): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const minutes = Math.max(1, Math.floor((info.endMillis - info.startMillis) / 60000));
    // 管理日历（3.22.4）：重复规则与全天属性原样记进账本，否则对账会误报、点修复还会把原日程改坏。
    const item = new TodoItem(info.id, info.title, info.startMillis, minutes, info.note, info.repeat, info.allDay);
    const r = await adoptEventWithLedger(ctx, item);
    if (r.ok) {
      this.toast('已纳入管理：' + info.title);
      this.onAdopted();
      await this.reload();
      return;
    }
    this.toast(this.adoptDeniedText(r.error));
  }

  /** 纳入被拒原因（对齐 Android 「没纳入：」+ SyncWriteGuard.describe 的文案口径）。 */
  private adoptDeniedText(code: string): string {
    if (code === 'conflict-pending') {
      return '没纳入：这条待办有同步冲突还没选，先用「跨设备同步 → 处理冲突」选一个版本';
    }
    if (code === 'sync-state-unreadable') {
      return '没纳入：同步状态读不出来，已拒绝这次纳入；请到「跨设备同步」检查一下';
    }
    if (code === 'pending-role') {
      return '没纳入：已加入空间、等域主分配角色后才能查看和编辑事项';
    }
    if (code === 'no-permission') {
      return '没纳入：这条事项是别的设备创建的：成员只能改自己创建的事项；需要修改请联系域主或管理者';
    }
    if (code === 'invalid-content') {
      return '没纳入：这条待办的数据不符合同步限制（标题最多 ' + MAX_TITLE_CHARS.toString() + ' 字、备注最多 ' +
        MAX_NOTE_CHARS.toString() + ' 字），这次没有保存';
    }
    return '没纳入：本地清单读写失败，请稍后重试';
  }

  private async deleteEvent(info: AllEventInfo): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    // 与首页一致：上一轮没写完的 pending 先收尾，没收完不删新的
    const rec = await recoverPendingTodoOps(ctx);
    if (!rec.ok || rec.remaining > 0) {
      this.toast('上次的修改还没收尾，稍后再试');
      await this.reload();
      return;
    }
    // 可恢复删除（对齐 Android AllEventsActivity: store.markDeletedByEventIds）：日历删成功、账本没删成功要报失败
    const r = await deleteTodoWithLedger(ctx, info.id, true);
    if (r.ok) {
      this.toast('已删除');
    } else if (r.error === 'conflict-pending') {
      this.toast('这条待办有同步冲突还没选，先用「跨设备同步 → 处理冲突」选一个版本');
    } else if (r.error === 'sync-state-unreadable') {
      this.toast('同步状态读不出来，已拒绝这次删除；请到「跨设备同步」检查一下');
    } else if (r.calendarWritten) {
      this.toast('日历已删除，但本地清单没删掉，稍后再试');
    } else {
      this.toast('删除失败');
    }
    await this.reload();
  }

  private confirmDelete(info: AllEventInfo): void {
    const title = info.title.trim().length > 0 ? info.title : '（无标题）';
    AlertDialog.show({
      title: '删除日程',
      message: '删除「' + title + '」？手机日历里的这条会被删掉。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: T.danger,
        action: () => {
          this.deleteEvent(info);
        }
      }
    });
  }

  private openActions(info: AllEventInfo): void {
    const title = info.title.trim().length > 0 ? info.title : '（无标题）';
    const sheets: SheetInfo[] = [];
    sheets.push({
      title: '编辑',
      action: () => {
        this.editEvent(info);
      }
    });
    if (!info.isOwn) {
      sheets.push({
        title: '纳入 Bellnote 管理',
        action: () => {
          this.adoptEvent(info);
        }
      });
    }
    sheets.push({
      title: '删除',
      action: () => {
        this.confirmDelete(info);
      }
    });
    ActionSheet.show({
      title: title,
      message: '',
      sheets: sheets,
      autoCancel: true,
      cancel: () => {
      }
    });
  }

  @Builder
  allEventsTopBar() {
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

      Text('全部日程')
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
  eventCard(info: AllEventInfo) {
    Column() {
      Text(info.title.trim().length > 0 ? info.title : '（无标题）')
        .width('100%')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.textPrimary)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.spanText(info))
        .width('100%')
        .fontSize(13)
        .fontColor(T.primary)
        .margin({ top: 4 })
      Text(this.metaText(info))
        .width('100%')
        .fontSize(12)
        .fontColor(T.textSecondary)
        .margin({ top: 4 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(T.card)
    .borderRadius(15)
    .border({ width: 1, color: T.cardEdge })
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 10 })
    .onClick(() => {
      this.openActions(info);
    })
  }

  build() {
    Column() {
      this.allEventsTopBar()
      Column() {
        Text(this.summaryText())
          .width('100%')
          .fontSize(13)
          .fontColor(T.textSecondary)

        if (!this.loading && (this.failed || this.events.length === 0)) {
          Column() {
            Text(this.failed ? '读取日历失败，请稍后重试' : '这段时间没有日程')
              .fontSize(14)
              .fontColor(T.textSecondary)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else {
          List() {
            ForEach(this.rows(), (row: AllEventRow) => {
              ListItem() {
                if (row.isHeader) {
                  Text(row.label)
                    .width('100%')
                    .fontSize(11)
                    .fontColor(T.textSecondary)
                    .letterSpacing(0.88)
                    .padding({ left: 4, top: 20, bottom: 8 })
                } else {
                  this.eventCard(row.info as AllEventInfo)
                }
              }
            }, (row: AllEventRow) => row.key)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ top: 8, bottom: 16 })
          .scrollBar(BarState.Auto)
        }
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
