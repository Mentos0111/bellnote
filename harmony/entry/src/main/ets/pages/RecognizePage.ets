import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { T } from '../theme/Theme';
import { fullTime } from '../model/TodoModel';
import {
  openAiPrefs, readAiAllowed, readAiImageEnabled, readCloudModelEnabled, readCloudBaseUrl, readApiKey,
  readCloudModel, readLocalModelEnabled
} from '../model/AiSettings';
import {
  AiTodoSpec, extractVisionCloud
} from '../ai/TodoAiExtractor';
import { recognizeLocalOcr, loadJpegBase64 } from '../ai/LocalOcr';
import { parseScreenText, fallbackScreenSpec } from '../parser/ScreenTextParser';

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
  /** 抽屉「拍照识别」从系统相机返回后带进来的图片（对齐 ImportActivity 的 incoming intent + auto=true）。 */
  initialUri: string = '';
  autoRecognize: boolean = false;
  onBack: () => void = () => {
  };
  onRecognized: (spec: AiTodoSpec) => void = () => {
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

  private finishWithSpec(spec: AiTodoSpec, count: number, hint: string): void {
    this.busy = false;
    this.status = '识别完成：' + spec.title + ' / ' + fullTime(spec.startMillis) +
      '\n请在编辑页确认后再保存' + (hint.length > 0 ? '\n' + hint : '');
    if (count > 1) {
      this.toast('AI 认出 ' + count + ' 条，先填了第一条；其余的在首页分开记');
    }
    this.onRecognized(spec);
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
            this.finishWithSpec(out.specs[0], out.specs.length, hint);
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
          this.finishWithSpec(spec, 1, hint);
          this.toast('本地没认出时间，先按明天 9:00 填，点进去改');
          return;
        }
      }
      if (specs.length > 0) {
        const s = specs[0];
        const spec = new AiTodoSpec(s.title, s.startMillis, s.durationMinutes, 0, s.note);
        let hint = notes.length > 0 ? notes.join('；') + '\n' : '';
        hint = hint + '（本地 OCR，' + ocr.millis + 'ms）';
        this.finishWithSpec(spec, 1, hint);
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

  build() {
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
}
