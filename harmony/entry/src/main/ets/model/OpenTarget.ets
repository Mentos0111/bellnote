/**
 * 通知点击后的页面路由目标：WorkScheduler 发通知时带上 want 参数 bellnoteOpen=reconcile，
 * EntryAbility 在 onCreate/onNewWant 里读出来写进 AppStorage，Index 用 @StorageLink 收到后切到对账页。
 */
export const OPEN_TARGET_KEY: string = 'bellnoteOpenTarget';
export const OPEN_TARGET_RECONCILE: string = 'reconcile';

export function setOpenTarget(target: string): void {
  try {
    AppStorage.setOrCreate<string>(OPEN_TARGET_KEY, target);
  } catch (e) {
    // 极早期/没有 UI 时忽略；页面加载后读到当前值即可
  }
}
