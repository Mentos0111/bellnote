/**
 * 「生成配置码 / 导入配置码」页 —— 对照 Android 3.22.0 ConfigCodeActivity.kt + activity_config_code.xml。
 *
 * 生成：读当前配色主题（theme_palette）+ ntfy 主题（ntfy_topic），编成 BN1. 一串字，可复制 / 系统分享。
 * 导入：粘贴 → 即时校验/预览（逐字照 ConfigCode.decode + ConfigCodeActivity.render）→ 确认后写配色。
 *
 * 鸿蒙这边没有 ntfy 收件（没有可填的 ntfy 主题），所以：
 *  - 生成时 topic 恒为空串，配置码只带配色；文案仍用原版「（没填 ntfy 主题，所以只带配色）」。
 *  - 导入别人带 ntfy 主题的码时只写 theme_palette；预览与 toast 明确写「ntfy 主题未适配」，不号称打开了 ntfy 模式。
 */
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { pasteboard } from '@kit.BasicServicesKit';
import { systemShare } from '@kit.ShareKit';
import { T, PALETTES, themePaletteLabel, setThemePalette } from '../theme/Theme';
import { configDecode, configEncode, ConfigDecoded } from '../data/BackupCodec';

const GENERATE_HINT = '这串码里只有配色主题和 ntfy 主题，不含 API Key；朋友导入后还要自己填 Key。';
const IMPORT_INTRO = '粘贴朋友发来的那串配置码，确认下面预览的内容后再导入。\n只会改配色和 ntfy 主题，不动你的待办、日历和 API Key。';

/** Android ThemeManager.palettes.firstOrNull { it.id == id }；鸿蒙侧同 id 列表。 */
function paletteExists(id: string): boolean {
  for (let i = 0; i < PALETTES.length; i++) {
    if (PALETTES[i].id === id) {
      return true;
    }
  }
  return false;
}

@Component
export struct ConfigCodePage {
  /** 'generate' | 'import'（Android EXTRA_MODE） */
  mode: string = 'generate';
  onBack: () => void = () => {
  };
  @State introText: string = '';
  @State code: string = '';
  @State inputText: string = '';
  @State previewText: string = '';
  /** 0 = 次要色（失败原因）、1 = 主文字色（可导入预览）、2 = 危险色（配色不认识） */
  @State previewLevel: number = 0;
  @State canImport: boolean = false;
  private decodedOk: boolean = false;
  private decodedTheme: string = '';
  private decodedTopic: string = '';
  private busy: boolean = false;

  aboutToAppear(): void {
    if (this.mode === 'import') {
      this.introText = IMPORT_INTRO;
      this.renderImport();
    } else {
      this.loadGenerate();
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  /** 生成模式：读 theme_palette / ntfy_topic（Android 同名键，默认 ink / 空）。 */
  private async loadGenerate(): Promise<void> {
    let themeId = 'ink';
    let topic = '';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      const rawTheme = await p.get('theme_palette', 'ink') as string;
      themeId = rawTheme.trim().length > 0 ? rawTheme : 'ink';
      const rawTopic = await p.get('ntfy_topic', '') as string;
      topic = rawTopic === undefined || rawTopic === null ? '' : rawTopic.trim();
    } catch (e) {
      // 读不到偏好就用默认：墨黑（默认）、没填 ntfy 主题
    }
    this.code = configEncode(themeId, topic);
    this.introText = '把下面这串发给朋友，她在「设置 → 备份 → 导入配置码」粘贴就能一次设好。' +
      '\n这次会带过去：配色「' + themePaletteLabel(themeId) + '」' +
      (topic.length === 0 ? '（没填 ntfy 主题，所以只带配色）' : '、ntfy 主题「' + topic + '」');
  }

  private async copyCode(): Promise<void> {
    if (this.code.length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.code);
      await pasteboard.getSystemPasteboard().setData(data);
      this.toast('已复制，粘给朋友就行');
    } catch (e) {
      this.toast('复制失败，请再试一次');
    }
  }

  /** 原版 ACTION_SEND 文本：`用 Bellnote 的「设置 → 备份 → 导入配置码」粘贴这串：\n<code>`，系统分享面板。 */
  private async shareCode(): Promise<void> {
    if (this.code.length === 0) {
      return;
    }
    const shareText = '用 Bellnote 的「设置 → 备份 → 导入配置码」粘贴这串：\n' + this.code;
    try {
      const record: systemShare.SharedRecord = {
        utd: 'general.plain-text',
        content: shareText,
        title: '发给朋友',
        description: 'Bellnote 配置码'
      };
      const data: systemShare.SharedData = new systemShare.SharedData(record);
      const controller: systemShare.ShareController = new systemShare.ShareController(data);
      const ctx = getContext(this) as common.UIAbilityContext;
      const options: systemShare.ShareControllerOptions = {};
      await controller.show(ctx, options);
    } catch (e) {
      // 分享面板不可用：退回复制配置码（但提示仍是原版的「已复制…」）
      await this.copyCode();
    }
  }

  private renderImport(): void {
    const r: ConfigDecoded = configDecode(this.inputText);
    if (!r.ok) {
      this.decodedOk = false;
      this.previewText = r.reason;
      this.previewLevel = 0;
      this.canImport = false;
      return;
    }
    if (!paletteExists(r.theme)) {
      this.decodedOk = false;
      this.previewText = '对方用的配色「' + r.theme + '」这个版本还没有，先升级 Bellnote 再导入';
      this.previewLevel = 2;
      this.canImport = false;
      return;
    }
    this.decodedOk = true;
    this.decodedTheme = r.theme;
    this.decodedTopic = r.topic;
    let text = '导入后会变成：\n';
    text += '· 配色：' + themePaletteLabel(r.theme) + '\n';
    if (r.topic.length === 0) {
      text += '· ntfy 主题：不带（导完还是你现在填的）';
    } else {
      // 原版是「（会打开 ntfy 模式）」；鸿蒙没有 ntfy，不能这么承诺。
      text += '· ntfy 主题：' + r.topic + '（ntfy 模式未适配：导入只改配色）';
    }
    this.previewText = text;
    this.previewLevel = 1;
    this.canImport = true;
  }

  /** ConfigCodeActivity.applyImport：只改配色（theme_palette）与 ntfy 主题；鸿蒙没有 ntfy，只写前者。 */
  private async applyImport(): Promise<void> {
    if (this.busy || !this.canImport || !this.decodedOk) {
      return;
    }
    this.busy = true;
    const themeId = this.decodedTheme;
    const topic = this.decodedTopic;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      await p.put('theme_palette', themeId);
      await p.flush();
      setThemePalette(ctx, themeId);
      if (topic.length > 0) {
        this.toast('已导入：' + themePaletteLabel(themeId) + '（ntfy 主题未适配，未导入）');
      } else {
        this.toast('已导入：' + themePaletteLabel(themeId));
      }
      this.busy = false;
      this.onBack();
    } catch (e) {
      this.busy = false;
      this.toast('导入失败，请再试一次');
    }
  }

  private previewColor(): string {
    if (this.previewLevel === 2) {
      return T.danger;
    }
    if (this.previewLevel === 1) {
      return T.textPrimary;
    }
    return T.textSecondary;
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

      Text(this.mode === 'import' ? '导入配置码' : '生成配置码')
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
  primaryButton(label: string, marginTop: number, enabled: boolean, tap: number) {
    Button(label, { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(16)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.onPrimary)
      .backgroundColor(T.primary)
      .borderRadius(18)
      .margin({ top: marginTop })
      .opacity(this.mode === 'import' ? (this.canImport ? 1 : 0.45) : 1)
      .enabled(this.mode === 'import' ? this.canImport : true)
      .onClick(() => {
        if (tap === 1) {
          this.copyCode();
        } else if (tap === 2) {
          this.applyImport();
        }
      })
  }

  @Builder
  tonalButton(label: string, marginTop: number) {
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
      .onClick(() => {
        this.shareCode();
      })
  }

  @Builder
  hintLine(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .lineHeight(18)
      .fontColor(T.textSecondary)
      .margin({ top: marginTop })
  }

  @Builder
  generateGroup() {
    Column() {
      Text(this.code)
        .width('100%')
        .fontSize(12)
        .lineHeight(19)
        .fontFamily('monospace')
        .fontColor(T.textPrimary)
        .padding(14)
        .backgroundColor(T.card)
        .borderRadius(15)
        .border({ width: 1, color: T.cardEdge })
        .copyOption(CopyOptions.LocalDevice)

      this.primaryButton('复制配置码', 14, true, 1)
      this.tonalButton('发给朋友', 10)
      this.hintLine(GENERATE_HINT, 10)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 12 })
  }

  @Builder
  importGroup() {
    Column() {
      TextArea({ text: this.inputText, placeholder: '粘贴朋友发来的配置码（BN1. 开头）' })
        .width('100%')
        .constraintSize({ minHeight: 110 })
        .fontSize(16)
        .fontColor(T.textPrimary)
        .placeholderColor(T.textSecondary)
        .backgroundColor(T.surface)
        .borderRadius(14)
        .border({ width: 1, color: T.cardStroke })
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .margin({ top: 6 })
        .onChange((value: string) => {
          this.inputText = value;
          this.renderImport();
        })

      Text(this.previewText)
        .width('100%')
        .fontSize(12)
        .lineHeight(18)
        .fontColor(this.previewColor())
        .margin({ top: 10 })

      this.primaryButton('导入这些设置', 14, this.canImport, 2)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 12 })
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column() {
          Text(this.introText)
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(T.textSecondary)
            .margin({ top: 6 })

          if (this.mode === 'import') {
            this.importGroup()
          } else {
            this.generateGroup()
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
    .backgroundColor(T.windowBg)
  }
}
