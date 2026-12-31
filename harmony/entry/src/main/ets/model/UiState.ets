/**
 * 页面进程内界面状态（不写盘）：屏幕/抽屉/快速记输入/编辑页未保存草稿/分组收展/滚动位置/窗口宽高。
 * 横竖屏切换或页面组件重建时由它保住「当前页面 + 未保存输入 + 选中项 + 滚动位置」。
 * 已保存的待办另存本机 Preferences。
 */
export class UiState {
  screen: string = 'home';
  drawerOpen: boolean = false;
  quickText: string = '';
  editTitle: string = '';
  editNote: string = '';
  editDurationText: string = '60';
  editRepeatIndex: number = 0;
  editStartMillis: number = 0;
  editExistingId: string = '';
  /** 编辑页正在编辑的日程是否全天：旋转/重建后要跟着 editExistingId 一起恢复，否则保存会把全天写丢。 */
  editAllDay: boolean = false;
  /** 打开编辑页时预填的时长文本（仅已有日程，新建为空）：旋转/重建后仍能判断用户是否改过时长。 */
  editOriginalDurationText: string = '';
  collapsedGroups: string[] = [];
  expandedGroups: string[] = [];
  scrollOffset: number = 0;
  widthVp: number = 0;
  heightVp: number = 0;
  // 设置页（SettingsActivity 每次 onCreate 都全收起；这里只在旋转重建时兜住，不写盘）
  settingsExpanded: boolean[] = [false, false, false, false, false, false, false, false];
  settingsScrollOffset: number = 0;
  // 「运行体检」是从设置进的（返回回设置）还是从首页健康 chip 进的（返回回首页）；只在进程内兜住
  healthFromSettings: boolean = false;
  // 「对账」是从设置「立即对账」进的（返回回设置）还是从抽屉进的（返回回首页）；只在进程内兜住
  reconcileFromSettings: boolean = false;
  /** 配置码页模式（生成/导入）：旋转/重建时保住，不写盘。 */
  configCodeMode: string = 'generate';
}

export const uiState: UiState = new UiState();
