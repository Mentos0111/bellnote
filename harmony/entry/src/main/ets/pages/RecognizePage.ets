import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { T } from '../theme/Theme';
import { fullTime, REPEAT_LABELS, TodoItem } from '../model/TodoModel';
import { ensureCalendarAccess, loadCalendarTodos } from '../data/CalendarStore';
import { addTodoWithLedger, recoverPendingTodoOps } from '../data/TodoOps';
import {
  openAiPrefs, readAiAllowed, readAiImageEnabled, readCloudModelEnabled, readCloudBaseUrl, readApiKey,
  readCloudModel, readLocalModelEnabled
} from '../model/AiSettings';
import {
  AiTodoSpec, extractVisionCloud
} from '../ai/TodoAiExtractor';
import { recognizeLocalOcr, loadJpegBase64 } from '../ai/LocalOcr';
import { parseScreenText, fallbackScreenSpec } from '../parser/ScreenTextParser';

/** 批量预览的一行（Android showBatchDialog 的 labels + checked）。 */
class BatchItem {
  spec: AiTodoSpec = new AiTodoSpec('', 0, 15, 0, '');
  label: string = '';
  checked: boolean = true;
  duplicate: boolean = false;

  constructor(spec: AiTodoSpec, label: string, checked: boolean, duplicate: boolean) {
    this.spec = spec;
    this.label = label;
    this.checked = checked;
    this.duplicate = duplicate;
  }
}

/**
 * 截图识别待办页（Android 3.22.0 ImportActivity + activity_import.xml 的最小垂直切片）。
 * 选图（系统文件选择器，对齐 OpenDocument image/*）→ 云端视觉模型（已保存的 cloud_base_url / deepseek_api_key /
 * deepseek_vlm_model）或本机 Core Vision Kit 文本识别（不联网）→ 第一条结果带入编辑页预览确认后保存。
 * 多条时只填第一条（Android 的多选批量写入未做）；本地模型（LocalLlm）未移植。
 */
@Component
export struct RecognizePage {
  @State imageUri: string = '';
  @State status: string = '';
  @State busy: boolean = false;
  @State ocrText: string = '';
  @State batchItems: BatchItem[] = [];
  @State batchBusy: boolean = false;
  /** 抽屉「拍照识别」从系统相机返回后带进来的图片（对齐 ImportActivity 的 incoming intent + auto=true）。 */
  initialUri: string = '';
  autoRecognize: boolean = false;
  onBack: () => void = () => {
  };
  onRecognized: (spec: AiTodoSpec) => void = () => {
  };
  onBatchSaved: (written: number, failed: number) => void = () => {
  };
  private scroll: Scroller = new Scroller();

  aboutToAppear(): void {
    if (this.initialUri.length > 0) {
      this.imageUri = this.initialUri;
      this.ocrText = '';
      this.status = '已选好截图，会自动开始识别；也可以点下面的按钮';
      if (this.autoRecognize) {
        setTimeout(() => {
          this.recognize();
        }, 320);
      }
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  private async pickImage(): Promise<void> {
    if (this.busy) {
      return;
    }
    let uri = '';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const uris = await docPicker.select(options);
      if (uris === undefined || uris.length === 0) {
        return;
      }
      uri = uris[0];
    } catch (e) {
      return;
    }
    this.imageUri = uri;
    this.ocrText = '';
    this.status = '已选好截图，会自动开始识别；也可以点下面的按钮';
    setTimeout(() => {
      this.recognize();
    }, 320);
  }

  private pad2(n: number): string {
    return n < 10 ? '0' + n.toString() : n.toString();
  }

  /** 对齐 Android TimeFormat.monthDay 的 "MM-dd HH:mm"。 */
  private monthDayClock(millis: number): string {
    const d = new Date(millis);
    return this.pad2(d.getMonth() + 1) + '-' + this.pad2(d.getDate()) + ' ' +
      this.pad2(d.getHours()) + ':' + this.pad2(d.getMinutes());
  }

  private finishWithSpec(spec: AiTodoSpec, hint: string): void {
    this.busy = false;
    this.batchItems = [];
    this.status = '识别完成：' + spec.title + ' / ' + fullTime(spec.startMillis) +
      '\n请在编辑页确认后再保存' + (hint.length > 0 ? '\n' + hint : '');
    this.onRecognized(spec);
  }

  /** 多条结果：对齐 ImportActivity.confirmBatch/showBatchDialog 的预览+勾选（先查日历里同标题同开始时间的「已在日历里」，默认不勾）。 */
  private async handleSpecs(specs: AiTodoSpec[], hint: string): Promise<void> {
    this.busy = false;
    if (specs.length === 1) {
      this.finishWithSpec(specs[0], hint);
      return;
    }
    if (specs.length === 0) {
      return;
    }
    // 先跟日历里已有的比一遍：同标题同开始时间 → 标「（已在日历里）」并默认不勾（读失败按 Android catch 当不重复）
    let existing: TodoItem[] = [];
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const loaded = await loadCalendarTodos(ctx);
      if (loaded.ok) {
        existing = loaded.items;
      }
    } catch (e) {
      existing = [];
    }
    const items: BatchItem[] = [];
    let allDuplicate = true;
    for (let i = 0; i < specs.length; i++) {
      const s = specs[i];
      let duplicate = false;
      for (let j = 0; j < existing.length; j++) {
        if (existing[j].title === s.title && existing[j].startMillis === s.startMillis) {
          duplicate = true;
          break;
        }
      }
      const suffix = duplicate ? '（已在日历里）' : '';
      const label = s.title + '｜' + this.monthDayClock(s.startMillis) + ' · ' +
        s.durationMinutes + ' 分钟' + suffix;
      items.push(new BatchItem(s, label, !duplicate, duplicate));
      if (!duplicate) {
        allDuplicate = false;
      }
    }
    if (allDuplicate) {
      this.status = '这几条日历里都有了，没有重复写入';
      this.toast('这几条日历里都有了');
      return;
    }
    this.batchItems = items;
    this.status = '识别完成：' + specs.length + ' 条待办，勾选后写入';
  }

  private toggleBatch(index: number): void {
    if (index < 0 || index >= this.batchItems.length) {
      return;
    }
    const next = this.batchItems.slice();
    next[index].checked = !next[index].checked;
    this.batchItems = next;
  }

  private allBatchChecked(): boolean {
    if (this.batchItems.length === 0) {
      return false;
    }
    for (let i = 0; i < this.batchItems.length; i++) {
      if (!this.batchItems[i].checked) {
        return false;
      }
    }
    return true;
  }

  /** 需求里的「可全选」：一键全选 / 取消全选（Android 是初始全勾，没有单独按钮）。 */
  private toggleAllBatch(): void {
    const target = !this.allBatchChecked();
    const next = this.batchItems.slice();
    for (let i = 0; i < next.length; i++) {
      next[i].checked = target;
    }
    this.batchItems = next;
  }

  private firstOnly(): void {
    if (this.batchItems.length === 0) {
      return;
    }
    const first = this.batchItems[0].spec;
    this.batchItems = [];
    this.status = '识别完成：' + first.title + ' / ' + fullTime(first.startMillis) +
      '\n请在编辑页确认后再保存';
    this.onRecognized(first);
  }

  private cancelBatch(): void {
    this.batchItems = [];
    this.status = '已取消批量写入';
  }

  private describeOpError(error: string, calendarWritten: boolean): string {
    if (error === 'conflict-pending') {
      return '有同步冲突还没选';
    }
    if (error === 'sync-state-unreadable') {
      return '同步状态读不出来';
    }
    if (calendarWritten) {
      return '日历已写入但本地清单没记上';
    }
    if (error === 'calendar') {
      return '写日历失败';
    }
    if (error === 'pending') {
      return '本地清单写入中断';
    }
    return error.length > 0 ? error : '写入失败';
  }

  /**
   * 对齐 ImportActivity.saveAll：逐条经 TodoOps.addTodoWithLedger（先 pending → 写日历 → 记账本 → 清 pending，
   * 出错保留 pending 待恢复）→ 只数 ok 的；失败条数+原因如实报，不把失败说成成功。
   */
  private async saveBatch(): Promise<void> {
    if (this.batchBusy) {
      return;
    }
    const picked: AiTodoSpec[] = [];
    for (let i = 0; i < this.batchItems.length; i++) {
      if (this.batchItems[i].checked) {
        picked.push(this.batchItems[i].spec);
      }
    }
    if (picked.length === 0) {
      this.toast('一条都没选，没有写入');
      return;
    }
    this.batchBusy = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const granted = await ensureCalendarAccess(ctx);
      if (!granted) {
        this.toast('先给日历权限才能写入');
        return;
      }
      const rec = await recoverPendingTodoOps(ctx);
      if (!rec.ok || rec.remaining > 0) {
        this.toast('上次的修改还没收尾，稍后再试');
        return;
      }
      let done = 0;
      let failed = 0;
      const reasons: string[] = [];
      for (let i = 0; i < picked.length; i++) {
        const s = picked[i];
        const item = new TodoItem('', s.title, s.startMillis, s.durationMinutes, s.note,
          REPEAT_LABELS[s.repeatIndex] ?? '不重复');
        const r = await addTodoWithLedger(ctx, item, '', 'shot', 0);
        if (r.ok) {
          done++;
        } else {
          failed++;
          const why = this.describeOpError(r.error, r.calendarWritten);
          if (reasons.indexOf(why) < 0) {
            reasons.push(why);
          }
        }
      }
      const total = picked.length;
      const reasonText = reasons.join('；');
      const summary = failed > 0
        ? '已写入 ' + done + ' / ' + total + ' 条（' + failed + ' 条没保存：' + reasonText + '）'
        : '已写入 ' + done + ' / ' + total + ' 条';
      this.toast(summary);
      if (done > 0) {
        this.status = failed > 0
          ? '已写入 ' + done + ' 条；' + failed + ' 条没保存（' + reasonText + '）'
          : '已写入 ' + done + ' 条，可在主页查看、点开修改或长按删除';
        this.batchItems = [];
        this.onBatchSaved(done, failed);
      } else {
        this.status = '写入失败：' + reasonText;
      }
    } finally {
      this.batchBusy = false;
    }
  }

  /** 对齐 ImportActivity.recognize 的最小链路：云端视觉（如可用）→ 本机 OCR → 本地规则解析。 */
  private async recognize(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.imageUri.length === 0) {
      this.toast('先选一张截图');
      return;
    }
    this.busy = true;
    this.ocrText = '';
    const notes: string[] = [];
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await openAiPrefs(ctx);
      const aiAllowed = await readAiAllowed(p);
      const aiImage = await readAiImageEnabled(p);
      const cloudOn = await readCloudModelEnabled(p);
      const apiKey = await readApiKey(p);
      const model = await readCloudModel(p);
      const baseUrl = await readCloudBaseUrl(p);
      await readLocalModelEnabled(p);

      const useCloud = aiAllowed && aiImage && cloudOn && apiKey.trim().length > 0;

      if (useCloud) {
        this.status = '云端识别中…';
        const jpeg = await loadJpegBase64(this.imageUri, 2000);
        if (jpeg.ok) {
          this.status = '已上传（约 ' + jpeg.kb + ' KB），等模型返回…';
          const started = Date.now();
          const out = await extractVisionCloud(apiKey, model, jpeg.base64, Date.now(), baseUrl);
          const cost = Date.now() - started;
          if (out.specs.length > 0) {
            let hint = '（云端，' + cost + 'ms）';
            if (out.error.length > 0) {
              hint = out.error + '\n' + hint;
            }
            await this.handleSpecs(out.specs, hint);
            return;
          }
          notes.push('云端：' + (out.error.length > 0 ? out.error : '没有结果'));
        } else {
          notes.push('云端：图片压缩失败');
        }
      }

      // 本地规则兜底：Core Vision Kit 文本识别 + ScreenTextParser（不联网）
      this.status = '正在用本地 OCR 识别（不联网）…';
      const ocr = await recognizeLocalOcr(this.imageUri);
      if (!ocr.ok) {
        notes.push('本地：' + ocr.error);
        this.busy = false;
        this.status = '识别失败：\n' + notes.join('\n');
        return;
      }
      this.ocrText = ocr.text;
      const now = Date.now();
      let specs = parseScreenText(ocr.text, now, 5);
      const guessed = specs.length === 0;
      if (guessed) {
        const fb = fallbackScreenSpec(ocr.text, now);
        if (fb !== null) {
          const spec = new AiTodoSpec(fb.title, fb.startMillis, fb.durationMinutes, 0, fb.note);
          let hint = '本地没认出时间，先按明天 9:00 填，点进去改';
          if (notes.length > 0) {
            hint = notes.join('；') + '\n' + hint;
          }
          hint = hint + '\n（本地 OCR，' + ocr.millis + 'ms）';
          this.finishWithSpec(spec, hint);
          this.toast('本地没认出时间，先按明天 9:00 填，点进去改');
          return;
        }
      }
      if (specs.length > 0) {
        const aiSpecs: AiTodoSpec[] = [];
        for (let i = 0; i < specs.length; i++) {
          const s = specs[i];
          aiSpecs.push(new AiTodoSpec(s.title, s.startMillis, s.durationMinutes, 0, s.note));
        }
        let hint = notes.length > 0 ? notes.join('；') + '\n' : '';
        hint = hint + '（本地 OCR，' + ocr.millis + 'ms）';
        await this.handleSpecs(aiSpecs, hint);
        return;
      }
      notes.push('本地：没认出待办');
      this.busy = false;
      this.status = '识别失败：\n' + notes.join('\n');
    } catch (e) {
      this.busy = false;
      notes.push('识别异常：' + ((e as Error).message !== undefined ? (e as Error).message : ''));
      this.status = '识别失败：\n' + notes.join('\n');
    }
  }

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

      Text('截图识别待办')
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
  tonalButton(label: string, marginTop: number, action: () => void) {
    Button(label, { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.primary)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .margin({ top: marginTop })
      .onClick(action)
  }

  @Builder
  mainContent() {
    Column() {
      this.topBar()
      Scroll(this.scroll) {
        Column() {
          Text('选一张截图或刚拍的照片，识别后可在编辑页确认再保存。')
            .width('100%')
            .fontSize(14)
            .fontColor(T.textPrimary)

          if (this.imageUri.length > 0) {
            Image(this.imageUri)
              .width('100%')
              .constraintSize({ maxHeight: 260 })
              .objectFit(ImageFit.Contain)
              .borderRadius(12)
              .margin({ top: 12 })
          }

          this.tonalButton('选择截图', 12, () => {
            this.pickImage();
          })

          Button(this.busy ? '识别中…' : '识别这张图', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(T.surface)
            .borderRadius(16)
            .border({ width: 1, color: T.cardStroke })
            .margin({ top: 10 })
            .enabled(!this.busy && this.imageUri.length > 0)
            .opacity(this.busy || this.imageUri.length === 0 ? 0.5 : 1)
            .onClick(() => {
              this.recognize();
            })

          Text(this.status)
            .width('100%')
            .fontSize(13)
            .lineHeight(20)
            .fontColor(T.textSecondary)
            .margin({ top: 14 })

          if (this.ocrText.length > 0) {
            Text(this.ocrText)
              .width('100%')
              .fontSize(12)
              .lineHeight(18)
              .fontColor(T.textSecondary)
              .margin({ top: 10 })
          }
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(T.windowBg)
  }

  /** 多条结果预览弹层：标题/逐条勾选（已在日历里默认不勾）/全选/只看第一条/取消/写入选中。 */
  @Builder
  batchOverlay() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')

      Column() {
        Text('识别到 ' + this.batchItems.length + ' 条待办')
          .width('100%')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
          .textAlign(TextAlign.Center)
          .margin({ top: 4, bottom: 10 })

        Scroll() {
          Column() {
            ForEach(this.batchItems, (item: BatchItem, index: number) => {
              Row() {
                Stack() {
                  if (item.checked) {
                    Row()
                      .width(20)
                      .height(20)
                      .borderRadius(3)
                      .backgroundColor(T.accent)
                    Image($r('app.media.ic_check_white'))
                      .width(16)
                      .height(16)
                  } else {
                    Row()
                      .width(20)
                      .height(20)
                      .borderRadius(3)
                      .border({ width: 2, color: T.textSecondary })
                  }
                }
                .width(20)
                .height(20)

                Text(item.label)
                  .layoutWeight(1)
                  .fontSize(14)
                  .lineHeight(21)
                  .fontColor(item.duplicate ? T.textSecondary : T.textPrimary)
                  .margin({ left: 12 })
              }
              .width('100%')
              .constraintSize({ minHeight: 44 })
              .padding({ top: 6, bottom: 6 })
              .alignItems(VerticalAlign.Center)
              .onClick(() => {
                this.toggleBatch(index);
              })
            }, (item: BatchItem, index: number) => index.toString() + '-' +
              (item.checked ? '1' : '0') + '-' + (item.duplicate ? 'd' : 'n'))
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .constraintSize({ maxHeight: 360 })
        .scrollBar(BarState.Auto)

        Row() {
          Text(this.allBatchChecked() ? '取消全选' : '全选')
            .fontSize(14)
            .fontColor(T.primary)
            .padding({ top: 10, bottom: 10, right: 14 })
            .onClick(() => {
              this.toggleAllBatch();
            })
          Blank()
          Text('只看第一条')
            .fontSize(14)
            .fontColor(T.primary)
            .padding({ top: 10, bottom: 10, left: 14 })
            .onClick(() => {
              this.firstOnly();
            })
        }
        .width('100%')
        .margin({ top: 4 })

        Row({ space: 12 }) {
          Button('取消', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(T.surface)
            .borderRadius(16)
            .border({ width: 1, color: T.cardStroke })
            .onClick(() => {
              this.cancelBatch();
            })

          Button(this.batchBusy ? '写入中…' : '写入选中', { type: ButtonType.Normal })
            .layoutWeight(1)
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.onPrimary)
            .backgroundColor(T.primary)
            .borderRadius(16)
            .opacity(this.batchBusy ? 0.55 : 1)
            .onClick(() => {
              this.saveBatch();
            })
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .width('88%')
      .constraintSize({ maxWidth: 680 })
      .backgroundColor(T.card)
      .borderRadius(20)
      .border({ width: 1, color: T.cardEdge })
      .padding({ left: 20, right: 20, top: 20, bottom: 16 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }

  build() {
    Stack() {
      this.mainContent()
      if (this.batchItems.length > 0) {
        this.batchOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(T.windowBg)
  }
}
