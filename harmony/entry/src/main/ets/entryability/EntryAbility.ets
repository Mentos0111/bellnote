import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  applySystemBars, bootTheme, onConfigurationUpdate as onThemeConfigurationUpdate, refreshFromContext
} from '../theme/Theme';
import { installCrashLog } from '../util/CrashLog';
import { OPEN_TARGET_RECONCILE, setOpenTarget } from '../model/OpenTarget';

const DOMAIN = 0x0001;
const TAG = 'Bellnote';

/** 差异通知点击：want 参数 bellnoteOpen=reconcile → 写进 AppStorage，Index 收到后切到对账页。 */
function handleOpenWant(want: Want): void {
  try {
    const params = want.parameters;
    if (params === undefined || params === null) {
      return;
    }
    const raw = params['bellnoteOpen'];
    if (typeof raw === 'string' && (raw as string) === OPEN_TARGET_RECONCILE) {
      setOpenTarget(OPEN_TARGET_RECONCILE);
      hilog.info(DOMAIN, TAG, 'EntryAbility wants open target reconcile');
    }
  } catch (e) {
    // ignore
  }
}

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onCreate');
    handleOpenWant(want);
    // 首帧前按 Android 同名键 theme_mode 定好明暗（默认 system 跟随系统）。
    bootTheme(this.context);
    // 对齐 Android Application.onCreate 的 CrashLog.install：最近一次未捕获异常写私有文件，设置→诊断与帮助→崩溃日志可看/清。
    installCrashLog(this.context);
  }

  /** 已在运行时点通知：want 再进来一次（默认单例 launchType 走 onNewWant）。 */
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onNewWant');
    handleOpenWant(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onWindowStageCreate');
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'loadContent succeeded');
      applySystemBars(this.context);
      // loadContent 回调当下窗口刚创建，立即设系统栏颜色偶尔不生效（冷启动后底部手势条仍是白色）；
      // 等首帧画完再补一次（setThemeMode 时同步调用是生效的，说明只是时机问题）。
      setTimeout(() => {
        applySystemBars(this.context);
      }, 800);
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onForeground');
    refreshFromContext(this.context);
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onBackground');
  }

  /** 系统深浅切换（以及应用级 setColorMode 引起的配置变化）都会到这里；只有「跟随系统」会采用。 */
  onConfigurationUpdate(newConfig: Configuration): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onConfigurationUpdate');
    onThemeConfigurationUpdate(newConfig.colorMode === undefined ? -1 : newConfig.colorMode as number);
  }
}
