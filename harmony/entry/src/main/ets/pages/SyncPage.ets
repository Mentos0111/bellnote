import { T } from '../theme/Theme';
/**
 * 跨设备同步页（Android 3.22.0 SyncActivity.kt + activity_sync.xml 的 ArkUI 移植）。
 * 结构/文案/按钮顺序照原版；本轮只接「仅 Bellnote 账本」范围：新建/加入/立即同步/导出/导入/停用/复制配对码。
 * 「分享配对码」「处理冲突」「系统日历全部待办」未适配：保留原按钮/选项，点按如实提示，不假装成功。
 */
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { systemShare } from '@kit.ShareKit';
import { notifySyncApplied, requestAutoSync } from '../sync/SyncAuto';
import {
  ApplyReport, ExportResult, ImportInspection, NetSyncResult, SyncEngine, SyncStatus, describeNetError,
  syncUserMessage
} from '../sync/SyncEngine';
import { CalendarScopeProbeResult, probeCalendarScope, probeSummaryText } from '../sync/CalendarScopeProbe';
import { MAX_PACKAGE_BYTES, NTFY_DEFAULT, SyncFormatException, checkEndpoint } from '../sync/SyncModels';
import { SCOPE_ALL_CALENDAR, SCOPE_BELLNOTE } from '../sync/SyncCodec';
import { SpaceDevice, roleLabel, ROLE_OWNER, ROLE_PENDING, ROLE_ADMIN, ROLE_MEMBER } from '../sync/SpaceDoc';


const SYNC_INTRO = '每条事项在编辑页单独勾选是否同步；没勾的只留在本机。';
const SCOPE_LABEL = '同步范围（新建时选；加入时跟随对方配对码）';
const SCOPE_EXPLAIN = '仅 Bellnote：只带 Bellnote 自己记的待办，行为和以前完全一样。\n系统日历全部待办：只扫可写的系统日历里「今天本地零点起还没结束」的日程（含全天、跨天、重复系列整条、地点、备注、原始重复规则；不含只读的节假日/生日订阅，也不含多年以前已结束的历史）。含参会人的账号日程只作只读单向复制：另一台只收到独立本机日历「同步日程」里的只读副本，参会人和组织者不外传、不发邀请，也绝不回写原账号；无参会人的日程才可双向，并发改动两份都留、到冲突页选。会加密上传更多日程（联网同步包上限 64KB，太大时请用离线同步包）。启用后不能直接改范围：要先停用，再重新新建/加入。';
const SERVER_LABEL = 'ntfy 服务器地址（默认 ntfy.sh，自建才需要改）';
const CREATE_HINT = '新建会随机生成钥匙和配对码；加入只需对方的配对码（BNSYNC1. 开头）。勾上同步后，打开 App 或保存时会自动同步。';
const PAIR_HINT = '配对码就是钥匙：只当面给信任的设备，不要发群里；谁拿到它就能解开同步包。丢了就停用同步后新建同步空间。';
const OFFLINE_HINT = '同步包是压缩后加密的版本快照，要用这把钥匙打开；导入前会先显示「新增 / 修改 / 删除 / 冲突」预览，确认后才动账本和日历。导入同一个包两次不会重复新增。';
const DISABLE_HINT = '停用只清这台手机上的同步配置、钥匙、同步版本、日历映射与冲突暂存；本机待办和日历不动（之前收进「同步日程」日历的副本会留成本机普通日程）。要换同步范围，先停用再重新新建/加入。';
const FOOTER_PRIVACY = '隐私：默认关闭。开启后只在你打开 App / 保存后自动触发或点「立即同步」时，把端到端加密的同步快照经你选的 ntfy 服务器短期中转（服务器只看到随机主题和密文，看不到标题、备注、地点和钥匙）；它不是云端长期备份，设备都离线或清掉数据时无法找回。范围选「系统日历全部待办」时只上传可写日历里今天起未结束的日程（标题、时间、全天、地点、备注、原始重复规则）；参会人、组织者、邀请、通知、颜色、附件、时区细节和账号信息不传、不同步。收到的系统日程只写本机独立日历「同步日程」，不写进任何邮箱/Google 账号。不会自动同步设置或 AI Key。离线同步包照旧可用。';
const NET_STATUS_DEFAULT = '打开 App、保存或点「立即同步」时会自动联网同步。';
const NET_STATUS_TAIL = '只在你触发时经 ntfy 短期中转端到端加密的账本快照；不是云端长期备份。';
const JOIN_DIALOG_HINT = '加入会开启同一个同步空间。同步范围自动跟随对方的配对码：旧码 = 仅 Bellnote；带范围的码会显示在同步页顶部，加入后不能直接改（要换先停用再重新加入）。\n\n加入不会动你现有的系统日历原件；之后打开 App / 保存后会自动经 ntfy 加密同步，也可点「立即同步」；没网时导入对方导出的同步包也能传。本机已有的「同标题 + 同开始时间」同类型记录会按同一件事合并。若对方范围含系统日历：收到的是独立本机日历「同步日程」里的副本（含参会人的只读单向、不回写原账号、不发邀请）。\n\n配对码就是钥匙：只当面给信任的设备，不要发群里。';

function pad2(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

function formatTime(at: number): string {
  const d = new Date(at);
  return pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}

function stampForFile(): string {
  const d = new Date();
  return d.getFullYear().toString() + pad2(d.getMonth() + 1) + pad2(d.getDate()) + '-' +
    pad2(d.getHours()) + pad2(d.getMinutes());
}

@Component
export struct SyncPage {
  onBack: () => void = () => {
  };
  onOpenConflicts: () => void = () => {
  };
  @State loaded: boolean = false;
  @State syncEnabled: boolean = false;
  @State spaceId: string = '';
  @State server: string = '';
  @State versionCount: number = 0;
  @State conflictCount: number = 0;
  @State lastResult: string = '';
  @State lastResultAt: number = 0;
  @State skippedBootstrap: number = 0;
  @State lastNetSuccessAt: number = 0;
  @State lastNetError: string = '';
  @State lastNetSummary: string = '';
  @State lastNetErrorAt: number = 0;
  @State scope: string = SCOPE_BELLNOTE;
  @State pairCode: string = '';
  @State serverText: string = NTFY_DEFAULT;
  @State scopeIndex: number = 0;
  @State joinOpen: boolean = false;
  @State joinCode: string = '';
  @State busy: boolean = false;
  @State syncing: boolean = false;
  @State loadFailed: boolean = false;
  // 同步改版：空间名 / 角色 / 设备列表
  @State spaceName: string = '';
  @State role: string = ROLE_PENDING;
  @State myDeviceId: string = '';
  @State myDeviceName: string = '';
  @State ownerDevice: string = '';
  @State epoch: number = 0;
  @State devices: SpaceDevice[] = [];
  @State leftDevices: string[] = [];
  @State spaceNameText: string = '';
  @State deviceNameText: string = '';
  @State newSpaceName: string = '';
  @State rejoinOpen: boolean = false;
  @State rejoinCode: string = '';
  // 折叠分组（默认全部收起，首屏只留状态 + 立即同步 + 设备）
  @State foldServer: boolean = false;
  @State foldPrivacy: boolean = false;
  @State foldPair: boolean = false;
  @State foldOffline: boolean = false;
  @State foldSettings: boolean = false;
  @State foldDanger: boolean = false;
  @State foldAbout: boolean = false;
  private engine: SyncEngine | null = null;
  private reloading: boolean = false;
  private rotating: boolean = false;

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    this.engine = new SyncEngine(ctx);
    this.reloadOnBackground();
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 3000 });
    } catch (e) {
      // ignore
    }
  }

  private codeOf(e: Object): string {
    if (e instanceof SyncFormatException) {
      return (e as SyncFormatException).code;
    }
    return '';
  }

  private async refresh(): Promise<void> {
    if (this.engine === null) {
      return;
    }
    try {
      const st: SyncStatus = await this.engine.status();
      this.loadFailed = false;
      this.syncEnabled = st.enabled;
      this.spaceId = st.spaceId;
      this.server = st.server;
      this.versionCount = st.versionCount;
      this.conflictCount = st.conflictCount;
      this.lastResult = st.lastResult;
      this.lastResultAt = st.lastResultAt;
      this.skippedBootstrap = st.skippedBootstrap;
      this.lastNetSuccessAt = st.lastNetSuccessAt;
      this.lastNetError = st.lastNetError;
      this.lastNetSummary = st.lastNetSummary;
      this.lastNetErrorAt = st.lastNetErrorAt;
      this.scope = st.scope;
      this.spaceName = st.spaceName;
      this.role = st.role;
      this.myDeviceId = st.myDeviceId;
      this.myDeviceName = st.myDeviceName;
      this.ownerDevice = st.ownerDevice;
      this.epoch = st.epoch;
      this.devices = st.devices;
      this.leftDevices = st.leftDevices;
      this.spaceNameText = st.spaceName;
      this.deviceNameText = st.myDeviceName;
      this.pairCode = '';
      this.loaded = true;
      if (st.enabled && st.role !== ROLE_PENDING) {
        this.pairCode = await this.engine.pairCode();
      }
      if (st.enabled && st.role === ROLE_OWNER && st.leftDevices.length > 0 && !this.rotating) {
        // 有设备主动退出过：域主确认换锁（新钥匙/新主题/新配对码，epoch+1）。
        this.rotating = true;
        try {
          const n = await this.engine.rotateForLeftDevices();
          this.rotating = false;
          if (n > 0) {
            this.toast('有 ' + n + ' 台设备已退出：已换锁，旧配对码作废，请把新配对码当面给其余设备重新加入');
            this.reloadOnBackground();
          }
        } catch (e) {
          this.rotating = false;
        }
      }
    } catch (e) {
      // 状态读失败：明确显示「读取失败」，不能显示成「未开启」的假象
      this.loadFailed = true;
      this.loaded = true;
    }
  }

  /** 对齐 Android reloadOnBackground：先幂等补齐（recoverAll），再读状态/配对码。 */
  private async reloadOnBackground(): Promise<void> {
    if (this.engine === null || this.reloading) {
      return;
    }
    this.reloading = true;
    try {
      try {
        await this.engine.recoverAll();
      } catch (e) {
        // 下次再打开 / 下次同步重试
      }
      await this.refresh();
    } finally {
      this.reloading = false;
    }
  }

  // ---------------- 新建 / 加入 ----------------

  private onCreateSpace(): void {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    if (this.scopeIndex === 1) {
      // 本版未实现「系统日历全部待办」：先真机探明 Calendar Kit 能看到哪些日历，再用实测结果如实说明平台限制，
      // 不假装新建成功（原文案「这一版还没适配」保留）。
      this.showScopeUnavailable();
      return;
    }
    const spaceName = this.newSpaceName.trim();
    if (spaceName.length === 0 || spaceName.length > 20) {
      this.toast('先填空间名（1～20 个字）');
      return;
    }
    const input = this.serverText.trim().length === 0 ? NTFY_DEFAULT : this.serverText;
    const check = checkEndpoint(input);
    if (!check.ok) {
      AlertDialog.show({
        title: '服务器地址不对',
        message: check.reason,
        confirm: { value: '知道了', action: () => {
        } }
      });
      return;
    }
    this.busy = true;
    const engine = this.engine;
    engine.createSpace(check.normalized, SCOPE_BELLNOTE, spaceName).then(() => {
      this.busy = false;
      requestAutoSync();
      this.reloadAndThen(true);
    }).catch((e: Object) => {
      this.busy = false;
      this.toast('新建失败：' + this.describeError(e));
    });
  }

  /** 点「系统日历全部待办」+「新建同步空间」：跑一次平台能力探针（只读日历列表+试建后删除），弹窗说明限制。 */
  private async showScopeUnavailable(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    let detail = '';
    try {
      const r: CalendarScopeProbeResult = await probeCalendarScope(ctx);
      detail = probeSummaryText(r);
    } catch (e) {
      detail = '平台能力探针没跑成（内部错误）。';
    }
    AlertDialog.show({
      title: '「系统日历全部待办」暂不可用',
      message: '这一版还没适配。\n鸿蒙 Calendar Kit 的 getAllCalendars 只返回本应用自己创建/默认的日历，' +
        '读不到其它应用或系统账号的日历，拿不到 Android「可写日历里今天起未结束的日程」这种数据来源。\n' + detail,
      confirm: {
        value: '知道了',
        action: () => {
        }
      }
    });
  }

  private describeError(e: Object): string {
    const code = this.codeOf(e);
    if (code.length > 0) {
      return syncUserMessage(code);
    }
    return '内部错误';
  }

  private reloadAndThen(showCreated: boolean): void {
    this.reloadOnBackground().then(() => {
      if (showCreated) {
        this.showCreatedDialog();
      }
    });
  }

  private showCreatedDialog(): void {
    AlertDialog.show({
      title: '已新建同步空间',
      message: '同步范围：仅 Bellnote（配对码里带着范围，加入的设备会跟着用；要改范围须先停用再新建/加入）。\n\n' +
        '配对码已经生成在本页——它就是钥匙，只当面给信任的设备，不要发群里。\n\n' +
        '下一步：另一台设备粘贴配对码「加入同步空间」。两台都开着 App 时会经 ntfy 自动加密同步，' +
        '也可以点「立即同步」。没网时仍可点「导出同步包」，用系统文件管理器或分享面板传给另一台，' +
        '对方加入后再导入这个包。',
      primaryButton: {
        value: '复制配对码',
        action: () => {
          this.copyCode();
        }
      },
      secondaryButton: {
        value: '知道了',
        action: () => {
        }
      }
    });
  }

  private onJoinTap(): void {
    if (this.busy || this.syncing) {
      return;
    }
    if (this.joinOpen) {
      this.doJoin();
    } else {
      this.joinOpen = true;
    }
  }

  private doJoin(): void {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.busy = true;
    this.engine.joinSpace(this.joinCode).then(() => {
      this.busy = false;
      this.joinOpen = false;
      this.joinCode = '';
      this.toast('已加入同步空间。打开 App / 保存后会自动联网同步，也可点「立即同步」或导入离线包');
      requestAutoSync();
      this.reloadOnBackground();
    }).catch((e: Object) => {
      this.busy = false;
      hilog.info(0x0001, 'BellnoteSync', 'join failed code=%{public}s joinLen=%{public}d',
        this.codeOf(e), this.joinCode.trim().length);
      this.toast('加入失败：' + this.describeError(e));
    });
  }

  // ---------------- 空间名 / 设备 / 角色 / 换锁重配 / 退出 ----------------

  private async saveSpaceName(): Promise<void> {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    const name = this.spaceNameText.trim();
    if (name.length === 0 || name.length > 20) {
      this.toast('空间名要填 1～20 个字');
      return;
    }
    this.busy = true;
    try {
      await this.engine.renameSpace(name);
      this.busy = false;
      this.toast('已改空间名为「' + name + '」');
      this.reloadOnBackground();
    } catch (e) {
      this.busy = false;
      this.toast('改名失败：' + this.describeError(e));
    }
  }

  private async saveDeviceName(): Promise<void> {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    const name = this.deviceNameText.trim();
    if (name.length === 0 || name.length > 24) {
      this.toast('设备名要填 1～24 个字');
      return;
    }
    this.busy = true;
    try {
      await this.engine.renameDevice(name);
      this.busy = false;
      this.toast('已改本机设备名');
      this.reloadOnBackground();
    } catch (e) {
      this.busy = false;
      this.toast('改名失败：' + this.describeError(e));
    }
  }

  private async assignRole(deviceId: string, role: string): Promise<void> {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.busy = true;
    try {
      await this.engine.assignRole(deviceId, role);
      this.busy = false;
      this.toast('已把该设备设为' + roleLabel(role));
      this.reloadOnBackground();
    } catch (e) {
      this.busy = false;
      this.toast('改角色失败：' + this.describeError(e));
    }
  }

  private confirmTransfer(deviceId: string): void {
    AlertDialog.show({
      title: '转让域主？',
      message: '转让后新域主可以改空间名、管理设备；你（原域主）会变成管理者。',
      primaryButton: {
        value: '转让',
        action: () => {
          this.doTransfer(deviceId);
        }
      },
      secondaryButton: { value: '取消', action: () => {
      } }
    });
  }

  private async doTransfer(deviceId: string): Promise<void> {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.busy = true;
    try {
      await this.engine.transferOwner(deviceId);
      this.busy = false;
      this.toast('已转让域主；原域主现在是管理者');
      this.reloadOnBackground();
    } catch (e) {
      this.busy = false;
      this.toast('转让失败：' + this.describeError(e));
    }
  }

  private confirmRemove(deviceId: string): void {
    AlertDialog.show({
      title: '移出设备并换锁？',
      message: '会立刻换新钥匙、新中转主题和新配对码，旧配对码作废；被移出的设备解不开新内容，但它本机数据不删。' +
        '空间名、设备名单和其余设备本机数据保留，其余设备都要用新配对码重新加入才能继续同步。',
      primaryButton: {
        value: '移出并换锁',
        action: () => {
          this.doRemove(deviceId);
        }
      },
      secondaryButton: { value: '取消', action: () => {
      } }
    });
  }

  private async doRemove(deviceId: string): Promise<void> {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.busy = true;
    try {
      await this.engine.removeDevice(deviceId);
      this.busy = false;
      this.toast('已移出设备并换锁：旧配对码已作废，请把新配对码当面给其余设备重新加入');
      this.reloadOnBackground();
    } catch (e) {
      this.busy = false;
      this.toast('移出失败：' + this.describeError(e));
    }
  }

  private openDeviceActions(d: SpaceDevice): void {
    if (this.role !== ROLE_OWNER || d.deviceId === this.myDeviceId || this.busy || this.syncing) {
      return;
    }
    const sheets: SheetInfo[] = [];
    if (d.role !== ROLE_ADMIN) {
      sheets.push({ title: '设为管理者', action: () => {
        this.assignRole(d.deviceId, ROLE_ADMIN);
      } });
    }
    if (d.role !== ROLE_MEMBER) {
      sheets.push({ title: '设为成员', action: () => {
        this.assignRole(d.deviceId, ROLE_MEMBER);
      } });
    }
    if (d.role !== ROLE_PENDING) {
      sheets.push({ title: '转让域主', action: () => {
        this.confirmTransfer(d.deviceId);
      } });
    }
    sheets.push({ title: '移出并换锁', action: () => {
      this.confirmRemove(d.deviceId);
    } });
    ActionSheet.show({
      title: this.editDeviceTitle(d),
      message: '',
      sheets: sheets,
      cancel: () => {
      }
    });
  }

  private editDeviceTitle(d: SpaceDevice): string {
    const n = d.name.length > 0 ? d.name : ('设备 ' + d.deviceId.substring(0, 6));
    return n + '（' + roleLabel(d.role) + '）';
  }

  private confirmExit(): void {
    AlertDialog.show({
      title: '退出同步空间？',
      message: '退出前会发一条「我已退出」公告（下次同步时域主会看到并提示换锁），然后本机立即停用同步；' +
        '本机待办和日历全部保留。要再回来得让域主用新配对码重新邀请。',
      primaryButton: {
        value: '退出',
        action: () => {
          this.doExit();
        }
      },
      secondaryButton: { value: '取消', action: () => {
      } }
    });
  }

  private async doExit(): Promise<void> {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.busy = true;
    try {
      const notified = await this.engine.exitSpace();
      this.busy = false;
      this.toast(notified ? '已退出并停用；已通知域主换锁，本机数据保留' :
        '已退出并停用；退出公告没发出，请让域主手动换锁，本机数据保留');
      await this.refresh();
    } catch (e) {
      this.busy = false;
      this.toast('退出失败：' + this.describeError(e));
    }
  }

  private doRejoin(): void {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.busy = true;
    this.engine.rejoinSpace(this.rejoinCode).then(() => {
      this.busy = false;
      this.rejoinOpen = false;
      this.rejoinCode = '';
      this.toast('已用新配对码重新加入（本机数据保留），等收到域主快照恢复角色');
      requestAutoSync();
      this.reloadOnBackground();
    }).catch((e: Object) => {
      this.busy = false;
      this.toast('重新加入失败：' + this.describeError(e));
    });
  }

  private lastSyncLabel(at: number): string {
    if (at <= 0) {
      return '还没同步过';
    }
    return '上次同步 ' + formatTime(at);
  }

  // ---------------- 配对码 / 复制 ----------------

  private async copyCode(): Promise<void> {
    const code = this.pairCode;
    if (code.length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, code);
      await pasteboard.getSystemPasteboard().setData(data);
      this.toast('配对码已复制。它就是钥匙：只当面给信任的设备，不要发群里');
    } catch (e) {
      this.toast('复制失败：' + this.describeError(e));
    }
  }

  /**
   * 「分享配对码」：照 Android SyncEngine 的分享文本，把配对码当纯文本交给系统分享面板（Share Kit systemShare）。
   * 不写文件、不写日志（日志只记面板失败回退，不含配对码）；分享面板调用失败 → 退回系统剪贴板（同「复制配对码」）。
   */
  private async shareCode(): Promise<void> {
    const code = this.pairCode;
    if (code.length === 0) {
      return;
    }
    const shareText = 'Bellnote 跨设备同步配对码（就是钥匙，只当面给信任的设备，不要发到群里；丢了就换新同步空间）：\n' + code;
    try {
      const record: systemShare.SharedRecord = {
        utd: 'general.plain-text',
        content: shareText,
        title: 'Bellnote 跨设备同步配对码',
        description: '跨设备同步配对码（就是钥匙，只当面给信任的设备）'
      };
      const data: systemShare.SharedData = new systemShare.SharedData(record);
      const controller: systemShare.ShareController = new systemShare.ShareController(data);
      const ctx = getContext(this) as common.UIAbilityContext;
      const options: systemShare.ShareControllerOptions = {};
      await controller.show(ctx, options);
    } catch (e) {
      hilog.warn(0x0001, 'BellnoteSync', 'share panel failed, fallback to clipboard');
      await this.copyCode();
    }
  }

  // ---------------- 立即同步（联网中转） ----------------

  private startNetSync(): void {
    if (this.syncing || this.busy || this.engine === null) {
      return;
    }
    if (!this.syncEnabled) {
      this.toast('同步还没开启');
      return;
    }
    this.syncing = true;
    const engine = this.engine;
    engine.syncNow().then((result: NetSyncResult) => {
      this.syncing = false;
      if (result.ok) {
        this.toast('同步完成：新增 ' + result.added + ' / 修改 ' + result.changed + ' / 删除 ' + result.deleted +
          ' / 冲突 ' + result.conflicts);
      } else if (result.error === 'apply-partial') {
        this.toast('同步未完成：新增 ' + result.added + ' / 修改 ' + result.changed + ' / 删除 ' + result.deleted +
          ' / 冲突 ' + result.conflicts + '；' + result.calendarFailures + ' 条没写进日历/账本，会重试');
      } else {
        this.toast('同步失败：' + describeNetError(result.error));
      }
      if (result.added + result.changed + result.deleted > 0) {
        notifySyncApplied();
      }
      this.reloadOnBackground();
    }).catch(() => {
      this.syncing = false;
      this.toast('同步失败：内部错误（本机数据没动）');
      this.reloadOnBackground();
    });
  }

  // ---------------- 导出 ----------------

  private onExportTap(): void {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.doExport();
  }

  private async doExport(): Promise<void> {
    this.busy = true;
    let uri = '';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = ['bellnote-sync-' + stampForFile() + '.bnsync'];
      const uris = await docPicker.save(options);
      if (uris === undefined || uris.length === 0) {
        this.busy = false;
        return;
      }
      uri = uris[0];
    } catch (e) {
      this.busy = false;
      this.toast('导出失败：文件打不开');
      return;
    }
    try {
      const engine = this.engine;
      if (engine === null) {
        this.busy = false;
        return;
      }
      const result: ExportResult = await engine.exportPackage();
      const file = fs.openSync(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        const buf = result.bytes.buffer.slice(result.bytes.byteOffset,
          result.bytes.byteOffset + result.bytes.byteLength) as ArrayBuffer;
        fs.writeSync(file.fd, buf);
      } finally {
        fs.closeSync(file);
      }
      this.toast('已导出同步包：' + result.versionCount + ' 个版本，' + result.bytes.length + ' 字节');
    } catch (e) {
      this.toast('导出失败：' + this.describeError(e));
    }
    this.busy = false;
    this.reloadOnBackground();
  }

  // ---------------- 导入（预览 → 确认） ----------------

  private onImportTap(): void {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.doImportPick();
  }

  private async doImportPick(): Promise<void> {
    this.busy = true;
    let uri = '';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const uris = await docPicker.select(options);
      if (uris === undefined || uris.length === 0) {
        this.busy = false;
        return;
      }
      uri = uris[0];
    } catch (e) {
      this.busy = false;
      return;
    }
    try {
      const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      let bytes: Uint8Array;
      try {
        const stat = fs.statSync(file.fd);
        if (stat.size > MAX_PACKAGE_BYTES) {
          throw new SyncFormatException('too-large');
        }
        const buf = new ArrayBuffer(stat.size);
        const n = fs.readSync(file.fd, buf);
        bytes = new Uint8Array(buf, 0, n);
      } finally {
        fs.closeSync(file);
      }
      const engine = this.engine;
      if (engine === null) {
        this.busy = false;
        return;
      }
      const insp: ImportInspection = await engine.inspectImport(bytes);
      this.busy = false;
      this.showImportPreview(insp);
    } catch (e) {
      this.busy = false;
      this.toast('导入失败：' + this.describeError(e) + '；本机数据没有改动');
    }
  }

  private showImportPreview(insp: ImportInspection): void {
    const d = insp.plan.diff;
    let message = '新增 ' + d.added + ' 条 / 修改 ' + d.changed + ' 条 / 删除 ' + d.deleted + ' 条 / 冲突 ' +
      d.conflicts + ' 条\n';
    if (d.conflicts > 0) {
      message += '冲突的待办不会自动选一方，也不会丢任何一份；导入后在「处理冲突」里逐个选。\n';
    }
    message += '确认时还会再核对一次本机状态；如果预览之后本机又变了，会拒绝并请你重新预览。';
    AlertDialog.show({
      title: '导入前预览',
      message: message,
      primaryButton: {
        value: '确认导入',
        action: () => {
          this.applyInspection(insp);
        }
      },
      secondaryButton: {
        value: '取消',
        action: () => {
        }
      }
    });
  }

  private applyInspection(insp: ImportInspection): void {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.busy = true;
    this.engine.applyImport(insp).then((report: ApplyReport) => {
      this.busy = false;
      if (report.calendarFailures > 0) {
        this.toast('导入部分完成：新增 ' + report.added + ' / 修改 ' + report.changed + ' / 删除 ' + report.deleted +
          ' / 冲突 ' + report.conflicts + '；' + report.calendarFailures + ' 条没写进日历/账本，会重试');
      } else {
        this.toast('已导入：新增 ' + report.added + ' / 修改 ' + report.changed + ' / 删除 ' + report.deleted +
          ' / 冲突 ' + report.conflicts);
      }
      if (report.added + report.changed + report.deleted > 0) {
        notifySyncApplied();
      }
      requestAutoSync();
      this.reloadOnBackground();
    }).catch((e: Object) => {
      this.busy = false;
      const code = this.codeOf(e);
      if (code === 'preview-stale') {
        AlertDialog.show({
          title: '本机状态变过了',
          message: '预览之后这台手机又新增 / 修改 / 删除了待办，旧预览作废，这次没有导入（你的新改动都还在）。请重新点「导入同步包」再预览确认。',
          confirm: { value: '知道了', action: () => {
          } }
        });
      } else {
        this.toast('导入失败：' + syncUserMessage(code) + '；这次没有改动本机账本');
      }
      this.reloadOnBackground();
    });
  }

  // ---------------- 停用 ----------------

  private confirmDisable(): void {
    AlertDialog.show({
      title: '停用跨设备同步？',
      message: '本机待办和日历不会动；之前收进「同步日程」日历的副本会留下，成为本机普通日程。\n' +
        '会清掉这台手机上的同步配置、钥匙、同步版本、日历映射和冲突暂存；以后要同步得新建同步空间或重新加入。要换同步范围也是先停用，再重新新建/加入。',
      primaryButton: {
        value: '停用',
        action: () => {
          this.doDisable();
        }
      },
      secondaryButton: {
        value: '取消',
        action: () => {
        }
      }
    });
  }

  private async doDisable(): Promise<void> {
    if (this.busy || this.syncing || this.engine === null) {
      return;
    }
    this.busy = true;
    try {
      await this.engine.disable();
      this.syncEnabled = false;
      this.pairCode = '';
      this.toast('已停用；本机待办和日历没动');
      await this.refresh();
    } catch (e) {
      this.toast('停用失败：' + this.describeError(e));
    }
    this.busy = false;
    this.reloadOnBackground();
  }

  // ---------------- 展示文案 ----------------

  private scopeText(): string {
    if (this.scope === SCOPE_ALL_CALENDAR) {
      return '同步范围：系统日历全部待办\n扫可写日历里「今天本地零点起还没结束」的日程（含全天、跨天、重复系列整条、地点、备注、原始重复规则）；' +
        '不含只读节假日/生日订阅和多年以前已结束的历史。含参会人的账号日程只读单向：只收进本机独立日历「同步日程」的副本，' +
        '不传参会人/组织者、不发邀请、绝不回写原账号；无参会人的才双向、并发冲突两份都留到冲突页选。\n改范围须先停用，再重新新建/加入。';
    }
    return '同步范围：仅 Bellnote（只同步 Bellnote 自己的待办账本，行为同以前）。\n' +
      '要改成「系统日历全部待办」须先停用，再重新新建/加入。';
  }

  private stateText(): string {
    return '空间号：' + this.spaceId.substring(0, 8) + '…\n服务器：' + this.server +
      '\n同步版本：' + this.versionCount + ' 个\n换锁代数：' + this.epoch;
  }

  private lastText(): string {
    if (this.lastResult.length === 0) {
      return '上次操作：还没有';
    }
    return '上次操作：' + formatTime(this.lastResultAt) + ' ' + this.lastResult;
  }

  private netStatusText(): string {
    let sb = '';
    if (this.syncing) {
      sb += '正在联网同步…';
    }
    if (!this.syncing && this.lastNetError.length > 0) {
      sb += '上次联网同步失败：' + describeNetError(this.lastNetError);
      if (this.lastNetErrorAt > 0) {
        sb += '（' + formatTime(this.lastNetErrorAt) + '）';
      }
    }
    if (this.lastNetSuccessAt > 0) {
      if (sb.length > 0) {
        sb += '\n';
      }
      sb += '上次成功：' + formatTime(this.lastNetSuccessAt) + ' ' + this.lastNetSummary;
    }
    if (sb.length === 0) {
      sb = NET_STATUS_DEFAULT;
    }
    return sb;
  }

  private conflictText(): string {
    if (this.conflictCount > 0) {
      return '冲突待处理：' + this.conflictCount + ' 条（未选之前不猜，也不丢任何一份）';
    }
    return '冲突待处理：0 条';
  }

  private warningText(): string {
    const warnings: string[] = [];
    if (this.skippedBootstrap > 0) {
      warnings.push('有 ' + this.skippedBootstrap + ' 条旧待办数据不合法（如标题为空 / 时长异常），没纳入同步。' +
        '请回首页编辑修正或删除后，停用同步再重新新建 / 加入同步空间。');
    }
    if (this.versionCount >= 45000) {
      warnings.push('同步版本快接近上限（' + this.versionCount + ' / 50000）：' +
        '建议停用同步后新建同步空间来清掉旧版本历史（本机待办不会丢）。');
    }
    return warnings.join('\n');
  }

  private pairCodeText(): string {
    return this.pairCode.length > 0 ? this.pairCode : '（配对码读取失败，请停用后新建同步空间）';
  }

  // ---------------- UI ----------------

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

      Text('跨设备同步')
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
  hint(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(12)
      .lineHeight(18)
      .fontColor(T.textSecondary)
      .margin({ top: marginTop })
  }

  /** 随 @State 变化的说明文字：必须在 builder 内直接读 state（@Builder 按值传参不会刷新）。 */
  @Builder
  dynHint(kind: number, marginTop: number) {
    Text(kind === 1 ? this.scopeText() : (kind === 2 ? this.stateText() :
      (kind === 3 ? this.lastText() : (kind === 4 ? this.conflictText() :
        (kind === 5 ? this.netStatusText() : this.warningText())))))
      .width('100%')
      .fontSize(12)
      .lineHeight(18)
      .fontColor(T.textSecondary)
      .margin({ top: marginTop })
  }

  @Builder
  sectionLabel(text: string, marginTop: number) {
    Text(text)
      .width('100%')
      .fontSize(13)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.textSecondary)
      .margin({ top: marginTop })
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
  primaryButton(label: string, marginTop: number, tap: number) {
    Button(label, { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(16)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.onPrimary)
      .backgroundColor(T.primary)
      .borderRadius(18)
      .margin({ top: marginTop })
      .opacity(this.primaryDisabled(tap) ? 0.45 : 1)
      .enabled(!this.primaryDisabled(tap))
      .onClick(() => {
        if (tap === 1) {
          this.onCreateSpace();
        } else if (tap === 2) {
          this.startNetSync();
        }
      })
  }

  private primaryDisabled(tap: number): boolean {
    return tap === 1 ? (this.busy || this.syncing) : (tap === 2 ? (this.syncing || this.busy) : false);
  }

  private anyBusy(): boolean {
    return this.busy || this.syncing;
  }

  private tonalDisabled(tap: number): boolean {
    if (tap === 1 || tap === 4 || tap === 5) {
      return this.busy || this.syncing;
    }
    if (tap === 6) {
      return this.conflictCount === 0 || this.busy || this.syncing;
    }
    return false;
  }

  /** 「立即同步」按钮：文字/可用态在 builder 内直接读 this.syncing，避免按值传参不刷新。 */
  @Builder
  syncNowButton() {
    Button(this.syncing ? '正在同步…' : '立即同步', { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(16)
      .fontWeight(FontWeight.Bold)
      .fontColor(T.onPrimary)
      .backgroundColor(T.primary)
      .borderRadius(18)
      .margin({ top: 10 })
      .opacity((this.syncing || this.busy) ? 0.45 : 1)
      .enabled(!this.syncing && !this.busy)
      .onClick(() => {
        this.startNetSync();
      })
  }

  @Builder
  tonalButton(label: string, marginTop: number, tap: number) {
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
      .opacity(this.tonalDisabled(tap) ? 0.45 : 1)
      .enabled(!this.tonalDisabled(tap))
      .onClick(() => {
        if (tap === 1) {
          this.onJoinTap();
        } else if (tap === 2) {
          this.copyCode();
        } else if (tap === 3) {
          this.shareCode();
        } else if (tap === 4) {
          this.onExportTap();
        } else if (tap === 5) {
          this.onImportTap();
        } else if (tap === 6) {
          if (this.conflictCount > 0) {
            this.onOpenConflicts();
          } else {
            this.toast('没有待处理的冲突。');
          }
        }
      })
  }

  @Builder
  dangerButton(label: string, marginTop: number) {
    Button(label, { type: ButtonType.Normal })
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontColor(T.danger)
      .backgroundColor(T.surface)
      .borderRadius(16)
      .border({ width: 1, color: T.cardStroke })
      .margin({ top: marginTop })
      .opacity((this.busy || this.syncing) ? 0.45 : 1)
      .enabled(!this.busy && !this.syncing)
      .onClick(() => {
        if (this.busy || this.syncing) {
          return;
        }
        this.confirmDisable();
      })
  }

  @Builder
  radioRow(label: string, index: number) {
    Row() {
      Stack() {
        if (this.scopeIndex === index) {
          Row()
            .width(10)
            .height(10)
            .borderRadius(5)
            .backgroundColor(T.accent)
        }
      }
      .width(20)
      .height(20)
      .borderRadius(10)
      .border({ width: 1.5, color: this.scopeIndex === index ? T.accent : T.textSecondary })
      .margin({ right: 8 })

      Text(label)
        .layoutWeight(1)
        .fontSize(15)
        .fontColor(T.textPrimary)
        .lineHeight(22)
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.scopeIndex = index;
    })
  }

  private toggleFold(kind: number): void {
    if (kind === 1) {
      this.foldServer = !this.foldServer;
    } else if (kind === 2) {
      this.foldPrivacy = !this.foldPrivacy;
    } else if (kind === 3) {
      this.foldPair = !this.foldPair;
    } else if (kind === 4) {
      this.foldOffline = !this.foldOffline;
    } else if (kind === 5) {
      this.foldSettings = !this.foldSettings;
    } else if (kind === 6) {
      this.foldDanger = !this.foldDanger;
    } else if (kind === 7) {
      this.foldAbout = !this.foldAbout;
    }
  }

  private foldOpen(kind: number): boolean {
    if (kind === 1) {
      return this.foldServer;
    }
    if (kind === 2) {
      return this.foldPrivacy;
    }
    if (kind === 3) {
      return this.foldPair;
    }
    if (kind === 4) {
      return this.foldOffline;
    }
    if (kind === 5) {
      return this.foldSettings;
    }
    if (kind === 6) {
      return this.foldDanger;
    }
    if (kind === 7) {
      return this.foldAbout;
    }
    return false;
  }

  /** 折叠分组标题：点整行展开 / 收起。默认都收起，首屏只留关键信息。 */
  @Builder
  foldHead(title: string, kind: number) {
    Column() {
      Divider()
        .color(T.divider)
        .strokeWidth(1)
        .width('100%')
      Row() {
        Text(title)
          .layoutWeight(1)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
        Text(this.foldOpen(kind) ? '收起 ▴' : '展开 ▾')
          .fontSize(12)
          .fontColor(T.textSecondary)
      }
      .width('100%')
      .height(50)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.toggleFold(kind);
      })
    }
    .width('100%')
    .margin({ top: 10 })
  }

  @Builder
  disabledGroup() {
    Column() {
      this.sectionLabel('开启同步', 18)
      this.hint('新建一个同步空间，或用对方当面给的配对码加入。只有你在编辑页勾上同步的事项才会同步。', 4)

      this.formLabel('空间名（创建时必填，1～20 个字）', 14)
      TextInput({ text: this.newSpaceName, placeholder: '给空间起个名字（可重名）' })
        .width('100%')
        .height(48)
        .fontSize(15)
        .fontColor(T.textPrimary)
        .placeholderColor(T.textSecondary)
        .backgroundColor(T.surface)
        .borderRadius(14)
        .border({ width: 1, color: T.cardStroke })
        .padding({ left: 12, right: 12 })
        .margin({ top: 6 })
        .onChange((value: string) => {
          this.newSpaceName = value;
        })

      this.primaryButton('新建同步空间', 14, 1)
      this.tonalButton('用配对码加入', 10, 1)

      if (this.joinOpen) {
        Column() {
          Text(JOIN_DIALOG_HINT)
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(T.textSecondary)
          TextArea({ text: this.joinCode, placeholder: '粘贴对方的配对码（BNSYNC1. 开头）' })
            .width('100%')
            .height(96)
            .fontSize(13)
            .fontColor(T.textPrimary)
            .placeholderColor(T.textSecondary)
            .backgroundColor(T.surface)
            .borderRadius(12)
            .border({ width: 1, color: T.cardStroke })
            .margin({ top: 8 })
            .onChange((value: string) => {
              this.joinCode = value;
            })
          Row({ space: 10 }) {
            Button('取消', { type: ButtonType.Normal })
              .layoutWeight(1)
              .height(40)
              .fontSize(15)
              .fontColor(T.primary)
              .backgroundColor(T.surface)
              .borderRadius(16)
              .border({ width: 1, color: T.cardStroke })
              .onClick(() => {
                this.joinOpen = false;
                this.joinCode = '';
              })
            Button('加入', { type: ButtonType.Normal })
              .layoutWeight(1)
              .height(40)
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(T.onPrimary)
              .backgroundColor(T.primary)
              .borderRadius(16)
              .opacity((this.busy || this.syncing) ? 0.45 : 1)
              .enabled(!this.busy && !this.syncing)
              .onClick(() => {
                this.doJoin();
              })
          }
          .width('100%')
          .margin({ top: 8 })
        }
        .width('100%')
        .padding(12)
        .backgroundColor(T.surface)
        .borderRadius(14)
        .border({ width: 1, color: T.cardStroke })
        .margin({ top: 10 })
      }

      this.hint(CREATE_HINT, 8)

      this.foldHead('高级选项（服务器地址 / 同步范围）', 1)
      if (this.foldServer) {
        this.formLabel('同步范围（新建时生效；加入时跟随对方配对码）', 6)
        Column() {
          this.radioRow('仅 Bellnote（默认）', 0)
          this.radioRow('系统日历全部待办', 1)
        }
        .width('100%')

        if (this.scopeIndex === 1) {
          Text('当前平台限制：「系统日历全部待办」这一版还没适配——鸿蒙 Calendar Kit 只能读到本应用自己创建/默认的日历，读不到其它应用或系统账号的日历。点「新建同步空间」可查看本机实测到的日历数。')
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(T.danger)
            .margin({ top: 6 })
        }

        this.hint(SCOPE_EXPLAIN, 4)
        this.formLabel(SERVER_LABEL, 8)
        TextInput({ text: this.serverText, placeholder: 'https://ntfy.sh' })
          .width('100%')
          .height(48)
          .fontSize(15)
          .fontColor(T.textPrimary)
          .placeholderColor(T.textSecondary)
          .backgroundColor(T.surface)
          .borderRadius(14)
          .border({ width: 1, color: T.cardStroke })
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
          .onChange((value: string) => {
            this.serverText = value;
          })
      }

      this.foldHead('隐私说明', 2)
      if (this.foldPrivacy) {
        this.hint(FOOTER_PRIVACY, 4)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  enabledGroup() {
    Column() {
      if (this.role === ROLE_PENDING) {
        this.sectionLabel('同步状态', 14)
        Text('已加入，等域主分配角色')
          .width('100%')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
          .margin({ top: 8 })
        this.hint('待分配期间看不到空间里的待办，也不能新建 / 修改 / 删除 / 改勾选或生成配对码。域主在设备列表里把你设为成员或管理者后，才会收到历史事项。', 8)
        this.hint('退出后本机待办和日历全部保留；要再回来得让域主用新配对码重新邀请。', 8)
        Button('退出同步空间', { type: ButtonType.Normal })
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontColor(T.danger)
          .backgroundColor(T.surface)
          .borderRadius(16)
          .border({ width: 1, color: T.cardStroke })
          .margin({ top: 18 })
          .opacity((this.busy || this.syncing) ? 0.45 : 1)
          .enabled(!this.busy && !this.syncing)
          .onClick(() => {
            this.confirmExit();
          })
      } else {
        // ---------- 状态卡：首屏只留空间名 / 角色 / 结果 / 主按钮 ----------
        this.sectionLabel('同步状态', 14)
        Text('同步已开启 · 端到端加密')
          .width('100%')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(T.textSecondary)
        Text(this.spaceName.length > 0 ? this.spaceName : '未命名空间')
          .width('100%')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(T.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 4 })
        Text('我的角色：' + roleLabel(this.role) + ' · 本机：' +
          (this.myDeviceName.length > 0 ? this.myDeviceName : '未命名设备'))
          .width('100%')
          .fontSize(12)
          .fontColor(T.textSecondary)
          .margin({ top: 2 })

        if (this.warningText().length > 0) {
          Text(this.warningText())
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontColor(T.danger)
            .margin({ top: 6 })
        }
        if (this.conflictCount > 0) {
          this.dynHint(4, 8)
          this.tonalButton('处理冲突', 8, 6)
        }

        this.dynHint(5, 8)
        this.dynHint(3, 2)
        this.syncNowButton()

        // ---------- 设备列表 ----------
        this.sectionLabel('设备（' + this.devices.length.toString() + ' 台）', 24)
        if (this.role === ROLE_OWNER) {
          this.hint('点一台其他设备可改角色、转让域主或移出并换锁。', 2)
        }
        ForEach(this.devices, (d: SpaceDevice) => {
          Row() {
            Column() {
              Text((d.name.length > 0 ? d.name : ('设备 ' + d.deviceId.substring(0, 6))) +
                (d.deviceId === this.myDeviceId ? '（本机）' : ''))
                .width('100%')
                .fontSize(15)
                .fontColor(T.textPrimary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(roleLabel(d.role) + ' · ' + this.lastSyncLabel(d.lastSyncAt))
                .width('100%')
                .fontSize(12)
                .fontColor(T.textSecondary)
                .margin({ top: 2 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            if (this.role === ROLE_OWNER && d.deviceId !== this.myDeviceId) {
              Text('管理 ›')
                .fontSize(13)
                .fontColor(T.primary)
                .margin({ left: 8 })
            }
          }
          .width('100%')
          .padding({ top: 8, bottom: 8, left: 12, right: 12 })
          .margin({ top: 6 })
          .backgroundColor(T.surface)
          .borderRadius(14)
          .border({ width: 1, color: T.cardStroke })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.openDeviceActions(d);
          })
        }, (d: SpaceDevice) => d.deviceId)

        // ---------- 折叠：配对码 ----------
        this.foldHead('配对码（就是钥匙）', 3)
        if (this.foldPair) {
          Text(this.pairCodeText())
            .width('100%')
            .fontSize(12)
            .lineHeight(18)
            .fontFamily('monospace')
            .fontColor(T.textPrimary)
            .backgroundColor(T.surface)
            .borderRadius(14)
            .border({ width: 1, color: T.cardStroke })
            .padding(14)
            .margin({ top: 6 })
            .copyOption(CopyOptions.LocalDevice)
          this.hint(PAIR_HINT, 6)
          this.tonalButton('复制配对码', 10, 2)
          this.tonalButton('分享配对码', 10, 3)
        }

        // ---------- 折叠：离线同步包 ----------
        this.foldHead('离线同步包', 4)
        if (this.foldOffline) {
          this.tonalButton('导出同步包（.bnsync）', 6, 4)
          this.tonalButton('导入同步包（.bnsync）', 10, 5)
          this.hint(OFFLINE_HINT, 8)
        }

        // ---------- 折叠：空间与设备设置 ----------
        this.foldHead('空间与设备设置', 5)
        if (this.foldSettings) {
          this.formLabel('空间名（1～20 字；只有域主能改）', 6)
          if (this.role === ROLE_OWNER) {
            Row() {
              TextInput({ text: this.spaceNameText, placeholder: '空间名（1～20 字）' })
                .layoutWeight(1)
                .height(44)
                .fontSize(15)
                .fontColor(T.textPrimary)
                .placeholderColor(T.textSecondary)
                .backgroundColor(T.surface)
                .borderRadius(14)
                .border({ width: 1, color: T.cardStroke })
                .padding({ left: 12, right: 12 })
                .onChange((value: string) => {
                  this.spaceNameText = value;
                })
              Button('保存', { type: ButtonType.Normal })
                .width(76)
                .height(44)
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(T.primary)
                .backgroundColor(T.surface)
                .borderRadius(14)
                .border({ width: 1, color: T.cardStroke })
                .margin({ left: 8 })
                .opacity((this.busy || this.syncing) ? 0.45 : 1)
                .enabled(!this.busy && !this.syncing)
                .onClick(() => {
                  this.saveSpaceName();
                })
            }
            .width('100%')
            .margin({ top: 6 })
            .alignItems(VerticalAlign.Center)
          } else {
            Text(this.spaceName.length > 0 ? this.spaceName : '未命名空间')
              .width('100%')
              .fontSize(15)
              .fontColor(T.textPrimary)
              .margin({ top: 6 })
          }

          this.formLabel('本机设备名（1～24 字，改完同步到别处）', 12)
          Row() {
            TextInput({ text: this.deviceNameText, placeholder: '设备名' })
              .layoutWeight(1)
              .height(44)
              .fontSize(15)
              .fontColor(T.textPrimary)
              .placeholderColor(T.textSecondary)
              .backgroundColor(T.surface)
              .borderRadius(14)
              .border({ width: 1, color: T.cardStroke })
              .padding({ left: 12, right: 12 })
              .onChange((value: string) => {
                this.deviceNameText = value;
              })
            Button('保存', { type: ButtonType.Normal })
              .width(76)
              .height(44)
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(T.primary)
              .backgroundColor(T.surface)
              .borderRadius(14)
              .border({ width: 1, color: T.cardStroke })
              .margin({ left: 8 })
              .opacity((this.busy || this.syncing) ? 0.45 : 1)
              .enabled(!this.busy && !this.syncing)
              .onClick(() => {
                this.saveDeviceName();
              })
          }
          .width('100%')
          .margin({ top: 6 })
          .alignItems(VerticalAlign.Center)

          this.hint(this.stateText(), 12)

          this.formLabel('换了域主的钥匙之后', 12)
          this.hint('域主换锁后旧配对码作废：本机数据保留，粘贴域主给的新配对码重新加入即可恢复同步（角色等收到域主快照后确认）。', 4)
          Button(this.rejoinOpen ? '收起重新加入' : '用新配对码重新加入', { type: ButtonType.Normal })
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(T.primary)
            .backgroundColor(T.surface)
            .borderRadius(16)
            .border({ width: 1, color: T.cardStroke })
            .margin({ top: 8 })
            .opacity((this.busy || this.syncing) ? 0.45 : 1)
            .enabled(!this.busy && !this.syncing)
            .onClick(() => {
              this.rejoinOpen = !this.rejoinOpen;
            })
          if (this.rejoinOpen) {
            TextArea({ text: this.rejoinCode, placeholder: '粘贴域主给的新配对码（BNSYNC1. 开头）' })
              .width('100%')
              .height(96)
              .fontSize(13)
              .fontColor(T.textPrimary)
              .placeholderColor(T.textSecondary)
              .backgroundColor(T.surface)
              .borderRadius(12)
              .border({ width: 1, color: T.cardStroke })
              .margin({ top: 8 })
              .onChange((value: string) => {
                this.rejoinCode = value;
              })
            Button('重新加入', { type: ButtonType.Normal })
              .width('100%')
              .height(40)
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(T.onPrimary)
              .backgroundColor(T.primary)
              .borderRadius(16)
              .margin({ top: 8 })
              .opacity((this.busy || this.syncing) ? 0.45 : 1)
              .enabled(!this.busy && !this.syncing)
              .onClick(() => {
                this.doRejoin();
              })
          }
        }

        // ---------- 折叠：退出与停用 ----------
        this.foldHead('退出与停用', 6)
        if (this.foldDanger) {
          if (this.role !== ROLE_OWNER) {
            Button('退出同步空间', { type: ButtonType.Normal })
              .width('100%')
              .height(44)
              .fontSize(15)
              .fontColor(T.danger)
              .backgroundColor(T.surface)
              .borderRadius(16)
              .border({ width: 1, color: T.cardStroke })
              .margin({ top: 6 })
              .opacity((this.busy || this.syncing) ? 0.45 : 1)
              .enabled(!this.busy && !this.syncing)
              .onClick(() => {
                this.confirmExit();
              })
            this.hint('退出后本机待办和日历全部保留；域主确认换锁后其余设备用新配对码重新加入。', 6)
          } else {
            this.hint('域主不能直接退出：请先在设备列表把域主转让给别的设备。', 6)
          }
          this.dangerButton('停用同步', 14)
          this.hint(DISABLE_HINT, 4)
        }

        // ---------- 折叠：隐私与同步规则 ----------
        this.foldHead('隐私与同步规则', 7)
        if (this.foldAbout) {
          this.dynHint(1, 4)
          this.hint(NET_STATUS_TAIL, 8)
          this.hint(FOOTER_PRIVACY, 10)
        }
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
          if (!this.loaded || !this.syncEnabled) {
            this.hint(SYNC_INTRO, 6)
          }
          if (this.loaded && this.loadFailed) {
            Text('读取同步状态失败，请稍后重试（本机待办没动）')
              .width('100%')
              .fontSize(12)
              .lineHeight(18)
              .fontColor(T.danger)
              .margin({ top: 8 })
          } else if (this.loaded && this.syncEnabled) {
            this.enabledGroup()
          } else if (this.loaded) {
            this.disabledGroup()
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
