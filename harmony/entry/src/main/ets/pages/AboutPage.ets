import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';

// Android 3.22.0 AboutActivity.kt + activity_about.xml + themes.xml（默认 Ink 浅色）
const WINDOW_BG = '#F7F7F6';
const SURFACE = '#FFFFFF';
const CARD_STROKE = '#E6EDEB';
const DIVIDER = '#EDF2F0';
const PRIMARY = '#1F2321';
const PRIMARY_DARK = '#0E1110';
const TEXT_PRIMARY = '#15181A';
const TEXT_SECONDARY = '#6D7375';
const ON_PRIMARY = '#FFFFFF';

const FEEDBACK_URL = 'https://github.com/Mentos0111/bellnote/issues';
const REPO_URL = 'https://github.com/Mentos0111/bellnote';
const REPO_TEXT = 'github.com/Mentos0111/bellnote';
const VERSION_FULL = '3.22.0 (32200)';
const DEVELOPER = 'Mentos';
const LICENSE = 'MIT License';
const TAGLINE = '截图、一句话，就能记进日历';
const PRIVACY_NOTE = '隐私说明：所有待办、账本和截图识别结果都只存在这台手机上。只有你在 App 里主动点「识别」时，图片才会发送到 DeepSeek 用于提取日程；不收集设备信息，也不含任何统计 SDK。';
const FEEDBACK_HINT = '版本、机型、设置和运行信息，自动打成一个包';

/**
 * Android AboutActivity.kt + activity_about.xml（「关于 Bellnote」）。
 * 信息表 5 行（版本/开发者/反馈入口/项目主页/开源协议）、隐私说明、两个按钮、版权。
 * 「反馈问题（附诊断包）」原版打开 FeedbackActivity（未做）→ 保留原按钮，点按提示未适配；
 * 反馈入口行 / 项目主页行 / 「在 GitHub 上查看」打开浏览器；失败按原版退到提示/复制。
 */
@Component
export struct AboutPage {
  onBack: () => void = () => {
  };

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  private async openRepo(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      await ctx.openLink(REPO_URL);
    } catch (e) {
      this.toast(REPO_URL);
    }
  }

  private async openFeedback(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      await ctx.openLink(FEEDBACK_URL);
    } catch (e) {
      try {
        const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, FEEDBACK_URL);
        await pasteboard.getSystemPasteboard().setData(data);
        this.toast('没装浏览器，链接已复制：' + FEEDBACK_URL);
      } catch (e2) {
        this.toast(FEEDBACK_URL);
      }
    }
  }

  @Builder
  aboutTopBar() {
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

      Text('关于 Bellnote')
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
  infoRow(label: string, value: string, valuePrimary: boolean, tap: number) {
    Row() {
      Text(label)
        .width(88)
        .fontSize(14)
        .fontColor(TEXT_PRIMARY)
      Text(value)
        .layoutWeight(1)
        .fontSize(13)
        .fontColor(valuePrimary ? PRIMARY : TEXT_SECONDARY)
        .textAlign(TextAlign.End)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(50)
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      if (tap === 1) {
        this.openFeedback();
      } else if (tap === 2) {
        this.openRepo();
      }
    })
  }

  @Builder
  dividerLine() {
    Row()
      .width('100%')
      .height(1)
      .backgroundColor(DIVIDER)
  }

  build() {
    Column() {
      this.aboutTopBar()
      Scroll() {
        Column() {
          Image($r('app.media.app_icon'))
            .width(64)
            .height(64)

          Text('Bellnote')
            .width('100%')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(TEXT_PRIMARY)
            .textAlign(TextAlign.Center)
            .margin({ top: 14 })

          Text('版本 ' + VERSION_FULL)
            .width('100%')
            .fontSize(12)
            .fontColor(TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .margin({ top: 4 })

          Text(TAGLINE)
            .width('100%')
            .fontSize(12)
            .fontColor(TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .letterSpacing(0.24)
            .margin({ top: 6 })

          Column() {
            this.infoRow('版本', VERSION_FULL, false, 0)
            this.dividerLine()
            this.infoRow('开发者', DEVELOPER, false, 0)
            this.dividerLine()
            this.infoRow('反馈入口', FEEDBACK_URL, true, 1)
            this.dividerLine()
            this.infoRow('项目主页', REPO_TEXT, true, 2)
            this.dividerLine()
            this.infoRow('开源协议', LICENSE, false, 0)
          }
          .width('100%')
          .padding({ left: 18, right: 18, top: 4, bottom: 4 })
          .backgroundColor(SURFACE)
          .borderRadius(15)
          .border({ width: 1, color: CARD_STROKE })
          .margin({ top: 24 })

          Text(PRIVACY_NOTE)
            .width('100%')
            .fontSize(12)
            .fontColor(TEXT_SECONDARY)
            .lineHeight(22)
            .margin({ top: 20 })

          Button('反馈问题（附诊断包）', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(ON_PRIMARY)
            .backgroundColor(PRIMARY)
            .borderRadius(18)
            .margin({ top: 18 })
            .onClick(() => {
              // FeedbackActivity 未做：保留原入口与原文案，点按如实提示（不自创替代页面）
              this.toast('该功能暂未适配');
            })

          Text(FEEDBACK_HINT)
            .width('100%')
            .fontSize(12)
            .fontColor(TEXT_SECONDARY)
            .lineHeight(18)
            .margin({ top: 6 })

          Button('在 GitHub 上查看', { type: ButtonType.Normal })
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
              this.openRepo();
            })

          Text('© ' + new Date().getFullYear().toString() + ' ' + DEVELOPER + ' · 保留所有权利')
            .width('100%')
            .fontSize(11)
            .fontColor(TEXT_SECONDARY)
            .letterSpacing(0.22)
            .textAlign(TextAlign.Center)
            .margin({ top: 26 })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 28, bottom: 28 })
        .alignItems(HorizontalAlign.Center)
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
