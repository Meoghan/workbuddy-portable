#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""wb-run.py — 带自动上报 + 熔断的命令包装器。

解决的问题：上一轮任务在同一个删除动作上反复试了 4 种方法、烧掉一小时。
靠人记住"别重试"不可靠，所以把纪律做成机制：

  · 命令跑起来就自动 start/step/beat，进度面板不用人喂
  · 同一 label 失败满 2 次且从未成功 -> 直接拒绝执行，退出码 2
  · 超时 -> 杀进程并记一次失败，退出码 3
  · 失败达到熔断线 -> 退出码 2，提示必须换方法

用法：
  python bin\\wb-run.py --task "整理根目录" --label "robocopy /MIR" -- robocopy A B /MIR
  python bin\\wb-run.py --task "..." --label "x" --timeout 120 -- some.exe args

退出码：0 成功 / 2 熔断（拒绝或刚达线）/ 3 超时 / 其他为命令自身退出码
"""

import argparse
import json
import os
import queue
import shutil
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if os.path.basename(ROOT).lower() == 'app':      # 兼容脚本还在 app\bin 时的旧布局
    ROOT = os.path.dirname(ROOT)


def _newest_under(path, depth=2):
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
    """与 wb-watchdog 同一套判据：谁的 projects 最新就是活库。"""
    cands = [os.path.join(ROOT, '.workbuddy'),
             os.path.join(ROOT, 'app', '.workbuddy')]
    best, best_t = None, -1.0
    for c in cands:
        t = _newest_under(os.path.join(c, 'projects'))
        if t > best_t:
            best, best_t = c, t
    return best or cands[0]


STATE_DIR = os.path.join(_pick_data_dir(), 'watchdog')
STATE_FILE = os.path.join(STATE_DIR, 'progress.json')
EVENT_FILE = os.path.join(STATE_DIR, 'events.log')
FAIL_LIMIT = 2


def _stdout_cp():
    if os.name != 'nt':
        return
    try:
        import ctypes
        cp = ctypes.windll.kernel32.GetConsoleOutputCP()
    except Exception:
        cp = 936
    enc = 'cp%d' % cp if cp else 'utf-8'
    for s in (sys.stdout, sys.stderr):
        try:
            s.reconfigure(encoding=enc, errors='replace')
        except (AttributeError, OSError, ValueError):
            pass


def _load():
    try:
        with open(STATE_FILE, encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def _save(st):
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = STATE_FILE + '.tmp'
    try:
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump(st, f, ensure_ascii=False)
        os.replace(tmp, STATE_FILE)
    except OSError:
        pass


def _event(kind, msg):
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        with open(EVENT_FILE, 'a', encoding='utf-8') as f:
            f.write('%s  %-8s %s\n' % (time.strftime('%H:%M:%S'), kind, msg))
    except OSError:
        pass


def _method(st, label):
    return (st.get('methods') or {}).get(label) or {'fail': 0, 'ok': 0, 'note': ''}


def begin(task, total, plan_b):
    st = _load() or {}
    if not st or st.get('status') in ('done', 'failed') or not st.get('task'):
        st = {
            'task': task, 'stage': task, 'step': 0, 'total': total or 0,
            'percent': 0, 'status': 'running', 'started_at': time.time(),
            'updated_at': time.time(), 'plan_b': plan_b or '',
            'notes': [], 'stall_count': 0, 'methods': {},
        }
        _event('START', task)
        _save(st)
    return st


def touch(st, stage=None):
    st['updated_at'] = time.time()
    if stage:
        st['stage'] = stage
    if st.get('total'):
        st['percent'] = min(100, int(round(100.0 * st.get('step', 0) / st['total'])))
    _save(st)


def record_ok(st, label):
    m = _method(st, label)
    m['ok'] = int(m.get('ok', 0)) + 1
    m['note'] = 'ok @' + time.strftime('%H:%M:%S')
    st.setdefault('methods', {})[label] = m
    st['step'] = int(st.get('step', 0)) + 1
    touch(st)
    _event('OK', '%s（成功 %d 次）' % (label, m['ok']))


def record_fail(st, label, note):
    m = _method(st, label)
    m['fail'] = int(m.get('fail', 0)) + 1
    m['note'] = note
    st.setdefault('methods', {})[label] = m
    notes = st.get('notes') or []
    notes.append('%s: %s' % (label, note))
    st['notes'] = notes[-6:]
    st['stall_count'] = int(st.get('stall_count', 0)) + 1
    touch(st)
    _event('FAIL', '%s（第 %d 次）%s' % (label, m['fail'], note))
    return m


def main(argv=None):
    _stdout_cp()
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument('--task', default='')
    ap.add_argument('--total', type=int, default=0)
    ap.add_argument('--plan-b', dest='plan_b', default='')
    ap.add_argument('--label', default='')
    ap.add_argument('--timeout', type=float, default=600.0, help='0 表示不限')
    ap.add_argument('--beat', type=float, default=5.0)
    ap.add_argument('--no-step', action='store_true', help='成功后不推进步数')
    ap.add_argument('cmd', nargs=argparse.REMAINDER)
    a = ap.parse_args(argv)

    cmd = list(a.cmd)
    if cmd and cmd[0] == '--':
        cmd = cmd[1:]
    if not cmd:
        print('[wb-run] 用法: wb-run.py --task "..." -- <命令>')
        return 64
    label = a.label or os.path.basename(cmd[0])

    st = begin(a.task or label, a.total, a.plan_b)
    m = _method(st, label)
    if int(m.get('fail', 0)) >= FAIL_LIMIT and int(m.get('ok', 0)) == 0:
        print('[wb-run] 拒绝执行：方法「%s」已失败 %d 次且从未成功。' % (label, m['fail']))
        pb = st.get('plan_b') or '(未填写备用路径)'
        print('[wb-run] 换方法，不要重试。备用路径：%s' % pb)
        _event('BLOCK', '%s 已熔断，拒绝再次执行' % label)
        return 2

    touch(st, stage=label)
    t0 = time.time()
    try:
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             cwd=os.getcwd())
    except OSError as e:
        m = record_fail(st, label, 'spawn 失败: %s' % e)
        print('[wb-run] 无法启动: %s' % e)
        return 2 if m['fail'] >= FAIL_LIMIT else 1

    q = queue.Queue()

    def _reader():
        try:
            for raw in iter(p.stdout.readline, b''):
                q.put(raw)
        finally:
            q.put(None)

    threading.Thread(target=_reader, daemon=True).start()

    last_beat = 0.0
    timed_out = False
    while True:
        try:
            raw = q.get(timeout=1.0)
        except queue.Empty:
            raw = b''
        if raw is None:
            break
        if raw:
            try:
                sys.stdout.buffer.write(raw)
                sys.stdout.flush()
            except (AttributeError, OSError, ValueError):
                pass
        now = time.time()
        if now - last_beat >= max(1.0, a.beat):
            touch(st, stage='%s（%.0fs）' % (label, now - t0))
            last_beat = now
        if a.timeout and (now - t0) > a.timeout:
            timed_out = True
            try:
                p.kill()
            except OSError:
                pass
            break

    rc = p.wait()
    dur = time.time() - t0

    if timed_out:
        m = record_fail(st, label, '超时 %.0fs 被杀' % dur)
        print('\n[wb-run] 超时 %.0fs，已终止进程。' % dur)
        print('[wb-run] 换方法。备用路径：%s' % (st.get('plan_b') or '(未填写)'))
        return 3

    if rc == 0:
        if not a.no_step:
            record_ok(st, label)
        else:
            touch(st, stage='%s 完成 %.1fs' % (label, dur))
        print('\n[wb-run] OK  %.1fs  %s' % (dur, label))
        return 0

    m = record_fail(st, label, 'rc=%d %.1fs' % (rc, dur))
    print('\n[wb-run] 失败 rc=%d  %.1fs  %s（该方法已失败 %d 次）'
          % (rc, dur, label, m['fail']))
    if m['fail'] >= FAIL_LIMIT and int(m.get('ok', 0)) == 0:
        print('[wb-run] 已到熔断线，禁止第三次重试。换方法：%s'
              % (st.get('plan_b') or '(未填写)'))
        return 2
    return rc


if __name__ == '__main__':
    sys.exit(main())
