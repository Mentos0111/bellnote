import { T } from '../theme/Theme';
/**
 * 「运行体检」页 —— Android 3.22.0 HealthActivity + activity_health.xml + item_health.xml 的对照复刻。
 *
 * 只执行鸿蒙官方 API 能真实判定的检查：日历权限、目标日历、通知权限、云端模型、本地模型、
 * ntfy 开启时的自动补查（检查与缓存逻辑集中在 data/HealthInspector.ets，首页两颗灯共用）。
 * 平台/本项目尚未具备能力、无法真实判定的检查项（截屏服务、后台电池白名单、自启动）
 * 一律不显示，绝不伪造「正常」。读取失败一律显示「无法判定」，不当成正常。
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  ACTION_CALENDAR, ACTION_NONE, ACTION_SETTINGS, CachedHealth, HealthItem, STATUS_BAD, STATUS_OK, STATUS_UNKNOWN,
  STATUS_WARN, healthFullTime, healthVendorLabel, inspectHealth, readCachedHealth, readStatusSnapshot,
  saveHealthCache, syncRecentLines
} from '../data/HealthInspector';
import { refreshNtfyPrefs } from '../ntfy/NtfyReceive';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteHealth';

// Android 3.22.0 values/colors.xml（Ink 浅色主题）+ drawable/dot_ok|dot_warn|dot_bad + bg_card

function statusText(status: number): string {
  if (status === STATUS_OK) {
    return '正常';
  }
  if (status === STATUS_WARN) {
    return '可优化';
  }
  if (status === STATUS_BAD) {
    return '需要处理';
  }
  return '无法判定';
}

function statusDotColor(status: number): string {
  if (status === STATUS_OK) {
    return T.ok;
  }
  if (status === STATUS_BAD) {
    return T.danger;
  }
  // Android dotOf：WARN 与 UNKNOWN 都用 dot_warn
  return T.warn;
}

function actionText(action: string): string {
  if (action === ACTION_CALENDAR) {
    return '去处理日历';
  }
  if (action === ACTION_SETTINGS) {
    return '去设置';
  }
  return '去开启';
}

@Component
export struct HealthPage {
  @State items: HealthItem[] = [];
  @State loading: boolean = true;
  @State checkedAt: number = 0;
  @State recentLines: string[] = [];
  onBack: () => void = () => {
  };
  onOpenSettings: () => void = () => {
  };
  private inspecting: boolean = false;
  private vendor: string = '';

  aboutToAppear(): void {
    this.vendor = healthVendorLabel();
    this.start();
  }

  private async start(): Promise<void> {
    this.loading = true;
    await this.loadCacheAndRecent();
    await this.recheck();
  }

  /** 先显示上次缓存（Android 的 Prefs health_cache / health_cached_at）+ 最近状态三行。 */
  private async loadCacheAndRecent(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    // B1：进体检页也要先清 bellnote_ntfy + bellnote_harmony 两份进程缓存，
    // 否则后台对账/补查刚写的值在本进程还是旧的（「最近状态」与缓存过滤都会读旧值）。
    await refreshNtfyPrefs(ctx);
    try {
      const cached: CachedHealth = await readCachedHealth(ctx);
      if (cached.items.length > 0) {
        this.items = cached.items;
        this.checkedAt = cached.cachedAt;
      }
    } catch (e) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'loadCache error=%{public}s', JSON.stringify(e));
    }
    try {
      const snap = await readStatusSnapshot(ctx);
      this.recentLines = syncRecentLines(snap);
    } catch (e) {
      // 读不到就保持空；不编造「最近状态」
      this.recentLines = [];
    }
  }

  /** 重新检测：只把真实读到的结果写回界面和缓存。 */
  private async recheck(): Promise<void> {
    if (this.inspecting) {
      return;
    }
    this.inspecting = true;
    this.loading = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const list = await inspectHealth(ctx);
      const at = Date.now();
      this.items = list;
      this.checkedAt = at;
      try {
        await saveHealthCache(ctx, list, at);
      } catch (eCache) {
        // 缓存写失败不影响本轮真实结果展示
        hilog.error(LOG_DOMAIN, LOG_TAG, 'saveCache error=%{public}s', JSON.stringify(eCache));
      }
      hilog.info(LOG_DOMAIN, LOG_TAG, 'health checked count=%{public}d', list.length);
    } catch (e) {
      // 整个检测异常：不写正常，保留既有结果（没有就停在「还没检测过」）
      hilog.error(LOG_DOMAIN, LOG_TAG, 'recheck error=%{public}s', JSON.stringify(e));
    } finally {
      this.inspecting = false;
      this.loading = false;
    }
  }

  private worst(): HealthItem | null {
    let w: HealthItem | null = null;
    for (let i = 0; i < this.items.length; i++) {
      if (w === null || this.items[i].status > w.status) {
        w = this.items[i];
      }
    }
    return w;
  }

  private pendingCount(): number {
    let n = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].status >= STATUS_WARN) {
        n++;
      }
    }
    return n;
  }

  private unknownCount(): number {
    let n = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].status === STATUS_UNKNOWN) {
        n++;
      }
    }
    return n;
  }

  /** Android HealthActivity.render 的三个标题 + 诚实补充的「无法判定」态（不把读失败说成「一切正常」）。 */
  private summaryTitle(): string {
    if (this.items.length === 0) {
      return this.loading ? '正在检测…' : '还没检测过';
    }
    const w = this.worst();
    if (w === null) {
      return '一切正常';
    }
    if (w.status === STATUS_BAD) {
      return '有 ' + this.pendingCount().toString() + ' 项需要处理';
    }
    if (w.status === STATUS_WARN) {
      return '一切可用，' + this.pendingCount().toString() + ' 项可优化';
    }
    if (w.status === STATUS_UNKNOWN) {
      return '有 ' + this.unknownCount().toString() + ' 项无法判定';
    }
    return '一切正常';
  }

  private summaryDetail(): string {
    if (this.items.length === 0) {
      return '点下面「重新检测」，几秒出结果';
    }
    const w = this.worst();
    return w !== null ? w.label + '：' + w.detail : '所有检查项都通过';
  }

  private summaryDotColor(): string {
    if (this.items.length === 0) {
      // Android 的空列表分支不改 summaryDot，保持 XML 默认的 dot_ok
      return T.ok;
    }
    const w = this.worst();
    return statusDotColor(w !== null ? w.status : STATUS_UNKNOWN);
  }

  private checkedAtText(): string {
    if (this.checkedAt <= 0) {
      return '';
    }
    const base = '检测于 ' + healthFullTime(this.checkedAt);
    return this.vendor.length > 0 ? base + '\u3000·\u3000' + this.vendor : base;
  }

  // ---------------- 原版基础样式（HealthActivity / activity_health.xml / item_health.xml） ----------------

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

      Text('运行体检')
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
  summaryCard() {
    Column() {
      Row() {
        Row()
          .width(9)
          .height(9)
          .borderRadius(4.5)
          .backgroundColor(this.summaryDotColor())
        Text(this.summaryTitle())
          .layoutWeight(1)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
          .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.summaryDetail())
        .width('100%')
        .fontSize(12)
        .lineHeight(20)
        .fontColor(T.textSecondary)
        .margin({ top: 8 })
    }
    .width('100%')
    .padding(18)
    .backgroundColor(T.card)
    .borderRadius(15)
    .border({ width: 1, color: T.cardEdge })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  itemCard(item: HealthItem) {
    Column() {
      Row() {
        Row()
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor(statusDotColor(item.status))
        Text(item.label)
          .layoutWeight(1)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
          .margin({ left: 10 })
          .maxLines(1)
        Text(statusText(item.status))
          .fontSize(11)
          .fontColor(T.textSecondary)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(item.detail)
        .width('100%')
        .fontSize(12)
        .lineHeight(18)
        .fontColor(T.textSecondary)
        .margin({ top: 6 })

      if (item.action !== ACTION_NONE && item.status !== STATUS_OK) {
        Row() {
          Button(actionText(item.action), { type: ButtonType.Normal })
            .height(38)
            .constraintSize({ minWidth: 96 })
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(T.surface)
            .borderRadius(16)
            .border({ width: 1, color: T.cardStroke })
            .padding({ left: 14, right: 14, top: 0, bottom: 0 })
            .onClick(() => {
              // Android 的 CALENDAR / SETTINGS 动作都是打开「设置」页
              this.onOpenSettings();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .margin({ top: 10 })
      }
    }
    .width('100%')
    .padding(16)
    .margin({ bottom: 10 })
    .backgroundColor(T.card)
    .borderRadius(15)
    .border({ width: 1, color: T.cardEdge })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  recentCard() {
    Column() {
      Text('最近状态')
        .width('100%')
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(T.textPrimary)
      Text(this.recentLines.join('\n'))
        .width('100%')
        .fontSize(12)
        .lineHeight(20)
        .fontColor(T.textSecondary)
        .margin({ top: 8 })
    }
    .width('100%')
    .padding(16)
    .margin({ top: 12 })
    .backgroundColor(T.card)
    .borderRadius(15)
    .border({ width: 1, color: T.cardEdge })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column() {
          this.summaryCard()

          Column() {
            ForEach(this.items, (item: HealthItem) => {
              this.itemCard(item)
            }, (item: HealthItem) => item.id + '|' + item.status.toString() + '|' + item.detail)
          }
          .width('100%')
          .margin({ top: 12 })

          this.recentCard()

          Button('重新检测', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.onPrimary)
            .backgroundColor(T.primary)
            .borderRadius(18)
            .margin({ top: 20 })
            .onClick(() => {
              this.recheck();
            })

          Text(this.checkedAtText())
            .width('100%')
            .fontSize(11)
            .fontColor(T.textSecondary)
            .textAlign(TextAlign.Center)
            .margin({ top: 10 })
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
