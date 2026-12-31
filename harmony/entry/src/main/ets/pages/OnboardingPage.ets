import { T } from '../theme/Theme';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  ensureCalendarAccess, getTargetCalendarId, hasCalendarAccess, listAccessibleCalendars
} from '../data/CalendarStore';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteOnboarding';

// Android 3.22.0 activity_onboarding.xml + OnboardingActivity.kt（Ink 浅色主题）

const STAGE2_INTRO = '如何实现';
const STAGE2_TITLE = '先授权，再开始';
const DEFAULT_MODEL = 'deepseek-flash';
const ONBOARDED_KEY = 'onboarded';
const API_KEY_KEY = 'deepseek_api_key';
const MODEL_KEY = 'deepseek_vlm_model';

const ONB_ENGINE_HINT =
  '设置 → 输入渠道 → 截图识别里，本地规则常亮，云端模型 / 本地模型可以分别打开。';
const ONB_FEEDBACK_TITLE = '用着不顺手，随时说';
const ONB_FEEDBACK_BODY =
  '卡住、识别不对、日历没写进去，都可以直接说。点下面这个按钮，版本、机型、设置和最近的运行信息会打成一个包，发过来就行。';
const ONB_FEEDBACK_ACTION = '打包诊断并反馈';
const ONB_FEEDBACK_HINT = '包里不含待办标题和推送原文，API Key 与 ntfy 主题只报配置状态。';
const CALENDAR_HELP_TITLE = '日历不止一个？';
const CALENDAR_HELP_MESSAGE = '手机里的日历可以有很多份：本地日历、各个邮箱账号同步来的日历、别的 App 自己建的日历。' +
  '它们互相独立，Bellnote 只往你选中的那一份里写。\n\n' +
  '想让待办出现在系统日历里、靠系统日历弹提醒：\n' +
  '1. 选一个系统日历 App 会显示的日历（没账号时用列表最后的「＋ 新建本地日历…」）；\n' +
  '2. 在系统日历 App 里确认这个日历是勾选显示的，并且允许它发通知；\n' +
  '3. Bellnote 里的提醒时间会一起写进事件，系统日历到点弹提醒。';

const DOTS: number[] = [0, 1, 2, 3, 4, 5];

/**
 * 新手引导（Android 3.22.0 OnboardingActivity，六页）：
 * 0 记法 → 1 权限（先「如何实现」再换词「先授权，再开始」）→ 2 截图识别（可选，API Key / 视觉模型）
 * → 3 写进哪个日历 → 4 反馈 → 5 结束。底部进度点 + 「下一步」/「开始使用」。
 *
 * 真接线：日历读写权限（abilityAccessCtrl）、通知权限（notificationManager）、API Key / 视觉模型 / onboarded 写 Preferences。
 * 平台做不到的保留原版行/原文案，点按提示「该功能暂未适配」：读取相册、截屏服务（无障碍）、选日历、打包诊断并反馈。
 * 没有抄 Android 的逐元素淡入动画（只保留第二页「如何实现」→「先授权，再开始」的延时换词），也未做左右拖拽翻页。
 */
@Component
export struct OnboardingPage {
  @State step: number = 0;
  @State calGranted: boolean = false;
  @State notifyGranted: boolean = false;
  @State calText: string = '（还没给日历权限）';
  @State calHintVisible: boolean = true;
  @State calHintText: string = '下一步里点「日历读写」授权后，这里会自动列出来';
  @State stage2Title: string = STAGE2_INTRO;
  @State stage2BodyVisible: boolean = false;
  @State apiKey: string = '';
  @State model: string = DEFAULT_MODEL;
  onBack: () => void = () => {
  };
  onFinish: () => void = () => {
  };
  private stageTimer: number = -1;
  private finishing: boolean = false;
  private requestingCalendar: boolean = false;
  private requestingNotify: boolean = false;

  aboutToAppear(): void {
    this.init();
  }

  aboutToDisappear(): void {
    this.clearStageTimer();
  }

  private async init(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      this.apiKey = await p.get(API_KEY_KEY, '') as string;
      const storedModel = await p.get(MODEL_KEY, DEFAULT_MODEL) as string;
      this.model = storedModel !== undefined && storedModel !== null && storedModel.trim().length > 0
        ? storedModel : DEFAULT_MODEL;
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'read config prefs failed');
    }
    await this.refreshPermissionRows();
    await this.loadCalendarInfo();
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (e) {
      // ignore
    }
  }

  // ---------------- 权限与配置（对齐 OnboardingActivity.refreshPermissionRows / loadCalendars） ----------------

  private async refreshPermissionRows(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      this.calGranted = await hasCalendarAccess(ctx);
    } catch (e) {
      this.calGranted = false;
    }
    try {
      this.notifyGranted = await notificationManager.isNotificationEnabled();
    } catch (e) {
      this.notifyGranted = false;
    }
  }

  private async loadCalendarInfo(): Promise<void> {
    if (!this.calGranted) {
      this.calText = '（还没给日历权限）';
      this.calHintVisible = true;
      this.calHintText = '下一步里点「日历读写」授权后，这里会自动列出来';
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const prefId = await getTargetCalendarId(ctx);
      if (prefId < 0) {
        this.calText = '（读取目标日历设置失败，暂时显示不了）';
        this.calHintVisible = true;
        this.calHintText = '读取失败不代表没有日历，请到设置里重新选择目标日历';
        return;
      }
      const res = await listAccessibleCalendars(ctx);
      if (!res.ok) {
        this.calText = '（读取日历列表失败，暂时显示不了）';
        this.calHintVisible = true;
        this.calHintText = '请稍后重试，或到设置里重新选择目标日历';
        return;
      }
      if (prefId > 0 && res.ids.indexOf(prefId) < 0) {
        this.calText = '（设置里的目标日历已不存在，请到设置里重新选择）';
        this.calHintVisible = true;
        this.calHintText = '目标日历可能被删了，请到设置里重选目标日历';
        return;
      }
      if (!res.targetOk || res.selectedId <= 0) {
        if (res.ids.length === 0) {
          this.calText = '（没有可写日历）';
          this.calHintVisible = false;
          return;
        }
        this.calText = '（目标日历状态读不出来，请到设置里重新选择）';
        this.calHintVisible = true;
        this.calHintText = '稍后再试，或到设置里重新选择目标日历';
        return;
      }
      const idx = res.ids.indexOf(res.selectedId);
      const label = idx >= 0 && idx < res.labels.length ? res.labels[idx] : '';
      if (label.length > 0 && label !== '（未知日历）') {
        this.calText = label;
        this.calHintVisible = false;
      } else {
        this.calText = '（日历名读不出来，id=' + res.selectedId.toString() + '）';
        this.calHintVisible = false;
      }
    } catch (e) {
      this.calText = '（读取目标日历失败，请稍后重试）';
      this.calHintVisible = true;
      this.calHintText = '读取失败不代表没有日历，请到设置里重新选择目标日历';
    }
  }

  private async requestCalendar(): Promise<void> {
    if (this.calGranted) {
      this.toast('日历权限已经有了');
      this.loadCalendarInfo();
      return;
    }
    if (this.requestingCalendar) {
      return;
    }
    this.requestingCalendar = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      await ensureCalendarAccess(ctx);
    } catch (e) {
      // 申请失败保持未授权态
    } finally {
      this.requestingCalendar = false;
    }
    await this.refreshPermissionRows();
    await this.loadCalendarInfo();
  }

  private async requestNotify(): Promise<void> {
    if (this.notifyGranted) {
      this.toast('通知已经开着');
      return;
    }
    if (this.requestingNotify) {
      return;
    }
    this.requestingNotify = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      await notificationManager.requestEnableNotification(ctx);
    } catch (e) {
      this.toast('去系统设置里允许 Bellnote 的通知');
    } finally {
      this.requestingNotify = false;
    }
    await this.refreshPermissionRows();
  }

  private showCalendarHelp(): void {
    AlertDialog.show({
      title: CALENDAR_HELP_TITLE,
      message: CALENDAR_HELP_MESSAGE,
      confirm: {
        value: '知道了',
        action: () => {
        }
      }
    });
  }

  // ---------------- 翻页（对齐 goTo / afterPageChanged / playStage2 / finishOnboarding） ----------------

  private clearStageTimer(): void {
    if (this.stageTimer >= 0) {
      clearTimeout(this.stageTimer);
      this.stageTimer = -1;
    }
  }

  private resetStage2(): void {
    this.clearStageTimer();
    this.stage2Title = STAGE2_INTRO;
    this.stage2BodyVisible = false;
  }

  private playStage2(): void {
    this.clearStageTimer();
    this.stage2Title = STAGE2_INTRO;
    this.stage2BodyVisible = false;
    this.stageTimer = setTimeout(() => {
      this.stageTimer = -1;
      this.stage2Title = STAGE2_TITLE;
      this.stage2BodyVisible = true;
    }, 900);
  }

  private goTo(target: number): void {
    if (target === this.step || target < 0 || target > DOTS.length - 1) {
      return;
    }
    if (this.step === 1 && target > 1 && !this.calGranted) {
      this.toast('先把日历权限开了才能继续');
      return;
    }
    this.step = target;
    if (target === 1) {
      this.playStage2();
    } else {
      this.resetStage2();
    }
    if (target === 3) {
      this.loadCalendarInfo();
    }
  }

  private next(): void {
    if (this.step === 1 && !this.calGranted) {
      this.toast('先把日历权限开了才能继续');
      return;
    }
    if (this.step < DOTS.length - 1) {
      this.goTo(this.step + 1);
    } else {
      this.finishOnboarding();
    }
  }

  /** 对齐 OnboardingActivity.persistConfig / finishOnboarding：非空才写 Key/模型，再记 onboarded=true。 */
  private async finishOnboarding(): Promise<void> {
    if (this.finishing) {
      return;
    }
    this.finishing = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = await preferences.getPreferences(ctx, { name: 'bellnote_harmony' });
      const key = this.apiKey.trim();
      if (key.length > 0) {
        await p.put(API_KEY_KEY, key);
      }
      const model = this.model.trim();
      if (model.length > 0) {
        await p.put(MODEL_KEY, model);
      }
      await p.put(ONBOARDED_KEY, true);
      await p.flush();
      hilog.info(LOG_DOMAIN, LOG_TAG, 'onboarding finished');
    } catch (e) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'onboarding finished write failed');
    } finally {
      this.finishing = false;
    }
    this.onFinish();
  }

  // ---------------- builders ----------------

  @Builder
  hero(icon: Resource) {
    Row() {
      Image(icon)
        .width(48)
        .height(48)
        .colorFilter(T.primary)
    }
    .width(112)
    .height(112)
    .borderRadius(56)
    .backgroundColor(T.chipBg)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: 14 })
  }

  @Builder
  pageTitle(text: string) {
    Text(text)
      .width('100%')
      .fontSize(28)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.textPrimary)
  }

  @Builder
  formLabel(text: string) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .fontColor(T.textSecondary)
      .margin({ top: 16 })
  }

  @Builder
  permRow(label: string, kind: string, action: () => void) {
    Row() {
      Text(label)
        .width(88)
        .fontSize(14)
        .fontColor(T.textPrimary)
      if (kind === 'calendar') {
        Text(this.calGranted ? '已开启' : '未开启')
          .layoutWeight(1)
          .fontSize(13)
          .fontColor(this.calGranted ? T.ok : T.danger)
          .textAlign(TextAlign.End)
      } else if (kind === 'notify') {
        Text(this.notifyGranted ? '已开启' : '建议开启')
          .layoutWeight(1)
          .fontSize(13)
          .fontColor(this.notifyGranted ? T.ok : T.textSecondary)
          .textAlign(TextAlign.End)
      } else {
        Text('建议开启')
          .layoutWeight(1)
          .fontSize(13)
          .fontColor(T.textSecondary)
          .textAlign(TextAlign.End)
      }
    }
    .width('100%')
    .height(50)
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      action();
    })
  }

  @Builder
  permDivider() {
    Row()
      .width('100%')
      .height(1)
      .backgroundColor(T.divider)
  }

  @Builder
  step1() {
    Column() {
      this.hero($r('app.media.ic_onb_quick'))
      this.pageTitle('记一条，只要一步')
      Text('一句话、一张截图、一次分享，都能变成日历里的待办。')
        .width('100%')
        .fontSize(14)
        .fontColor(T.textSecondary)
        .lineHeight(22)
        .margin({ top: 8 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  step2() {
    Column() {
      this.hero($r('app.media.ic_onb_shield'))
      // 注意：@Builder 按值传参不会随状态刷新，这里直接写 Text 读 this.stage2Title（实测传参版停在「如何实现」）
      Text(this.stage2Title)
        .width('100%')
        .fontSize(28)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.textPrimary)
      if (this.stage2BodyVisible) {
        Column() {
          Text('日历用来写待办，相册用来识别截图，通知让提醒能弹出来。')
            .width('100%')
            .fontSize(14)
            .fontColor(T.textSecondary)
          Column() {
            this.permRow('日历读写', 'calendar', () => {
              this.requestCalendar();
            })
            this.permDivider()
            this.permRow('读取相册', 'media', () => {
              this.toast('该功能暂未适配');
            })
            this.permDivider()
            this.permRow('截屏服务（无障碍）', 'a11y', () => {
              this.toast('该功能暂未适配');
            })
            this.permDivider()
            this.permRow('通知', 'notify', () => {
              this.requestNotify();
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          .backgroundColor(T.card)
          .borderRadius(15)
          .border({ width: 1, color: T.cardEdge })
          .margin({ top: 18 })

          if (!this.calGranted) {
            Text('还要开：日历读写')
              .width('100%')
              .fontSize(12)
              .fontColor(T.danger)
              .margin({ top: 12 })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  step3() {
    Column() {
      this.hero($r('app.media.ic_screenshot'))
      this.pageTitle('截图识别（可选）')
      Text('不配 Key 也能用：本地识别完全不联网，就在手机上把字读出来。')
        .width('100%')
        .fontSize(14)
        .fontColor(T.textSecondary)
        .lineHeight(20)
        .margin({ top: 6 })
      Text(ONB_ENGINE_HINT)
        .width('100%')
        .fontSize(12)
        .fontColor(T.textSecondary)
        .lineHeight(18)
        .margin({ top: 10 })
      this.formLabel('DeepSeek API Key')
      TextInput({ placeholder: 'sk-…', text: this.apiKey })
        .width('100%')
        .height(52)
        .fontSize(16)
        .fontColor(T.textPrimary)
        .placeholderColor(T.textSecondary)
        .type(InputType.Password)
        .backgroundColor(T.surface)
        .borderRadius(14)
        .border({ width: 1, color: T.cardStroke })
        .padding({ left: 14, right: 14 })
        .margin({ top: 6 })
        .onChange((value: string) => {
          this.apiKey = value;
        })
      this.formLabel('视觉模型')
      TextInput({ text: this.model })
        .width('100%')
        .height(52)
        .fontSize(16)
        .fontColor(T.textPrimary)
        .placeholderColor(T.textSecondary)
        .backgroundColor(T.surface)
        .borderRadius(14)
        .border({ width: 1, color: T.cardStroke })
        .padding({ left: 14, right: 14 })
        .margin({ top: 6 })
        .onChange((value: string) => {
          this.model = value;
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  step4() {
    Column() {
      this.hero($r('app.media.ic_onb_calendar'))
      Row() {
        Text('写进哪个日历')
          .layoutWeight(1)
          .fontSize(28)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
        Row() {
          Image($r('app.media.ic_onb_help'))
            .width(22)
            .height(22)
            .colorFilter(T.primary)
        }
        .width(36)
        .height(36)
        .borderRadius(18)
        .backgroundColor(T.iconBg)
        .border({ width: 1, color: T.cardStroke })
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.showCalendarHelp();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text('选一次就行，之后随时能改。')
        .width('100%')
        .fontSize(14)
        .fontColor(T.textSecondary)
        .margin({ top: 6 })

      Row() {
        Text(this.calText)
          .layoutWeight(1)
          .fontSize(16)
          .fontColor(this.calGranted ? T.textPrimary : T.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .height(52)
      .padding({ left: 14, right: 14 })
      .backgroundColor(T.surface)
      .borderRadius(14)
      .border({ width: 1, color: T.cardStroke })
      .margin({ top: 20 })
      .onClick(() => {
        if (!this.calGranted) {
          this.toast('先给日历权限，再点一次');
          this.requestCalendar();
        } else {
          // 鸿蒙 CalendarKit 只能写本应用默认/自建日历，选别的日历做不到：保留原控件，点按提示未适配。
          this.toast('该功能暂未适配');
        }
      })

      if (this.calHintVisible) {
        Text(this.calHintText)
          .width('100%')
          .fontSize(12)
          .fontColor(T.textSecondary)
          .lineHeight(18)
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  stepFeedback() {
    Column() {
      this.hero($r('app.media.ic_onb_help'))
      this.pageTitle(ONB_FEEDBACK_TITLE)
      Text(ONB_FEEDBACK_BODY)
        .width('100%')
        .fontSize(14)
        .fontColor(T.textSecondary)
        .lineHeight(22)
        .margin({ top: 8 })
      Button(ONB_FEEDBACK_ACTION, { type: ButtonType.Normal })
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.primary)
        .backgroundColor(T.surface)
        .borderRadius(16)
        .border({ width: 1, color: T.cardStroke })
        .margin({ top: 22 })
        .onClick(() => {
          this.toast('该功能暂未适配');
        })
      Text(ONB_FEEDBACK_HINT)
        .width('100%')
        .fontSize(12)
        .fontColor(T.textSecondary)
        .lineHeight(18)
        .margin({ top: 10 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  step5() {
    Column() {
      this.hero($r('app.media.ic_onb_check'))
      this.pageTitle('可以开始用了')
      Text('首页敲一句就能记，设置里都能改。')
        .width('100%')
        .fontSize(14)
        .fontColor(T.textSecondary)
        .lineHeight(22)
        .margin({ top: 8 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  bottomBar() {
    Row() {
      Row() {
        ForEach(DOTS, (i: number) => {
          Row()
            .width(i === this.step ? 18 : 6)
            .height(6)
            .borderRadius(100)
            .backgroundColor(i <= this.step ? T.primary : T.textSecondary)
            .opacity(i <= this.step ? 1 : 0.35)
            .margin({ right: 6 })
        })
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)

      Button(this.step === DOTS.length - 1 ? '开始使用' : '下一步', { type: ButtonType.Normal })
        .height(44)
        .padding({ left: 22, right: 22, top: 0, bottom: 0 })
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.onPrimary)
        .backgroundColor(T.primary)
        .borderRadius(18)
        .opacity(this.step === 1 && !this.calGranted ? 0.4 : 1)
        .onClick(() => {
          this.next();
        })
    }
    .width('100%')
    .padding({ left: 28, right: 28, top: 10, bottom: 22 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.TopStart }) {
        // 顶部一层很淡的底色渐晕（Android bg_ambient：chip_bg → 透明，440dp）
        Column()
          .width('100%')
          .height(440)
          .linearGradient({
            angle: 180,
            colors: [[T.chipBg, 0.0], [T.chipBg00, 1.0]]
          })

        Column() {
          if (this.step === 0) {
            this.step1()
          } else if (this.step === 1) {
            this.step2()
          } else if (this.step === 2) {
            this.step3()
          } else if (this.step === 3) {
            this.step4()
          } else if (this.step === 4) {
            this.stepFeedback()
          } else {
            this.step5()
          }
        }
        .width('100%')
        .height('100%')
        .padding({ left: 28, right: 28, top: 56, bottom: 104 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)

      this.bottomBar()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(T.windowBg)
  }
}
