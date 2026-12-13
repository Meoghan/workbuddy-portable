#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""wb-watchdog - WorkBuddy 换路熔断器（纯判定，无界面）。

只做一件事：判断当前任务是不是「长时间没进展 / 同一方法反复失败」，
是就给出退出码，让调用方立刻换方法。不画面板、不开窗口、不写状态栏。

分级（依据 wb-progress / wb-run 写下的 progress.json）：
    0  正常
    1  偏慢        idle >= 30s
    2  建议换路    idle >= 90s，或某方法失败 >= 2 次且从未成功
    3  卡死        idle >= 300s，或工作进程已退出而任务仍 running
    4  没有任务

用法
----
    python bin/wb-watchdog.py check          # 打印一行结论，退出码见上
    python bin/wb-watchdog.py check --quiet  # 只给退出码，脚本用
    python bin/wb-watchdog.py tail -n 12     # 历史事件

退出码 2 或 3 时禁止第三次重试同一方法，立即切备用路径。
"""
import argparse
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
# 兼容半扁平化残留：脚本曾在 <根>\app\bin 时 ROOT 会多一层
if os.path.basename(ROOT).lower() == 'app':
    ROOT = os.path.dirname(ROOT)

WARN = 30.0
SLOW = 90.0
DEAD = 300.0
LONG_TASK = 1200.0        # 单任务总时长告警线（20 分钟）
FAIL_LIMIT = 2
STALE = 600.0             # 任务记录超过 10 分钟没更新视为过期

LEVELS = {0: '正常', 1: '偏慢', 2: '建议换路', 3: '卡死', 4: '没有任务'}


def _newest_under(path, depth=2):
    """目录下（最多 depth 层）最新文件的 mtime，当作「真的在干活」的心跳。"""
    newest = 0.0
    if not os.path.isdir(path):
        return newest
    try:
        names = os.listdir(path)
    except OSError:
        return newest
    for n in names:
        sub = os.path.join(path, n)
        try:
            if os.path.isdir(sub):
                if depth > 1:
                    newest = max(newest, _newest_under(sub, depth - 1))
            else:
                newest = max(newest, os.path.getmtime(sub))
        except OSError:
            pass
    return newest


def _pick_data_dir():
    """挑出「真正在用」的数据目录。

    扁平化只做了一半时同级会同时存在 <根>\\.workbuddy 与 <根>\\app\\.workbuddy，
    盯错那个就永远读不到活心跳。判定依据：谁的 projects 最新。
    """
    cands = [os.path.join(ROOT, '.workbuddy'),
             os.path.join(ROOT, 'app', '.workbuddy')]
    best, best_t = None, -1.0
    for c in cands:
        t = _newest_under(os.path.join(c, 'projects'))
        if t > best_t:
            best, best_t = c, t
    return best or cands[0]


DATA_DIR = _pick_data_dir()
STATE_DIR = os.path.join(DATA_DIR, 'watchdog')
STATE_FILE = os.path.join(STATE_DIR, 'progress.json')
EVENT_LOG = os.path.join(STATE_DIR, 'events.log')

_ACT = {'t': 0.0, 'v': None}


def _activity_idle():
    """距最近一次真实文件写入过了多少秒（3 秒缓存）。"""
    now = time.time()
    if now - _ACT['t'] < 3.0:
        return _ACT['v']
    newest = max(_newest_under(os.path.join(DATA_DIR, 'projects')),
                 _newest_under(os.path.join(DATA_DIR, 'sessions'), 1))
    v = None if not newest else max(0.0, now - newest)
    _ACT['t'] = now
    _ACT['v'] = v
    return v


def _fmt_dur(sec):
    if sec is None:
        return '—'
    sec = int(max(0, sec))
    if sec < 60:
        return '%d 秒' % sec
    if sec < 3600:
        return '%d 分 %d 秒' % (sec // 60, sec % 60)
    return '%d 时 %d 分' % (sec // 3600, (sec % 3600) // 60)


def _load():
    try:
        with open(STATE_FILE, 'r', encoding='utf-8') as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def _pid_alive(pid):
    if not pid:
        return None
    try:
        os.kill(int(pid), 0)
        return True
    except PermissionError:
        return True
    except OSError:
        return False
    except Exception:
        return None


def _blocked(st):
    out = []
    for name, rec in (st.get('methods') or {}).items():
        if rec.get('fail', 0) >= FAIL_LIMIT and rec.get('ok', 0) == 0:
            out.append(name)
    return out


def assess(st=None):
    """返回 (level, headline, detail_lines, idle, elapsed)。"""
    if st is None:
        st = _load()
    if st:
        age = time.time() - float(st.get('updated_at') or 0)
        if age > STALE:
            st = None
    if not st:
        act = _activity_idle()
        if act is not None and act < 90:
            return (0, '执行中（%.0f 秒前有新写入）' % act,
                    ['没有任务记录，按会话文件活动判定'], act, 0.0)
        return (4, '空闲', ['没有进行中的任务（%s）'
                            % ('最近活动 %s 前' % _fmt_dur(act)
                               if act is not None else '无活动记录')], 0.0, 0.0)

    now = time.time()
    idle = now - float(st.get('updated_at') or now)
    elapsed = now - float(st.get('started_at') or now)
    status = st.get('status', 'running')
    watch_pid = st.get('watch_pid') or 0
    alive = _pid_alive(watch_pid) if watch_pid else None

    detail = []
    if status in ('done', 'failed'):
        return 0, '任务已%s（总耗时 %s）' % (
            '完成' if status == 'done' else '标记失败', _fmt_dur(elapsed)), detail, idle, elapsed

    if idle >= DEAD:
        lvl, head = 3, '超过 %.0f 秒没有任何进展，判定卡死' % idle
    elif idle >= SLOW:
        lvl, head = 2, '已 %.0f 秒没进展，建议换方法' % idle
    elif idle >= WARN:
        lvl, head = 1, '已 %.0f 秒没进展，偏慢'
    else:
        lvl, head = 0, '正常推进中'

    if watch_pid and alive is False and lvl >= 1:
        lvl = 3
        head = '工作进程 %s 已退出，但任务仍是 running（判定卡死/崩溃）' % watch_pid
        detail.append('pid=%s 已不存在' % watch_pid)

    blocked = _blocked(st)
    if blocked:
        detail.append('熔断: %s 失败 %d 次未成功，禁止再试'
                      % ('/'.join(blocked), FAIL_LIMIT))
        if lvl < 2:
            lvl = 2
            head = '有方法已熔断，必须换路'

    if elapsed >= LONG_TASK and int(st.get('percent', 0)) < 100:
        detail.append('总耗时已 %s，若这一步不是必需的，换更短的路径' % _fmt_dur(elapsed))
        if lvl < 1:
            lvl = 1
            head = '整体偏慢：已 %s 仍在「%s」' % (_fmt_dur(elapsed), st.get('stage', ''))

    if st.get('plan_b'):
        detail.append('备用路径: ' + st['plan_b'])
    return lvl, head, detail, idle, elapsed


# ----------------------------------------------------------------------------
# 子命令
# ----------------------------------------------------------------------------

def cmd_check(a):
    lvl, head, detail, _idle, _el = assess()
    if not a.quiet:
        print('%d\t%s\t%s' % (lvl, LEVELS.get(lvl, '?'), head))
        for d in detail:
            print('    ' + d)
    return lvl


cmd_once = cmd_check


def cmd_tail(a):
    if not os.path.exists(EVENT_LOG):
        print('（还没有事件）')
        return 0
    try:
        with open(EVENT_LOG, 'r', encoding='utf-8', errors='replace') as fh:
            lines = fh.readlines()
    except OSError as e:
        print('读不到事件日志: %s' % e)
        return 1
    for ln in lines[-a.n:]:
        print(ln.rstrip('\n'))
    return 0


def build_parser():
    p = argparse.ArgumentParser(
        prog='wb-watchdog', description='WorkBuddy 换路熔断器（无界面）')
    sub = p.add_subparsers(dest='cmd')

    s = sub.add_parser('check', help='检查一次，退出码即结论')
    s.add_argument('--quiet', action='store_true')
    s.set_defaults(func=cmd_check)

    s = sub.add_parser('once', help='同 check')
    s.set_defaults(func=cmd_check)

    s = sub.add_parser('tail', help='看最近事件')
    s.add_argument('-n', type=int, default=12)
    s.set_defaults(func=cmd_tail)
    return p


def _setup_stdout():
    """只有输出被重定向时才跟随控制台代码页。

    Windows 控制台上 sys.stdout 走 WriteConsoleW（UTF-8），reconfigure 成 cp936
    会二次编码，中文全乱。判据：GetConsoleMode 成功即为控制台，别动编码。
    """
    try:
        import ctypes
        h = ctypes.windll.kernel32.GetStdHandle(-11)
        mode = ctypes.c_uint32()
        if ctypes.windll.kernel32.GetConsoleMode(h, ctypes.byref(mode)):
            return
    except Exception:
        return
    enc = None
    try:
        import ctypes
        cp = ctypes.windll.kernel32.GetConsoleOutputCP()
        if cp:
            enc = 'cp%d' % cp
    except Exception:
        pass
    if not enc:
        return
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding=enc, errors='replace')
        except (AttributeError, OSError, ValueError, LookupError):
            pass


def main(argv=None):
    _setup_stdout()
    a = build_parser().parse_args(argv)
    if not getattr(a, 'func', None):
        build_parser().print_help()
        return 1
    return a.func(a)


if __name__ == '__main__':
    sys.exit(main())
