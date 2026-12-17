/**
 * 「ntfy 模式」页（Round 31 最小切片）：开关 + 服务器 + 主题 + 自动写入/严格识别开关 + 「立即补查」+ 上次结果。
 * 照 activity_ntfy.xml 的文案/顺序做能做的部分；后台接收方式/测试推送/消息记录页/通知权限等未适配项不在此页伪造。
 */
import { common } from '@kit.AbilityKit';
import {
  catchUpNtfy, loadNtfyConfig, NtfyCatchUpResult, NtfyConfig, ntfyLastSummary, refreshNtfyPrefs, saveNtfyConfig
} from '../ntfy/NtfyReceive';
import { queryNtfyWorkRegistered, requestNtfyWorkSync, syncNtfyWork } from '../ntfy/NtfyWorkSchedule';

const WINDOW_BG = '#F7F7F6';
const SURFACE = '#FFFFFF';
const CARD_STROKE = '#E6EDEB';
const PRIMARY = '#1F2321';
const PRIMARY_DARK = '#0E1110';
const TEXT_PRIMARY = '#15181A';
const TEXT_SECONDARY = '#6D7375';
const ON_PRIMARY = '#FFFFFF';
const DANGER = '#C94848';

@Component
export struct NtfyPage {
  onBack: () => void = () => {
  };
  @State ntfyEnabled: boolean = false;
  @State server: string = 'https://ntfy.sh';
  @State topic: string = '';
  @State autoImport: boolean = true;
  @State strictParse: boolean = true;
  @State lastSummary: string = '';
  @State busy: boolean = false;
  @State loaded: boolean = false;
  @State workRegistered: boolean = false;

  aboutToAppear(): void {
    this.reload();
  }

  private async reload(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    await refreshNtfyPrefs(ctx);
    const c: NtfyConfig = await loadNtfyConfig(ctx);
    this.ntfyEnabled = c.enabled;
    this.server = c.server;
    this.topic = c.topic;
    this.autoImport = c.autoImport;
    this.strictParse = c.strictParse;
    this.lastSummary = await ntfyLastSummary(ctx);
    this.workRegistered = await queryNtfyWorkRegistered();
    this.loaded = true;
  }

  private async persist(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    // 写之前先把两份 preferences 缓存丢掉：否则切开关时 UI 的旧缓存（旧游标/last_summary/旧账本）会把后台进程写的值盖回去。
    await refreshNtfyPrefs(ctx);
    const c = new NtfyConfig();
    c.enabled = this.ntfyEnabled;
    c.server = this.server.trim().length === 0 ? 'https://ntfy.sh' : this.server.trim();
    c.topic = this.topic.trim();
    c.autoImport = this.autoImport;
    c.strictParse = this.strictParse;
    await saveNtfyConfig(ctx, c);
    requestNtfyWorkSync(ctx);
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 3000 });
    } catch (e) {
      // ignore
    }
  }

  private async doCatchUp(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    await this.persist();
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      const r: NtfyCatchUpResult = await catchUpNtfy(ctx);
      this.lastSummary = r.summary;
      this.toast(r.summary);
    } catch (e) {
      this.lastSummary = '补查失败：内部错误';
      this.toast(this.lastSummary);
    }
    this.busy = false;
    this.workRegistered = await queryNtfyWorkRegistered();
  }

  private statusText(): string {
    if (!this.ntfyEnabled) {
      return 'ntfy 模式已关闭：不联网、不拉取。';
    }
    if (this.topic.trim().length === 0) {
      return '已开启，还没填主题：填了主题才会去拉取。';
    }
    return '已开启：可点「立即补查」，也会按后台周期任务自动拉取。';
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

      Text('ntfy 模式')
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
  label(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .fontColor(TEXT_SECONDARY)
      .letterSpacing(0.24)
      .margin({ top: marginTop })
  }

  @Builder
  hint(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .lineHeight(18)
      .fontColor(TEXT_SECONDARY)
      .margin({ top: marginTop })
  }

  @Builder
  switchRow(label: string, kind: number) {
    Row() {
      Text(label)
        .layoutWeight(1)
        .fontSize(15)
        .fontColor(TEXT_PRIMARY)
      Toggle({ type: ToggleType.Switch, isOn: kind === 1 ? this.ntfyEnabled : (kind === 2 ? this.autoImport : this.strictParse) })
        .onChange((isOn: boolean) => {
          if (kind === 1) {
            this.ntfyEnabled = isOn;
          } else if (kind === 2) {
            this.autoImport = isOn;
          } else {
            this.strictParse = isOn;
          }
          this.persist();
        })
    }
    .width('100%')
    .height(48)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  inputBox(label: string, kind: number) {
    Column() {
      this.label(label, 12)
      if (kind === 1) {
        TextInput({ text: this.server, placeholder: 'https://ntfy.sh' })
          .width('100%')
          .height(48)
          .fontSize(15)
          .fontColor(TEXT_PRIMARY)
          .placeholderColor(TEXT_SECONDARY)
          .backgroundColor(SURFACE)
          .borderRadius(14)
          .border({ width: 1, color: CARD_STROKE })
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
          .onChange((value: string) => {
            this.server = value;
            this.persist();
          })
      } else {
        TextInput({ text: this.topic, placeholder: '电脑要发到的主题名' })
          .width('100%')
          .height(48)
          .fontSize(15)
          .fontColor(TEXT_PRIMARY)
          .placeholderColor(TEXT_SECONDARY)
          .backgroundColor(SURFACE)
          .borderRadius(14)
          .border({ width: 1, color: CARD_STROKE })
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
          .onChange((value: string) => {
            this.topic = value;
            this.persist();
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column() {
          this.switchRow('打开 ntfy 模式', 1)
          Text(this.statusText())
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(this.ntfyEnabled ? TEXT_SECONDARY : DANGER)
            .margin({ top: 2 })

          this.inputBox('服务器地址', 1)
          this.inputBox('ntfy 主题', 2)
          this.hint('官方 ntfy.sh 用默认服务器地址即可；自建服务器填地址（公网必须 https）。主题只用来请求，不写日志。', 6)

          this.switchRow('自动把推送写进日历', 2)
          this.switchRow('严格识别（只写认得出标题和时间的）', 3)
          this.hint('这一版只认 JSON 推送：{"title":"标题","time":"yyyy-MM-dd HH:mm","duration":60,"note":"备注"}；' +
            '时间解析得出就写（过去的时间照写，会进首页「已过期」组）；时长默认 15 分钟、限 5–1440。' +
            '同标题+同开始时间的重复推送不会重复建，内容不同会更新这条。' +
            '「严格识别」关掉时，有标题但没时间的按当前时间+1 小时写入（对齐原版非严格口径）。', 2)

          Button(this.busy ? '正在补查…' : '立即补查', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(ON_PRIMARY)
            .backgroundColor(PRIMARY)
            .borderRadius(18)
            .margin({ top: 14 })
            .opacity((this.busy || !this.ntfyEnabled) ? 0.45 : 1)
            .enabled(!this.busy && this.ntfyEnabled)
            .onClick(() => {
              this.doCatchUp();
            })

          Text('上次补查：' + (this.lastSummary.length > 0 ? this.lastSummary : '还没有'))
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(TEXT_SECONDARY)
            .margin({ top: 8 })
          Text(this.workRegistered ? '后台定时：已注册（WorkScheduler 周期任务，系统允许的最短周期 20 分钟一次；到点系统拉起，结果写「上次补查」）' : '后台定时：未注册（打开 ntfy 模式并填好主题后会自动注册）')
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(TEXT_SECONDARY)
            .margin({ top: 8 })
          this.hint('这一版未做：通知监听（平台无 Android 通知监听同款能力）/ 消息记录 200 条 / 发送测试推送 / ' +
            '删除·移动命令 / 自然语言推送解析（只认 JSON）。后台定时用系统 WorkScheduler（不是 Android 的 15 分钟 JobScheduler；实际触发时机由系统决定，可能延后）。', 10)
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
