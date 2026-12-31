/**
 * 鸿蒙纯逻辑 .ets 真实执行核对（Node 类型剥离直接跑仓库真实源码）。
 *
 * 做法（沿用 2027-01-01 回执 0218 独立审查员的手法）：
 *   1. 从仓库读真实 .ets，原样复制到 _tmp 下的临时目录并改名为 .ts；
 *   2. 只把 import 路径改成临时目录里的 .ts 文件名 / 常量桩，不改任何逻辑；
 *   3. 用 Node 24 类型剥离直接 import 并调用真实导出的函数；
 *   4. 断言写在脚本里，逐模块输出 PASS 数 / 总数；有失败或模块跑不动时退出码非 0。
 *
 * 这不是 ArkTS 单测、不编译、不上真机；只证明这些纯函数在 JS 语义下的行为。
 * 由 harmony/scripts/run_ets_checks.ps1 调用（也接受 --repo / --tmp-root / --keep-temp）。
 */
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { inspect, isDeepStrictEqual } from 'node:util';

const scriptDir = dirname(fileURLToPath(import.meta.url));

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--repo') {
      out.repo = argv[++i];
    } else if (a === '--tmp-root') {
      out.tmpRoot = argv[++i];
    } else if (a === '--keep-temp') {
      out.keepTemp = true;
    } else {
      throw new Error('未知参数：' + a);
    }
  }
  return out;
}

const args = parseArgs(process.argv.slice(2));
const repo = resolve(args.repo ?? resolve(scriptDir, '..', '..'));
const tmpRoot = resolve(args.tmpRoot ?? join(repo, '_tmp'));
const keepTemp = args.keepTemp === true;

const runDir = join(tmpRoot, 'ets_checks_' + process.pid + '_' + Date.now());
const srcDir = join(runDir, 'src');

// TodoLedger 的 @kit.ArkData 偏好读写在临时副本里换成可替换的假偏好（每个用例自己设置）。
// 没设置就抛错，避免「读取失败」被悄悄当成空账本。
globalThis.__bnPrefsImpl = () => {
  throw new Error('测试未配置假偏好');
};

const SOURCE = {
  quickParse: 'harmony/entry/src/main/ets/parser/QuickParse.ets',
  homeEvents: 'harmony/entry/src/main/ets/data/HomeEvents.ets',
  reconcileSettings: 'harmony/entry/src/main/ets/model/ReconcileSettings.ets',
  reconcileNotify: 'harmony/entry/src/main/ets/model/ReconcileNotifyModel.ets',
  todoModel: 'harmony/entry/src/main/ets/model/TodoModel.ets',
  reconcileModel: 'harmony/entry/src/main/ets/model/ReconcileModel.ets',
  todoLedger: 'harmony/entry/src/main/ets/data/TodoLedger.ets',
  syncModels: 'harmony/entry/src/main/ets/sync/SyncModels.ets',
  syncMath: 'harmony/entry/src/main/ets/sync/SyncMath.ets',
  spaceDoc: 'harmony/entry/src/main/ets/sync/SpaceDoc.ets',
  syncCodec: 'harmony/entry/src/main/ets/sync/SyncCodec.ets',
  uiState: 'harmony/entry/src/main/ets/model/UiState.ets',
  pendingReplaceModel: 'harmony/entry/src/main/ets/data/PendingReplaceModel.ets',
  ntfyMergeModel: 'harmony/entry/src/main/ets/model/NtfyMergeModel.ets',
  todoPendingModel: 'harmony/entry/src/main/ets/data/TodoPendingModel.ets',
  targetCalendarModel: 'harmony/entry/src/main/ets/data/TargetCalendarModel.ets',
  guardModel: 'harmony/entry/src/main/ets/sync/GuardModel.ets',
};

function sha256(text) {
  return createHash('sha256').update(text, 'utf8').digest('hex');
}

function errText(e) {
  if (e && typeof e.message === 'string') {
    const first = e.message.split('\n')[0];
    if (e.code === 'ERR_ASSERTION' && 'actual' in e && 'expected' in e) {
      return first + ' | actual=' + show(e.actual) + ' expected=' + show(e.expected);
    }
    return first;
  }
  return String(e);
}

function show(value) {
  if (typeof value === 'string') {
    return JSON.stringify(value);
  }
  if (typeof value === 'number' || typeof value === 'boolean' || value === null || value === undefined) {
    return String(value);
  }
  return inspect(value, { depth: 5, breakLength: 200 });
}

/** 读真实 .ets → 只改 import → 写到临时目录的 .ts；记录源文件 sha256 与行数。 */
function copyTransformed(relSource, outName, rewrites) {
  const abs = join(repo, relSource);
  if (!existsSync(abs)) {
    throw new Error('源文件不存在：' + relSource);
  }
  const original = readFileSync(abs, 'utf8');
  let text = original;
  for (const [from, to] of rewrites) {
    const count = text.split(from).length - 1;
    if (count !== 1) {
      throw new Error('import 改写失败：' + relSource + ' 里 "' + from + '" 出现 ' + count +
        ' 次（期望 1 次）；源码 import 可能变了，请更新 ets_checks.mjs');
    }
    text = text.replace(from, to);
  }
  const remaining = [...text.matchAll(/from\s+['"](\.[^'"]+)['"]/g)].map((m) => m[1]);
  const bad = remaining.filter((s) => !s.endsWith('.ts'));
  if (bad.length > 0) {
    throw new Error('仍有未改写的相对 import：' + relSource + ' -> ' + bad.join(', '));
  }
  const outPath = join(srcDir, outName);
  writeFileSync(outPath, text, 'utf8');
  return {
    source: relSource,
    sha256: sha256(original),
    lines: original.split(/\r?\n/).length,
    rewrites: rewrites.length,
  };
}

function makeChecker(display) {
  const state = { passed: 0, failed: [] };
  return {
    state,
    check(label, got, want) {
      let ok = false;
      try {
        ok = isDeepStrictEqual(got, want);
      } catch {
        ok = false;
      }
      if (ok) {
        state.passed += 1;
      } else {
        state.failed.push('FAIL [' + display + '] ' + label + ' | got=' + show(got) + ' want=' + show(want));
      }
    },
    caseCheck(label, fn) {
      try {
        fn();
        state.passed += 1;
      } catch (e) {
        state.failed.push('FAIL [' + display + '] ' + label + ' | ' + errText(e));
      }
    },
    async asyncCheck(label, fn) {
      try {
        await fn();
        state.passed += 1;
      } catch (e) {
        state.failed.push('FAIL [' + display + '] ' + label + ' | ' + errText(e));
      }
    },
  };
}

// ---------------------------------------------------------------------------
// 用例：QuickParse.ets（与镜像 quickparse_crossday_logic_check.py 同用例）
// 跨天 4 条 + 旧回归 25 条 = 29 条；每条用例算 1 个 PASS。
// 多行用例：鸿蒙无 parseFirstLine，脚本按镜像同规则拆行后逐行调用真实 quickParse。
// ---------------------------------------------------------------------------

function quickParseCases(qp, ctx) {
  // 与 Python 镜像 NOW = datetime(2026, 11, 11, 23, 0) 等价的本地时间。
  const NOW = new Date(2026, 10, 11, 23, 0, 0, 0).getTime();
  const pad = (n) => (n < 10 ? '0' + n : '' + n);
  const fmt = (ms) => {
    const d = new Date(ms);
    return d.getFullYear().toString() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()) +
      'T' + pad(d.getHours()) + ':' + pad(d.getMinutes());
  };
  const parsed = (text) => qp.quickParse(text, NOW);
  const timeOf = (text) => {
    const r = parsed(text);
    assert.ok(r !== null, '应该能解析：' + text);
    return fmt(r.startMillis);
  };
  const parseFirstLine = (text) => {
    for (const line of text.split(/\r?\n/)) {
      const trimmed = line.trim();
      if (trimmed.length < 2) {
        continue;
      }
      const r = qp.quickParse(trimmed, NOW);
      if (r !== null) {
        return r;
      }
    }
    return null;
  };

  const cases = [
    // ---- 本次新增 4 条（对应镜像 / QuickParseTest）----
    ['跨天区间 周四晚八点到周五早四点', () => {
      const text = '周四晚上八点去图书馆，待到周五早上四点';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '去图书馆');
      assert.equal(timeOf(text), '2026-11-12T20:00');
      assert.equal(result.durationMinutes, 480);
    }],
    ['跨零点区间 今晚到明天早上', () => {
      const text = '今晚十点值班到明天早上六点';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '值班');
      assert.equal(timeOf(text), '2026-11-11T22:00');
      assert.equal(result.durationMinutes, 480);
    }],
    ['跨天区间 周五下午到周六上午', () => {
      const text = '周五下午三点到周六上午十点开会';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '开会');
      assert.equal(timeOf(text), '2026-11-13T15:00');
      assert.equal(result.durationMinutes, 1140);
    }],
    ['跨天区间 冒号加短横带星期', () => {
      const text = '周四20:00-周五04:00图书馆';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '图书馆');
      assert.equal(timeOf(text), '2026-11-12T20:00');
      assert.equal(result.durationMinutes, 480);
    }],

    // ---- 原有 25 条（回归）----
    ['明天下午三点交作业', () => {
      const result = parsed('明天下午三点交作业');
      assert.ok(result !== null);
      assert.equal(result.title, '交作业');
      assert.equal(timeOf('明天下午三点交作业'), '2026-11-12T15:00');
      assert.equal(result.durationMinutes, 15);
    }],
    ['后天晚8点开会', () => {
      assert.equal(timeOf('后天晚8点开会'), '2026-11-13T20:00');
    }],
    ['明早八点半跑步', () => {
      assert.equal(timeOf('明早八点半跑步'), '2026-11-12T08:30');
    }],
    ['周五下午两点化学课', () => {
      assert.equal(timeOf('周五下午两点化学课'), '2026-11-13T14:00');
    }],
    ['带具体日期和冒号时间', () => {
      const result = parsed('11月14日 20:30 化学课');
      assert.ok(result !== null);
      assert.equal(result.title, '化学课');
      assert.equal(timeOf('11月14日 20:30 化学课'), '2026-11-14T20:30');
    }],
    ['两小时后提醒我交作业', () => {
      const result = parsed('2小时后提醒我交作业');
      assert.ok(result !== null);
      assert.equal(result.title, '交作业');
      assert.equal(result.startMillis, NOW + 2 * 3600000);
    }],
    ['带时长的课', () => {
      const result = parsed('周四 20:30 物理课 2小时');
      assert.ok(result !== null);
      assert.equal(result.title, '物理课');
      assert.equal(result.durationMinutes, 120);
      assert.equal(timeOf('周四 20:30 物理课 2小时'), '2026-11-12T20:30');
    }],
    ['只说了时间且已过 顺延到明天', () => {
      assert.equal(timeOf('晚上八点吃饭'), '2026-11-12T20:00');
    }],
    ['今天上午九点已过 照原文留在今天', () => {
      assert.equal(timeOf('今天上午九点开会'), '2026-11-11T09:00');
    }],
    ['中午十二点', () => {
      assert.equal(timeOf('明天中午12点吃饭'), '2026-11-12T12:00');
    }],
    ['没有时间就返回 null', () => {
      assert.equal(parsed('交作业'), null);
      assert.equal(parsed('把第三章习题做完'), null);
      assert.equal(parsed(''), null);
    }],
    ['多行文本取第一行能解析的', () => {
      const result = parseFirstLine('老师说：\n明天下午三点交作业\n别忘了');
      assert.ok(result !== null);
      assert.equal(result.title, '交作业');
    }],
    ['标题不会把时间词带进去', () => {
      const result = parsed('明天下午三点 开项目会');
      assert.ok(result !== null);
      assert.equal(result.title, '开项目会');
    }],
    ['中文分钟加区间', () => {
      const text = '数学物理方法24号测试，九点五十到十一点二十五';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '数学物理方法测试');
      assert.equal(timeOf(text), '2026-11-24T09:50');
      assert.equal(result.durationMinutes, 95);
    }],
    ['阿拉伯数字的点区间', () => {
      const text = '数学物理方法24号测试 9点50到11点25';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '数学物理方法测试');
      assert.equal(timeOf(text), '2026-11-24T09:50');
      assert.equal(result.durationMinutes, 95);
    }],
    ['冒号加短横的区间', () => {
      const text = '数学物理方法24号测试 9:50-11:25';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '数学物理方法测试');
      assert.equal(timeOf(text), '2026-11-24T09:50');
      assert.equal(result.durationMinutes, 95);
    }],
    ['带分字的区间', () => {
      const text = '24号 九点五十分到十一点二十五分 考试';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '考试');
      assert.equal(timeOf(text), '2026-11-24T09:50');
      assert.equal(result.durationMinutes, 95);
    }],
    ['下午两点到四点半 终点继承下午', () => {
      const text = '明天下午两点到四点半教研';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '教研');
      assert.equal(timeOf(text), '2026-11-12T14:00');
      assert.equal(result.durationMinutes, 150);
    }],
    ['跨零点的区间按次日算', () => {
      const result = parsed('明天22:00到01:00值班');
      assert.ok(result !== null);
      assert.equal(result.durationMinutes, 180);
    }],
    ['明晚十点之前交作业 之前不进标题 十点是晚上', () => {
      const result = parsed('明晚十点之前交数学物理方法作业');
      assert.ok(result !== null);
      assert.equal(result.title, '交数学物理方法作业');
      assert.equal(timeOf('明晚十点之前交数学物理方法作业'), '2026-11-12T22:00');
    }],
    ['期限词不算标题', () => {
      assert.equal(parsed('明天十点前交作业').title, '交作业');
      assert.equal(parsed('截止到明天下午三点交作业').title, '交作业');
      assert.equal(parsed('交作业 明晚十点之前').title, '交作业');
      assert.equal(parsed('十点以后去跑步').title, '去跑步');
    }],
    ['前台不是期限词', () => {
      assert.equal(parsed('明天十点去前台开会').title, '去前台开会');
    }],
    ['微信群里转出来的通知 剪掉列表符号和通知标签', () => {
      const text = '·通知：大家今天下午14：05到风雨馆集合，测试俯卧撑仰卧起坐';
      const result = parsed(text);
      assert.ok(result !== null);
      assert.equal(result.title, '大家到风雨馆集合，测试俯卧撑仰卧起坐');
      assert.equal(timeOf(text), '2026-11-11T14:05');
    }],
    ['没有列表符号的通知标签也剪掉', () => {
      assert.equal(parsed('通知：明天下午三点开会').title, '开会');
      assert.equal(parsed('群公告：明天下午三点开会').title, '开会');
    }],
    ['正文里的通知不算标签', () => {
      assert.equal(parsed('明天下午三点通知大家开会').title, '通知大家开会');
    }],
  ];

  for (const [name, fn] of cases) {
    ctx.caseCheck(name, fn);
  }
}

// ---------------------------------------------------------------------------
// 用例：HomeEvents.ets（与镜像 home_events_logic_check.py 的 HomeEvents 段同用例）
// ---------------------------------------------------------------------------

function homeEventsCase(H, ctx) {
  const todo = (id, start, title = null, minutes = 60, note = '', repeat = '不重复', allDay = false) =>
    new H.TodoItem(id, title === null ? '事件' + id : title, start, minutes, note, repeat, allDay);
  const ids = (list) => list.map((x) => x.id);
  const start = 1700000000000;
  const hour = 3600000;
  const { mergeHome, mergeManaged, fromEventInfo, timeText, durationText, allDayDays } = H.HomeEvents;

  // ---------- 首页并集 / 去重 / managed 优先 / 排序 ----------
  let visible = [fromEventInfo('501', '日历事件501', start + hour, start + 2 * hour, '', '不重复', false)];
  let home = mergeHome([], visible);
  ctx.check('普通可访问日历事件进入首页并集', ids(home), ['501']);
  ctx.check('普通事件非全天', home[0].allDay, false);
  ctx.check('普通事件时长 60 分', home[0].durationMinutes, 60);

  const old = todo('100', 1000, '很早的重复待办', 60, '', '每周');
  home = mergeHome([old], []);
  ctx.check('自家旧待办不在时间窗内也不消失', ids(home), ['100']);
  ctx.check('自家旧待办标题保留', home[0].title, '很早的重复待办');
  ctx.check('自家旧待办重复保留', home[0].repeat, '每周');

  const managed = [todo('2', 200, 'managed')];
  const vis = [todo('2', 999, 'visible'), todo('1', 100), todo('3', 50)];
  home = mergeHome(managed, vis);
  ctx.check('并集按 id 去重且 managed 优先并按开始时间升序', ids(home), ['3', '1', '2']);
  ctx.check('同 id 保留 managed 那条', home.filter((x) => x.id === '2')[0].title, 'managed');
  ctx.check('首页严格按 startMillis 升序',
    home.every((x, i) => i === 0 || home[i - 1].startMillis <= x.startMillis), true);

  // ---------- fromEventInfo ----------
  let it = fromEventInfo('7', '日历事件7', start, start + 2 * 86400000, '', '每周', true);
  ctx.check('fromEventInfo id/标题/开始', [it.id, it.title, it.startMillis], ['7', '日历事件7', start]);
  ctx.check('fromEventInfo 两天 = 2880 分', it.durationMinutes, 2880);
  ctx.check('fromEventInfo 带 allDay', it.allDay, true);
  ctx.check('fromEventInfo 带 repeat', it.repeat, '每周');
  it = fromEventInfo('8', '日历事件8', start, start + 90000, '', '不重复', false);
  ctx.check('fromEventInfo 非全天默认 allDay false', it.allDay, false);
  ctx.check('fromEventInfo 非全天默认 repeat 不重复', it.repeat, '不重复');
  ctx.check('fromEventInfo 90 秒算 1 分钟', it.durationMinutes, 1);
  it = fromEventInfo('9', '日历事件9', start, start, '', '不重复', false);
  ctx.check('fromEventInfo 零时长也至少 1 分钟', it.durationMinutes, 1);
  it = fromEventInfo('10', '日历事件10', start, start - 60000, '', '不重复', false);
  ctx.check('fromEventInfo 负时长也至少 1 分钟', it.durationMinutes, 1);

  // ---------- 全天文案 ----------
  const oneDay = todo('1', start, null, 1440, '', '不重复', true);
  const threeDays = todo('2', start, null, 3 * 1440, '', '不重复', true);
  ctx.check('全天时间列显示 全天', timeText(oneDay), '全天');
  ctx.check('全天一天时长显示 1 天', durationText(oneDay), '1 天');
  ctx.check('全天三天时长显示 3 天', durationText(threeDays), '3 天');
  ctx.check('全天时间列不出现点钟', timeText(oneDay).includes(':'), false);
  ctx.check('全天天数文案不出现 分', durationText(oneDay).includes('分'), false);
  ctx.check('allDayDays 0→1', allDayDays(0), 1);
  ctx.check('allDayDays 5→1', allDayDays(5), 1);
  ctx.check('allDayDays 1440→1', allDayDays(1440), 1);
  ctx.check('allDayDays 1441→2', allDayDays(1441), 2);
  ctx.check('allDayDays 2880→2', allDayDays(2880), 2);
  ctx.check('allDayDays 负值→1', allDayDays(-5), 1);
  const dailyAllDay = todo('3', start, null, 2 * 1440, '', '每天', true);
  ctx.check('全天重复事件保留重复后缀', durationText(dailyAllDay), '2 天 · 每天');
  const plain = todo('4', start);
  const weekly = todo('5', start, null, 60, '', '每周');
  ctx.check('定时时间列保持 HH:mm', /^\d\d:\d\d$/.test(timeText(plain)), true);
  ctx.check('定时时长保持 60 分', durationText(plain), '60 分');
  ctx.check('定时重复后缀保留', durationText(weekly), '60 分 · 每周');

  // ---------- mergeManaged ----------
  const own = [todo('100', 1000, 'own')];
  let merged = mergeManaged(own, new Set(['100']), new Map([['100', todo('100', 1000, 'ledger')]]));
  ctx.check('own 与账本项同 id 不重复', merged.length, 1);
  ctx.check('同 id 保留 own 那条', merged[0].title, 'own');

  merged = mergeManaged(own, new Set(['100', '200']), new Map([['200', todo('200', 2000, '日历里那条')]]));
  ctx.check('账本项在 own 之外要出现', ids(merged), ['100', '200']);
  ctx.check('账本项内容来自日历回读', merged[1].title, '日历里那条');

  merged = mergeManaged(
    [todo('100', 3000), todo('101', 1000)],
    new Set(['200', '201']),
    new Map([['200', todo('200', 2000)], ['201', todo('201', 500)]]));
  ctx.check('mergeManaged 按开始时间升序', ids(merged), ['201', '101', '200', '100']);
  ctx.check('mergeManaged 升序断言',
    merged.every((x, i) => i === 0 || merged[i - 1].startMillis <= x.startMillis), true);

  merged = mergeManaged(own, new Set(['100', '200', '300']), new Map([['200', todo('200', 2000)]]));
  ctx.check('取不到的账本 id 不进列表', ids(merged), ['100', '200']);

  merged = mergeManaged(own, new Set(['200', '201']), new Map([['201', todo('201', 2000)]]));
  ctx.check('mergeManaged 传入的 loaded 缺某 id 时只跳过那一条（纯合并层）', ids(merged), ['100', '201']);

  merged = mergeManaged(
    [],
    new Set(['-1', '0', '300']),
    new Map([['-1', todo('-1', 1)], ['0', todo('0', 1)], ['300', todo('300', 1)]]));
  ctx.check('非正数 eventId 不当作账本项去读', ids(merged), ['300']);

  merged = mergeManaged(
    [],
    new Set(['abc', '', '300']),
    new Map([['abc', todo('abc', 1)], ['300', todo('300', 1)]]));
  ctx.check('非数字 eventId 不当作账本项去读', ids(merged), ['300']);

  merged = mergeManaged([], new Set(), new Map());
  ctx.check('账本没有 eventId 时 managed 只剩 own/空', merged, []);

  // ---------- 纳入后：首页认它 ----------
  const adoptedCal = todo('100', start, '别人的会议', 1440, '', '每周', true);
  const managedHome = mergeManaged([], new Set(['100']), new Map([['100', adoptedCal]]));
  const visibleHome = [fromEventInfo('100', '别人的会议', start, start + 1440 * 60000, '', '每周', true)];
  home = mergeHome(managedHome, visibleHome);
  ctx.check('纳入后首页出现且只出现一次', ids(home), ['100']);
  ctx.check('纳入后首页 managed 优先（保留日历回读的 repeat/allDay）',
    [home[0].repeat, home[0].allDay], ['每周', true]);
  ctx.check('纳入后首页全天文案', [timeText(home[0]), durationText(home[0])], ['全天', '1 天 · 每周']);
}

// ---------------------------------------------------------------------------
// 用例：ReconcileSettings.ets（与镜像 reconcile_schedule_logic_check.py 的
// interval 解析 / 选项 / 标签 / 后台周期段同用例，另加导出常量默认值）
// ---------------------------------------------------------------------------

function reconcileSettingsCase(S, ctx) {
  const PRESETS = [15, 30, 45, 60, 90, 120, 180, 1440];
  const { normalizeReconcileInterval, reconcileIntervalOptions, reconcileIntervalLabel, reconcileWorkMinutes,
    reconcileWorkCycleMs } = S;

  // ---------- 导出常量 / 默认值 ----------
  ctx.check('默认值 DEFAULT_RECONCILE_INTERVAL', S.DEFAULT_RECONCILE_INTERVAL, 30);
  ctx.check('默认值 MIN_RECONCILE_INTERVAL', S.MIN_RECONCILE_INTERVAL, 15);
  ctx.check('默认值 RECONCILE_WORK_MIN_MINUTES', S.RECONCILE_WORK_MIN_MINUTES, 20);
  ctx.check('预设列表 RECONCILE_INTERVAL_PRESETS', S.RECONCILE_INTERVAL_PRESETS, PRESETS);
  ctx.check('偏好键 reconcile_enabled', S.RECONCILE_ENABLED_KEY, 'reconcile_enabled');
  ctx.check('偏好键 reconcile_interval', S.RECONCILE_INTERVAL_KEY, 'reconcile_interval');
  ctx.check('偏好键 reconcile_notify', S.RECONCILE_NOTIFY_KEY, 'reconcile_notify');

  // ---------- interval 解析 ----------
  ctx.check('normalize default 30', normalizeReconcileInterval(30), 30);
  ctx.check('normalize preset 15 stays 15', normalizeReconcileInterval(15), 15);
  ctx.check('normalize 14 -> 15 (min 15)', normalizeReconcileInterval(14), 15);
  ctx.check('normalize 0 -> 15', normalizeReconcileInterval(0), 15);
  ctx.check('normalize -5 -> 15', normalizeReconcileInterval(-5), 15);
  ctx.check('normalize 1440 stays 1440', normalizeReconcileInterval(1440), 1440);
  ctx.check('normalize 30.9 -> floor 30', normalizeReconcileInterval(30.9), 30);
  ctx.check('normalize 20 (non-preset) stays 20', normalizeReconcileInterval(20), 20);
  ctx.check('normalize NaN -> 30', normalizeReconcileInterval(Number.NaN), 30);
  ctx.check('normalize inf -> 30', normalizeReconcileInterval(Number.POSITIVE_INFINITY), 30);
  ctx.check('normalize non-number -> 30', normalizeReconcileInterval('abc'), 30);
  ctx.check('normalize bool -> 30', normalizeReconcileInterval(true), 30);

  // ---------- interval 选项（当前值不在列表补进去） ----------
  ctx.check('options current 30 = presets', reconcileIntervalOptions(30), PRESETS);
  ctx.check('options current 20 inserts 20 sorted', reconcileIntervalOptions(20),
    [15, 20, 30, 45, 60, 90, 120, 180, 1440]);
  ctx.check('options current 1440 = presets (no dup)', reconcileIntervalOptions(1440), PRESETS);
  ctx.check('options current 17 inserts 17', reconcileIntervalOptions(17),
    [15, 17, 30, 45, 60, 90, 120, 180, 1440]);
  ctx.check('options current 15 = presets (no dup)', reconcileIntervalOptions(15), PRESETS);
  ctx.check('options current 2880 appends largest', reconcileIntervalOptions(2880),
    [15, 30, 45, 60, 90, 120, 180, 1440, 2880]);
  ctx.check('options length 8 for preset', reconcileIntervalOptions(30).length, 8);

  // ---------- interval 标签（照安卓） ----------
  ctx.check('label 15', reconcileIntervalLabel(15), '15 分钟');
  ctx.check('label 30', reconcileIntervalLabel(30), '30 分钟');
  ctx.check('label 45', reconcileIntervalLabel(45), '45 分钟');
  ctx.check('label 60', reconcileIntervalLabel(60), '1 小时');
  ctx.check('label 90', reconcileIntervalLabel(90), '90 分钟');
  ctx.check('label 120', reconcileIntervalLabel(120), '2 小时');
  ctx.check('label 180', reconcileIntervalLabel(180), '3 小时');
  ctx.check('label 1440', reconcileIntervalLabel(1440), '每天一次（1 天）');
  ctx.check('label 2880', reconcileIntervalLabel(2880), '每天一次（2 天）');
  ctx.check('label 100', reconcileIntervalLabel(100), '100 分钟');
  ctx.check('label 1500 = 25 小时', reconcileIntervalLabel(1500), '25 小时');
  ctx.check('label 2160 = 36 小时（不是整天）', reconcileIntervalLabel(2160), '36 小时');

  // ---------- 后台实际周期：不得短于 20 分钟 ----------
  for (const m of PRESETS) {
    const expected = Math.max(m, 20);
    ctx.check('work minutes preset ' + m + ' -> ' + expected, reconcileWorkMinutes(m), expected);
  }
  ctx.check('work minutes 15 -> 20 (platform lower bound)', reconcileWorkMinutes(15), 20);
  ctx.check('work minutes 14 -> 20 (normalize 15 then bound)', reconcileWorkMinutes(14), 20);
  ctx.check('work minutes 20 -> 20', reconcileWorkMinutes(20), 20);
  ctx.check('work cycle 15 -> 1200000 ms', reconcileWorkCycleMs(15), 20 * 60 * 1000);
  ctx.check('work cycle 30 -> 1800000 ms', reconcileWorkCycleMs(30), 30 * 60 * 1000);
  ctx.check('work cycle 1440 -> 86400000 ms', reconcileWorkCycleMs(1440), 1440 * 60 * 1000);
  ctx.check('every preset actual cycle >= 20 minutes',
    PRESETS.every((m) => reconcileWorkCycleMs(m) >= 20 * 60 * 1000), true);
  ctx.check('option label for 15 stays 15 分钟 (not rewritten)', reconcileIntervalLabel(15), '15 分钟');
}

// ---------------------------------------------------------------------------
// 用例：ReconcileNotifyModel.ets（与镜像 reconcile_schedule_logic_check.py 的
// 通知标题 / 正文拼装 / 开关判定段同用例）
// ---------------------------------------------------------------------------

function reconcileNotifyCase(N, M, ctx) {
  const diff = (kind, title = '标题', detail = '说明') => new M.DiffItem(kind, title, 0, null, null, detail);
  const notifyBody = N.reconcileNotifyBody;

  ctx.check('RECONCILE_NOTIFY_ID = 1002', N.RECONCILE_NOTIFY_ID, 1002);
  ctx.check('notify title', N.reconcileNotifyTitle('缺 1 · 多 2'), '日历和待办清单对不上：缺 1 · 多 2');

  // ---------- 通知正文拼装 ----------
  const one = [diff(0, '交作业', '日历里没有这条')];
  ctx.check('body 1 diff', notifyBody(3, 2, one),
    '清单 3 条 · 日历 2 条\n〔缺〕交作业　日历里没有这条\n点这里去补齐或清理');
  const five = Array.from({ length: 5 }, (_, k) => diff(k % 4, '标题' + k, '说明' + k));
  const body5 = notifyBody(10, 11, five);
  ctx.check('body 5 diffs has no rest line', body5.includes('…还有'), false);
  ctx.check('body 5 diffs has 7 lines', body5.split('\n').length, 7);
  ctx.check('body 5 diffs line1', body5.split('\n')[1], '〔缺〕标题0　说明0');
  ctx.check('body 5 diffs last line', body5.split('\n')[body5.split('\n').length - 1], '点这里去补齐或清理');
  const six = Array.from({ length: 6 }, (_, k) => diff(k % 4, '标题' + k, '说明' + k));
  const body6 = notifyBody(10, 11, six);
  ctx.check('body 6 diffs rest = 1', body6.split('\n')[body6.split('\n').length - 2], '…还有 1 条，点开看全部');
  ctx.check('body 6 diffs only first 5 listed', body6.includes('标题5'), false);
  ctx.check('body 6 diffs 8 lines', body6.split('\n').length, 8);
  const ten = Array.from({ length: 10 }, (_, k) => diff(k % 4, '标题' + k, '说明' + k));
  const body10 = notifyBody(10, 11, ten);
  ctx.check('body 10 diffs rest = 5', body10.split('\n')[body10.split('\n').length - 2], '…还有 5 条，点开看全部');
  const badges = notifyBody(1, 1, [diff(0), diff(1), diff(2), diff(3)]);
  ctx.check('body badge 缺', badges.includes('〔缺〕标题　说明'), true);
  ctx.check('body badge 改', badges.includes('〔改〕标题　说明'), true);
  ctx.check('body badge 多', badges.includes('〔多〕标题　说明'), true);
  ctx.check('body badge 删', badges.includes('〔删〕标题　说明'), true);
  ctx.check('body header', notifyBody(12, 34, one).split('\n')[0], '清单 12 条 · 日历 34 条');
  ctx.check('body full-width space between title and detail', notifyBody(1, 1, one).includes('　'), true);
  ctx.check('body full-width brackets',
    notifyBody(1, 1, one).includes('〔') && notifyBody(1, 1, one).includes('〕'), true);

  // ---------- 开关判定 ----------
  ctx.check('run true+true', N.shouldRunScheduledReconcile(true, true), true);
  ctx.check('run true+privacy false', N.shouldRunScheduledReconcile(true, false), false);
  ctx.check('run enabled false', N.shouldRunScheduledReconcile(false, true), false);
  ctx.check('run both false', N.shouldRunScheduledReconcile(false, false), false);
  ctx.check('notify all ok', N.shouldNotifyReconcile(true, true, true, 1), true);
  ctx.check('notify switch off', N.shouldNotifyReconcile(false, true, true, 1), false);
  ctx.check('notify permission off', N.shouldNotifyReconcile(true, false, true, 1), false);
  ctx.check('notify run failed', N.shouldNotifyReconcile(true, true, false, 1), false);
  ctx.check('notify no diffs', N.shouldNotifyReconcile(true, true, true, 0), false);
  ctx.check('notify negative diffs', N.shouldNotifyReconcile(true, true, true, -1), false);
}

// ---------------------------------------------------------------------------
// 主流程：复制 → 导入 → 逐模块跑 → 汇总 → 清理
// ---------------------------------------------------------------------------

// 用例：同步全天属性（SyncModels 校验 / SpaceDoc 能力位与旧版降级 / SyncCodec v1-v2 编解码 / TodoModel 全天日期口径）
function syncAllDayCases(load, ctx) {
  const SM = load('SyncModels');
  const SD = load('SpaceDoc');
  const SC = load('SyncCodec');
  const TM = load('TodoModel');
  const devA = 'a'.repeat(32);
  const devB = 'b'.repeat(32);
  const todo1 = '1'.repeat(32);
  const todo2 = '2'.repeat(32);
  const start = 1800000000000;
  const content = (allDay) => {
    const c = new SM.TodoContent();
    c.title = '全天待办';
    c.startMillis = start;
    c.durationMinutes = allDay ? 1440 : 30;
    c.note = null;
    c.repeat = 'NONE';
    c.present = true;
    c.allDay = allDay;
    return c.normalized();
  };
  const version = (todo, dev, seq, c) => {
    const v = new SM.SyncVersion();
    v.todoId = todo;
    v.deviceId = dev;
    v.seq = seq;
    v.vector = new Map([[dev, seq]]);
    v.content = c;
    return v;
  };
  const device = (id, role, allDaySync) => {
    const d = new SD.SpaceDevice();
    d.deviceId = id;
    d.name = id.charAt(0).toUpperCase();
    d.role = role;
    d.allDaySync = allDaySync;
    return d;
  };
  const doc = (a, b) => {
    const d = new SD.SpaceDoc();
    d.name = '空间';
    d.ownerDevice = devA;
    d.devices = [device(devA, 'owner', a), device(devB, 'member', b)];
    return d;
  };
  const oldDocText = () => SD.SpaceDocCodec.encode(doc(true, true)).split('\n').map((line) =>
    line.startsWith('dev=') ? line.split('\t').slice(0, 6).join('\t') : line).join('\n');
  const allDay = content(true);

  ctx.caseCheck('bellnote+allDay 校验通过（不再 bad-kind）', () => {
    assert.equal(SM.validateContent(allDay), '');
  });
  ctx.caseCheck('bellnote+allDay 仍禁止日历专属字段', () => {
    const bad = content(true);
    bad.location = 'x';
    assert.equal(SM.validateContent(bad), 'bad-kind');
  });
  ctx.caseCheck('bellnote+allDay 墓碑保留 allDay 并通过校验', () => {
    const tomb = SM.TodoContent.tombstoneOf(allDay);
    assert.equal(tomb.allDay, true);
    assert.equal(SM.validateContent(tomb), '');
  });
  ctx.caseCheck('快照编解码往返保留 bellnote allDay 且 bellnote+allDay 走 v2', () => {
    const bytes = SC.encodeSnapshot([version(todo1, devA, 1, allDay)]);
    assert.equal(bytes[8], 2);
    const back = SC.decodeSnapshot(bytes);
    assert.equal(back.length, 1);
    assert.equal(back[0].content.allDay, true);
    assert.equal(back[0].content.durationMinutes, 1440);
  });
  ctx.caseCheck('定点 bellnote 仍编 v1（旧版可读）', () => {
    const bytes = SC.encodeSnapshot([version(todo1, devA, 1, content(false))]);
    assert.equal(bytes[8], 1);
    const back = SC.decodeSnapshot(bytes);
    assert.equal(back[0].content.allDay, false);
  });
  ctx.caseCheck('空间文档能力位编码解码往返', () => {
    const back = SD.SpaceDocCodec.decode(SD.SpaceDocCodec.encode(doc(true, false)));
    assert.notEqual(back, null);
    assert.equal(back.device(devA).allDaySync, true);
    assert.equal(back.device(devB).allDaySync, false);
  });
  ctx.caseCheck('旧文档缺第 7 列按旧版 false', () => {
    const old = SD.SpaceDocCodec.decode(oldDocText());
    assert.equal(old.device(devA).allDaySync, false);
    assert.equal(old.allDevicesSupportBellnoteAllDay(), false);
  });
  ctx.caseCheck('全部新版才发 bellnote 全天，旧版在场暂缓并保留定时版本', () => {
    const versions = [version(todo1, devA, 1, allDay), version(todo2, devA, 1, content(false))];
    const blocked = SD.SyncVisibility.filterBellnoteAllDayOutgoing(doc(true, false), versions, devA);
    assert.equal(blocked.length, 1);
    assert.equal(blocked[0].content.allDay, false);
    const open = SD.SyncVisibility.filterBellnoteAllDayOutgoing(doc(true, true), versions, devA);
    assert.equal(open.length, 2);
  });
  ctx.caseCheck('过滤后旧版解码规则不会遇到 bad-kind', () => {
    const oldAccepts = (c) => !(c.kind === 'bellnote' && c.allDay);
    const versions = [version(todo1, devA, 1, allDay), version(todo2, devA, 1, content(false))];
    const filtered = SD.SyncVisibility.filterBellnoteAllDayOutgoing(doc(true, false), versions, devA);
    assert.equal(filtered.every((v) => oldAccepts(v.content)), true);
    assert.equal(oldAccepts(allDay), false);
    const bytes = SC.encodeSnapshot(filtered, doc(false, false));
    assert.equal(SC.decodeSnapshot(bytes).length, 1);
  });
  ctx.caseCheck('旧版发布者自报缺列让本机把它降回不支持，本机仍自报支持', () => {
    const local = doc(true, true);
    const incoming = SD.SpaceDocCodec.decode(oldDocText());
    incoming.publisher = devB;
    const merged = SD.SpaceDocMerge.merge(local, incoming, devB, devA, 'A', 100);
    assert.equal(merged.device(devB).allDaySync, false);
    assert.equal(merged.device(devA).allDaySync, true);
    assert.equal(merged.allDevicesSupportBellnoteAllDay(), false);
  });
  ctx.caseCheck('touchLocal 自报全天能力', () => {
    const d = new SD.SpaceDoc();
    d.ownerDevice = devA;
    d.devices = [device(devA, 'owner', false)];
    const touched = d.touchLocal(devA, 'A', 1);
    assert.equal(touched.device(devA).allDaySync, true);
  });
  ctx.caseCheck('全天日期统一为逻辑日期 UTC 零点并归整整天', () => {
    const utc = Date.UTC(2027, 0, 1);
    const localMidnight = new Date(2027, 0, 1, 0, 0, 0, 0).getTime();
    assert.equal(TM.allDayUtcStart(localMidnight), utc);
    assert.equal(TM.allDayUtcStart(utc), utc);
    assert.equal(TM.allDayWholeDays(2881), 3);
    assert.equal(TM.allDayWholeDayMinutes(1), 1440);
  });
  ctx.caseCheck('TodoContent.forLedger 带 allDay，TodoItem 构造带 allDay', () => {
    const c = SM.TodoContent.forLedger('全天', start, 1440, null, 'NONE', true, true);
    assert.equal(c.allDay, true);
    const item = new TM.TodoItem('', '全天', start, 1440, '', '不重复', true);
    assert.equal(item.allDay, true);
  });
  ctx.caseCheck('鸿蒙主链路接线包含 allDay（源码核对，不是运行日历）', () => {
    const engine = readFileSync(join(repo, 'harmony/entry/src/main/ets/sync/SyncEngine.ets'), 'utf8');
    assert.ok(engine.includes('e.allDay);'));
    assert.ok(engine.includes('repeatFromWire(c.repeat), c.allDay);'));
    assert.ok(engine.includes('filterBellnoteAllDayOutgoing'));
    const store = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/CalendarStore.ets'), 'utf8');
    assert.ok(store.includes('ev.isAllDay = allDayOverride === undefined ? item.allDay : allDayOverride;'));
    assert.ok(store.includes('allDayUtcStart(item.startMillis)'));
    const ledger = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/TodoLedger.ets'), 'utf8');
    assert.ok(ledger.includes('e.allDay = s.allDay === true;'));
  });
}

// ---------------------------------------------------------------------------
// 用例：界面状态 UiState.ets（真实 .ets 实例执行） + Index.ets 的 stashUi/restoreUi 接线
// 旋转/重建时 aboutToAppear → restoreUi()：编辑已有全天事件，editExistingId 恢复了但
// editAllDay 被漏掉就会回默认 false，保存后账本 allDay 写成 false。这里既跑真实
// UiState.ets，也从 Index.ets 真实源码里抽出 stashUi/restoreUi 的赋值对来驱动它。
// 注意：Index.ets 是 ArkUI 页面，不能 import 执行；接线部分是对真实源文件的静态抽取。
// ---------------------------------------------------------------------------

/** 从源码里按方法签名取出花括号内的完整方法体（花括号配对计数；仅用于本页无花括号字面量的方法）。 */
function sourceMethodBody(source, marker) {
  const at = source.indexOf(marker);
  if (at < 0) {
    throw new Error('源码里找不到方法：' + marker);
  }
  const open = source.indexOf('{', at);
  if (open < 0) {
    throw new Error('方法没有花括号：' + marker);
  }
  let depth = 0;
  for (let i = open; i < source.length; i++) {
    const ch = source[i];
    if (ch === '{') {
      depth += 1;
    } else if (ch === '}') {
      depth -= 1;
      if (depth === 0) {
        return source.slice(open + 1, i);
      }
    }
  }
  throw new Error('方法花括号不配对：' + marker);
}

function uiStateCases(load, ctx) {
  const US = load('UiState');
  const indexSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/pages/Index.ets'), 'utf8');
  const stashBody = sourceMethodBody(indexSource, 'private stashUi(): void {');
  const restoreBody = sourceMethodBody(indexSource, 'private restoreUi(): void {');
  const stashPairs = [...stashBody.matchAll(/uiState\.(\w+)\s*=\s*this\.(\w+);/g)].map((m) => [m[1], m[2]]);
  const restorePairs = [...restoreBody.matchAll(/this\.(\w+)\s*=\s*uiState\.(\w+);/g)].map((m) => [m[1], m[2]]);

  ctx.caseCheck('真实 UiState：editAllDay 是布尔字段且默认 false', () => {
    const s = new US.UiState();
    assert.equal(typeof s.editAllDay, 'boolean');
    assert.equal(s.editAllDay, false);
  });

  ctx.caseCheck('真实 UiState：既有默认界面状态不回归', () => {
    const s = new US.UiState();
    assert.equal(s.screen, 'home');
    assert.equal(s.drawerOpen, false);
    assert.equal(s.editTitle, '');
    assert.equal(s.editExistingId, '');
    assert.equal(s.editDurationText, '60');
    assert.equal(s.editOriginalDurationText, '');
    assert.equal(s.configCodeMode, 'generate');
  });

  ctx.caseCheck('真实 UiState：editAllDay=true 写入后复制到新实例仍为 true', () => {
    const stored = new US.UiState();
    assert.ok(Object.prototype.hasOwnProperty.call(stored, 'editAllDay'), 'UiState 实例上没有 editAllDay 字段');
    stored.editAllDay = true;
    stored.editExistingId = 'ev-1';
    stored.screen = 'edit';
    const rebuilt = new US.UiState();
    for (const k of Object.keys(stored)) {
      rebuilt[k] = stored[k];
    }
    assert.equal(rebuilt.editAllDay, true);
    assert.equal(rebuilt.editExistingId, 'ev-1');
    assert.equal(rebuilt.screen, 'edit');
  });

  ctx.caseCheck('Index.ets stashUi 源码把 editAllDay 存进 UiState', () => {
    assert.ok(stashBody.includes('uiState.editAllDay = this.editAllDay;'), 'stashUi 缺少 uiState.editAllDay 赋值');
  });

  ctx.caseCheck('Index.ets restoreUi 源码从 UiState 恢复 editAllDay', () => {
    assert.ok(restoreBody.includes('this.editAllDay = uiState.editAllDay;'), 'restoreUi 缺少 editAllDay 恢复');
  });

  ctx.caseCheck('真源码驱动往返：编辑已有全天→旋转重建（stash→restore）后 editAllDay 仍为 true', () => {
    assert.ok(stashPairs.some((p) => p[0] === 'editAllDay' && p[1] === 'editAllDay'),
      'stashUi 提取到的赋值对里没有 editAllDay：' + JSON.stringify(stashPairs));
    assert.ok(restorePairs.some((p) => p[0] === 'editAllDay' && p[1] === 'editAllDay'),
      'restoreUi 提取到的赋值对里没有 editAllDay：' + JSON.stringify(restorePairs));
    // 重建前页面字段（打开已有全天事件后）：editAllDay=true，editExistingId 有值
    const page = {
      screen: 'edit', drawerOpen: false, quickText: 'x', editTitle: '全天事件', editNote: '',
      editDurationText: '1440', editRepeatIndex: 0, editStartMillis: 1800000000000,
      editExistingId: 'ev-1', editAllDay: true, editOriginalDurationText: '2880', healthFromSettings: false,
      reconcileFromSettings: false, configCodeMode: 'generate',
    };
    const stored = new US.UiState();
    for (const [uiField, pageField] of stashPairs) {
      stored[uiField] = page[pageField];
    }
    assert.equal(stored.editAllDay, true);
    // 组件重建：新页面字段回到默认值，再执行 restoreUi 的赋值对
    const rebuilt = {
      screen: 'home', drawerOpen: false, quickText: '', editTitle: '', editNote: '',
      editDurationText: '60', editRepeatIndex: 0, editStartMillis: 0,
      editExistingId: '', editAllDay: false, editOriginalDurationText: '', healthFromSettings: false,
      reconcileFromSettings: false, configCodeMode: 'generate',
    };
    for (const [pageField, uiField] of restorePairs) {
      rebuilt[pageField] = stored[uiField];
    }
    assert.equal(rebuilt.editAllDay, true);
    assert.equal(rebuilt.editExistingId, 'ev-1');
    assert.equal(rebuilt.screen, 'edit');
    assert.equal(rebuilt.editTitle, '全天事件');
    assert.equal(rebuilt.editOriginalDurationText, '2880');
    // 新建事件（editAllDay=false）重建后仍 false，新建默认不回归
    const fresh = new US.UiState();
    assert.equal(fresh.editAllDay, false);
  });

  ctx.caseCheck('真实 UiState：editOriginalDurationText 默认空、写入后可随重建保留（改过时长仍可判断）', () => {
    const stored = new US.UiState();
    assert.equal(typeof stored.editOriginalDurationText, 'string');
    assert.equal(stored.editOriginalDurationText, '');
    stored.editExistingId = 'ev-2';
    stored.editOriginalDurationText = '2880';
    stored.editDurationText = '60';
    const rebuilt = new US.UiState();
    for (const k of Object.keys(stored)) {
      rebuilt[k] = stored[k];
    }
    assert.equal(rebuilt.editOriginalDurationText, '2880');
    assert.equal(rebuilt.editDurationText, '60');
  });

  ctx.caseCheck('打开已有事件时 editAllDay 取自 item.allDay', () => {
    const b = sourceMethodBody(indexSource, 'private openEditExisting(item: TodoItem): void {');
    assert.ok(b.includes('this.editAllDay = item.allDay;'), 'openEditExisting 没有把 item.allDay 赋给 editAllDay');
  });

  ctx.caseCheck('打开新建事件时 editAllDay 复位为 false', () => {
    const b = sourceMethodBody(indexSource, 'private openEditNew(');
    assert.ok(b.includes('this.editAllDay = false;'), 'openEditNew 没有把 editAllDay 复位为 false');
  });

  ctx.caseCheck('保存路径：编辑已有与新建都传 this.editAllDay 给 TodoItem', () => {
    const b = sourceMethodBody(indexSource, 'private async saveEditInner(): Promise<void> {');
    const uses = [...b.matchAll(/new TodoItem\([^)]*this\.editAllDay\)/g)];
    assert.equal(uses.length, 2, 'saveEditInner 里带 editAllDay 的 TodoItem 构造应为 2 处，实际 ' + uses.length);
  });

  ctx.caseCheck('返回/保存后/删除后都把 editAllDay 清回 false', () => {
    for (const marker of [
      'private backHome(): void {',
      'private async saveEditInner(): Promise<void> {',
      'private async deleteTodoInner(id: string): Promise<void> {',
    ]) {
      const b = sourceMethodBody(indexSource, marker);
      assert.ok(b.includes('this.editAllDay = false;'), marker + ' 里没有把 editAllDay 清回 false');
    }
  });
}

// ---------------------------------------------------------------------------
// 用例：编辑已有日程未改时长时保留原时长（多日全天 >1440 不再被缩成 1 天）。
// 规则纯函数在真实 TodoModel.ets 里由 Node 实跑；Index.ets 页面接线是源码静态断言
// （ArkUI 页面不执行，不等于真机验证）。
// ---------------------------------------------------------------------------
function editDurationCases(load, ctx) {
  const TM = load('TodoModel');
  const indexSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/pages/Index.ets'), 'utf8');

  ctx.caseCheck('编辑已有两天/三天全天未改时长保留 2880/4320', () => {
    assert.equal(TM.resolveEditDuration('2880', '2880'), 2880);
    assert.equal(TM.resolveEditDuration('4320', '4320'), 4320);
  });

  ctx.caseCheck('全天口径仍按整天：2 天=2880、3 天=4320，不被上限截断', () => {
    assert.equal(TM.allDayWholeDays(2880), 2);
    assert.equal(TM.allDayWholeDayMinutes(2880), 2880);
    assert.equal(TM.allDayWholeDays(4320), 3);
    assert.equal(TM.allDayWholeDayMinutes(4320), 4320);
    assert.equal(TM.allDayWholeDayMinutes(1440), 1440);
  });

  ctx.caseCheck('编辑已有普通定时事件未改时长保持不变', () => {
    assert.equal(TM.resolveEditDuration('30', '30'), 30);
    assert.equal(TM.resolveEditDuration('1440', '1440'), 1440);
    assert.equal(TM.resolveEditDuration(' 30 ', '30'), 30);
  });

  ctx.caseCheck('编辑已有原始时长低于 5 但未改时保留原值', () => {
    assert.equal(TM.resolveEditDuration('3', '3'), 3);
  });

  ctx.caseCheck('编辑已有明确改时长超上限仍截到 1440', () => {
    assert.equal(TM.resolveEditDuration('2000', '2880'), 1440);
    assert.equal(TM.resolveEditDuration('3000', '60'), 1440);
  });

  ctx.caseCheck('编辑已有明确改时长低于下限仍夹到 5', () => {
    assert.equal(TM.resolveEditDuration('3', '2880'), 5);
    assert.equal(TM.resolveEditDuration('0', '60'), 5);
    assert.equal(TM.resolveEditDuration('-5', '60'), 5);
  });

  ctx.caseCheck('编辑已有改时长输入无效仍回落 60', () => {
    assert.equal(TM.resolveEditDuration('abc', '2880'), 60);
    assert.equal(TM.resolveEditDuration('', '2880'), 60);
    assert.equal(TM.resolveEditDuration('   ', '2880'), 60);
  });

  ctx.caseCheck('编辑已有把时长改回原始文本时按未改处理保留原值', () => {
    assert.equal(TM.resolveEditDuration('60', '2880'), 60);
    assert.equal(TM.resolveEditDuration('2880', '2880'), 2880);
  });

  ctx.caseCheck('新建日程 2880 仍按上限截到 1440', () => {
    assert.equal(TM.resolveEditDuration('2880', ''), 1440);
  });

  ctx.caseCheck('新建日程低于下限仍夹到 5', () => {
    assert.equal(TM.resolveEditDuration('3', ''), 5);
  });

  ctx.caseCheck('新建日程输入无效仍回落 60', () => {
    assert.equal(TM.resolveEditDuration('abc', ''), 60);
    assert.equal(TM.resolveEditDuration('', ''), 60);
    assert.equal(TM.resolveEditDuration('60', ''), 60);
  });

  ctx.caseCheck('Index.ets openEditExisting 记录预填的原始时长文本', () => {
    const b = sourceMethodBody(indexSource, 'private openEditExisting(item: TodoItem): void {');
    assert.ok(b.includes('this.editOriginalDurationText = item.durationMinutes.toString();'),
      'openEditExisting 没有记录原始时长文本');
  });

  ctx.caseCheck('Index.ets openEditNew 清空原始时长文本（新建不保留旧值）', () => {
    const b = sourceMethodBody(indexSource, 'private openEditNew(');
    assert.ok(b.includes("this.editOriginalDurationText = '';"), 'openEditNew 没有清空原始时长文本');
  });

  ctx.caseCheck('Index.ets saveEditInner 用纯函数决定时长且不再硬夹 5..1440', () => {
    const b = sourceMethodBody(indexSource, 'private async saveEditInner(): Promise<void> {');
    assert.ok(b.includes('resolveEditDuration(this.editDurationText, this.editOriginalDurationText)'),
      'saveEditInner 没有调用 resolveEditDuration');
    assert.ok(!b.includes('Math.max(5, Math.min(24 * 60, duration))'), 'saveEditInner 仍保留旧的硬夹上限');
  });

  ctx.caseCheck('Index.ets 返回/保存后/删除后清空原始时长文本', () => {
    for (const marker of [
      'private backHome(): void {',
      'private async saveEditInner(): Promise<void> {',
      'private async deleteTodoInner(id: string): Promise<void> {',
    ]) {
      const b = sourceMethodBody(indexSource, marker);
      assert.ok(b.includes("this.editOriginalDurationText = '';"), marker + ' 里没有清空 editOriginalDurationText');
    }
  });

  ctx.caseCheck('Index.ets stashUi/restoreUi 带上原始时长文本（旋转后可继续判断是否改过）', () => {
    assert.ok(indexSource.includes('uiState.editOriginalDurationText = this.editOriginalDurationText;'),
      'stashUi 缺少 editOriginalDurationText');
    assert.ok(indexSource.includes('this.editOriginalDurationText = uiState.editOriginalDurationText;'),
      'restoreUi 缺少 editOriginalDurationText');
  });
}

// ---------------------------------------------------------------------------
// PendingReplaceModel.ets：loadPending 三态判定 + removePending/updateCalendarTodo 写回条件。
// 纯函数真跑；CalendarStore.ets 的接线（读失败先守卫、守卫在删事件/写盘之前）做源码静态断言，
// 因为 CalendarStore 依赖 @kit.* 系统 API，不能在本执行器里 import 执行。
// ---------------------------------------------------------------------------

async function pendingReplaceCases(load, ctx) {
  const PR = load('PendingReplaceModel');
  const storeSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/CalendarStore.ets'), 'utf8');

  // ---- 三态解析（读成功/读失败不混淆）----
  ctx.caseCheck("parsePendingRaw('[]') → 成功空列表（原行为）", () => {
    const r = PR.parsePendingRaw('[]');
    assert.equal(r.ok, true);
    assert.deepEqual(r.list, []);
  });
  ctx.caseCheck('parsePendingRaw(空串/undefined/null) → 成功空列表（从未写过）', () => {
    for (const raw of ['', undefined, null]) {
      const r = PR.parsePendingRaw(raw);
      assert.equal(r.ok, true, 'raw=' + String(raw));
      assert.deepEqual(r.list, [], 'raw=' + String(raw));
    }
  });
  ctx.caseCheck('parsePendingRaw(合法 JSON 数组) → 成功并保留原记录', () => {
    const raw = JSON.stringify([
      { oldId: 11, newIdentifier: 'bellnote-replace-11-1' },
      { oldId: 22, newIdentifier: 'bellnote-replace-22-2' },
    ]);
    const r = PR.parsePendingRaw(raw);
    assert.equal(r.ok, true);
    assert.deepEqual(r.list, [
      { oldId: 11, newIdentifier: 'bellnote-replace-11-1' },
      { oldId: 22, newIdentifier: 'bellnote-replace-22-2' },
    ]);
  });
  ctx.caseCheck('parsePendingRaw(坏 JSON) → 失败 ok=false，不折成空列表', () => {
    const r = PR.parsePendingRaw('{"oldId":1,');
    assert.equal(r.ok, false);
    assert.deepEqual(r.list, []);
  });
  ctx.caseCheck("parsePendingRaw(非数组：'{}'/'null'/'123') → 失败 ok=false", () => {
    for (const raw of ['{}', 'null', '123', 'true']) {
      const r = PR.parsePendingRaw(raw);
      assert.equal(r.ok, false, 'raw=' + raw);
    }
  });
  ctx.caseCheck('pendingReconcileList(读失败) → null（放弃本轮，不删不写）', () => {
    const r = PR.pendingReconcileList(PR.parsePendingRaw('not-json'));
    assert.equal(r, null);
  });
  ctx.caseCheck('pendingReconcileList(成功但为空) → []（原行为直接返回）', () => {
    assert.deepEqual(PR.pendingReconcileList(new PR.PendingLoadResult(true, [])), []);
  });
  ctx.caseCheck('pendingReconcileList(成功有记录) → 原样列表', () => {
    const list = [{ oldId: 1, newIdentifier: 'a' }];
    assert.deepEqual(PR.pendingReconcileList(new PR.PendingLoadResult(true, list)), list);
  });
  ctx.caseCheck('filterPendingList 只移除匹配 identifier，其它记录保留', () => {
    const list = [
      { oldId: 1, newIdentifier: 'a' },
      { oldId: 2, newIdentifier: 'b' },
      { oldId: 3, newIdentifier: 'a' },
    ];
    const before = JSON.stringify(list);
    assert.deepEqual(PR.filterPendingList(list, 'a'), [{ oldId: 2, newIdentifier: 'b' }]);
    assert.equal(JSON.stringify(list), before, '入参被修改');
  });
  ctx.caseCheck('filterPendingList 没有匹配时原样保留（不清空其它记录）', () => {
    const list = [{ oldId: 1, newIdentifier: 'a' }, { oldId: 2, newIdentifier: 'b' }];
    assert.deepEqual(PR.filterPendingList(list, 'zzz'), list);
  });
  ctx.caseCheck('appendPendingList 追加一条且不修改入参', () => {
    const list = [{ oldId: 1, newIdentifier: 'a' }];
    const before = JSON.stringify(list);
    const fields = PR.appendPendingList(list, 9, 'n9')
      .map((p) => ({ oldId: p.oldId, newIdentifier: p.newIdentifier }));
    assert.deepEqual(fields, [
      { oldId: 1, newIdentifier: 'a' },
      { oldId: 9, newIdentifier: 'n9' },
    ]);
    assert.equal(JSON.stringify(list), before, '入参被修改');
  });

  // ---- removePending 写回条件：读失败不调用 save ----
  await ctx.asyncCheck('commitPendingRemoval 读失败 → 不调用 save、返回 false、旧记录不覆盖', async () => {
    let saves = 0;
    const r = await PR.commitPendingRemoval(PR.parsePendingRaw('{bad'), 'new-1', async () => {
      saves += 1;
      return true;
    });
    assert.equal(r, false);
    assert.equal(saves, 0, '读失败时仍调用了 save（会覆盖旧 pending）');
  });
  await ctx.asyncCheck('commitPendingRemoval 读成功 → 原行为过滤后写回、返回 true', async () => {
    let saved = null;
    let saves = 0;
    const loaded = new PR.PendingLoadResult(true, [
      { oldId: 1, newIdentifier: 'new-1' },
      { oldId: 2, newIdentifier: 'other' },
    ]);
    const r = await PR.commitPendingRemoval(loaded, 'new-1', async (list) => {
      saves += 1;
      saved = list;
      return true;
    });
    assert.equal(r, true);
    assert.equal(saves, 1);
    assert.deepEqual(saved, [{ oldId: 2, newIdentifier: 'other' }]);
  });
  await ctx.asyncCheck('commitPendingRemoval save 失败 → 返回 false（不吞）', async () => {
    const loaded = new PR.PendingLoadResult(true, [{ oldId: 1, newIdentifier: 'new-1' }]);
    const r = await PR.commitPendingRemoval(loaded, 'new-1', async () => false);
    assert.equal(r, false);
  });

  // ---- updateCalendarTodo 的 load→append→save：读失败不写回 ----
  await ctx.asyncCheck('commitPendingAppend 读失败 → 不调用 save、返回 false、不覆盖旧 pending', async () => {
    let saves = 0;
    const r = await PR.commitPendingAppend(PR.parsePendingRaw('{bad'), 7, 'new-7', async () => {
      saves += 1;
      return true;
    });
    assert.equal(r, false);
    assert.equal(saves, 0, '读失败时仍调用了 save（旧的 pending 会被仅新一条覆盖）');
  });
  await ctx.asyncCheck('commitPendingAppend 读成功 → 原行为追加后写回、返回 true', async () => {
    let saved = null;
    let saves = 0;
    const loaded = new PR.PendingLoadResult(true, [{ oldId: 1, newIdentifier: 'old-1' }]);
    const r = await PR.commitPendingAppend(loaded, 7, 'new-7', async (list) => {
      saves += 1;
      saved = list;
      return true;
    });
    assert.equal(r, true);
    assert.equal(saves, 1);
    assert.deepEqual(saved.map((p) => ({ oldId: p.oldId, newIdentifier: p.newIdentifier })), [
      { oldId: 1, newIdentifier: 'old-1' },
      { oldId: 7, newIdentifier: 'new-7' },
    ]);
  });
  await ctx.asyncCheck('commitPendingAppend save 失败 → 返回 false（不吞）', async () => {
    const loaded = new PR.PendingLoadResult(true, []);
    const r = await PR.commitPendingAppend(loaded, 7, 'new-7', async () => false);
    assert.equal(r, false);
  });

  // ---- CalendarStore.ets 源码接线（静态断言，不是执行 ArkTS）----
  const loadBody = sourceMethodBody(storeSource, 'async function loadPending(');
  const removeBody = sourceMethodBody(storeSource, 'async function removePending(');
  const reconcileBody = sourceMethodBody(storeSource, 'async function reconcilePending(');
  const updateBody = sourceMethodBody(storeSource, 'export async function updateCalendarTodo(');

  ctx.caseCheck('接线：CalendarStore.loadPending 用 parsePendingRaw，失败返回 ok=false 不再是 return []', () => {
    assert.ok(loadBody.includes('parsePendingRaw(raw)'), 'loadPending 没有解析三态');
    assert.ok(loadBody.includes('new PendingLoadResult(false, [])'), 'loadPending 读失败没有返回 ok=false');
    assert.ok(!loadBody.includes('return []'), 'loadPending 仍有读失败返回空数组');
    assert.ok(!/catch\s*\([^)]*\)\s*\{\s*return\s*\[\s*\]\s*;/.test(loadBody), 'loadPending catch 仍直接 return []');
  });
  ctx.caseCheck('接线：reconcilePending 读失败守卫在删事件/写 pending 之前', () => {
    assert.ok(reconcileBody.includes('pendingReconcileList(loaded)'), 'reconcile 没有用三态判定');
    assert.ok(reconcileBody.includes('if (pend === null)'), 'reconcile 没有读失败守卫');
    const guardAt = reconcileBody.indexOf('if (pend === null)');
    const delAt = reconcileBody.indexOf('deleteAccessibleEvent(');
    const saveAt = reconcileBody.indexOf('savePending(');
    assert.ok(guardAt >= 0 && delAt > guardAt, '守卫不在删旧事件之前');
    assert.ok(saveAt > guardAt, '守卫不在写 pending 之前');
  });
  ctx.caseCheck('接线：reconcilePending 读成功仍按原行为保存剩余记录', () => {
    assert.ok(reconcileBody.includes('await savePending(ctx, remain)'), '读成功后的保存路径被改动');
  });
  ctx.caseCheck('接线：removePending 改为 commitPendingRemoval，不再用 loadPending 结果直接 savePending', () => {
    assert.ok(removeBody.includes('commitPendingRemoval(loaded'), 'removePending 没有用带守卫的写回');
    assert.ok(removeBody.indexOf('commitPendingRemoval') < removeBody.indexOf('savePending'),
      'savePending 出现在守卫写回之前');
    assert.ok(!removeBody.includes('const rest: PendingReplace[] = [];'), '仍保留把读失败当空的旧写法');
  });
  ctx.caseCheck('接线：updateCalendarTodo 用 commitPendingAppend，失败在 addEvent 之前返回 UNVERIFIED', () => {
    assert.ok(updateBody.includes('commitPendingAppend(loadedPending'), 'updateCalendarTodo 没有用带守卫的追加');
    const guardAt = updateBody.indexOf('if (!pendingSaved)');
    const addAt = updateBody.indexOf('cal.addEvent(');
    assert.ok(guardAt >= 0 && addAt > guardAt, '读失败/保存失败守卫不在新建事件之前');
    const guardBlock = updateBody.slice(guardAt, addAt);
    assert.ok(guardBlock.includes('return new CalendarWriteResult(CAL_WRITE_UNVERIFIED, id);'),
      '读失败/保存失败没有返回「已写入未核对」，而是被当成功');
    assert.ok(!updateBody.includes('pend.push(pr)'), '仍保留把旧 pending 结果直接 push 的写法');
  });
  ctx.caseCheck('接线：loadPending 全部 3 个调用点各自走对应守卫（remove/reconcile/update）', () => {
    const calls = [...storeSource.matchAll(/await loadPending\(ctx\)/g)].length;
    assert.equal(calls, 3, 'CalendarStore 里 loadPending 调用点数量变了：' + calls);
    assert.ok(removeBody.includes('await loadPending(ctx)'));
    assert.ok(reconcileBody.includes('await loadPending(ctx)'));
    assert.ok(updateBody.includes('await loadPending(ctx)'));
  });
  ctx.caseCheck('接线：PendingReplace 只由 PendingReplaceModel 定义，CalendarStore 从它 import', () => {
    assert.ok(!/\bclass\s+PendingReplace\b/.test(storeSource), 'CalendarStore 仍自己定义 PendingReplace');
    assert.ok(storeSource.includes("from './PendingReplaceModel'"), 'CalendarStore 没有 import 纯逻辑模块');
  });
  ctx.caseCheck('日志脱敏：本卡涉及的错误日志行不含 title/note 等用户内容', () => {
    const hilogLines = [loadBody, removeBody, reconcileBody, updateBody].join('\n')
      .split(/\r?\n/).filter((l) => l.includes('hilog.'));
    for (const line of hilogLines) {
      assert.ok(!/(^|[^a-zA-Z])(title|note)([^a-zA-Z]|$)/.test(line), '错误日志疑似带标题/备注：' + line.trim());
      assert.ok(!line.includes('JSON.stringify(item'), '错误日志疑似带待办内容：' + line.trim());
    }
  });
}

// ---------------------------------------------------------------------------
// 用例：ntfy 补写命中已有待办时保留重复规则（旧逻辑固定写「不重复」）。
// 规则纯函数在真实 NtfyMergeModel.ets 里由 Node 实跑；NtfyReceive.ets 接线是源码静态断言
// （不执行 ArkUI/服务/系统日历，不等于真机验证）。
// ---------------------------------------------------------------------------
function ntfyMergeCases(NM, ctx) {
  const receiveSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/ntfy/NtfyReceive.ets'), 'utf8');

  ctx.caseCheck('已有每周重复 同内容推送应跳过且重复保留', () => {
    assert.equal(NM.ntfyUpdateRepeat('每周'), '每周');
    assert.equal(NM.ntfyContentSame('化学课', 1000, 60, '备注', '每周',
      '化学课', 1000, 60, '备注'), true);
  });

  ctx.caseCheck('已有每周重复 改备注要更新且重复保留', () => {
    assert.equal(NM.ntfyUpdateRepeat('每周'), '每周');
    assert.equal(NM.ntfyContentSame('化学课', 1000, 60, '旧备注', '每周',
      '化学课', 1000, 60, '新备注'), false);
  });

  ctx.caseCheck('已有每月重复 改时长要更新且重复保留', () => {
    assert.equal(NM.ntfyUpdateRepeat('每月'), '每月');
    assert.equal(NM.ntfyContentSame('化学课', 1000, 60, '备注', '每月',
      '化学课', 1000, 90, '备注'), false);
  });

  ctx.caseCheck('已有每年重复 改开始时间要更新且重复保留', () => {
    assert.equal(NM.ntfyUpdateRepeat('每年'), '每年');
    assert.equal(NM.ntfyContentSame('化学课', 1000, 60, '备注', '每年',
      '化学课', 2000, 60, '备注'), false);
  });

  ctx.caseCheck('已有不重复 改备注仍不重复', () => {
    assert.equal(NM.ntfyUpdateRepeat('不重复'), '不重复');
    assert.equal(NM.ntfyContentSame('化学课', 1000, 60, '旧备注', '不重复',
      '化学课', 1000, 60, '新备注'), false);
  });

  ctx.caseCheck('已有不重复 同内容仍跳过', () => {
    assert.equal(NM.ntfyContentSame('化学课', 1000, 60, '备注', '不重复',
      '化学课', 1000, 60, '备注'), true);
  });

  ctx.caseCheck('已有重复为空时回落到不重复，空重复内容视为有变化', () => {
    assert.equal(NM.ntfyUpdateRepeat(''), '不重复');
    assert.equal(NM.ntfyUpdateRepeat('   '), '不重复');
    assert.equal(NM.ntfyContentSame('化学课', 1000, 60, '备注', '',
      '化学课', 1000, 60, '备注'), false);
  });

  ctx.caseCheck('NtfyReceive 生成更新 item 时使用已有 repeat', () => {
    assert.ok(receiveSource.includes("ntfyUpdateRepeat(existing.repeat)"),
      'NtfyReceive 没有用已有待办的 repeat 生成更新 item');
    assert.ok(receiveSource.includes("existing !== null ? ntfyUpdateRepeat(existing.repeat) : '不重复'"),
      'NtfyReceive 没有区分更新沿用已有重复与新建写不重复');
  });

  ctx.caseCheck('NtfyReceive 的 same 按实际写入内容比较，不再要求已有项是不重复', () => {
    assert.ok(receiveSource.includes('ntfyContentSame(existing.title, existing.startMillis, existing.durationMinutes,'),
      'NtfyReceive 没有调用 ntfyContentSame 比较已有项与实际写入内容');
    assert.ok(receiveSource.includes('existing.note, existing.repeat, parsed.title, parsed.startMillis, parsed.durationMinutes, parsed.note);'),
      'NtfyReceive 调用 ntfyContentSame 时缺少字段');
    assert.ok(!receiveSource.includes("existing.repeat === '不重复'"),
      'NtfyReceive 的 same 仍要求已有项是不重复');
  });

  ctx.caseCheck('NtfyReceive 新建推送仍写不重复', () => {
    assert.ok(/existingList\.push\(new TodoItem\(r\.eventId,[\s\S]*?parsed\.note, '不重复'\)\);/.test(receiveSource),
      'NtfyReceive 新建待办没有写「不重复」');
  });
}

// ---------------------------------------------------------------------------
// 用例：旧账本缺 allDay 时按日历回填（任务卡 修复_鸿蒙旧账本全天回填）。
// 真实执行 TodoLedger.ets（偏好换成假实现）与 ReconcileModel.ets 的纯逻辑；
// ReconcileEngine / CalendarStore 的接线是对真实源码的静态断言，不是 ArkTS 单测、不是真机。
// ---------------------------------------------------------------------------
async function ledgerAllDayCases(load, ctx) {
  const TL = load('TodoLedger');
  const RM = load('ReconcileModel');
  const TM = load('TodoModel');
  const ledgerSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/TodoLedger.ets'), 'utf8');
  const modelSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/model/ReconcileModel.ets'), 'utf8');
  const engineSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/ReconcileEngine.ets'), 'utf8');
  const storeSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/CalendarStore.ets'), 'utf8');

  const legacyRow = () => ({
    id: 1, title: '旧全天', startMillis: 1000, durationMinutes: 1440, note: '', repeat: '不重复',
    eventId: '77', source: 'baseline', createdAt: 1, updatedAt: 2,
  });
  const rowWith = (allDay) => Object.assign(legacyRow(), { allDay });
  const calItem = (id, allDay) => new TM.TodoItem(id, '旧全天', 1000, 1440, '', '不重复', allDay);
  const entryOf = (allDay, known, eventId) => {
    const e = new RM.LedgerEntry();
    e.title = '旧全天';
    e.startMillis = 1000;
    e.durationMinutes = 1440;
    e.eventId = eventId === undefined ? '77' : eventId;
    e.allDay = allDay;
    if (known !== undefined) {
      e.allDayKnown = known;
    }
    return e;
  };

  const fakeCtx = {};
  const usePrefs = (text, opts) => {
    const map = new Map();
    if (text !== undefined) {
      map.set(TL.LEDGER_KEY, text);
    }
    const o = opts || {};
    const p = {
      map,
      get: async (k, d) => {
        if (o.getThrows) {
          throw new Error('get boom');
        }
        return map.has(k) ? map.get(k) : d;
      },
      put: async (k, v) => {
        if (o.putThrows) {
          throw new Error('put boom');
        }
        map.set(k, v);
      },
      flush: async () => true,
    };
    globalThis.__bnPrefsImpl = async () => p;
    return p;
  };

  // ---- 真实 loadLedger：缺字段 / 明确 false / 明确 true / 坏类型 / 读失败 ----
  await ctx.asyncCheck('loadLedger 旧账本缺 allDay → 未知（allDayKnown=false），不再直接当权威 false', async () => {
    usePrefs(JSON.stringify([legacyRow()]));
    const list = await TL.loadLedger(fakeCtx);
    assert.equal(list.length, 1);
    assert.equal(list[0].allDayKnown, false);
    assert.equal(list[0].allDay, false);
  });
  await ctx.asyncCheck('loadLedger 明确 allDay:false → 已知 false', async () => {
    usePrefs(JSON.stringify([rowWith(false)]));
    const list = await TL.loadLedger(fakeCtx);
    assert.equal(list[0].allDayKnown, true);
    assert.equal(list[0].allDay, false);
  });
  await ctx.asyncCheck('loadLedger 明确 allDay:true → 已知 true', async () => {
    usePrefs(JSON.stringify([rowWith(true)]));
    const list = await TL.loadLedger(fakeCtx);
    assert.equal(list[0].allDayKnown, true);
    assert.equal(list[0].allDay, true);
  });
  await ctx.asyncCheck('loadLedger 坏类型 allDay（字符串/数字/null）仍整份失败返回 null', async () => {
    for (const bad of ['true', 1, null]) {
      usePrefs(JSON.stringify([rowWith(bad)]));
      const list = await TL.loadLedger(fakeCtx);
      assert.equal(list, null, 'allDay=' + JSON.stringify(bad) + ' 应整份失败');
    }
  });
  await ctx.asyncCheck('loadLedger 坏 JSON / 非数组 → null（回归）', async () => {
    usePrefs('{bad');
    assert.equal(await TL.loadLedger(fakeCtx), null);
    usePrefs('{"id":1}');
    assert.equal(await TL.loadLedger(fakeCtx), null);
  });
  await ctx.asyncCheck('loadLedger 偏好读取抛错 → null（读失败不当空账本）', async () => {
    usePrefs(JSON.stringify([legacyRow()]), { getThrows: true });
    assert.equal(await TL.loadLedger(fakeCtx), null);
  });

  // ---- 真实 saveLedger / recordLedgerNew：未知行写盘时不能落成 allDay:false ----
  await ctx.asyncCheck('saveLedger 未知行不写 allDay（保持旧格式），明确 false 行显式写 false', async () => {
    const p = usePrefs(JSON.stringify([legacyRow(), Object.assign(legacyRow(), { id: 2, allDay: false })]));
    const list = await TL.loadLedger(fakeCtx);
    assert.equal(list.length, 2);
    assert.equal(await TL.saveLedger(fakeCtx, list), true);
    const saved = JSON.parse(p.map.get(TL.LEDGER_KEY));
    assert.equal(Object.prototype.hasOwnProperty.call(saved[0], 'allDay'), false, '未知行被写成了 allDay');
    assert.equal(saved[1].allDay, false);
    const again = await TL.loadLedger(fakeCtx);
    assert.equal(again[0].allDayKnown, false);
    assert.equal(again[1].allDayKnown, true);
  });
  await ctx.asyncCheck('saveLedger 偏好写入抛错 → false（不吞失败）', async () => {
    usePrefs(JSON.stringify([]), { putThrows: true });
    assert.equal(await TL.saveLedger(fakeCtx, []), false);
  });
  await ctx.asyncCheck('未知行经 recordLedgerNew 落盘后仍未知，新行明确写 allDay', async () => {
    const p = usePrefs(JSON.stringify([legacyRow()]));
    const it = new TM.TodoItem('88', '新全天', 2000, 1440, '', '不重复', true);
    assert.equal(await TL.recordLedgerNew(fakeCtx, it, '88', 'manual'), true);
    const saved = JSON.parse(p.map.get(TL.LEDGER_KEY));
    assert.equal(saved.length, 2);
    assert.equal(Object.prototype.hasOwnProperty.call(saved[0], 'allDay'), false, '旧未知行被写成 false');
    assert.equal(saved[1].allDay, true);
  });

  // ---- 真实 describeChange / compare：allDay 必须参与比较 ----
  ctx.caseCheck('describeChange 比较 allDay：账本明确全天 vs 日历定时 → 报差异', () => {
    const text = RM.describeChange(entryOf(true, true), calItem('77', false));
    assert.ok(text.includes('全天'), 'describeChange 没报全天差异：' + text);
  });
  ctx.caseCheck('describeChange 比较 allDay：账本明确定时 vs 日历全天 → 报差异', () => {
    const text = RM.describeChange(entryOf(false, true), calItem('77', true));
    assert.ok(text.includes('全天'), 'describeChange 没报全天差异：' + text);
  });
  ctx.caseCheck('describeChange 账本缺 allDay（未知）vs 日历全天 → 不凭空当 false 报差异', () => {
    assert.equal(RM.describeChange(entryOf(false, false), calItem('77', true)), '');
  });
  ctx.caseCheck('describeChange 全天一致 → 不报差异', () => {
    assert.equal(RM.describeChange(entryOf(true, true), calItem('77', true)), '');
    assert.equal(RM.describeChange(entryOf(false, true), calItem('77', false)), '');
  });
  ctx.caseCheck('compare 账本明确全天 vs 日历定时 → DIFF_CHANGED 且 detail 含全天', () => {
    const diffs = RM.compare([entryOf(true, true)], [calItem('77', false)]);
    assert.equal(diffs.length, 1);
    assert.equal(diffs[0].kind, RM.DIFF_CHANGED);
    assert.ok(diffs[0].detail.includes('全天'), 'detail 没写全天差异：' + diffs[0].detail);
  });

  // ---- 真实回填纯决策：只按 eventId、只补未知行、找不到就保持未知 ----
  ctx.caseCheck('backfill 缺 allDay + 同 eventId 日历事件全天 → 回填 true 并标已知', () => {
    const e = entryOf(false, false);
    const resolved = RM.backfillAllDayFromCalendar([e], [calItem('77', true)]);
    assert.equal(resolved, 1);
    assert.equal(e.allDay, true);
    assert.equal(e.allDayKnown, true);
  });
  ctx.caseCheck('backfill 缺 allDay + 同 eventId 日历事件定时 → 回填 false 并标已知（有证据才写 false）', () => {
    const e = entryOf(false, false);
    const resolved = RM.backfillAllDayFromCalendar([e], [calItem('77', false)]);
    assert.equal(resolved, 1);
    assert.equal(e.allDay, false);
    assert.equal(e.allDayKnown, true);
  });
  ctx.caseCheck('backfill 日历里没有该 eventId → 不改写、保持未知', () => {
    const e = entryOf(false, false);
    assert.equal(RM.backfillAllDayFromCalendar([e], []), 0);
    assert.equal(e.allDay, false);
    assert.equal(e.allDayKnown, false);
  });
  ctx.caseCheck('backfill 标题相同但 eventId 不同 → 不按标题猜，保持未知', () => {
    const e = entryOf(false, false, '77');
    const other = new TM.TodoItem('99', '旧全天', 1000, 1440, '', '不重复', true);
    assert.equal(RM.backfillAllDayFromCalendar([e], [other]), 0);
    assert.equal(e.allDayKnown, false);
  });
  ctx.caseCheck('backfill eventId 为空或 0 → 不配对，保持未知', () => {
    for (const eid of ['', '0']) {
      const e = entryOf(false, false, eid);
      const c = new TM.TodoItem(eid, '旧全天', 1000, 1440, '', '不重复', true);
      assert.equal(RM.backfillAllDayFromCalendar([e], [c]), 0, 'eventId=' + JSON.stringify(eid));
      assert.equal(e.allDayKnown, false);
    }
  });
  ctx.caseCheck('backfill 只补未知行：明确 false/true 不被日历覆盖', () => {
    const knownFalse = entryOf(false, true);
    const knownTrue = entryOf(true, true);
    const resolved = RM.backfillAllDayFromCalendar([knownFalse, knownTrue], [calItem('77', true)]);
    assert.equal(resolved, 0);
    assert.equal(knownFalse.allDay, false);
    assert.equal(knownTrue.allDay, true);
  });
  ctx.caseCheck('backfill 多行只补未知行并返回实际回填数', () => {
    const unknown = entryOf(false, false);
    const known = entryOf(true, true);
    assert.equal(RM.backfillAllDayFromCalendar([unknown, known], [calItem('77', true)]), 1);
  });
  ctx.caseCheck('compare：旧账本缺 allDay + 日历全天 → 回填后不报差异（不会因旧 false 报错）', () => {
    const e = entryOf(false, false);
    const cal = calItem('77', true);
    RM.backfillAllDayFromCalendar([e], [cal]);
    assert.deepEqual(RM.compare([e], [cal]), []);
  });

  // ---- 修复决策：全天只升不降（不把旧的 false 覆盖日历 true）----
  ctx.caseCheck('修复决策：账本明确全天/日历定时 → true（把日历修成全天）', () => {
    assert.equal(RM.repairAllDayForCalendar(true, true, false), true);
  });
  ctx.caseCheck('修复决策：账本明确定时/日历全天 → true（不让 false 覆盖日历 true）', () => {
    assert.equal(RM.repairAllDayForCalendar(false, true, true), true);
  });
  ctx.caseCheck('修复决策：两边一致时保持原值', () => {
    assert.equal(RM.repairAllDayForCalendar(true, true, true), true);
    assert.equal(RM.repairAllDayForCalendar(false, true, false), false);
  });
  ctx.caseCheck('修复决策：账本未知时以日历为准（未知不主动写 false）', () => {
    assert.equal(RM.repairAllDayForCalendar(false, false, true), true);
    assert.equal(RM.repairAllDayForCalendar(false, false, false), false);
  });
  await ctx.asyncCheck('修复后账本一致：明确定时 vs 日历全天 → 修复值 true 写回账本后不再报差异', async () => {
    usePrefs(JSON.stringify([Object.assign(legacyRow(), { allDay: false })]));
    const local = entryOf(false, true);
    const cal = calItem('77', true);
    const item = local.toTodoItem();
    item.allDay = RM.repairAllDayForCalendar(local.allDay, local.allDayKnown, cal.allDay);
    assert.equal(item.allDay, true);
    assert.equal(await TL.ledgerAfterUpdate(fakeCtx, '77', item, '77'), TL.LEDGER_WRITE_OK);
    const reloaded = await TL.loadLedger(fakeCtx);
    assert.equal(reloaded[0].allDay, true);
    assert.equal(reloaded[0].allDayKnown, true);
    assert.equal(RM.describeChange(reloaded[0], cal), '');
  });
  await ctx.asyncCheck('账本明确全天 vs 日历定时 → 账本保持 true，修复值 true 会写回日历（只升不降）', async () => {
    usePrefs(JSON.stringify([Object.assign(legacyRow(), { allDay: true })]));
    const local = entryOf(true, true);
    const cal = calItem('77', false);
    assert.equal(RM.repairAllDayForCalendar(local.allDay, local.allDayKnown, cal.allDay), true);
    const reloaded = await TL.loadLedger(fakeCtx);
    assert.equal(reloaded[0].allDay, true);
    assert.equal(reloaded[0].allDayKnown, true);
  });

  // ---- 接线静态断言（不执行 ArkTS / 系统日历）----
  const loadBody = sourceMethodBody(ledgerSource, 'export async function loadLedger(');
  const saveBody = sourceMethodBody(ledgerSource, 'export async function saveLedger(');
  ctx.caseCheck('接线：loadLedger 记录 allDay 是否明确写出，缺列不当权威 false', () => {
    assert.ok(loadBody.includes('e.allDayKnown = s.allDay !== undefined;'), 'loadLedger 没有记录 allDay 是否明确');
    assert.ok(loadBody.includes('e.allDay = s.allDay === true;'), 'loadLedger 的 allDay 赋值口径变了');
    assert.ok(loadBody.includes("s.allDay !== undefined && typeof s.allDay !== 'boolean'"),
      '坏类型 allDay 仍应整份失败');
  });
  ctx.caseCheck('接线：saveLedger 用 serializeLedger，未知行不落盘 allDay', () => {
    assert.ok(saveBody.includes('serializeLedger(list)'), 'saveLedger 没有走序列化助手');
    assert.ok(ledgerSource.includes('if (e.allDayKnown) {'), '序列化没有区分已知/未知行');
    assert.ok(ledgerSource.includes("parts.push('\"allDay\":' + (e.allDay ? 'true' : 'false'));"),
      '已知行没有显式写 allDay');
    assert.ok(/if \(e\.allDayKnown\) \{\s*parts\.push\('"allDay":'/.test(ledgerSource),
      'allDay 写入不在 allDayKnown 守卫内');
  });
  const runBody = sourceMethodBody(engineSource, 'async function runReconcileLocked(');
  ctx.caseCheck('接线：对账在读数账本+日历后、compare 前回填 allDay', () => {
    const loadAt = runBody.indexOf('const ledger = await loadLedger(ctx);');
    const at = runBody.indexOf('backfillAllDayFromCalendar(ledger, calItems)');
    const cmp = runBody.indexOf('compare(ledger, calItems)');
    assert.ok(loadAt >= 0 && at > loadAt, '回填不在读回账本之后');
    assert.ok(cmp > at, '回填不在 compare 之前');
    assert.ok(runBody.indexOf("ledgerFromCalendar(item, 'baseline'") > 0, '首次基线导入接线被改动');
  });
  ctx.caseCheck('接线：后台只读对账不持久化回填，前台才保存（保存失败整轮报 ledger）', () => {
    const guardAt = runBody.indexOf('allDayResolved > 0 && !background');
    assert.ok(guardAt >= 0, '回填持久化没有区分后台只读');
    const saveAt = runBody.indexOf('await saveLedger(ctx, ledger)', guardAt);
    assert.ok(saveAt > guardAt, '后台路径可能写账本');
    const guardBlock = runBody.slice(guardAt, saveAt);
    assert.ok(guardBlock.includes('!background'), '保存没有只在非后台执行');
    assert.ok(runBody.indexOf('return new ReconcileRunResult(false, \'ledger\', null)', saveAt) > 0,
      '回填保存失败没有按账本读写作失败返回');
  });
  const missingBody = sourceMethodBody(engineSource, 'async function applyMissingCore(');
  ctx.caseCheck('接线：applyMissing 对 allDay 未知的账本行保守跳过，不按定时新建', () => {
    const g = missingBody.indexOf('if (!local.allDayKnown)');
    const add = missingBody.indexOf('addTodoWithLedgerCore(');
    assert.ok(g >= 0 && add > g, '未知 allDay 守卫不在新建之前');
    assert.ok(missingBody.includes("error = 'allday-unknown'"), '跳过时没有如实记失败原因');
  });
  const changedBody = sourceMethodBody(engineSource, 'async function applyChangedCore(');
  ctx.caseCheck('接线：applyChanged 对未知行保守跳过，并用修复决策决定写回日历/账本的全天值', () => {
    const g = changedBody.indexOf('if (!local.allDayKnown)');
    const upd = changedBody.indexOf('updateTodoWithLedgerCore(');
    assert.ok(g >= 0 && upd > g, '未知 allDay 守卫不在更新之前');
    assert.ok(changedBody.includes("error = 'allday-unknown'"), '跳过时没有如实记失败原因');
    const calc = changedBody.indexOf('repairAllDayForCalendar(local.allDay, local.allDayKnown, diff.calendar.allDay)');
    assert.ok(calc >= 0 && calc < upd, '修复全天值没有在更新之前算好');
    assert.ok(changedBody.includes('const item = local.toTodoItem();'), '没有用账本内容生成更新项');
    assert.ok(changedBody.includes('item.allDay = repairAllDayForCalendar'), '更新项没有带修复后的全天值');
    assert.ok(changedBody.includes('updateTodoWithLedgerCore(ctx, diff.calendar.id, item,'),
      '更新待办没有使用修复后的 item');
  });
  const extraBody = sourceMethodBody(engineSource, 'async function applyExtraCore(');
  ctx.caseCheck('接线：applyExtra 按日历 eventId 清理“多”，不依赖账本 allDay 猜测', () => {
    assert.ok(extraBody.includes('deleteTodoWithLedgerCore(ctx, diff.calendar.id, true)'),
      '多余项清理不再按日历 eventId 删除');
    assert.ok(!extraBody.includes('allDay'), 'applyExtra 不应按 allDay 分支（日历侧已给出 isAllDay 真值）');
  });
  const updateBody = sourceMethodBody(storeSource, 'export async function updateCalendarTodo(');
  ctx.caseCheck('接线：CalendarStore 更新事件全天只升不降（账本 true 或原事件全天 → 写全天）', () => {
    assert.ok(updateBody.includes('const keepAllDay = prevAllDay || item.allDay;'),
      'updateCalendarTodo 没有只升不降的全天口径');
    assert.ok(updateBody.includes('buildEvent(item, reminders, numId, undefined, keepAllDay)'),
      'updateCalendarTodo 更新事件时没有传只升不降的全天值');
    assert.ok(updateBody.includes('buildEvent(item, reminders, undefined, newIdentifier, keepAllDay)'),
      '清重复重建新事件时没有沿用只升不降的全天值');
  });
  ctx.caseCheck('接线：回填数据来源是日历事件按 id 回读的 isAllDay', () => {
    assert.ok(storeSource.includes("'isAllDay'"), '读取日历事件的 keys 不含 isAllDay');
    assert.ok(storeSource.includes('const allDay = e.isAllDay === true;'), 'toTodoFromEvent 的 allDay 口径变了');
    const backfillAt = modelSource.indexOf('export function backfillAllDayFromCalendar(');
    assert.ok(backfillAt >= 0, '缺少回填纯函数');
    const backfillBody = sourceMethodBody(modelSource, 'export function backfillAllDayFromCalendar(');
    assert.ok(backfillBody.includes('c.id === e.eventId'), '回填没有按 eventId 精确配对');
    assert.ok(!backfillBody.includes('sameTitle'), '回填不能按标题猜');
    assert.ok(!backfillBody.includes('title'), '回填不应比较标题');
  });
  const modelBaseline = sourceMethodBody(modelSource, 'export function ledgerFromCalendar(');
  ctx.caseCheck('接线：首次基线导入把日历全天真值写进账本（ledgerFromCalendar 带 allDay）', () => {
    assert.ok(modelBaseline.includes('e.allDay = item.allDay;'), '基线导入没有记录 allDay');
    assert.ok(runBody.includes("ledgerFromCalendar(item, 'baseline'"), '基线导入调用被改动');
  });
  ctx.caseCheck('日志脱敏：本卡新增错误日志不含标题/备注', () => {
    const lines = [loadBody, missingBody, changedBody, runBody].join('\n').split(/\r?\n/).filter((l) => l.includes('hilog.'));
    for (const line of lines) {
      assert.ok(!/(^|[^a-zA-Z])(title|note)([^a-zA-Z]|$)/.test(line), '错误日志疑似带标题/备注：' + line.trim());
    }
  });
}

// ---------------------------------------------------------------------------
// 4b pending item allDay 类型校验：真实 TodoPendingModel.ets 执行 + TodoOps 接线静态断言。
// 缺省兼容旧记录；存在但非 boolean 整份 pending 判失败（fail-closed）；三态读取不变。
// ---------------------------------------------------------------------------

function todoPendingCases(load, ctx) {
  const TP = load('TodoPendingModel');
  const opsSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/TodoOps.ets'), 'utf8');
  const base = () => ({
    title: 't', startMillis: 1000, durationMinutes: 30, note: '', repeat: '不重复', id: 'id-1',
  });

  ctx.caseCheck('4b 真实校验：allDay 缺省（旧记录）兼容通过', () => {
    assert.equal(TP.isTodoItemLike(base()), true);
  });
  ctx.caseCheck('4b 真实校验：allDay=true / false 均通过', () => {
    assert.equal(TP.isTodoItemLike({ ...base(), allDay: true }), true);
    assert.equal(TP.isTodoItemLike({ ...base(), allDay: false }), true);
  });
  ctx.caseCheck('4b 真实校验：allDay 是字符串 → 拒绝', () => {
    for (const bad of ['true', 'false', '']) {
      assert.equal(TP.isTodoItemLike({ ...base(), allDay: bad }), false, 'allDay=' + JSON.stringify(bad));
    }
  });
  ctx.caseCheck('4b 真实校验：allDay 是数字/null/对象/数组 → 拒绝', () => {
    for (const bad of [1, 0, -1, null, {}, []]) {
      assert.equal(TP.isTodoItemLike({ ...base(), allDay: bad }), false, 'allDay=' + JSON.stringify(bad));
    }
  });
  ctx.caseCheck('4b 真实校验：其它必填字段坏类型仍拒绝（不因 allDay 缺省放行）', () => {
    assert.equal(TP.isTodoItemLike({ ...base(), title: 1 }), false);
    assert.equal(TP.isTodoItemLike({ ...base(), durationMinutes: '30' }), false);
    assert.equal(TP.isTodoItemLike(null), false);
  });
  ctx.caseCheck('4b 接线：TodoOps 从纯模型 import isTodoItemLike，本地旧实现已删除', () => {
    assert.ok(opsSource.includes("import { isTodoItemLike } from './TodoPendingModel';"), 'TodoOps 没有从纯模型 import');
    assert.ok(!/function\s+isTodoItemLike\s*\(/.test(opsSource), 'TodoOps 仍保留本地 isTodoItemLike');
  });
  const loadBody = sourceMethodBody(opsSource, 'async function loadPendingOps(');
  ctx.caseCheck('4b 接线：loadPendingOps 任一条 item 校验失败即整份 return null（三态不变）', () => {
    assert.ok(loadBody.includes('if (!isTodoItemLike(s.item))'), 'item 校验调用被改动');
    const at = loadBody.indexOf('if (!isTodoItemLike(s.item))');
    assert.ok(loadBody.slice(at, at + 80).includes('return null;'), '坏 item 没有让整份 pending 失败');
    assert.ok(loadBody.includes('return [];'), '空串/从未写入仍应成功返回空列表');
    assert.ok(loadBody.includes('return null;'), '读/解析失败仍返回 null');
  });
}

// ---------------------------------------------------------------------------
// 4e 目标日历偏好 -1 判非法：真实 TargetCalendarModel.ets 执行 + CalendarStore 接线静态断言。
// 4d 体检/引导读真实目标日历：页面/服务依赖系统 API，只做源码静态断言（不是 ArkUI 执行）。
// ---------------------------------------------------------------------------

function targetCalendarCases(load, ctx) {
  const TC = load('TargetCalendarModel');
  const storeSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/CalendarStore.ets'), 'utf8');
  const healthSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/data/HealthInspector.ets'), 'utf8');
  const onboardingSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/pages/OnboardingPage.ets'), 'utf8');

  ctx.caseCheck('4e 真实解析：旧值 -1 → ok=false（不再当未设置）', () => {
    const r = TC.parseTargetCalendarPref(-1);
    assert.equal(r.ok, false);
    assert.equal(r.id, 0);
  });
  ctx.caseCheck('4e 真实解析：0 → ok=true/id=0（从未设置，可按原逻辑用默认日历）', () => {
    const r = TC.parseTargetCalendarPref(0);
    assert.equal(r.ok, true);
    assert.equal(r.id, 0);
  });
  ctx.caseCheck('4e 真实解析：正数 id → ok=true 且 id 保留', () => {
    const r = TC.parseTargetCalendarPref(42);
    assert.equal(r.ok, true);
    assert.equal(r.id, 42);
  });
  ctx.caseCheck('4e 真实解析：字符串 "42" 仍接受、"0" 视为未设置、"-1" 拒绝', () => {
    const s42 = TC.parseTargetCalendarPref('42');
    const s0 = TC.parseTargetCalendarPref('0');
    const sNeg = TC.parseTargetCalendarPref('-1');
    assert.deepEqual({ ok: s42.ok, id: s42.id }, { ok: true, id: 42 });
    assert.deepEqual({ ok: s0.ok, id: s0.id }, { ok: true, id: 0 });
    assert.equal(sNeg.ok, false);
  });
  ctx.caseCheck('4e 真实解析：其它负数/小数/NaN/布尔/null/undefined/空串 → 拒绝', () => {
    for (const bad of [-2, -100, 1.5, NaN, Infinity, true, false, null, undefined, '', 'abc']) {
      const r = TC.parseTargetCalendarPref(bad);
      assert.equal(r.ok, false, 'value=' + String(bad));
      assert.equal(r.id, 0, 'value=' + String(bad));
    }
  });
  const readBody = sourceMethodBody(storeSource, 'async function readTargetCalendarState(');
  ctx.caseCheck('4e 接线：CalendarStore 偏好解析走纯模型，读失败仍 fail-closed，缺省值仍 0', () => {
    assert.ok(storeSource.includes("from './TargetCalendarModel'"), 'CalendarStore 没有 import 纯模型');
    assert.ok(readBody.includes('parseTargetCalendarPref(v)'), 'readTargetCalendarState 没有调用纯解析');
    assert.ok(readBody.includes('p.get(TARGET_CALENDAR_KEY, 0)'), '缺省值 0 被改动（缺省仍应按未设置）');
    assert.ok(readBody.includes('out.ok = false;'), '读盘异常没有 fail-closed');
    assert.ok(!storeSource.includes('v !== -1'), 'CalendarStore 仍把 -1 当未设置放行');
  });
  ctx.caseCheck('4e 接线：设置页写正数 id 的路径未改（setTargetCalendar 仍只接受 >0）', () => {
    const setBody = sourceMethodBody(storeSource, 'export async function setTargetCalendar(');
    assert.ok(setBody.includes('id <= 0'), 'setTargetCalendar 不再拒绝非正数');
    assert.ok(setBody.includes('await p.put(TARGET_CALENDAR_KEY, id)'), 'setTargetCalendar 写盘路径被改');
  });

  const healthBody = sourceMethodBody(healthSource, 'async function checkTargetCalendar(');
  ctx.caseCheck('4d 体检：读真实目标偏好与可访问日历列表，不用默认日历冒充', () => {
    assert.ok(healthSource.includes('getTargetCalendarId'), 'HealthInspector 没有 import getTargetCalendarId');
    assert.ok(healthSource.includes('listAccessibleCalendars'), 'HealthInspector 没有 import listAccessibleCalendars');
    assert.ok(healthBody.includes('const targetId = await getTargetCalendarId(ctx);'), '未读真实目标偏好');
    assert.ok(healthBody.includes('await listAccessibleCalendars(ctx)'), '未读可访问日历/选中项');
    assert.ok(!healthBody.includes('getCalendar()'), '仍用默认日历 getCalendar()');
    assert.ok(!healthBody.includes('getAllCalendars()'), '仍绕过设置读全部日历取第一本');
    assert.ok(!healthBody.includes('all[0].id'), '仍保留回落第一本的旧逻辑');
  });
  ctx.caseCheck('4d 体检：偏好读失败/值非法 → UNKNOWN，不报默认日历 OK', () => {
    const prefFailAt = healthBody.indexOf('if (targetId < 0)');
    assert.ok(prefFailAt >= 0, '缺少 targetId<0 的失败分支');
    const block = healthBody.slice(prefFailAt, prefFailAt + 400);
    assert.ok(block.includes('STATUS_UNKNOWN'), '偏好读失败没有 UNKNOWN');
    assert.ok(!block.includes('STATUS_OK'), '偏好读失败仍报 OK');
    assert.ok(prefFailAt < healthBody.indexOf('STATUS_OK'), '偏好失败分支不在 OK 之前');
  });
  ctx.caseCheck('4d 体检：可访问日历读失败 → UNKNOWN，不回落默认', () => {
    assert.ok(healthBody.includes('if (!res.ok)'), '缺少列表读失败分支');
    const listFailAt = healthBody.indexOf('if (!res.ok)');
    const block = healthBody.slice(listFailAt, listFailAt + 300);
    assert.ok(block.includes('STATUS_UNKNOWN'), '列表读失败没有 UNKNOWN');
  });
  ctx.caseCheck('4d 体检：选中的目标日历已不存在 → WARN 明确提示重选', () => {
    const missingAt = healthBody.indexOf('res.ids.indexOf(targetId)');
    assert.ok(missingAt >= 0, '缺少目标日历不在列表里的判断');
    const block = healthBody.slice(missingAt, missingAt + 450);
    assert.ok(block.includes('idx < 0'), '缺少目标不在列表的分支');
    assert.ok(block.includes('STATUS_WARN'), '目标日历丢失没有 WARN');
    assert.ok(block.includes('重新选择'), '目标日历丢失没有提示重选');
  });
  ctx.caseCheck('4d 体检：只有真实目标在可访问列表且设置仍指向它时才 OK，名称取真实列表标签', () => {
    const missingAt = healthBody.indexOf('res.ids.indexOf(targetId)');
    const okAt = healthBody.indexOf('STATUS_OK');
    assert.ok(okAt > missingAt, 'OK 分支不在目标存在校验之后');
    assert.ok(healthBody.includes('res.labels[idx]'), 'OK 文案没有用真实日历名');
    assert.ok(healthBody.includes('res.selectedId !== targetId'), '缺少二次读取一致性保护');
  });

  const loadCalBody = sourceMethodBody(onboardingSource, 'private async loadCalendarInfo(');
  ctx.caseCheck('4d 引导：读真实目标与可访问日历，不再用 getCalendar()/固定「待办」', () => {
    assert.ok(loadCalBody.includes('const prefId = await getTargetCalendarId(ctx);'), '引导没有读目标偏好');
    assert.ok(loadCalBody.includes('await listAccessibleCalendars(ctx)'), '引导没有读可访问日历列表');
    assert.ok(loadCalBody.includes('res.labels[idx]'), '引导没有用真实选中日历名');
    assert.ok(!loadCalBody.includes('getCalendar()'), '引导仍用默认日历');
    assert.ok(!loadCalBody.includes("'待办'"), '引导仍固定写「待办」');
    assert.ok(!loadCalBody.includes('cal.id > 0'), '引导仍有旧的 cal.id 判定');
  });
  ctx.caseCheck('4d 引导：读失败/目标丢失如实显示（不写成可写/待办）', () => {
    assert.ok(loadCalBody.includes('if (prefId < 0)'), '缺少偏好读失败分支');
    assert.ok(loadCalBody.includes('if (!res.ok)'), '缺少列表读失败分支');
    assert.ok(loadCalBody.includes('读取目标日历设置失败'), '没有如实提示读失败');
    assert.ok(loadCalBody.includes('已不存在'), '没有提示目标已不存在');
    assert.ok(loadCalBody.includes('重新选择'), '没有提示重选');
  });
  ctx.caseCheck('4d 引导：import 已切换到真实目标日历接口（不再依赖 calendarManager）', () => {
    assert.ok(onboardingSource.includes('listAccessibleCalendars') && onboardingSource.includes('getTargetCalendarId'));
    assert.ok(!onboardingSource.includes("import { calendarManager } from '@kit.CalendarKit';"),
      '仍保留无用的 calendarManager import');
  });
}

// ---------------------------------------------------------------------------
// SyncGuard 收尾：真实 GuardModel.ets 重建 TodoContent 带 allDay；SyncGuard 接线静态断言。
// 该内容只用于向量冲突判断，不参与落账/发布。
// ---------------------------------------------------------------------------

function guardModelCases(load, ctx) {
  const GM = load('GuardModel');
  const guardSource = readFileSync(join(repo, 'harmony/entry/src/main/ets/sync/SyncGuard.ets'), 'utf8');
  const base = () => ({
    title: 't', startMillis: 1000, durationMinutes: 30, note: 'n', repeat: 'NONE', present: true,
  });

  ctx.caseCheck('SyncGuard 真实重建：allDay=true 复制到 TodoContent', () => {
    const c = GM.guardTodoContent({ ...base(), allDay: true });
    assert.equal(c.allDay, true);
  });
  ctx.caseCheck('SyncGuard 真实重建：allDay=false 保持 false', () => {
    assert.equal(GM.guardTodoContent({ ...base(), allDay: false }).allDay, false);
  });
  ctx.caseCheck('SyncGuard 真实重建：旧记录缺 allDay → false，不抛', () => {
    assert.equal(GM.guardTodoContent(base()).allDay, false);
  });
  ctx.caseCheck('SyncGuard 真实重建：allDay 坏值（字符串/数字/null）→ false，不抛', () => {
    for (const bad of ['true', 'yes', 1, 0, null, {}]) {
      assert.equal(GM.guardTodoContent({ ...base(), allDay: bad }).allDay, false, 'allDay=' + JSON.stringify(bad));
    }
  });
  ctx.caseCheck('SyncGuard 真实重建：其它字段照旧复制、kind 仍 bellnote、未新增落账字段', () => {
    const c = GM.guardTodoContent({ ...base(), allDay: true });
    assert.equal(c.title, 't');
    assert.equal(c.startMillis, 1000);
    assert.equal(c.durationMinutes, 30);
    assert.equal(c.note, 'n');
    assert.equal(c.repeat, 'NONE');
    assert.equal(c.present, true);
    assert.equal(c.kind, 'bellnote');
    assert.equal(c.location, null);
    assert.equal(c.rrule, null);
    assert.equal(c.durationRaw, null);
    assert.equal(c.readOnly, false);
    assert.equal(c.ownerDevice, '');
  });
  ctx.caseCheck('SyncGuard 接线：loadGuardState 用 GuardModel 重建内容，本地旧 GuardContent 已删除', () => {
    assert.ok(guardSource.includes("from './GuardModel'"), 'SyncGuard 没有 import GuardModel');
    assert.ok(guardSource.includes('v.content = guardTodoContent(s.content);'), 'loadGuardState 没有用纯重建函数');
    assert.ok(!/\bclass\s+GuardContent\b/.test(guardSource), 'SyncGuard 仍保留本地 GuardContent');
  });
  ctx.caseCheck('SyncGuard 接线：仍只用 ledger.conflicts() 得出拦截 id，未新增落账/发布路径', () => {
    assert.ok(guardSource.includes('const conflicts = ledger.conflicts();'), '冲突来源被改动');
    assert.ok(guardSource.includes('st.ids = ids;'), '拦截 id 赋值被改动');
    assert.ok(!guardSource.includes('recordLedger'), 'SyncGuard 不应落账');
  });
}

const MODULES = [
  {
    key: 'QuickParse.ets',
    deps: ['TodoModel'],
    sources: [
      [SOURCE.quickParse, 'QuickParse.ts', [["from '../model/TodoModel'", "from './TodoModel.ts'"]]],
      [SOURCE.todoModel, 'TodoModel.ts', []],
    ],
    note: '跨天 4 + 旧回归 25；多行用例由脚本按镜像同规则拆行后调用真实 quickParse',
    suite: (load, ctx) => quickParseCases(load('QuickParse'), ctx),
  },
  {
    key: 'HomeEvents.ets',
    deps: ['TodoModel'],
    sources: [
      [SOURCE.homeEvents, 'HomeEvents.ts', [["from '../model/TodoModel'", "from './TodoModel.ts'"]]],
      [SOURCE.todoModel, 'TodoModel.ts', []],
    ],
    note: '合并/去重/managed 优先/排序、fromEventInfo floor、timeText、durationText、allDayDays 边界',
    suite: (load, ctx) => homeEventsCase(
      { HomeEvents: load('HomeEvents'), TodoItem: load('TodoModel').TodoItem }, ctx),
  },
  {
    key: 'ReconcileSettings.ets',
    deps: [],
    sources: [
      [SOURCE.reconcileSettings, 'ReconcileSettings.ts', []],
    ],
    note: '导出常量/默认值、间隔预设/补入/标签、后台实际周期 ≥20 分钟',
    suite: (load, ctx) => reconcileSettingsCase(load('ReconcileSettings'), ctx),
  },
  {
    key: 'ReconcileNotifyModel.ets',
    deps: ['ReconcileModel', 'TodoModel'],
    sources: [
      [SOURCE.reconcileNotify, 'ReconcileNotifyModel.ts', [["from './ReconcileModel'", "from './ReconcileModel.ts'"]]],
      [SOURCE.reconcileModel, 'ReconcileModel.ts', [
        ["from '../theme/Theme'", "from './ThemeStub.ts'"],
        ["from './TodoModel'", "from './TodoModel.ts'"],
      ]],
      [SOURCE.todoModel, 'TodoModel.ts', []],
    ],
    note: '通知标题/正文（前 5 条 + 剩余条数 + 末行）、开关/权限/运行/差异门槛；Theme 仅用空常量桩',
    suite: (load, ctx) => reconcileNotifyCase(
      load('ReconcileNotifyModel'), load('ReconcileModel'), ctx),
  },
  {
    key: 'SyncModels.ets',
    deps: [],
    sources: [
      [SOURCE.syncModels, 'SyncModels.ts', [
        ["import { cryptoFramework } from '@kit.CryptoArchitectureKit';", "const cryptoFramework: any = {};"],
        ["import { util } from '@kit.ArkTS';", "const util: any = { TextEncoder: class { encodeInto(s: string): Uint8Array { return new globalThis.TextEncoder().encode(s); } }, TextDecoder: { create: (): any => ({ decodeToString: (b: Uint8Array): string => new globalThis.TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(b) }) }, Type: { BASIC_URL_SAFE: 1 }, Base64Helper: class { encodeToStringSync(): string { return ''; } decodeSync(): Uint8Array { return new Uint8Array(0); } } };"],
      ]],
    ],
    note: '校验放开 bellnote+allDay、墓碑保留 allDay、forLedger 带 allDay',
    suite: (load, ctx) => syncAllDayCases(load, ctx),
  },
  {
    key: 'SpaceDoc.ets',
    deps: ['SyncModels'],
    sources: [
      [SOURCE.spaceDoc, 'SpaceDoc.ts', [["from './SyncModels'", "from './SyncModels.ts'"]]],
      [SOURCE.syncModels, 'SyncModels.ts', [
        ["import { cryptoFramework } from '@kit.CryptoArchitectureKit';", "const cryptoFramework: any = {};"],
        ["import { util } from '@kit.ArkTS';", "const util: any = { TextEncoder: class { encodeInto(s: string): Uint8Array { return new globalThis.TextEncoder().encode(s); } }, TextDecoder: { create: (): any => ({ decodeToString: (b: Uint8Array): string => new globalThis.TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(b) }) }, Type: { BASIC_URL_SAFE: 1 }, Base64Helper: class { encodeToStringSync(): string { return ''; } decodeSync(): Uint8Array { return new Uint8Array(0); } } };"],
      ]],
    ],
    note: '能力位编解码/缺列按旧版、旧版在场暂缓全天、旧发布者降级',
    suite: (load, ctx) => syncAllDayCases(load, ctx),
  },
  {
    key: 'SyncCodec.ets',
    deps: ['SyncModels', 'SyncMath', 'SpaceDoc'],
    sources: [
      [SOURCE.syncCodec, 'SyncCodec.ts', [
        ["from './SyncModels'", "from './SyncModels.ts'"],
        ["from './SyncMath'", "from './SyncMath.ts'"],
        ["from './SpaceDoc'", "from './SpaceDoc.ts'"],
        ["import { hilog } from '@kit.PerformanceAnalysisKit';", "const hilog: any = { info: () => {}, error: () => {}, warn: () => {} };"],
      ]],
      [SOURCE.syncMath, 'SyncMath.ts', [
        ["import { cryptoFramework } from '@kit.CryptoArchitectureKit';", "const cryptoFramework: any = {};"],
        ["from './SyncModels'", "from './SyncModels.ts'"],
      ]],
      [SOURCE.spaceDoc, 'SpaceDoc.ts', [["from './SyncModels'", "from './SyncModels.ts'"]]],
      [SOURCE.syncModels, 'SyncModels.ts', [
        ["import { cryptoFramework } from '@kit.CryptoArchitectureKit';", "const cryptoFramework: any = {};"],
        ["import { util } from '@kit.ArkTS';", "const util: any = { TextEncoder: class { encodeInto(s: string): Uint8Array { return new globalThis.TextEncoder().encode(s); } }, TextDecoder: { create: (): any => ({ decodeToString: (b: Uint8Array): string => new globalThis.TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(b) }) }, Type: { BASIC_URL_SAFE: 1 }, Base64Helper: class { encodeToStringSync(): string { return ''; } decodeSync(): Uint8Array { return new Uint8Array(0); } } };"],
      ]],
    ],
    note: 'bellnote+allDay 快照 v2 往返、定点仍 v1、旧版不遇 bad-kind',
    suite: (load, ctx) => syncAllDayCases(load, ctx),
  },
  {
    key: 'UiState.ets',
    deps: [],
    sources: [
      [SOURCE.uiState, 'UiState.ts', []],
    ],
    note: '真实 UiState 实例：editAllDay 默认 false/往返；追加以 Index.ets 真实源码驱动的 stash→restore 旋转往返与各重置点接线（静态抽取，不是 ArkUI 执行）',
    suite: (load, ctx) => uiStateCases(load, ctx),
  },
  {
    key: 'PendingReplaceModel.ets',
    deps: [],
    sources: [
      [SOURCE.pendingReplaceModel, 'PendingReplaceModel.ts', []],
    ],
    note: 'pending 三态解析（坏 JSON/非数组不当空）、remove/update 读失败不调用 save、save 失败不吞；CalendarStore 接线静态断言',
    suite: (load, ctx) => pendingReplaceCases(load, ctx),
  },
  {
    key: 'TodoModel.ets',
    deps: [],
    sources: [
      [SOURCE.todoModel, 'TodoModel.ts', []],
    ],
    note: '编辑时长决策：已有未改保留（多日全天 2880/4320）、改过仍 5..1440、新建仍上限；全天整天口径；Index 接线为源码静态断言',
    suite: (load, ctx) => editDurationCases(load, ctx),
  },
  {
    key: 'NtfyMergeModel.ets',
    deps: [],
    sources: [
      [SOURCE.ntfyMergeModel, 'NtfyMergeModel.ts', []],
    ],
    note: 'ntfy 命中已有待办：更新重复沿用已有、same 按实际写入比较；NtfyReceive 接线为源码静态断言',
    suite: (load, ctx) => ntfyMergeCases(load('NtfyMergeModel'), ctx),
  },
  {
    key: 'TodoLedger.ets',
    deps: ['ReconcileModel', 'TodoModel'],
    sources: [
      [SOURCE.reconcileModel, 'ReconcileModel.ts', [
        ["from '../theme/Theme'", "from './ThemeStub.ts'"],
        ["from './TodoModel'", "from './TodoModel.ts'"],
      ]],
      [SOURCE.todoModel, 'TodoModel.ts', []],
      [SOURCE.todoLedger, 'TodoLedger.ts', [
        ["import { preferences } from '@kit.ArkData';",
          "const preferences: any = { getPreferences: async (ctx: any, o: any): Promise<any> => (globalThis as any).__bnPrefsImpl(ctx, o) };"],
        ["import { common } from '@kit.AbilityKit';", "const common: any = {};"],
        ["import { hilog } from '@kit.PerformanceAnalysisKit';",
          "const hilog: any = { info: () => {}, error: () => {}, warn: () => {} };"],
        ["from '../model/ReconcileModel'", "from './ReconcileModel.ts'"],
        ["from '../model/TodoModel'", "from './TodoModel.ts'"],
      ]],
    ],
    note: '真实 TodoLedger.loadLedger/saveLedger/recordLedgerNew 用假偏好执行（旧格式缺 allDay→未知、坏类型整份失败、读失败 null、未知不落盘 allDay）+ ReconcileModel 的 allDay 回填/差异/修复决策；ReconcileEngine/CalendarStore 接线为源码静态断言',
    suite: (load, ctx) => ledgerAllDayCases(load, ctx),
  },
  {
    key: 'TodoPendingModel.ets',
    deps: ['TodoModel'],
    sources: [
      [SOURCE.todoPendingModel, 'TodoPendingModel.ts', [["from '../model/TodoModel'", "from './TodoModel.ts'"]]],
      [SOURCE.todoModel, 'TodoModel.ts', []],
    ],
    note: '4b pending item allDay：缺省兼容/true/false 通过，字符串/数字/null 拒绝、坏字段仍拒绝；TodoOps 整份 null 接线为静态断言',
    suite: (load, ctx) => todoPendingCases(load, ctx),
  },
  {
    key: 'TargetCalendarModel.ets',
    deps: [],
    sources: [
      [SOURCE.targetCalendarModel, 'TargetCalendarModel.ts', []],
    ],
    note: '4e 目标偏好解析：-1 非法、0/缺省未设置、正数正常；4d 体检按真实目标判定/读失败不回落/丢失提示重选、引导读真实日历名为源码静态断言',
    suite: (load, ctx) => targetCalendarCases(load, ctx),
  },
  {
    key: 'GuardModel.ets',
    deps: ['SyncModels'],
    sources: [
      [SOURCE.guardModel, 'GuardModel.ts', [["from './SyncModels'", "from './SyncModels.ts'"]]],
      [SOURCE.syncModels, 'SyncModels.ts', [
        ["import { cryptoFramework } from '@kit.CryptoArchitectureKit';", "const cryptoFramework: any = {};"],
        ["import { util } from '@kit.ArkTS';", "const util: any = { TextEncoder: class { encodeInto(s: string): Uint8Array { return new globalThis.TextEncoder().encode(s); } }, TextDecoder: { create: (): any => ({ decodeToString: (b: Uint8Array): string => new globalThis.TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(b) }) }, Type: { BASIC_URL_SAFE: 1 }, Base64Helper: class { encodeToStringSync(): string { return ''; } decodeSync(): Uint8Array { return new Uint8Array(0); } } };"],
      ]],
    ],
    note: 'SyncGuard 重建 TodoContent：allDay=true/false 复制、缺省/坏值按 false 不抛、其它字段不变；接线为源码静态断言',
    suite: (load, ctx) => guardModelCases(load, ctx),
  },
];

let exitCode = 0;
let cleanupOk = true;

console.log('== 鸿蒙纯逻辑 .ets 实跑核对（Node 类型剥离；不是 ArkTS 单测、不是真机） ==');
console.log('Node: ' + process.version);
console.log('仓库: ' + repo);
console.log('临时目录: ' + runDir + (keepTemp ? '（--keep-temp，结束后保留）' : '（结束后自动删除）'));

try {
  mkdirSync(srcDir, { recursive: true });
  writeFileSync(join(runDir, 'package.json'), '{"type":"module"}\n', 'utf8');

  // 常量桩：ReconcileModel 只在 diffInk/diffColor 里用 T，本核对不调用那两个函数。
  writeFileSync(join(srcDir, 'ThemeStub.ts'), 'export const T = {};\n', 'utf8');

  // 去重复制：同一依赖（TodoModel / ReconcileModel）只复制一次。
  const copied = new Map();
  const outNameToKey = {
    'QuickParse.ts': 'QuickParse',
    'HomeEvents.ts': 'HomeEvents',
    'ReconcileSettings.ts': 'ReconcileSettings',
    'ReconcileNotifyModel.ts': 'ReconcileNotifyModel',
    'TodoModel.ts': 'TodoModel',
    'ReconcileModel.ts': 'ReconcileModel',
    'SyncModels.ts': 'SyncModels',
    'SyncMath.ts': 'SyncMath',
    'SpaceDoc.ts': 'SpaceDoc',
    'SyncCodec.ts': 'SyncCodec',
    'UiState.ts': 'UiState',
    'PendingReplaceModel.ts': 'PendingReplaceModel',
    'NtfyMergeModel.ts': 'NtfyMergeModel',
    'TodoLedger.ts': 'TodoLedger',
    'TodoPendingModel.ts': 'TodoPendingModel',
    'TargetCalendarModel.ts': 'TargetCalendarModel',
    'GuardModel.ts': 'GuardModel',
  };
  const loaded = {};
  const loadErrors = {};

  console.log('读取仓库真实源文件 → 复制到临时目录（只改 import 路径，不改逻辑）：');
  for (const mod of MODULES) {
    for (const [relSource, outName, rewrites] of mod.sources) {
      if (copied.has(outName)) {
        continue;
      }
      const info = copyTransformed(relSource, outName, rewrites);
      copied.set(outName, info);
      console.log('  ' + relSource + '  sha256=' + info.sha256.slice(0, 16) + '…  ' + info.lines +
        ' 行  导入改写 ' + info.rewrites + ' 处 → ' + outName);
    }
  }

  for (const [outName, key] of Object.entries(outNameToKey)) {
    try {
      loaded[key] = await import(pathToFileURL(join(srcDir, outName)).href);
    } catch (e) {
      loadErrors[key] = e;
    }
  }
  const results = [];
  for (const mod of MODULES) {
    const checker = makeChecker(mod.key);
    let unrun = null;
    if (loadErrors[mod.key]) {
      unrun = '导入失败：' + errText(loadErrors[mod.key]);
    }
    if (unrun === null) {
      for (const dep of mod.deps) {
        if (loadErrors[dep]) {
          unrun = '依赖 ' + dep + ' 导入失败：' + errText(loadErrors[dep]);
          break;
        }
      }
    }
    if (unrun === null) {
      try {
        await mod.suite((name) => loaded[name], checker);
      } catch (e) {
        unrun = '用例执行中断：' + errText(e);
      }
    }
    const total = checker.state.passed + checker.state.failed.length;
    const result = {
      key: mod.key,
      status: unrun !== null ? 'unrun' : (checker.state.failed.length > 0 ? 'fail' : 'pass'),
      passed: checker.state.passed,
      total: total,
      failed: checker.state.failed,
      unrun: unrun,
      note: mod.note,
    };
    results.push(result);
    if (result.status === 'pass') {
      console.log('[' + mod.key + '] PASS ' + result.passed + '/' + result.total + '  （' + mod.note + '）');
    } else if (result.status === 'fail') {
      console.log('[' + mod.key + '] FAIL ' + result.passed + '/' + result.total + '  （' + mod.note + '）');
      for (const line of result.failed) {
        console.log('  ' + line);
      }
    } else {
      console.log('[' + mod.key + '] 跑不动：' + unrun + '  （已通过 ' + result.passed + ' 条，不计为 PASS）');
    }
  }

  console.log('== 汇总 ==');
  let sumPassed = 0;
  let sumTotal = 0;
  for (const r of results) {
    const width = 26;
    const pad = r.key.length < width ? r.key + ' '.repeat(width - r.key.length) : r.key;
    if (r.status === 'unrun') {
      console.log('  ' + pad + ' 跑不动：' + r.unrun);
    } else {
      console.log('  ' + pad + ' PASS ' + r.passed + '/' + r.total);
      sumPassed += r.passed;
      sumTotal += r.total;
    }
  }
  console.log('  合计 PASS ' + sumPassed + '/' + sumTotal);
  for (const r of results) {
    if (r.status !== 'pass') {
      exitCode = 1;
    }
  }
  if (sumTotal === 0) {
    exitCode = 1;
  }
} catch (e) {
  console.log('运行失败（复制/准备阶段）：' + (e && e.stack ? e.stack : String(e)));
  exitCode = 1;
} finally {
  if (!keepTemp) {
    try {
      rmSync(runDir, { recursive: true, force: true });
    } catch (e) {
      cleanupOk = false;
      console.log('临时目录清理失败：' + errText(e));
    }
  }
  const stillThere = existsSync(runDir);
  if (!keepTemp && stillThere) {
    cleanupOk = false;
  }
  console.log('临时目录' + (keepTemp ? '保留' : (stillThere ? '仍在（清理失败）' : '已清理')) + '：' + runDir);
  if (!cleanupOk) {
    exitCode = 1;
  }
}

process.exitCode = exitCode;
