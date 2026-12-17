import { common } from '@kit.AbilityKit';
import { T } from '../theme/Theme';
import { ensureMicAccess, VoiceSession } from '../ai/VoiceInput';

/**
 * 「语音说一条」页：Core Speech Kit 离线中文识别 + AudioCapturer 麦克风。
 * 点一下开始说、再点一下结束 → 识别文字交给 Index 现有的 submitQuick（QuickParse → 编辑页确认保存），
 * 对齐 Android MainActivity.startVoiceInput → etQuick.setText → submitQuick。
 */
@Component
export struct VoicePage {
  @State listening: boolean = false;
  @State busy: boolean = false;
  @State statusText: string = '点一下麦克风，说一条待办';
  @State partialText: string = '';
  @State errorText: string = '';
  onBack: () => void = () => {
  };
  onRecognized: (text: string) => void = () => {
  };
  private session: VoiceSession | null = null;

  aboutToDisappear(): void {
    if (this.session !== null) {
      const s = this.session;
      this.session = null;
      s.cancel();
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  private async startOrStop(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.session !== null) {
      // 正在听 → 再点一下结束
      if (this.listening) {
        this.busy = true;
        this.listening = false;
        this.statusText = '正在识别…';
        await this.session.stop();
        this.busy = false;
      }
      return;
    }
    this.busy = true;
    this.errorText = '';
    this.partialText = '';
    this.statusText = '正在打开麦克风…';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const granted = await ensureMicAccess(ctx);
      if (!granted) {
        this.busy = false;
        this.statusText = '没有麦克风权限，去系统设置里允许后再试';
        this.errorText = this.statusText;
        this.toast('没有麦克风权限');
        return;
      }
      const s = new VoiceSession();
      this.session = s;
      s.onStatus = (text: string) => {
        this.statusText = text;
      };
      s.onPartial = (text: string) => {
        this.partialText = text;
      };
      s.onFinal = (text: string) => {
        if (this.session === s) {
          this.session = null;
          this.listening = false;
          this.busy = false;
          this.statusText = '识别完成';
          this.onRecognized(text);
        }
      };
      s.onError = (text: string) => {
        if (this.session === s) {
          this.session = null;
          this.listening = false;
          this.busy = false;
          this.statusText = text;
          this.errorText = text;
          this.toast(text);
        }
      };
      await s.start();
      this.listening = true;
      this.statusText = '正在听…说完再点一下';
      this.busy = false;
    } catch (e) {
      this.session = null;
      this.listening = false;
      this.busy = false;
      this.statusText = '语音识别打不开，改用键盘上的麦克风';
      this.errorText = this.statusText;
      this.toast('语音识别打不开，改用键盘上的麦克风');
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

      Text('语音说一条')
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

  build() {
    Column() {
      this.topBar()
      Column() {
        Text('说一条待办，比如「明天下午三点交作业」')
          .width('100%')
          .fontSize(14)
          .fontColor(T.textPrimary)
          .textAlign(TextAlign.Center)
          .margin({ top: 40 })

        Stack() {
          Image($r('app.media.ic_nav_mic'))
            .width(40)
            .height(40)
            .colorFilter(this.listening ? T.onPrimary : T.primary)
        }
        .width(112)
        .height(112)
        .borderRadius(56)
        .backgroundColor(this.listening ? T.primary : T.iconBg)
        .border({ width: 1, color: this.listening ? T.primary : T.cardStroke })
        .margin({ top: 32 })
        .onClick(() => {
          this.startOrStop();
        })

        Text(this.statusText)
          .width('100%')
          .fontSize(14)
          .lineHeight(22)
          .fontColor(this.errorText.length > 0 ? T.danger : T.textSecondary)
          .textAlign(TextAlign.Center)
          .margin({ top: 18 })

        if (this.partialText.length > 0) {
          Text(this.partialText)
            .width('100%')
            .fontSize(20)
            .lineHeight(30)
            .fontColor(T.textPrimary)
            .textAlign(TextAlign.Center)
            .padding(16)
            .margin({ top: 18 })
            .backgroundColor(T.card)
            .borderRadius(15)
            .border({ width: 1, color: T.cardEdge })
        }

        if (this.errorText.length > 0) {
          Button('去输入框打字', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(T.surface)
            .borderRadius(16)
            .border({ width: 1, color: T.cardStroke })
            .margin({ top: 20 })
            .onClick(() => {
              this.onBack();
            })
        }
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 24, right: 24 })
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(T.windowBg)
  }
}
