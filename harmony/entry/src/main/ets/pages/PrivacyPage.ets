import { PRIVACY_BODY } from '../model/PrivacyText';

// Android 3.22.0 activity_privacy.xml + PrivacyActivity.kt + themes.xml（默认 Ink 浅色）
const WINDOW_BG = '#F7F7F6';
const PRIMARY = '#1F2321';
const PRIMARY_DARK = '#0E1110';
const TEXT_PRIMARY = '#15181A';
const TEXT_SECONDARY = '#6D7375';
const ON_PRIMARY = '#FFFFFF';

/**
 * 「隐私政策」全文页。两个入口（对齐 Android PrivacyActivity）：
 * ① 首次启动隐私弹窗里的「查看全文」：gate=true，底部按钮是「同意并继续」，点了记已同意并返回；
 * ② 设置 → 诊断与帮助 → 隐私政策：按钮固定「我知道了」，只返回。
 * 正文逐字取自 Android PrivacyText.BODY；标题下「最后更新」沿用 activity_privacy.xml 的静态文字。
 * 顶部 ActionBar：PrivacyActivity 没有另设 title，沿用主题的 app 名称「Bellnote + ←（返回）」。
 */
@Component
export struct PrivacyPage {
  gate: boolean = false;
  onBack: () => void = () => {
  };
  onAccept: () => void = () => {
  };

  @Builder
  privacyTopBar() {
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

      Text('Bellnote')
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

  build() {
    Column() {
      this.privacyTopBar()
      Column() {
        Text('隐私政策')
          .width('100%')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(TEXT_PRIMARY)

        Text('最后更新：2026-11-12')
          .width('100%')
          .fontSize(12)
          .fontColor(TEXT_SECONDARY)
          .margin({ top: 4 })

        Scroll() {
          Text(PRIVACY_BODY)
            .width('100%')
            .fontSize(14)
            .fontColor(TEXT_PRIMARY)
            .lineHeight(25)
        }
        .width('100%')
        .layoutWeight(1)
        .margin({ top: 14 })
        .align(Alignment.Top)
        .scrollBar(BarState.Auto)

        Button(this.gate ? '同意并继续' : '我知道了', { type: ButtonType.Normal })
          .width('100%')
          .height(44)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(ON_PRIMARY)
          .backgroundColor(PRIMARY)
          .borderRadius(18)
          .margin({ top: 12 })
          .onClick(() => {
            if (this.gate) {
              this.onAccept();
            } else {
              this.onBack();
            }
          })
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 24, right: 24, top: 28, bottom: 16 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WINDOW_BG)
  }
}
