/**
 * 处理同步冲突页（Android 3.22.0 SyncConflictActivity.kt + activity_sync_conflict.xml + item_sync_version.xml 的 ArkUI 移植）。
 * 同一件事的并发版本按「版本 A / 版本 B …」逐个整条列出（不合并字段）；选定前什么都不改；
 * 选一个并确认后才生成覆盖所有旧分支的新版本并写回本机账本/日历（SyncEngine.resolveConflict）。
 * 只做「仅 Bellnote 账本」范围（系统日历范围的描述不在本轮）。
 */
import { common } from '@kit.AbilityKit';
import { SyncEngine, repeatFromWire, syncUserMessage } from '../sync/SyncEngine';
import { SyncFormatException, SyncVersion, TodoContent } from '../sync/SyncModels';
import { TodoOutcome } from '../sync/SyncMath';
import { requestAutoSync } from '../sync/SyncAuto';

const WINDOW_BG = '#F7F7F6';
const SURFACE = '#FFFFFF';
const CARD_STROKE = '#E6EDEB';
const PRIMARY = '#1F2321';
const PRIMARY_DARK = '#0E1110';
const TEXT_PRIMARY = '#15181A';
const TEXT_SECONDARY = '#6D7375';
const ON_PRIMARY = '#FFFFFF';

const INTRO = '同一件事出现了分叉的版本。没有选之前不会替你做主，也不会丢任何一份；本机账本先停在两边共同的旧状态。选定后会生成一个覆盖所有旧分支的新版本，并写回本机账本和日历。';
const EMPTY_TEXT = '没有待处理的冲突。';

function pad2(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

/** 对齐 SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.CHINA)。 */
function formatDateTime(ms: number): string {
  const d = new Date(ms);
  return d.getFullYear().toString() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' +
    pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}

@Component
export struct SyncConflictPage {
  onBack: () => void = () => {
  };
  @State conflicts: TodoOutcome[] = [];
  @State loaded: boolean = false;
  @State loadError: string = '';
  @State busy: boolean = false;
  private engine: SyncEngine | null = null;

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    this.engine = new SyncEngine(ctx);
    this.reload();
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 3000 });
    } catch (e) {
      // ignore
    }
  }

  private earliestStart(o: TodoOutcome): number {
    let min = -1;
    for (let i = 0; i < o.heads.length; i++) {
      const c = o.heads[i].content;
      if (c.present && (min < 0 || c.startMillis < min)) {
        min = c.startMillis;
      }
    }
    return min < 0 ? Number.MAX_SAFE_INTEGER : min;
  }

  private async reload(): Promise<void> {
    if (this.engine === null) {
      return;
    }
    try {
      const list: TodoOutcome[] = await this.engine.conflictOutcomes();
      list.sort((a: TodoOutcome, b: TodoOutcome) => {
        const ea = this.earliestStart(a);
        const eb = this.earliestStart(b);
        if (ea !== eb) {
          return ea < eb ? -1 : 1;
        }
        return a.todoId < b.todoId ? -1 : (a.todoId > b.todoId ? 1 : 0);
      });
      this.conflicts = list;
      this.loadError = '';
    } catch (e) {
      this.conflicts = [];
      this.loadError = '读取冲突失败，请稍后重试';
    }
    this.loaded = true;
  }

  /** 冲突标签：前 26 个 A–Z，之后用数字（同 Android versionLabel）。 */
  private versionLabel(index: number): string {
    if (index < 26) {
      return '版本 ' + String.fromCharCode(65 + index);
    }
    return '版本 ' + (index + 1).toString();
  }

  private sortedHeads(o: TodoOutcome): SyncVersion[] {
    const heads = o.heads.slice();
    heads.sort((a: SyncVersion, b: SyncVersion) => {
      if (a.deviceId !== b.deviceId) {
        return a.deviceId < b.deviceId ? -1 : 1;
      }
      return a.seq - b.seq;
    });
    return heads;
  }

  private repeatLabel(raw: string): string {
    return repeatFromWire(raw);
  }

  /** 对齐 Android SyncConflictActivity.describe（仅 Bellnote 内容）。 */
  private describe(version: SyncVersion): string {
    const c: TodoContent = version.content;
    if (!c.present) {
      if (c.title.trim().length > 0) {
        return '删除（原：' + c.title + '）';
      }
      return '删除（这个版本表示删掉这条记录）';
    }
    const note = (c.note !== null && c.note.trim().length > 0) ? c.note : '（无）';
    return '标题：' + c.title + '\n' +
      '开始时间：' + formatDateTime(c.startMillis) + '\n' +
      '时长：' + c.durationMinutes.toString() + ' 分钟\n' +
      '备注：' + note + '\n' +
      '重复：' + this.repeatLabel(c.repeat);
  }

  private confirmChoose(o: TodoOutcome, version: SyncVersion, label: string): void {
    AlertDialog.show({
      title: '选「' + label + '」？',
      message: '会按这个版本生成一个新版本、覆盖所有旧分支，并写回本机账本和日历。旧版本仍留在同步版本记录里。',
      primaryButton: {
        value: '就选它',
        action: () => {
          this.applyChoice(o, version, label);
        }
      },
      secondaryButton: {
        value: '取消',
        action: () => {
        }
      }
    });
  }

  private applyChoice(o: TodoOutcome, version: SyncVersion, label: string): void {
    if (this.busy || this.engine === null) {
      return;
    }
    this.busy = true;
    this.engine.resolveConflict(o.todoId, version.key()).then((ok: boolean) => {
      this.busy = false;
      if (ok) {
        this.toast('已选用 ' + label + '，并写回账本和日历');
        requestAutoSync();
      } else {
        this.toast('这个冲突已经处理过了');
      }
      this.reload();
    }).catch((e: Object) => {
      this.busy = false;
      let code = '';
      if (e instanceof SyncFormatException) {
        code = (e as SyncFormatException).code;
      }
      if (code === 'apply-partial') {
        this.toast('已选用 ' + label + '，但有内容没写进日历/账本，会重试（请回同步页查看）');
      } else if (code === 'bad-choice') {
        this.toast('这个版本已经不在当前冲突里，请重新选');
      } else {
        this.toast('选定失败：' + (code.length > 0 ? syncUserMessage(code) : '内部错误'));
      }
      this.reload();
    });
  }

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

      Text('处理同步冲突')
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
  versionCard(o: TodoOutcome, version: SyncVersion, index: number) {
    Column() {
      Text(this.versionLabel(index))
        .width('100%')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)

      Text(this.describe(version))
        .width('100%')
        .fontSize(12)
        .lineHeight(18)
        .fontColor(TEXT_SECONDARY)
        .margin({ top: 6 })

      Button('选「' + this.versionLabel(index) + '」', { type: ButtonType.Normal })
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor(PRIMARY)
        .backgroundColor(SURFACE)
        .borderRadius(16)
        .border({ width: 1, color: CARD_STROKE })
        .margin({ top: 10 })
        .onClick(() => {
          this.confirmChoose(o, version, this.versionLabel(index));
        })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(SURFACE)
    .borderRadius(15)
    .border({ width: 1, color: CARD_STROKE })
    .margin({ top: 10 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  conflictBlock(o: TodoOutcome) {
    Column() {
      Text('同一条待办 / 日程 · ' + o.heads.length.toString() + ' 个并发版本，请选一个')
        .width('100%')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)
        .margin({ top: 18, bottom: 2 })

      ForEach(this.sortedHeads(o), (v: SyncVersion, idx: number) => {
        this.versionCard(o, v, idx)
      }, (v: SyncVersion) => v.key())
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column() {
          Text(INTRO)
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(TEXT_SECONDARY)
            .margin({ top: 6 })

          if (this.loaded && this.loadError.length > 0) {
            Text(this.loadError)
              .width('100%')
              .fontSize(12)
              .lineHeight(18)
              .fontColor('#C94848')
              .margin({ top: 16 })
          } else if (this.loaded && this.conflicts.length === 0) {
            Text(EMPTY_TEXT)
              .width('100%')
              .fontSize(12)
              .lineHeight(18)
              .fontColor(TEXT_SECONDARY)
              .margin({ top: 16 })
          } else {
            ForEach(this.conflicts, (o: TodoOutcome) => {
              this.conflictBlock(o)
            }, (o: TodoOutcome) => o.todoId)
          }
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 10, bottom: 28 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WINDOW_BG)
  }
}
