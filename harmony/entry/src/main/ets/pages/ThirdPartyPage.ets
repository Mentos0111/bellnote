/**
 * 「第三方通道」页（Android 3.22.0 ThirdPartyActivity.kt + activity_third_party.xml 的 ArkUI 移植）。
 * 现在只有一个「ntfy 模式」子入口（点进 NtfyPage）。不打开通道时 App 不为它联网。
 */
import { common } from '@kit.AbilityKit';
import { ntfyRowSummary } from '../ntfy/NtfyReceive';

const WINDOW_BG = '#F7F7F6';
const SURFACE = '#FFFFFF';
const CARD_STROKE = '#E6EDEB';
const PRIMARY = '#1F2321';
const PRIMARY_DARK = '#0E1110';
const TEXT_PRIMARY = '#15181A';
const TEXT_SECONDARY = '#6D7375';
const ON_PRIMARY = '#FFFFFF';

const HINT = '第三方通道是可选的：不打开也能用「一句话 / 截图 / 分享」。打开后 App 才会联网拉取电脑发来的待办。';

@Component
export struct ThirdPartyPage {
  onBack: () => void = () => {
  };
  onOpenNtfy: () => void = () => {
  };
  @State summary: string = '未开启';
  @State loaded: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      this.summary = await ntfyRowSummary(ctx);
    } catch (e) {
      this.summary = '未开启';
    }
    this.loaded = true;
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

      Text('第三方通道')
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
      this.topBar()
      Scroll() {
        Column() {
          Text('可用通道')
            .width('100%')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(TEXT_PRIMARY)

          Row() {
            Column() {
              Text('ntfy 模式')
                .width('100%')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(TEXT_PRIMARY)
              Text(this.summary)
                .width('100%')
                .fontSize(12)
                .lineHeight(18)
                .fontColor(TEXT_SECONDARY)
                .margin({ top: 4 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Text('›')
              .fontSize(22)
              .fontColor(TEXT_SECONDARY)
              .margin({ left: 10 })
          }
          .width('100%')
          .padding(16)
          .margin({ top: 8 })
          .backgroundColor(SURFACE)
          .borderRadius(15)
          .border({ width: 1, color: CARD_STROKE })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.onOpenNtfy();
          })

          Text(HINT)
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(TEXT_SECONDARY)
            .margin({ top: 10 })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 12, bottom: 28 })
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
