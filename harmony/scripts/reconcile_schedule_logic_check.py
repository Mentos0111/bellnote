# -*- coding: utf-8 -*-
"""
定时对账 / 间隔 / 差异通知 —— Python 镜像校验，**不是 ArkTS 单元测试，也不是真机证据**。

为什么存在：仓库没有 Harmony 单元测试目录；这里把本卡新增/修改的纯逻辑用 Python 抄一份，
另加少量「源码静态接线」文本检查，作为改规则时快速对照的清单。真正是否跑通要看 hvigor 编译与真机。

镜像来源（harmony/entry/src/main/ets）：
  - model/ReconcileSettings.ets      normalizeReconcileInterval / reconcileIntervalOptions /
                                     reconcileIntervalLabel / reconcileWorkMinutes / reconcileWorkCycleMs
  - model/ReconcileNotifyModel.ets   reconcileNotifyTitle / reconcileNotifyBody /
                                     shouldRunScheduledReconcile / shouldNotifyReconcile
  - reconcile/ReconcileNotify.ets    发送门槛（通知开关 + 系统通知权限 + 有差异才发）
  - reconcile/ReconcileWorkAbility.ets / ReconcileWorkSchedule.ets 到期决策顺序、workId 4202、周期下限 20 分钟
  - pages/SettingsPage.ets           三个同名键写入、保存 toast 原文、页面写明 20 分钟下限

运行：python harmony/scripts/reconcile_schedule_logic_check.py（或 .\\tools\\py.cmd 同路径）
"""
import math
import os
import sys

try:
    sys.stdout.reconfigure(encoding='utf-8')
except Exception:
    pass

PRESETS = [15, 30, 45, 60, 90, 120, 180, 1440]
DEFAULT_INTERVAL = 30
MIN_INTERVAL = 15
WORK_MIN_MINUTES = 20
BADGES = {0: '缺', 1: '改', 2: '多', 3: '删'}


# ---------------- 镜像：interval 解析 / 选项 / 标签 / 后台实际周期 ----------------

def normalize_interval(raw):
    """镜像 normalizeReconcileInterval：非数字/非有限数 → 30；向下取整；最小 15。"""
    if isinstance(raw, bool) or not isinstance(raw, (int, float)) or not math.isfinite(raw):
        return DEFAULT_INTERVAL
    minutes = math.floor(raw)
    return MIN_INTERVAL if minutes < MIN_INTERVAL else minutes


def interval_options(current):
    """镜像 reconcileIntervalOptions：预设 + 当前值（去重、升序）。"""
    out = list(PRESETS)
    if current not in out:
        out.append(current)
    return sorted(out)


def interval_label(minutes):
    """镜像 reconcileIntervalLabel（Android SettingsActivity.intervalLabel 原文案）。"""
    if minutes >= 1440 and minutes % 1440 == 0:
        return '每天一次（%d 天）' % (minutes // 1440)
    if minutes >= 60 and minutes % 60 == 0:
        return '%d 小时' % (minutes // 60)
    return '%d 分钟' % minutes


def work_minutes(interval):
    """镜像 reconcileWorkMinutes：实际后台周期 = max(规范化间隔, 20)；15 分钟档按 20 分钟排。"""
    n = normalize_interval(interval)
    return WORK_MIN_MINUTES if n < WORK_MIN_MINUTES else n


def work_cycle_ms(interval):
    return work_minutes(interval) * 60 * 1000


# ---------------- 镜像：通知标题 / 正文 / 开关判定 / 差异门槛 ----------------

def notify_title(summary):
    """镜像 reconcileNotifyTitle（Android ReconcileRunner 原文）。"""
    return '日历和待办清单对不上：' + summary


def notify_body(local_count, calendar_count, diffs):
    """镜像 reconcileNotifyBody（Android ReconcileRunner.notifyDiff 原文）。"""
    lines = ['清单 %d 条 · 日历 %d 条' % (local_count, calendar_count)]
    for d in diffs[:5]:
        lines.append('〔%s〕%s　%s' % (BADGES[d['kind']], d['title'], d['detail']))
    rest = len(diffs) - 5
    if rest > 0:
        lines.append('…还有 %d 条，点开看全部' % rest)
    lines.append('点这里去补齐或清理')
    return '\n'.join(lines)


def should_run_scheduled(enabled, privacy_accepted):
    """镜像 shouldRunScheduledReconcile：定时对账开关开 + 已同意隐私才跑（读设置失败按不跑）。"""
    return bool(enabled and privacy_accepted)


def should_notify(notify_on, permission_enabled, run_ok, diff_count):
    """镜像 shouldNotifyReconcile：通知开关开 + 系统通知权限有 + 本轮成功 + 确有差异（一致不发）。"""
    return bool(notify_on and permission_enabled and run_ok and diff_count > 0)


def work_outcome(enabled, privacy_accepted, run_ok, diff_count, notify_on, permission_enabled):
    """镜像后台到期决策顺序：不跑 → 本轮失败静默 → 一致 → 差异但通知条件不满足 → 发通知。"""
    if not should_run_scheduled(enabled, privacy_accepted):
        return 'skip'
    if not run_ok:
        return 'run-failed-silent'
    if diff_count == 0:
        return 'consistent'
    if not should_notify(notify_on, permission_enabled, run_ok, diff_count):
        return 'diff-silent'
    return 'notify'


def diff(kind, title='标题', detail='说明'):
    return {'kind': kind, 'title': title, 'detail': detail}


# ---------------- B1 返工镜像：读设置失败不得当成「定时对账已关」 ----------------

def sync_work_plan(prefs_ok, enabled, present, obtain_ok, cur_cycle_min=None, desired_cycle_min=30,
                   is_repeat=True, start_fails=False):
    """镜像 syncReconcileWork 的决策顺序（不执行真实 WorkScheduler 调用）。
    返回 (返回布尔, 动作列表, 是否动过既有任务)。
      prefs_ok=False → 立即 (False, ['prefs-read-failed-untouched'], False)：不 obtainAllWorks/stopWork/startWork。
    """
    if not prefs_ok:
        return (False, ['prefs-read-failed-untouched'], False)
    if enabled:
        if present:
            if is_repeat and cur_cycle_min == desired_cycle_min:
                return (True, ['noop-already-scheduled'], False)
            if start_fails:
                return (False, ['stop-old', 'start-failed'], True)
            return (True, ['stop-old', 'start-new'], True)
        if start_fails:
            return (False, ['start-failed'], False)
        return (True, ['start-new'], False)
    if not present and obtain_ok:
        return (True, ['noop-already-absent'], False)
    return (True, ['stop-existing'], bool(present))


def old_sync_work_plan(prefs_ok, enabled, present, obtain_ok):
    """修复前旧逻辑（只用于红→绿对照）：prefs_ok=False 被混进 should=False，会 stop 并返回成功。"""
    should = prefs_ok and enabled
    if should:
        return (True, ['start-or-noop'], False)
    if not present and obtain_ok:
        return (True, ['noop-already-absent'], False)
    return (True, ['stop-existing'], bool(present))


def schedule_toast_mode(scheduled, enabled):
    """镜像 SettingsPage 保存后 toast：scheduled=False 不走安卓成功原文，走中性失败提示。"""
    if not scheduled:
        return 'honest-failure'
    return 'android-success' if enabled else 'android-success-off'


def read_work_prefs(enabled_raw=True, interval_raw=30, throws=False):
    """镜像 readWorkPrefs：getPreferences/get 抛错或存储类型不对 → ok=False（不能把坏值当「已关」）。"""
    if throws:
        return {'ok': False}
    if not isinstance(enabled_raw, bool):
        return {'ok': False}
    if isinstance(interval_raw, bool) or not isinstance(interval_raw, (int, float)) or not math.isfinite(interval_raw):
        return {'ok': False}
    return {'ok': True, 'enabled': enabled_raw, 'interval': normalize_interval(interval_raw)}


# ---------------- B2 返工镜像：共享 app_write 跨进程锁 / 非阻塞对账 / UI 短暂重试 ----------------

APP_WRITE = 'app_write'
NTFY_LOCK = 'ntfy_catchup'


class FakeFlock:
    """进程级文件锁模拟：try_lock 非阻塞独占；记录尝试顺序。"""
    def __init__(self, held=()):
        self.held = set(held)
        self.order = []

    def try_lock(self, name):
        self.order.append(name)
        if name in self.held:
            return False
        self.held.add(name)
        return True

    def unlock(self, name):
        self.held.discard(name)


def try_lock_app_write_files(lock, also_ntfy=False):
    """镜像 tryLockAppWriteFiles：先 app_write，可选再 ntfy_catchup；任一拿不到就把已拿到的全放掉。"""
    names = [APP_WRITE] + ([NTFY_LOCK] if also_ntfy else [])
    acquired = []
    for name in names:
        if not lock.try_lock(name):
            for n in acquired:
                lock.unlock(n)
            return None
        acquired.append(name)
    return acquired


def bg_reconcile_attempt(lock):
    """镜像后台/手动对账取锁：app_write + ntfy_catchup 都非阻塞；拿不到 → busy（不读/不写 last_*/不发通知）。"""
    files = try_lock_app_write_files(lock, True)
    if files is None:
        return ('busy', False)
    for n in files:
        lock.unlock(n)
    return ('proceed', True)


def ui_write_attempt(lock, release_after_steps=None, max_retries=3):
    """镜像 acquireAppWrite（只看文件锁；SYNC_GATE 本进程另算）：被占短暂重试，拿不到 → busy-error（不绕过）。
    release_after_steps: 模拟持锁者在第 N 次重试后释放（用来验证「等一下就拿到」）。"""
    for step in range(max_retries + 1):
        if lock.try_lock(APP_WRITE):
            return ('acquired', True)
        if release_after_steps is not None and step == release_after_steps:
            lock.unlock(APP_WRITE)
    return ('busy-error', False)


def read_text(root, rel):
    with open(os.path.join(root, rel), 'r', encoding='utf-8') as f:
        return f.read()


def run():
    passed = 0
    failed = []

    def check(name, got, want):
        nonlocal passed
        if got == want:
            passed += 1
        else:
            failed.append((name, got, want))

    def check_true(name, cond):
        check(name, bool(cond), True)

    # ---------------- interval 解析 ----------------
    check('normalize default 30', normalize_interval(30), 30)
    check('normalize preset 15 stays 15', normalize_interval(15), 15)
    check('normalize 14 -> 15 (min 15)', normalize_interval(14), 15)
    check('normalize 0 -> 15', normalize_interval(0), 15)
    check('normalize -5 -> 15', normalize_interval(-5), 15)
    check('normalize 1440 stays 1440', normalize_interval(1440), 1440)
    check('normalize 30.9 -> floor 30', normalize_interval(30.9), 30)
    check('normalize 20 (non-preset) stays 20', normalize_interval(20), 20)
    check('normalize NaN -> 30', normalize_interval(float('nan')), 30)
    check('normalize inf -> 30', normalize_interval(float('inf')), 30)
    check('normalize non-number -> 30', normalize_interval('abc'), 30)
    check('normalize bool -> 30', normalize_interval(True), 30)

    # ---------------- interval 选项（当前值不在列表补进去） ----------------
    check('options current 30 = presets', interval_options(30), PRESETS)
    check('options current 20 inserts 20 sorted', interval_options(20),
          [15, 20, 30, 45, 60, 90, 120, 180, 1440])
    check('options current 1440 = presets (no dup)', interval_options(1440), PRESETS)
    check('options current 17 inserts 17', interval_options(17),
          [15, 17, 30, 45, 60, 90, 120, 180, 1440])
    check('options current 15 = presets (no dup)', interval_options(15), PRESETS)
    check('options current 2880 appends largest', interval_options(2880),
          [15, 30, 45, 60, 90, 120, 180, 1440, 2880])
    check('options length 8 for preset', len(interval_options(30)), 8)

    # ---------------- interval 标签（照安卓） ----------------
    check('label 15', interval_label(15), '15 分钟')
    check('label 30', interval_label(30), '30 分钟')
    check('label 45', interval_label(45), '45 分钟')
    check('label 60', interval_label(60), '1 小时')
    check('label 90', interval_label(90), '90 分钟')
    check('label 120', interval_label(120), '2 小时')
    check('label 180', interval_label(180), '3 小时')
    check('label 1440', interval_label(1440), '每天一次（1 天）')
    check('label 2880', interval_label(2880), '每天一次（2 天）')
    check('label 100', interval_label(100), '100 分钟')
    check('label 1500 = 25 小时', interval_label(1500), '25 小时')
    check('label 2160 = 每天一次（1 天）? no, 1 day? 2160/1440 not int -> 36 小时',
          interval_label(2160), '36 小时')

    # ---------------- 后台实际周期：不得短于 20 分钟 ----------------
    for m in PRESETS:
        expected = max(m, 20)
        check('work minutes preset %d -> %d' % (m, expected), work_minutes(m), expected)
    check('work minutes 15 -> 20 (platform lower bound)', work_minutes(15), 20)
    check('work minutes 14 -> 20 (normalize 15 then bound)', work_minutes(14), 20)
    check('work minutes 20 -> 20', work_minutes(20), 20)
    check('work cycle 15 -> 1200000 ms', work_cycle_ms(15), 20 * 60 * 1000)
    check('work cycle 30 -> 1800000 ms', work_cycle_ms(30), 30 * 60 * 1000)
    check('work cycle 1440 -> 86400000 ms', work_cycle_ms(1440), 1440 * 60 * 1000)
    check_true('every preset actual cycle >= 20 minutes',
               all(work_cycle_ms(m) >= 20 * 60 * 1000 for m in PRESETS))
    check('option label for 15 stays 15 分钟 (not rewritten)', interval_label(15), '15 分钟')

    # ---------------- 通知标题 ----------------
    check('notify title', notify_title('缺 1 · 多 2'), '日历和待办清单对不上：缺 1 · 多 2')

    # ---------------- 通知正文拼装 ----------------
    one = [diff(0, '交作业', '日历里没有这条')]
    check('body 1 diff', notify_body(3, 2, one),
          '清单 3 条 · 日历 2 条\n〔缺〕交作业　日历里没有这条\n点这里去补齐或清理')
    five = [diff(k % 4, '标题%d' % k, '说明%d' % k) for k in range(5)]
    body5 = notify_body(10, 11, five)
    check('body 5 diffs has no rest line', '…还有' in body5, False)
    check('body 5 diffs has 7 lines', len(body5.split('\n')), 7)
    check('body 5 diffs line1', body5.split('\n')[1], '〔缺〕标题0　说明0')
    check('body 5 diffs last line', body5.split('\n')[-1], '点这里去补齐或清理')
    six = [diff(k % 4, '标题%d' % k, '说明%d' % k) for k in range(6)]
    body6 = notify_body(10, 11, six)
    check('body 6 diffs rest = 1', body6.split('\n')[-2], '…还有 1 条，点开看全部')
    check('body 6 diffs only first 5 listed', '标题5' in body6, False)
    check('body 6 diffs 8 lines', len(body6.split('\n')), 8)
    ten = [diff(k % 4, '标题%d' % k, '说明%d' % k) for k in range(10)]
    body10 = notify_body(10, 11, ten)
    check('body 10 diffs rest = 5', body10.split('\n')[-2], '…还有 5 条，点开看全部')
    badges = notify_body(1, 1, [diff(0), diff(1), diff(2), diff(3)])
    check('body badge 缺', '〔缺〕标题　说明' in badges, True)
    check('body badge 改', '〔改〕标题　说明' in badges, True)
    check('body badge 多', '〔多〕标题　说明' in badges, True)
    check('body badge 删', '〔删〕标题　说明' in badges, True)
    check('body header', notify_body(12, 34, one).split('\n')[0], '清单 12 条 · 日历 34 条')
    check('body full-width space between title and detail', '　' in notify_body(1, 1, one), True)
    check('body full-width brackets', '〔' in notify_body(1, 1, one) and '〕' in notify_body(1, 1, one), True)

    # ---------------- 开关判定 ----------------
    check('run true+true', should_run_scheduled(True, True), True)
    check('run true+privacy false', should_run_scheduled(True, False), False)
    check('run enabled false', should_run_scheduled(False, True), False)
    check('run both false', should_run_scheduled(False, False), False)
    check('notify all ok', should_notify(True, True, True, 1), True)
    check('notify switch off', should_notify(False, True, True, 1), False)
    check('notify permission off', should_notify(True, False, True, 1), False)
    check('notify run failed', should_notify(True, True, False, 1), False)
    check('notify no diffs', should_notify(True, True, True, 0), False)
    check('notify negative diffs', should_notify(True, True, True, -1), False)

    # ---------------- 差异门槛 / 后台到期决策顺序 ----------------
    check('outcome disabled -> skip', work_outcome(False, True, True, 3, True, True), 'skip')
    check('outcome privacy not accepted -> skip', work_outcome(True, False, True, 3, True, True), 'skip')
    check('outcome run failed -> silent (no fake notify)', work_outcome(True, True, False, 3, True, True),
          'run-failed-silent')
    check('outcome consistent -> no notify', work_outcome(True, True, True, 0, True, True), 'consistent')
    check('outcome diff + notify on + permission -> notify',
          work_outcome(True, True, True, 2, True, True), 'notify')
    check('outcome diff + notify off -> silent', work_outcome(True, True, True, 2, False, True), 'diff-silent')
    check('outcome diff + permission off -> silent', work_outcome(True, True, True, 2, True, False),
          'diff-silent')
    check('outcome diff threshold is > 0 (one diff notifies)', work_outcome(True, True, True, 1, True, True),
          'notify')

    # ---------------- B1 返工用例（红→绿）：读设置失败 ≠ 定时对账已关 ----------------
    # 修复前旧逻辑：prefs 读失败 + 已有 4202 任务 → 返回 true 并 stopWork（红）。
    check('B1 RED old logic on prefs failure returns true + stop',
          old_sync_work_plan(False, True, True, True), (True, ['stop-existing'], True))
    # 修复后：读取失败直接 false，不 obtain/stop/start，既有任务原样保留。
    check('B1 GREEN prefs failure with existing work -> false, untouched',
          sync_work_plan(False, True, True, True), (False, ['prefs-read-failed-untouched'], False))
    check('B1 GREEN prefs failure with no work -> false, untouched (no fake success)',
          sync_work_plan(False, True, False, True), (False, ['prefs-read-failed-untouched'], False))
    check('B1 GREEN prefs failure disabled -> false, untouched',
          sync_work_plan(False, False, True, True), (False, ['prefs-read-failed-untouched'], False))
    check_true('B1 GREEN result differs from old buggy result',
               sync_work_plan(False, True, True, True) != old_sync_work_plan(False, True, True, True))
    check('B1 enabled + absent -> start', sync_work_plan(True, True, False, True),
          (True, ['start-new'], False))
    check('B1 enabled + present same cycle -> noop already scheduled',
          sync_work_plan(True, True, True, True, cur_cycle_min=30, desired_cycle_min=30),
          (True, ['noop-already-scheduled'], False))
    check('B1 enabled + present different cycle -> stop then start',
          sync_work_plan(True, True, True, True, cur_cycle_min=30, desired_cycle_min=60),
          (True, ['stop-old', 'start-new'], True))
    check('B1 enabled + present not repeating -> reschedule',
          sync_work_plan(True, True, True, True, cur_cycle_min=30, desired_cycle_min=30, is_repeat=False),
          (True, ['stop-old', 'start-new'], True))
    check('B1 enabled + absent + start fails -> false (no fake success)',
          sync_work_plan(True, True, False, True, start_fails=True), (False, ['start-failed'], False))
    check('B1 enabled + present different cycle + start fails -> false after stop',
          sync_work_plan(True, True, True, True, cur_cycle_min=30, desired_cycle_min=60, start_fails=True),
          (False, ['stop-old', 'start-failed'], True))
    check('B1 disabled + present -> stop', sync_work_plan(True, False, True, True),
          (True, ['stop-existing'], True))
    check('B1 disabled + absent + obtain ok -> noop true',
          sync_work_plan(True, False, False, True), (True, ['noop-already-absent'], False))
    check('B1 disabled + absent + obtain failed -> try stop',
          sync_work_plan(True, False, False, False), (True, ['stop-existing'], False))
    check('B1 prefs failure -> toast is honest failure, not Android success',
          schedule_toast_mode(sync_work_plan(False, True, True, True)[0], True), 'honest-failure')
    check('B1 toast success path (enabled) still Android original',
          schedule_toast_mode(True, True), 'android-success')
    check('B1 toast success path (disabled) still Android original',
          schedule_toast_mode(True, False), 'android-success-off')
    check('B1 toast when schedule failed -> honest failure',
          schedule_toast_mode(False, True), 'honest-failure')
    # B1：可注入 getPreferences/get 失败与存储类型不符——都必须按「读失败」处理，不得当「已关」。
    check('B1 read prefs throws -> ok=false', read_work_prefs(throws=True)['ok'], False)
    check('B1 read prefs wrong enabled type (string) -> ok=false',
          read_work_prefs(enabled_raw='false')['ok'], False)
    check('B1 read prefs wrong enabled type (number) -> ok=false',
          read_work_prefs(enabled_raw=1)['ok'], False)
    check('B1 read prefs wrong interval type (string) -> ok=false',
          read_work_prefs(interval_raw='60')['ok'], False)
    check('B1 read prefs wrong interval type (None) -> ok=false',
          read_work_prefs(interval_raw=None)['ok'], False)
    check('B1 read prefs defaults ok', read_work_prefs(),
          {'ok': True, 'enabled': True, 'interval': 30})
    check('B1 read prefs disabled 60 ok', read_work_prefs(False, 60),
          {'ok': True, 'enabled': False, 'interval': 60})
    check('B1 injected getPreferences failure -> sync plan returns false untouched',
          sync_work_plan(read_work_prefs(throws=True)['ok'], True, True, True),
          (False, ['prefs-read-failed-untouched'], False))
    check('B1 corrupted enabled type -> sync plan returns false untouched (not stop)',
          sync_work_plan(read_work_prefs(enabled_raw='false')['ok'], True, True, True),
          (False, ['prefs-read-failed-untouched'], False))

    # ---------------- B2 返工用例（红→绿）：共享 app_write 锁覆盖同步/本地写/修复 ----------------
    # 后台对账空场：按 app_write → ntfy_catchup 顺序拿两把，读完释放。
    lock0 = FakeFlock()
    check('B2 bg reconcile free -> proceed', bg_reconcile_attempt(lock0), ('proceed', True))
    check('B2 bg reconcile lock order app_write then ntfy',
          lock0.order, [APP_WRITE, NTFY_LOCK])
    check('B2 bg reconcile releases both files', lock0.held, set())
    # UI 同步/TodoOps/apply 持 app_write 时：后台必须 busy（不读半套、不写 last_*、不发通知）。
    lock1 = FakeFlock({APP_WRITE})
    check('B2 bg reconcile while UI writer holds app_write -> busy',
          bg_reconcile_attempt(lock1), ('busy', False))
    check('B2 bg busy did not disturb UI held lock', lock1.held, {APP_WRITE})
    check('B2 bg busy only tried app_write first', lock1.order, [APP_WRITE])
    # ntfy 补查持 ntfy_catchup 时：后台拿到 app_write 后 ntfy 拿不到 → 必须放掉 app_write 并 busy。
    lock2 = FakeFlock({NTFY_LOCK})
    check('B2 bg reconcile while ntfy catch-up holds ntfy -> busy',
          bg_reconcile_attempt(lock2), ('busy', False))
    check('B2 bg busy releases app_write when ntfy lock fails', lock2.held, {NTFY_LOCK})
    check('B2 bg busy tried app_write then ntfy', lock2.order, [APP_WRITE, NTFY_LOCK])
    # 无死锁：补查持 ntfy、后台拿 app_write 失败后立即释放 → 补查内部 TodoOps 能拿到 app_write。
    check('B2 catch-up inner TodoOps can acquire app_write after bg yields',
          ui_write_attempt(lock2, max_retries=0), ('acquired', True))
    check('B2 after catch-up inner write lock held by app_write too', lock2.held, {APP_WRITE, NTFY_LOCK})
    # UI 写入口拿不到锁：短暂重试后如实 busy-error，不绕过。
    lock3 = FakeFlock({APP_WRITE})
    check('B2 UI writer busy after retries when bg holds lock',
          ui_write_attempt(lock3, max_retries=3), ('busy-error', False))
    check('B2 UI writer busy did not bypass/steal lock', lock3.held, {APP_WRITE})
    # UI 写入口短暂重试：持锁者在重试窗口内释放 → 拿到锁继续。
    lock4 = FakeFlock({APP_WRITE})
    check('B2 UI writer succeeds after brief wait when lock released',
          ui_write_attempt(lock4, release_after_steps=1, max_retries=3), ('acquired', True))
    check('B2 UI writer acquired app_write after wait', lock4.held, {APP_WRITE})
    check('B2 UI writer retried app_write (no other lock)',
          lock4.order, [APP_WRITE, APP_WRITE, APP_WRITE])
    # UI 写入口只取 app_write（不取 ntfy_catchup），不会把 ntfy 补查锁住。
    lock5 = FakeFlock()
    check('B2 UI writer takes only app_write',
          try_lock_app_write_files(lock5, False), [APP_WRITE])
    check('B2 UI writer lock order single app_write', lock5.order, [APP_WRITE])
    # 后台对账持锁期间：UI 写入口等不到就 busy（不读半套、不写假成功）。
    lock6 = FakeFlock({APP_WRITE, NTFY_LOCK})
    check('B2 UI writer while bg reconcile holds both -> busy-error',
          ui_write_attempt(lock6, max_retries=2), ('busy-error', False))
    # 后台持 app_write、ntfy 空闲时：后台读完先放 app_write 再放 ntfy（不留下锁）。
    lock7 = FakeFlock()
    bg_reconcile_attempt(lock7)
    check('B2 bg reconcile leaves no stale locks', lock7.held, set())

    # ---------------- 源码静态接线（文本检查，不是行为证明） ----------------
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(here)  # harmony/
    ets = 'entry/src/main/ets/'
    settings_src = read_text(root, ets + 'model/ReconcileSettings.ets')
    notify_model_src = read_text(root, ets + 'model/ReconcileNotifyModel.ets')
    notify_src = read_text(root, ets + 'reconcile/ReconcileNotify.ets')
    sched_src = read_text(root, ets + 'reconcile/ReconcileWorkSchedule.ets')
    ability_src = read_text(root, ets + 'reconcile/ReconcileWorkAbility.ets')
    engine_src = read_text(root, ets + 'data/ReconcileEngine.ets')
    page_src = read_text(root, ets + 'pages/SettingsPage.ets')
    index_src = read_text(root, ets + 'pages/Index.ets')
    entry_src = read_text(root, ets + 'entryability/EntryAbility.ets')
    module_src = read_text(root, 'entry/src/main/module.json5')
    open_target_src = read_text(root, ets + 'model/OpenTarget.ets')
    applock_src = read_text(root, ets + 'sync/AppWriteLock.ets')
    sync_src = read_text(root, ets + 'sync/SyncEngine.ets')
    todoops_src = read_text(root, ets + 'data/TodoOps.ets')
    reconcile_page_src = read_text(root, ets + 'pages/ReconcilePage.ets')
    ntfy_src = read_text(root, ets + 'ntfy/NtfyReceive.ets')

    check_true('key reconcile_enabled', "'reconcile_enabled'" in settings_src)
    check_true('key reconcile_interval', "'reconcile_interval'" in settings_src)
    check_true('key reconcile_notify', "'reconcile_notify'" in settings_src)
    check_true('presets list', '[15, 30, 45, 60, 90, 120, 180, 1440]' in settings_src)
    check_true('min interval 15', 'MIN_RECONCILE_INTERVAL: number = 15' in settings_src)
    check_true('work min 20', 'RECONCILE_WORK_MIN_MINUTES: number = 20' in settings_src)
    check_true('label day', "'每天一次（'" in settings_src and "' 天）'" in settings_src)
    check_true('label hour/minute', "' 小时'" in settings_src and "' 分钟'" in settings_src)
    check_true('settings writes enabled key', 'p.put(RECONCILE_ENABLED_KEY' in page_src)
    check_true('settings writes interval key', 'p.put(RECONCILE_INTERVAL_KEY' in page_src)
    check_true('settings writes notify key', 'p.put(RECONCILE_NOTIFY_KEY' in page_src)
    check_true('settings reads enabled key', 'p.get(RECONCILE_ENABLED_KEY' in page_src)
    check_true('settings reads interval key', 'p.get(RECONCILE_INTERVAL_KEY' in page_src)
    check_true('settings reads notify key', 'p.get(RECONCILE_NOTIFY_KEY' in page_src)
    check_true('settings toast template', "'设置已保存（提醒：'" in page_src and "' 分钟前；'" in page_src)
    check_true('settings toast reconcile segment', "+ '对账一次'" in page_src)
    check_true('settings toast reconcile off segment', "'定时对账已关'" in page_src)
    check_true('settings reschedules after save', 'await syncReconcileWork(ctx)' in page_src)
    check_true('settings page states platform lower bound',
               '系统后台任务最短 20 分钟一次；选 15 分钟时实际按 20 分钟对账。' in page_src)
    check_true('settings interval label uses reconcileIntervalLabel', 'reconcileIntervalLabel(this.reconcileInterval)'
               in page_src)
    check_true('settings presets include current', 'reconcileIntervalOptions(this.reconcileInterval)' in page_src)
    check_true('notify title source', '日历和待办清单对不上：' in notify_model_src)
    check_true('notify footer source', '点这里去补齐或清理' in notify_model_src)
    check_true('notify rest line source', '…还有 ' in notify_model_src and ' 条，点开看全部' in notify_model_src)
    check_true('notify header source', ' 条 · 日历 ' in notify_model_src)
    check_true('notify first 5', 'diffs.length < 5 ? diffs.length : 5' in notify_model_src)
    check_true('notify checks permission', 'notificationManager.isNotificationEnabled()' in notify_src)
    check_true('notify publishes', 'notificationManager.publish(request)' in notify_src)
    check_true('notify long text', 'NOTIFICATION_CONTENT_LONG_TEXT' in notify_src)
    check_true('notify want parameter', "'bellnoteOpen'" in notify_src and 'OPEN_TARGET_RECONCILE' in notify_src
               and "OPEN_TARGET_RECONCILE: string = 'reconcile'" in open_target_src)
    check_true('notify uses shouldNotifyReconcile gate', 'shouldNotifyReconcile(notifyOn, permission' in notify_src)
    check_true('work id 4202', 'RECONCILE_WORK_ID: number = 4202' in sched_src)
    check_true('ability name matches manifest', 'RECONCILE_WORK_ABILITY: string = ' in sched_src and
               "abilityName: RECONCILE_WORK_ABILITY" in sched_src)
    check_true('schedule registers', 'workScheduler.startWork(desired)' in sched_src)
    check_true('schedule unregisters', 'workScheduler.stopWork' in sched_src)
    check_true('schedule reschedules when cycle differs', 'curCycle === desired.repeatCycleTime' in sched_src)
    check_true('schedule persisted+repeat', 'isPersisted: true' in sched_src and 'isRepeat: true' in sched_src)
    check_true('schedule startup helper', 'requestReconcileWorkSync' in sched_src)
    check_true('ability runs read-only reconcile', 'runReconcile(ctx, true)' in ability_src)
    check_true('ability checks privacy+enabled', 'shouldRunScheduledReconcile(enabled, privacy)' in ability_src)
    check_true('ability notifies only with diffs', 'report.diffs.length === 0' in ability_src)
    check_true('ability never imports apply*', 'applyMissing' not in ability_src and 'applyExtra' not in ability_src
               and 'applyChanged' not in ability_src and 'applyRemoved' not in ability_src)
    check_true('engine reconcile uses shared lock helper', 'tryAcquireReconcileLocks' in engine_src)
    check_true('engine no direct SYNC_GATE.acquire', 'SYNC_GATE.acquire()' not in engine_src)
    check_true('engine uses *Core inside gate', 'recoverPendingTodoOpsCore(ctx)' in engine_src)
    check_true('engine no gated recover inside', 'await recoverPendingTodoOps(ctx)' not in engine_src)
    check_true('app_write lock constant in shared helper',
               "APP_WRITE_LOCK_FILE: string = '/app_write.lock'" in applock_src)
    check_true('ntfy lock constant in shared helper',
               "NTFY_CATCHUP_LOCK_FILE: string = '/ntfy_catchup.lock'" in applock_src)
    ta_start = applock_src.find('export async function tryAcquireReconcileLocks')
    ta_src = applock_src[ta_start:] if ta_start >= 0 else ''
    check_true('shared helper in-process gate before file lock',
               ta_start >= 0 and ta_src.find('const gateRelease = await SYNC_GATE.acquire();') >= 0 and
               ta_src.find('const files = tryLockAppWriteFiles(ctx, true);') >
               ta_src.find('const gateRelease = await SYNC_GATE.acquire();'))
    check_true('shared helper locks app_write first then ntfy',
               applock_src.find("const first = openTryLock(ctx, APP_WRITE_LOCK_FILE);") >= 0 and
               applock_src.find("const second = openTryLock(ctx, NTFY_CATCHUP_LOCK_FILE);") >
               applock_src.find("const first = openTryLock(ctx, APP_WRITE_LOCK_FILE);"))
    check_true('shared helper UI writer retries then throws busy error',
               'throw new AppWriteLockBusyError();' in applock_src and 'await sleep(60);' in applock_src
               and 'const deadline = Date.now() + waitMs;' in applock_src)
    check_true('shared helper busy error is named type', 'class AppWriteLockBusyError extends Error' in applock_src)
    check_true('engine no old reconcile_run.lock literal', "'/reconcile_run.lock'" not in engine_src)
    check_true('engine runReconcile uses shared lock', 'const release = await tryAcquireReconcileLocks(ctx);'
               in engine_src)
    check_true('engine four apply* use cross-process lock helper',
               engine_src.count('const release = await acquireRepairLock(ctx);') >= 4)
    check_true('engine repair busy returns busy', "return new RepairResult(0, 0, 'busy');" in engine_src)
    check_true('engine has same-critical-section reconcileAndRepair',
               'export async function reconcileAndRepair(' in engine_src)
    check_true('engine reconcileAndRepair runs locked reconcile',
               'const run = await runReconcileLocked(ctx, false);' in engine_src)
    rep_start = engine_src.find('export async function reconcileAndRepair(')
    rep_src = engine_src[rep_start:] if rep_start >= 0 else ''
    check_true('engine reconcileAndRepair applies all four Core inside same function',
               'applyMissingCore(ctx, targets)' in rep_src and 'applyExtraCore(ctx, targets)' in rep_src and
               'applyChangedCore(ctx, targets)' in rep_src and 'applyRemovedCore(ctx, targets)' in rep_src)
    check_true('engine reconcileAndRepair computes targets from fresh report',
               'run.report.diffs[i].kind === kind' in rep_src)
    check_true('sync engine all public gate sites use app_write lock',
               sync_src.count('acquireAppWrite(this.ctx)') >= 20 and 'SYNC_GATE.acquire()' not in sync_src)
    check_true('sync engine imports shared lock helper',
               "import { acquireAppWrite } from './AppWriteLock';" in sync_src)
    check_true('sync engine no old SyncGate import', "from './SyncGate'" not in sync_src)
    check_true('todoops public entries use app_write lock',
               todoops_src.count('acquireAppWrite(ctx)') >= 5 and 'SYNC_GATE.acquire()' not in todoops_src)
    check_true('todoops imports shared lock helper',
               "import { acquireAppWrite } from '../sync/AppWriteLock';" in todoops_src)
    check_true('todoops busy returns failure not throw',
               "return new TodoOpResult(false, false, false, '', 'busy');" in todoops_src and
               'busy.ok = false;' in todoops_src)
    check_true('no other source takes raw SYNC_GATE.acquire',
               all('SYNC_GATE.acquire()' not in read_text(root, ets + p) for p in [
                 'data/ReconcileEngine.ets', 'data/TodoOps.ets', 'sync/SyncEngine.ets',
                 'ntfy/NtfyReceive.ets', 'pages/Index.ets', 'pages/ReconcilePage.ets',
                 'pages/SettingsPage.ets', 'pages/AllEventsPage.ets']))
    check_true('ntfy catch-up still holds ntfy_catchup.lock',
               "'/ntfy_catchup.lock'" in ntfy_src)
    check_true('reconcile page uses same-critical-section reconcileAndRepair',
               'reconcileAndRepair(ctx, kind)' in reconcile_page_src)
    check_true('reconcile page no longer calls stale apply* with cached targets',
               'applyMissing(ctx, targets)' not in reconcile_page_src and 'applyExtra(ctx, targets)' not
               in reconcile_page_src and 'applyChanged(ctx, targets)' not in reconcile_page_src and
               'applyRemoved(ctx, targets)' not in reconcile_page_src)
    check_true('reconcile page honours busy from combined call',
               "outcome.error === 'busy' ? '有一轮对账或补查还在进行，先不修复'" in reconcile_page_src)
    check_true('B1 schedule returns false before any WorkScheduler call on prefs failure',
               'if (!prefs.ok) {' in sched_src and 'return false;' in sched_src and
               'const should = prefs.enabled;' in sched_src and 'prefs.ok && prefs.enabled' not in sched_src)
    check_true('B1 read prefs failure logs unchanged-existing-work',
               'reconcile work prefs read failed; keep existing work unchanged' in sched_src)
    check_true('B1 read prefs treats wrong stored types as failure',
               "typeof enabledRaw !== 'boolean'" in sched_src and "typeof intervalRaw !== 'number'" in sched_src
               and 'out.ok = false;' in sched_src)
    check_true('B1 settings failure toast no longer blames system rejection',
               '设置已保存，但定时对账的后台任务没对齐' in page_src and
               '系统拒绝了后台任务' not in page_src)
    check_true('engine read-only skips baseline import', "runReconcile background skips baseline import" in engine_src)
    check_true('engine read-only checks todo pending', 'pendingTodoOpsStatus(ctx)' in engine_src)
    check_true('engine read-only checks calendar pending', 'calendarPendingStatus(ctx)' in engine_src)
    check_true('engine busy result', "new ReconcileRunResult(false, 'busy', null)" in engine_src)
    check_true('engine background flag default false', 'background: boolean = false' in engine_src)
    check_true('module declares ReconcileWorkAbility', '"name": "ReconcileWorkAbility"' in module_src)
    check_true('module type workScheduler', module_src.count('"type": "workScheduler"') >= 2)
    check_true('module srcEntry reconcile', './ets/reconcile/ReconcileWorkAbility.ets' in module_src)
    check_true('index registers reconcile work', 'requestReconcileWorkSync(getContext(this) as ' in index_src)
    check_true('index has storage link', "@StorageLink('bellnoteOpenTarget')" in index_src)
    check_true('index routes to reconcile', 'tryOpenReconcileFromNotification' in index_src)
    check_true('entry handles cold start want', 'handleOpenWant(want)' in entry_src)
    check_true('entry handles onNewWant', 'onNewWant(want: Want' in entry_src)

    total = passed + len(failed)
    if failed:
        print('FAIL %d/%d' % (len(failed), total))
        for name, got, want in failed:
            print('  - %s: got %r want %r' % (name, got, want))
        return 1
    print('PASS %d/%d' % (passed, total))
    return 0


if __name__ == '__main__':
    sys.exit(run())
