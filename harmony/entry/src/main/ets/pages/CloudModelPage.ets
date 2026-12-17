import { common } from '@kit.AbilityKit';
import { T } from '../theme/Theme';
import {
  checkBaseUrl, inspectCloudModel, DEFAULT_BASE_URL, DEFAULT_CLOUD_MODEL, CloudModelInfo,
  openAiPrefs, readCloudModelEnabled, readCloudBaseUrl, readApiKey, readCloudModel
} from '../model/AiSettings';
import { listCloudModels, CloudListResult } from '../model/CloudModelList';

/**
 * 云端模型页（Android 3.22.0 CloudModelActivity + activity_cloud_model.xml）。
 * 真读写 Android 同名键：cloud_model_enabled / cloud_base_url / deepseek_api_key / deepseek_vlm_model。
 * 校验照 CloudEndpoint.check；状态文案照 renderState；读取模型列表照 CloudModels.list（真 GET {base}/models）。
 * 识别调用引擎未移植：这里只保存配置，不会调用模型。
 */
@Component
export struct CloudModelPage {
  @State cloudEnabled: boolean = true;
  @State baseUrl: string = DEFAULT_BASE_URL;
  @State apiKey: string = '';
  @State model: string = DEFAULT_CLOUD_MODEL;
  @State savedModel: string = DEFAULT_CLOUD_MODEL;
  @State stateText: string = '';
  @State stateDanger: boolean = false;
  @State loadingModels: boolean = false;
  onBack: () => void = () => {
  };
  private scroll: Scroller = new Scroller();

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await openAiPrefs(ctx);
      this.cloudEnabled = await readCloudModelEnabled(p);
      this.baseUrl = await readCloudBaseUrl(p);
      this.apiKey = await readApiKey(p);
      this.model = await readCloudModel(p);
      this.savedModel = this.model;
      this.renderState();
    } catch (e) {
      this.toast('读取设置失败，请再试一次');
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  /** CloudModelActivity.renderState 逐字：关了 / 缺 Key / 有 Key 时按模型名判断是否纯文本。 */
  private renderState(): void {
    const hasKey = this.apiKey.trim().length > 0;
    const rawModel = this.model.trim();
    const model = rawModel.length > 0 ? rawModel : this.savedModel;
    const vision = inspectCloudModel(model);
    const warning = vision.vision ? '' : '⚠ ' + vision.reason + '\n';
    if (!this.cloudEnabled) {
      this.stateText = '云端已关：识别时直接走本地模型或本地规则。';
    } else if (!hasKey) {
      this.stateText = '已开，但还没填 API Key，现在不会调用云端。';
    } else {
      this.stateText = warning + '已开：有网时优先用 ' + model + '。';
    }
    this.stateDanger = warning.length > 0;
  }

  private async setEnabled(on: boolean): Promise<void> {
    this.cloudEnabled = on;
    this.renderState();
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await openAiPrefs(ctx);
      await p.put('cloud_model_enabled', on);
      await p.flush();
    } catch (e) {
      this.toast('保存失败，请再试一次');
    }
  }

  private async persist(baseUrl: string): Promise<void> {
    const key = this.apiKey.trim();
    const rawModel = this.model.trim();
    const model = rawModel.length > 0 ? rawModel : DEFAULT_CLOUD_MODEL;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await openAiPrefs(ctx);
      await p.put('cloud_base_url', baseUrl.trim());
      await p.put('deepseek_api_key', key);
      await p.put('deepseek_vlm_model', model);
      await p.flush();
      this.baseUrl = baseUrl;
      this.savedModel = model;
      this.renderState();
      this.toast('已保存');
    } catch (e) {
      this.toast('保存失败，请再试一次');
    }
  }

  /** CloudModelActivity.save：先校验地址；局域网明文 http 弹原版风险确认，再 persist。 */
  private save(): void {
    const endpoint = checkBaseUrl(this.baseUrl);
    if (!endpoint.ok) {
      this.toast(endpoint.reason.length > 0 ? endpoint.reason : '地址不合法');
      return;
    }
    if (endpoint.cleartext) {
      AlertDialog.show({
        title: '这个地址是明文 http',
        message: '你填的是局域网地址，会用 http 明文传输：API Key 和截图在局域网里可能被别人看到。\n\n' +
          '只在家里/自己的网络里用没问题；能用 https 就换成 https。',
        primaryButton: {
          value: '知道了，保存',
          action: () => {
            this.persist(endpoint.normalized);
          }
        },
        secondaryButton: {
          value: '取消',
          action: () => {
          }
        }
      });
      return;
    }
    this.persist(endpoint.normalized);
  }

  /** CloudModelActivity.loadModels：空 Key 先提醒；后台读列表；失败/成功都按原版标题与选项。 */
  private async loadModels(): Promise<void> {
    if (this.loadingModels) {
      return;
    }
    if (this.apiKey.trim().length === 0) {
      this.toast('先填 API Key');
      return;
    }
    this.loadingModels = true;
    this.toast('正在读模型列表…');
    try {
      const result: CloudListResult = await listCloudModels(this.baseUrl, this.apiKey);
      if (!result.ok) {
        AlertDialog.show({
          title: '读不到模型列表',
          message: result.error.length > 0 ? result.error : '未知原因',
          confirm: {
            value: '知道了',
            action: () => {
            }
          }
        });
        return;
      }
      const sheets: SheetInfo[] = [];
      for (let i = 0; i < result.models.length; i++) {
        const m: CloudModelInfo = result.models[i];
        sheets.push({
          title: (m.vision ? '✓' : '⚠') + ' ' + m.id + '\n    ' + m.reason,
          action: () => {
            this.model = m.id;
            if (!m.vision) {
              this.toast('这个看着像纯文本模型，识别截图可能失败');
            }
            this.renderState();
          }
        });
      }
      ActionSheet.show({
        title: '选一个能看图的模型',
        message: '',
        sheets: sheets,
        cancel: () => {
        }
      });
    } finally {
      this.loadingModels = false;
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

      Text('云端模型')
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
  formLabel(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .fontColor(T.textSecondary)
      .letterSpacing(0.24)
      .margin({ top: marginTop })
  }

  @Builder
  hint(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .lineHeight(18)
      .fontColor(T.textSecondary)
      .margin({ top: marginTop })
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
        this.loadModels();
      })
  }

  build() {
    Column() {
      this.topBar()
      Scroll(this.scroll) {
        Column() {
          Row() {
            Column() {
              Text('启用云端模型')
                .width('100%')
                .fontSize(14)
                .fontColor(T.textPrimary)
              Text('关掉就跳过云端，本地规则照样能用')
                .width('100%')
                .fontSize(12)
                .fontColor(T.textSecondary)
                .margin({ top: 2 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Toggle({ type: ToggleType.Switch, isOn: this.cloudEnabled })
              .selectedColor(T.accent)
              .onChange((isOn: boolean) => {
                if (isOn !== this.cloudEnabled) {
                  this.setEnabled(isOn);
                }
              })
          }
          .width('100%')
          .padding(16)
          .backgroundColor(T.card)
          .borderRadius(15)
          .border({ width: 1, color: T.cardEdge })
          .alignItems(VerticalAlign.Center)

          this.formLabel('服务地址', 18)
          TextInput({ text: this.baseUrl, placeholder: 'https://api.deepseek.com' })
            .width('100%')
            .fontSize(16)
            .fontColor(T.textPrimary)
            .placeholderColor(T.textSecondary)
            .backgroundColor(T.surface)
            .borderRadius(14)
            .border({ width: 1, color: T.cardStroke })
            .padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .margin({ top: 6 })
            .onChange((value: string) => {
              this.baseUrl = value;
            })
          this.hint('任何 OpenAI 兼容地址都行，例如 https://api.deepseek.com、https://dashscope.aliyuncs.com/compatible-mode/v1。', 4)

          this.formLabel('API Key', 16)
          TextInput({ text: this.apiKey, placeholder: 'sk-…' })
            .type(InputType.Password)
            .width('100%')
            .fontSize(16)
            .fontColor(T.textPrimary)
            .placeholderColor(T.textSecondary)
            .backgroundColor(T.surface)
            .borderRadius(14)
            .border({ width: 1, color: T.cardStroke })
            .padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .margin({ top: 6 })
            .onChange((value: string) => {
              this.apiKey = value;
              this.renderState();
            })

          this.formLabel('视觉模型', 16)
          TextInput({ text: this.model, placeholder: '' })
            .width('100%')
            .fontSize(16)
            .fontColor(T.textPrimary)
            .placeholderColor(T.textSecondary)
            .backgroundColor(T.surface)
            .borderRadius(14)
            .border({ width: 1, color: T.cardStroke })
            .padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .margin({ top: 6 })
            .onChange((value: string) => {
              this.model = value;
              this.renderState();
            })

          this.tonalButton('读取模型列表', 14)

          Text(this.stateText)
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(this.stateDanger ? T.danger : T.textSecondary)
            .margin({ top: 8 })

          Button('保存', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.onPrimary)
            .backgroundColor(T.primary)
            .borderRadius(18)
            .margin({ top: 18 })
            .onClick(() => {
              this.save();
            })

          this.hint('云端只在「开着 + 有 Key + 有网」时才会被调用；失败会自动退到本地模型或本地规则，不会让你空手。', 12)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 20, bottom: 28 })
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
