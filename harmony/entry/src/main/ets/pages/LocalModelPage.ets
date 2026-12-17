import { common } from '@kit.AbilityKit';
import { T } from '../theme/Theme';
import {
  LOCAL_MODELS, LocalModelDef, localModelById, localModelBytes, localModelPath, isLocalModelReady,
  openAiPrefs, readLocalModelEnabled, readLocalModelId
} from '../model/AiSettings';
import { fileIo as fs } from '@kit.CoreFileKit';

/**
 * 本地模型页（Android 3.22.0 LocalModelActivity + activity_local_model.xml）。
 * 真读写 Android 同名键：local_model_enabled / local_model_id；模型列表/名称/体积逐条照 LocalModels.kt。
 * 本版本没有本地模型下载器与推理引擎：下载/重新下载/试跑只提示「该功能暂未适配」，不伪造进度或结果；
 * 磁盘上真有模型文件时才按原版显示「已下载 / 上次没下完 / 删除模型」。
 */
@Component
export struct LocalModelPage {
  @State localEnabled: boolean = false;
  @State selectedId: string = 'gemma-1b';
  @State ready: boolean = false;
  @State fileBytes: number = 0;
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
      this.localEnabled = await readLocalModelEnabled(p);
      this.selectedId = await readLocalModelId(p);
      this.refreshFile();
    } catch (e) {
      this.toast('读取设置失败，请再试一次');
    }
  }

  private refreshFile(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const model = localModelById(this.selectedId);
      this.fileBytes = localModelBytes(ctx, model);
      this.ready = isLocalModelReady(ctx, model);
    } catch (e) {
      this.fileBytes = 0;
      this.ready = false;
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  private notAvailable(): void {
    this.toast('该功能暂未适配');
  }

  private subtitleText(): string {
    const model = localModelById(this.selectedId);
    return '在手机上跑 ' + model.name + '（' + model.sizeMb + ' MB），不联网';
  }

  private stateText(): string {
    const model = localModelById(this.selectedId);
    if (this.ready) {
      return '已下载：' + model.name + '（' + model.sizeMb + ' MB）。识别时在手机上跑，不联网。';
    }
    if (this.fileBytes > 0) {
      return '上次没下完（' + Math.floor(this.fileBytes / 1024 / 1024) + ' MB / ' + model.sizeMb +
        ' MB），点下面重新下载。';
    }
    return '当前选的是 ' + model.name + '，还没下载（' + model.sizeMb + ' MB）。';
  }

  private actionText(): string {
    const model = localModelById(this.selectedId);
    if (this.ready) {
      return '试跑一次';
    }
    if (this.fileBytes > 0) {
      return '重新下载（' + model.sizeMb + ' MB）';
    }
    return '下载模型（' + model.sizeMb + ' MB）';
  }

  /** LocalModelActivity.onSwitch：立即写 local_model_enabled；开了但没模型时弹原版「还要下载模型」。 */
  private async onSwitch(on: boolean): Promise<void> {
    this.localEnabled = on;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await openAiPrefs(ctx);
      await p.put('local_model_enabled', on);
      await p.flush();
    } catch (e) {
      this.toast('保存失败，请再试一次');
    }
    if (on && !this.ready) {
      AlertDialog.show({
        title: '还要下载模型',
        message: '本地模型约 657 MB。不下载的话这一路会被跳过，识别照样走云端或本地规则。',
        primaryButton: {
          value: '开始下载',
          action: () => {
            this.notAvailable();
          }
        },
        secondaryButton: {
          value: '先不下',
          action: () => {
          }
        }
      });
    }
  }

  private onAction(): void {
    if (this.ready) {
      // 本地推理引擎（LocalLlm）未移植：不伪造试跑结果
      this.notAvailable();
      return;
    }
    // 本地模型下载器（Android DownloadManager）未移植：不伪造下载进度
    this.notAvailable();
  }

  private confirmDelete(): void {
    AlertDialog.show({
      title: '删除模型？',
      message: '会释放 657 MB。删除后「本地模型」这一路自动跳过，识别改走云端或本地规则。',
      primaryButton: {
        value: '删除',
        action: () => {
          this.deleteSelected();
        }
      },
      secondaryButton: {
        value: '取消',
        action: () => {
        }
      }
    });
  }

  private async deleteSelected(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const model = localModelById(this.selectedId);
      try {
        fs.unlinkSync(localModelPath(ctx, model));
      } catch (e) {
        // 文件不存在也算删除成功（原版 File.delete 不抛）
      }
      const p = await openAiPrefs(ctx);
      await p.put('local_model_enabled', false);
      await p.flush();
      this.localEnabled = false;
      this.refreshFile();
      this.toast('已删除');
    } catch (e) {
      this.toast('删除失败，请再试一次');
    }
  }

  private pickModel(): void {
    const sheets: SheetInfo[] = [];
    for (let i = 0; i < LOCAL_MODELS.length; i++) {
      const m: LocalModelDef = LOCAL_MODELS[i];
      const ctx = getContext(this) as common.UIAbilityContext;
      const mark = isLocalModelReady(ctx, m) ? '（已下载）' : '';
      sheets.push({
        title: m.name + '\n' + m.desc + mark,
        action: () => {
          this.selectModel(m.id);
        }
      });
    }
    ActionSheet.show({
      title: '选本地模型',
      message: '',
      sheets: sheets,
      cancel: () => {
      }
    });
  }

  private async selectModel(id: string): Promise<void> {
    this.selectedId = id;
    this.refreshFile();
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await openAiPrefs(ctx);
      await p.put('local_model_id', id);
      await p.flush();
    } catch (e) {
      this.toast('保存失败，请再试一次');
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

      Text('本地模型')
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
  }

  build() {
    Column() {
      this.topBar()
      Scroll(this.scroll) {
        Column() {
          Row() {
            Column() {
              Text('启用本地模型')
                .width('100%')
                .fontSize(14)
                .fontColor(T.textPrimary)
              Text(this.subtitleText())
                .width('100%')
                .fontSize(12)
                .fontColor(T.textSecondary)
                .margin({ top: 2 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Toggle({ type: ToggleType.Switch, isOn: this.localEnabled })
              .selectedColor(T.accent)
              .onChange((isOn: boolean) => {
                if (isOn !== this.localEnabled) {
                  this.onSwitch(isOn);
                }
              })
          }
          .width('100%')
          .padding(16)
          .backgroundColor(T.card)
          .borderRadius(15)
          .border({ width: 1, color: T.cardEdge })
          .alignItems(VerticalAlign.Center)

          Text(this.stateText())
            .width('100%')
            .fontSize(13)
            .lineHeight(20)
            .fontColor(T.textSecondary)
            .margin({ top: 14 })

          Button('切换模型', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(T.surface)
            .borderRadius(16)
            .border({ width: 1, color: T.cardStroke })
            .margin({ top: 10 })
            .onClick(() => {
              this.pickModel();
            })

          Button(this.actionText(), { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(T.surface)
            .borderRadius(16)
            .border({ width: 1, color: T.cardStroke })
            .margin({ top: 12 })
            .onClick(() => {
              this.onAction();
            })

          if (this.fileBytes > 0) {
            Button('删除模型', { type: ButtonType.Normal })
              .width('100%')
              .height(44)
              .fontSize(15)
              .fontColor(T.danger)
              .backgroundColor(Color.Transparent)
              .borderRadius(0)
              .margin({ top: 8 })
              .onClick(() => {
                this.confirmDelete();
              })
          }

          Text('模型只在这台手机上跑，不会把截图或文字发出去；没装好或没认出结果时，自动退回本地规则。')
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(T.textSecondary)
            .margin({ top: 14 })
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
