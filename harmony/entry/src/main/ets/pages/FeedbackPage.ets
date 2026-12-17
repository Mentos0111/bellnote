import { T } from '../theme/Theme';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FeedbackBundleFile, buildFeedback, previewFeedback, previewOf, writeBytes
} from '../data/Diagnostics';

/**
 * Android 3.22.0「诊断与反馈」页（FeedbackActivity.kt + activity_feedback.xml + strings.xml）。
 * 顶部深色 ActionBar 标题「诊断与反馈」；正文：说明 / 隐私提示 / 包内预览（180dp 可滚，等宽 10sp）/
 * 「包含详细日志（含消息内容）」勾选 + 提示 / 四个按钮「打包并发送」「在 GitHub 提 Issue」
 * 「仅保存到文件」「复制诊断文本」。
 * 勾选详细日志先弹原版二次确认（标题「这份 ZIP 会包含消息内容」，包含/取消，不可点外关闭）。
 */
const INTRO = '遇到卡住、识别不对、日历没写进去，点下面按钮打包诊断，选个 App 发过来就行。';
const PRIVACY = '不含待办标题与推送原文；API Key 与 ntfy 主题只报配置状态；只发给你信任的人。';
const PREVIEW_LABEL = '包内预览';
const LOADING = '正在收集…';
const LOADING_FAILED = '暂时读不到运行信息，直接点下面的按钮试试';
const SEND = '打包并发送';
const MAIL = '在 GitHub 提 Issue';
const ISSUE_OPENED = '正在打开项目 Issues：直接描述问题即可，别上传诊断包';
const SAVE = '仅保存到文件';
const COPY = '复制诊断文本';
const SAVED = '已保存：';
const SAVE_FAILED = '打包失败，稍后再试';
const SEND_FAILED = '没有可用的发送 App，可先「仅保存到文件」';
const COPIED = '诊断文本已复制，粘贴到聊天里即可';
const BUILDING = '正在打包诊断…';
const SUBJECT = 'Bellnote 反馈 v3.22.0';
const ISSUES_URL = 'https://github.com/Mentos0111/bellnote/issues';
const CHECK_LABEL = '包含详细日志（含消息内容）';
const CHECK_HINT = '默认不含。勾选后 ZIP 会多一个 verbose.log，里面有最近 24 小时的消息标题/正文/URL，只建议发给可信的人。';
const CONFIRM_TITLE = '这份 ZIP 会包含消息内容';
const CONFIRM_MSG = 'verbose.log 里有最近 24 小时的消息标题、正文和请求 URL，只存在本机。\n\n' +
  '确认只发给可信的人再包含；点「取消」就不会带上。';

function readAllBytes(path: string): Uint8Array {
  const size = fs.statSync(path).size;
  const out = new Uint8Array(size);
  const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    let offset = 0;
    while (offset < size) {
      const buf = new ArrayBuffer(size - offset);
      const n = fs.readSync(f.fd, buf, { offset: offset, length: size - offset });
      if (n <= 0) {
        break;
      }
      out.set(new Uint8Array(buf, 0, n), offset);
      offset += n;
    }
    return out.subarray(0, offset);
  } finally {
    fs.closeSync(f);
  }
}

@Component
export struct FeedbackPage {
  onBack: () => void = () => {
  };
  @State previewText: string = LOADING;
  @State includeVerbose: boolean = false;
  @State busy: boolean = false;
  private cachedText: string = '';
  private cachedZipPath: string = '';
  private cachedZipName: string = '';

  aboutToAppear(): void {
    this.loadPreview();
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  private async loadPreview(): Promise<void> {
    try {
      const text = await previewFeedback(this.ctx());
      this.cachedText = text;
      this.previewText = previewOf(text);
    } catch (e) {
      this.previewText = LOADING_FAILED;
    }
  }

  private invalidateCache(): void {
    if (this.cachedZipPath.length > 0) {
      try {
        fs.unlinkSync(this.cachedZipPath);
      } catch (e) {
        // ignore
      }
    }
    this.cachedZipPath = '';
    this.cachedZipName = '';
    this.cachedText = '';
  }

  private async ensureBundle(onReady: (bundle: FeedbackBundleFile) => void): Promise<void> {
    if (this.cachedZipPath.length > 0 && this.cachedText.length > 0) {
      try {
        if (fs.accessSync(this.cachedZipPath)) {
          onReady(new FeedbackBundleFile(this.cachedZipPath, this.cachedZipName, this.cachedText,
            fs.statSync(this.cachedZipPath).size));
          return;
        }
      } catch (e) {
        // 缓存文件没了就重打
      }
    }
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.toast(BUILDING);
    try {
      const result = await buildFeedback(this.ctx(), this.includeVerbose);
      this.busy = false;
      this.cachedZipPath = result.filePath;
      this.cachedZipName = result.name;
      this.cachedText = result.text;
      this.previewText = previewOf(result.text);
      onReady(result);
    } catch (e) {
      this.busy = false;
      this.toast(SAVE_FAILED);
    }
  }

  private onToggleVerbose(): void {
    if (this.includeVerbose) {
      this.includeVerbose = false;
      this.invalidateCache();
      return;
    }
    // Android 先把 isChecked 复位为 false，再弹确认框；只有点「包含」才真正带上。
    AlertDialog.show({
      title: CONFIRM_TITLE,
      message: CONFIRM_MSG,
      autoCancel: false,
      primaryButton: {
        value: '包含',
        action: () => {
          this.includeVerbose = true;
          this.invalidateCache();
          this.loadPreview();
        }
      },
      secondaryButton: {
        value: '取消',
        action: () => {
          this.includeVerbose = false;
        }
      }
    });
  }

  private async shareBundle(bundle: FeedbackBundleFile): Promise<void> {
    try {
      const record: systemShare.SharedRecord = {
        utd: 'general.file',
        uri: fileUri.getUriFromPath(bundle.filePath),
        title: SUBJECT,
        description: '发送日志包',
        content: 'Bellnote 反馈包（' + SUBJECT + '）\n日志已打包成附件，可以直接发过来。'
      };
      const data: systemShare.SharedData = new systemShare.SharedData(record);
      const controller: systemShare.ShareController = new systemShare.ShareController(data);
      const options: systemShare.ShareControllerOptions = {};
      await controller.show(this.ctx(), options);
    } catch (e) {
      hilog.warn(0x0001, 'BellnoteFeedback', 'share bundle failed');
      this.toast(SEND_FAILED);
    }
  }

  private send(): void {
    this.ensureBundle((bundle: FeedbackBundleFile) => {
      this.shareBundle(bundle);
    });
  }

  private async openIssues(): Promise<void> {
    // 公开入口只负责打开项目 Issues：不复制诊断包、不引导上传附件（对齐 Android）
    this.toast(ISSUE_OPENED);
    try {
      await this.ctx().openLink(ISSUES_URL);
    } catch (e) {
      this.toast(SEND_FAILED);
    }
  }

  private async saveOnly(): Promise<void> {
    this.ensureBundle((bundle: FeedbackBundleFile) => {
      this.doSave(bundle);
    });
  }

  private async doSave(bundle: FeedbackBundleFile): Promise<void> {
    let uri = '';
    try {
      const docPicker = new picker.DocumentViewPicker(this.ctx());
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [bundle.name];
      const uris = await docPicker.save(options);
      if (uris === undefined || uris.length === 0) {
        return;
      }
      uri = uris[0];
    } catch (e) {
      this.toast(SAVE_FAILED);
      return;
    }
    try {
      const src = readAllBytes(this.cachedZipPath.length > 0 ? this.cachedZipPath : bundle.filePath);
      const file = fs.openSync(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        let offset = 0;
        while (offset < src.length) {
          const rest = src.buffer.slice(src.byteOffset + offset, src.byteOffset + src.length) as ArrayBuffer;
          const n = fs.writeSync(file.fd, rest);
          if (n <= 0) {
            throw new Error('write failed');
          }
          offset += n;
        }
      } finally {
        fs.closeSync(file);
      }
      this.toast(SAVED + bundle.name);
    } catch (e) {
      this.toast(SAVE_FAILED);
    }
  }

  private async copyText(): Promise<void> {
    if (this.cachedText.length === 0) {
      this.toast(BUILDING);
      this.loadPreview();
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.cachedText);
      await pasteboard.getSystemPasteboard().setData(data);
      this.toast(COPIED);
    } catch (e) {
      this.toast(SAVE_FAILED);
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

      Text('诊断与反馈')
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
  primaryButton(label: string, marginTop: number, tap: number) {
    Button(label, { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(16)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.onPrimary)
      .backgroundColor(T.primary)
      .borderRadius(18)
      .margin({ top: marginTop })
      .enabled(!this.busy)
      .onClick(() => {
        if (tap === 1) {
          this.send();
        }
      })
  }

  @Builder
  tonalButton(label: string, marginTop: number, tap: number) {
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
      .enabled(!this.busy)
      .onClick(() => {
        if (tap === 2) {
          this.openIssues();
        } else if (tap === 3) {
          this.saveOnly();
        } else if (tap === 4) {
          this.copyText();
        }
      })
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column() {
          Text(INTRO)
            .width('100%')
            .fontSize(14)
            .lineHeight(24)
            .fontColor(T.textPrimary)

          Text(PRIVACY)
            .width('100%')
            .fontSize(12)
            .lineHeight(22)
            .fontColor(T.textSecondary)
            .margin({ top: 10 })

          Column() {
            Text(PREVIEW_LABEL)
              .width('100%')
              .fontSize(11)
              .letterSpacing(0.22)
              .fontColor(T.textSecondary)

            Scroll() {
              Text(this.previewText)
                .width('100%')
                .fontSize(10)
                .lineHeight(16)
                .fontFamily('monospace')
                .fontColor(T.textSecondary)
                .copyOption(CopyOptions.LocalDevice)
            }
            .width('100%')
            .height(180)
            .margin({ top: 8 })
            .scrollBar(BarState.Auto)
            .align(Alignment.TopStart)
          }
          .width('100%')
          .padding(14)
          .backgroundColor(T.card)
          .borderRadius(15)
          .border({ width: 1, color: T.cardEdge })
          .margin({ top: 18 })
          .alignItems(HorizontalAlign.Start)

          Row() {
            Stack() {
              if (this.includeVerbose) {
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

            Text(CHECK_LABEL)
              .layoutWeight(1)
              .fontSize(15)
              .lineHeight(22)
              .fontColor(T.textPrimary)
              .margin({ left: 12 })
          }
          .width('100%')
          .constraintSize({ minHeight: 48 })
          .padding({ top: 8, bottom: 8 })
          .alignItems(VerticalAlign.Center)
          .margin({ top: 18 })
          .onClick(() => {
            this.onToggleVerbose();
          })

          Text(CHECK_HINT)
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(T.textSecondary)

          this.primaryButton(SEND, 22, 1)
          this.tonalButton(MAIL, 8, 2)
          this.tonalButton(SAVE, 8, 3)
          this.tonalButton(COPY, 8, 4)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 22, bottom: 28 })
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
