import { common } from '@kit.AbilityKit';
import errorManager from '@ohos.app.ability.errorManager';
import { fileIo as fs } from '@kit.CoreFileKit';

/**
 * 崩溃自捕获（对齐 Android 3.22.0 util/CrashLog.kt）：
 * 把最近一次未捕获异常写到应用私有目录 `files/crash_last.txt`，设置页「崩溃日志」能看/清。
 * Android 用 Thread.setDefaultUncaughtExceptionHandler；Harmony 用官方
 * `errorManager.on('error', observer)`（仅 JS 主线程未捕获异常，onUnhandledException 给消息+堆栈）。
 * 文件格式、20,000 字上限、新记录在前与 Android 一致。
 */

const FILE_NAME = 'crash_last.txt';
const MAX_CHARS = 20000;

let installed: boolean = false;

function two(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

function stampNow(): string {
  const d = new Date();
  return d.getFullYear().toString() + '-' + two(d.getMonth() + 1) + '-' + two(d.getDate()) + ' ' +
    two(d.getHours()) + ':' + two(d.getMinutes()) + ':' + two(d.getSeconds());
}

function crashPath(ctx: common.UIAbilityContext): string {
  return ctx.filesDir + '/' + FILE_NAME;
}

function writeCrash(ctx: common.UIAbilityContext, errMsg: string): void {
  try {
    const entry = '==== ' + stampNow() + '  线程 main ====\n' + errMsg + '\n';
    const path = crashPath(ctx);
    let old = '';
    try {
      if (fs.accessSync(path)) {
        old = fs.readTextSync(path);
      }
    } catch (e) {
      old = '';
    }
    const merged = (entry + old).substring(0, MAX_CHARS);
    const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(f.fd, merged);
    } finally {
      fs.closeSync(f);
    }
  } catch (e) {
    // 写崩溃日志失败绝不能再抛
  }
}

class CrashObserver {
  private ctx: common.UIAbilityContext;

  constructor(ctx: common.UIAbilityContext) {
    this.ctx = ctx;
  }

  onUnhandledException(errMsg: string): void {
    writeCrash(this.ctx, errMsg);
  }
}

/** 装到 EntryAbility.onCreate：与 Android Application.onCreate 里 CrashLog.install 对应。 */
export function installCrashLog(ctx: common.UIAbilityContext): void {
  if (installed) {
    return;
  }
  try {
    errorManager.on('error', new CrashObserver(ctx));
    installed = true;
  } catch (e) {
    // 装不上就不装，不影响启动
  }
}

export async function readCrashLog(ctx: common.UIAbilityContext): Promise<string | null> {
  const path = crashPath(ctx);
  try {
    if (!fs.accessSync(path)) {
      return null;
    }
    const text = fs.readTextSync(path);
    return text.trim().length > 0 ? text : null;
  } catch (e) {
    return null;
  }
}

export function clearCrashLog(ctx: common.UIAbilityContext): void {
  const path = crashPath(ctx);
  try {
    if (fs.accessSync(path)) {
      fs.unlinkSync(path);
    }
  } catch (e) {
    // ignore
  }
}
