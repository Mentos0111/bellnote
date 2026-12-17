"""备份组纯逻辑核对（Python 镜像，不是编译后的 ArkTS 单测）。

依据 Android 3.22.0：
  - app/src/main/java/com/bellnote/util/ConfigCode.kt
  - app/src/main/java/com/bellnote/util/IcsExport.kt
  - app/src/main/java/com/bellnote/util/LedgerBackup.kt
并对照 harmony/evidence 里 2026-12-17 真机导出的假数据文件（470/473）与独立算出的期望值（470b/473b）。

运行：.\\tools\\py.cmd harmony\\scripts\\backup_logic_check.py
"""
import base64
import binascii
import json
import os
import re
import sys
import zlib
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
EV = os.path.join(HERE, '..', 'evidence')

passed = 0
failed = []


def check(name, cond):
    global passed
    if cond:
        passed += 1
    else:
        failed.append(name)
        print('FAIL', name)


# ---------------- ConfigCode (ConfigCode.kt) ----------------
SEP = '\x01'


def crc_short(b: bytes) -> str:
    return ('%08x' % (zlib.crc32(b) & 0xffffffff))[-4:]


def config_encode(theme: str, topic: str) -> str:
    body = ('v=1' + SEP + 't=' + theme.replace(SEP, ' ').strip() + SEP + 'n=' + topic.replace(SEP, ' ').strip()).encode('utf-8')
    return 'BN1.' + crc_short(body) + '.' + base64.urlsafe_b64encode(body).decode('ascii').rstrip('=')


def config_decode(raw: str):
    text = re.sub(r'[ \t\n\r\f\v]+', '', raw)
    if not text:
        return None, '先把配置码粘贴进来'
    if not text.lower().startswith('bn1.'):
        return None, '这不像 Bellnote 配置码：应该以 BN1. 开头'
    parts = text.split('.')
    if len(parts) != 3:
        return None, '配置码格式不对：中间少了分隔符或复制不全'
    checksum = parts[1].lower()
    try:
        b = base64.urlsafe_b64decode(parts[2] + '=' * (-len(parts[2]) % 4))
    except (binascii.Error, ValueError):
        return None, '配置码里的内容读不出来，可能复制时少了一段'
    if crc_short(b) != checksum:
        return None, '配置码校验没过：转发时可能少了字符，让对方重新复制一遍'
    fields = b.decode('utf-8', errors='replace').split(SEP)
    m = {}
    for f in fields:
        at = f.find('=')
        if at > 0:
            m[f[:at]] = f[at + 1:]
    if m.get('v') != '1':
        return None, '这串配置码是更新版本 App 生成的，先升级 Bellnote'
    theme = m.get('t', '').strip()
    topic = m.get('n', '').strip()
    if not theme and not topic:
        return None, '配置码里没有可导入的设置'
    if not theme:
        return None, '配置码里没有配色，请对方重新生成'
    return (theme, topic), ''


# Android ConfigCodeTest 的已知期望码（独立算出的固定向量）
vectors = {}
with open(os.path.join(EV, '460_backup_config_vectors.txt'), encoding='utf-8') as f:
    for line in f:
        if line.strip():
            t, n, c = line.rstrip('\n').split('|')
            vectors[(t, n)] = c
for (t, n), c in vectors.items():
    check(f'config encode {t}/{n}', config_encode(t, n) == c)
check('config sakura/todo-abc-123 vector', vectors[('sakura', 'todo-abc-123')] == 'BN1.6d4f.dj0xAXQ9c2FrdXJhAW49dG9kby1hYmMtMTIz')
check('config ink/empty vector', vectors[('ink', '')] == 'BN1.c56e.dj0xAXQ9aW5rAW49')

for theme, topic in [('sakura', 'todo-abc-123'), ('pink', 'x'), ('teal', 'todo-1'), ('sakura', ''),
                     ('ink', ''), ('teal', ''), ('indigo', ''), ('sand', ''),
                     ('sand', 'bellnote-test-topic-fake')]:
    c = config_encode(theme, topic)
    got, err = config_decode(c)
    check(f'roundtrip {theme}/{topic}', got == (theme, topic) and err == '')

c = config_encode('teal', 'todo-1')
messy = '  ' + '\n'.join(c[i:i + 10] for i in range(0, len(c), 10)) + '  '
check('whitespace tolerated', config_decode(messy)[0] == ('teal', 'todo-1'))
check('truncated rejected', '校验' in config_decode(config_encode('sakura', 'todo-abc')[:-1])[1])
check('not a code rejected', config_decode('BN2.aaaa.bbbb')[0] is None)
check('empty input says paste', '粘贴' in config_decode('   ')[1])
check('garbage rejected', config_decode('BN1.1234.@@@@@')[0] is None)
check('empty theme rejected', '配色' in config_decode(config_encode('', 'todo-abc'))[1])
check('only topic rejected', config_decode(config_encode('', 'todo-abc'))[0] is None)
check('prefix case-insensitive', config_decode(config_encode('ink', '').replace('BN1.', 'bn1.'))[0] == ('ink', ''))

# ---------------- IcsExport / LedgerBackup 期望（对照真机导出文件） ----------------
items = [
    {
        'id': 9001,
        'title': '备份自测-假数据A,含;分号\\反斜杠',
        'startMillis': int(datetime(2026, 12, 18, 2, 30, 0, tzinfo=timezone.utc).timestamp() * 1000),
        'durationMinutes': 45,
        'note': '第一行\n第二行, 含;分号\\反斜杠',
        'repeat': '每天',
        'eventId': '900001',
        'source': 'manual',
    },
    {
        'id': 9002,
        'title': '备份自测-假数据B"引号"',
        'startMillis': int(datetime(2026, 12, 18, 6, 0, 0, tzinfo=timezone.utc).timestamp() * 1000),
        'durationMinutes': 60,
        'note': '',
        'repeat': '不重复',
        'eventId': '',
        'source': 'baseline',
    },
]


def ics_escape(raw: str) -> str:
    return (raw.replace('\\', '\\\\').replace(';', '\\;').replace(',', '\\,')
            .replace('\r\n', '\\n').replace('\n', '\\n'))


def ics_stamp(ms: int) -> str:
    return datetime.fromtimestamp(ms / 1000, tz=timezone.utc).strftime('%Y%m%dT%H%M%SZ')


RR = {'每天': 'FREQ=DAILY', '每周': 'FREQ=WEEKLY', '每月': 'FREQ=MONTHLY', '每年': 'FREQ=YEARLY'}
NAME = {'不重复': 'NONE', '每天': 'DAILY', '每周': 'WEEKLY', '每月': 'MONTHLY', '每年': 'YEARLY'}


def build_ics(rows, now):
    out = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Bellnote//Todo export//CN', 'CALSCALE:GREGORIAN',
           'X-WR-CALNAME:Bellnote 待办']
    for it in rows:
        end = it['startMillis'] + it['durationMinutes'] * 60000
        out += ['BEGIN:VEVENT', f"UID:bellnote-{it['id']}-{it['startMillis']}@local",
                'DTSTAMP:' + ics_stamp(now), 'DTSTART:' + ics_stamp(it['startMillis']),
                'DTEND:' + ics_stamp(end), 'SUMMARY:' + ics_escape(it['title'])]
        if it['note'].strip():
            out.append('DESCRIPTION:' + ics_escape(it['note']))
        if it['repeat'] in RR:
            out.append('RRULE:' + RR[it['repeat']])
        out.append('END:VEVENT')
    out.append('END:VCALENDAR')
    return '\r\n'.join(out) + '\r\n'


def quote(s: str) -> str:
    o = '"'
    for c in s:
        if c == '"':
            o += '\\"'
        elif c == '\\':
            o += '\\\\'
        elif c == '\n':
            o += '\\n'
        elif c == '\r':
            o += '\\r'
        elif c == '\t':
            o += '\\t'
        elif ord(c) < 32:
            o += '\\u%04x' % ord(c)
        else:
            o += c
    return o + '"'


def build_json(rows, now):
    j = '{\n  "app": "bellnote",\n  "exported_at": %d,\n  "count": %d,\n  "items": [\n' % (now, len(rows))
    for i, it in enumerate(rows):
        eid = it['eventId'].strip()
        eid_out = str(int(eid)) if eid and eid.lstrip('-').isdigit() else '0'
        j += '    {'
        j += '"title": ' + quote(it['title']) + ', '
        j += '"start_millis": %d, ' % it['startMillis']
        j += '"duration_minutes": %d, ' % it['durationMinutes']
        j += '"repeat": ' + quote(NAME.get(it['repeat'], 'NONE')) + ', '
        j += '"source": ' + quote(it['source']) + ', '
        j += '"event_id": ' + eid_out + ', '
        j += '"note": ' + (quote(it['note']) if it['note'] else 'null')
        j += '}'
        if i != len(rows) - 1:
            j += ','
        j += '\n'
    j += '  ]\n}\n'
    return j


# 1) 期望文件 vs 用固定 now 独立算出的内容
with open(os.path.join(EV, '470b_backup_ics_expected.ics'), 'rb') as f:
    expected_ics = f.read().decode('utf-8')
with open(os.path.join(EV, '473b_backup_ledger_expected.json'), 'rb') as f:
    expected_json = f.read().decode('utf-8')
NOW = 1797514500000
check('expected ics self-consistent', build_ics(items, NOW) == expected_ics)
check('expected json self-consistent', build_json(items, NOW) == expected_json)
check('ics CRLF line endings', expected_ics.count('\r\n') == expected_ics.count('\n') and expected_ics.endswith('\r\n'))
check('ics escape order', 'SUMMARY:备份自测-假数据A\\,含\\;分号\\\\反斜杠\r\n' in expected_ics)
check('ics no RRULE for NONE', expected_ics.count('RRULE:') == 1 and 'RRULE:FREQ=DAILY\r\n' in expected_ics)
check('ics no DESCRIPTION for empty note', 'DESCRIPTION:null' not in expected_ics and expected_ics.count('DESCRIPTION:') == 1)
check('ics UTC', 'DTSTART:20261218T023000Z' in expected_ics and 'DTEND:20261218T031500Z' in expected_ics)

# 2) 真机导出的文件：除时间戳（now / exported_at）外逐字节与期望一致
with open(os.path.join(EV, '470_backup_ics_export_data.ics'), 'rb') as f:
    actual_ics = f.read().decode('utf-8')
m = re.search(r'DTSTAMP:(\d{8}T\d{6}Z)', actual_ics)
check('device ics has DTSTAMP', m is not None)
if m:
    dt = datetime.strptime(m.group(1), '%Y%m%dT%H%M%SZ').replace(tzinfo=timezone.utc)
    actual_now = int(dt.timestamp() * 1000)
    check('device ics equals expected with its own DTSTAMP (byte-exact)',
          actual_ics == build_ics(items, actual_now))
    check('device ics size 589', len(actual_ics.encode('utf-8')) == 589)

with open(os.path.join(EV, '473_backup_ledger_export_data.json'), 'rb') as f:
    actual_json = f.read().decode('utf-8')
mm = re.search(r'"exported_at": (\d+),', actual_json)
check('device json has exported_at', mm is not None)
if mm:
    check('device json equals expected with its own exported_at (byte-exact)',
          actual_json == build_json(items, int(mm.group(1))))
    check('device json parses & count=2', json.loads(actual_json)['count'] == 2)
    check('device json size 496', len(actual_json.encode('utf-8')) == 496)
    check('device json note null for empty', '"note": null}' in actual_json)
    check('device json repeat enum names', '"repeat": "DAILY"' in actual_json and '"repeat": "NONE"' in actual_json)

with open(os.path.join(EV, '467_backup_ledger_empty_export.json'), 'rb') as f:
    empty = f.read().decode('utf-8')
check('empty ledger json is count 0 items [] shape',
      re.sub(r'"exported_at": \d+', '"exported_at": X', empty) ==
      re.sub(r'"exported_at": \d+', '"exported_at": X', build_json([], NOW)) and json.loads(empty)['items'] == [])
check('empty ledger json size 88', len(empty.encode('utf-8')) == 88)

print(f'PASS {passed}/{passed + len(failed)}')
if failed:
    print('FAILED:', failed)
    sys.exit(1)
