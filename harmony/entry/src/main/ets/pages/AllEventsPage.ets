import { common } from '@kit.AbilityKit';
import {
  AllEventInfo, loadAllCalendarEvents
} from '../data/CalendarStore';
import { TodoItem } from '../model/TodoModel';
import { deleteTodoWithLedger, recoverPendingTodoOps } from '../data/TodoOps';

// Android 3.22.0 AllEventsActivity / AllEventsAdapter / activity_all_events.xml / item_all_event.xml / item_day_header.xml
const WINDOW_BG = '#F7F7F6';
const SURFACE = '#FFFFFF';
const CARD_STROKE = '#E6EDEB';
const PRIMARY = '#1F2321';
const PRIMARY_DARK = '#0E1110';
const TEXT_PRIMARY = '#15181A';
const TEXT_SECONDARY = '#6D7375';
const DANGER = '#C94848';
const ON_PRIMARY = '#FFFFFF';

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
 * 「全部日程」页（Android AllEventsActivity）：读 [-7 天, +120 天] 的日历事件，按天分组，点卡片弹 编辑/删除
 * （非 Bellnote 写的事件还多一项「纳入 Bellnote 管理」——这条依赖本地账本，未做 → 保留选项、点按提示未适配）。
 * 说明：Harmony CalendarKit 的 getAllCalendars 只返回本应用可访问的日历，读不到别家账号日历 → summary 用诚实措辞。
 * 「编辑」复用 Index 的编辑页（onEdit 回调）；返回/保存后会回到「全部日程」并重读。
 */
@Component
export struct AllEventsPage {
  onBack: () => void = () => {
  };
  onEdit: (item: TodoItem) => void = () => {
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
    const minutes = Math.max(0, Math.round((info.endMillis - info.startMillis) / 60000));
    return monthDayClock(info.startMillis) + ' · ' + minutes.toString() + ' 分钟';
  }

  private metaText(info: AllEventInfo): string {
    const source = info.isOwn ? 'Bellnote' : info.calendarName;
    return source + ' · ' + info.calendarName;
  }

  private editEvent(info: AllEventInfo): void {
    const minutes = Math.max(1, Math.round((info.endMillis - info.startMillis) / 60000));
    // 对齐 Android AllEventsActivity.toTodoItem：repeat = NONE
    const item = new TodoItem(info.id, info.title, info.startMillis, minutes, info.note, '不重复');
    this.onEdit(item);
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
        fontColor: DANGER,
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
          // 依赖 TodoStore 本地账本（未移植）→ 保留原选项，点按如实提示
          this.toast('该功能暂未适配');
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
          .fontColor(ON_PRIMARY)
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
  eventCard(info: AllEventInfo) {
    Column() {
      Text(info.title.trim().length > 0 ? info.title : '（无标题）')
        .width('100%')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.spanText(info))
        .width('100%')
        .fontSize(13)
        .fontColor(PRIMARY)
        .margin({ top: 4 })
      Text(this.metaText(info))
        .width('100%')
        .fontSize(12)
        .fontColor(TEXT_SECONDARY)
        .margin({ top: 4 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(SURFACE)
    .borderRadius(15)
    .border({ width: 1, color: CARD_STROKE })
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
          .fontColor(TEXT_SECONDARY)

        if (!this.loading && (this.failed || this.events.length === 0)) {
          Column() {
            Text(this.failed ? '读取日历失败，请稍后重试' : '这段时间没有日程')
              .fontSize(14)
              .fontColor(TEXT_SECONDARY)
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
                    .fontColor(TEXT_SECONDARY)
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
    .backgroundColor(WINDOW_BG)
  }
}
