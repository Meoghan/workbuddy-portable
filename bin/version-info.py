#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""version-info.py - 版本体检与旧版本回收（便携版专用）

为什么需要它：
  官方升级会在 <程序根>\\versions\\<新版本>\\ 旁边并存一个新目录，旧版本不自动删。
  每个版本约 1.2GB / 7500 个文件，U 盘上写一次要 10-15 分钟、删一次也要十几分钟。
  所以「升级能不能成、现在跑的是哪一版、旧版占了多少、要不要清」必须能一眼看到。

用法：
  python bin\\version-info.py                 体检报告
  python bin\\version-info.py --json           机器可读
  python bin\\version-info.py --clean          把非当前版本移入 data\\_trash（不直接删）
  python bin\\version-info.py --clean --keep 2 保留当前 + 最近 2 个旧版

判定依据（与主程序一致）：
  * 完整版本目录 = 有 WorkBuddy-app.exe 且 .versioned-layout-complete.json 的 version 与目录名相符
  * 当前版本   = <程序根>\\activation.record 第 4 行（主程序升级/回滚后自己会改写它）
  * 启动器选版 = 同一份 activation.record，缺失则按「主.次.修订」数值取最大
"""

import io
import json
import os
import re
import shutil
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..'))
MARKER = os.path.join(ROOT, '.workbuddy', '.wb-portable.marker')
TRASH = os.path.join(ROOT, 'data', '_trash')
VER_RE = re.compile(r'^(0|[1-9]\d{0,4})\.(0|[1-9]\d{0,4})\.(0|[1-9]\d{0,4})(?:\.\d+)?$')


def setup_stdout():
    """跟随控制台代码页输出：真控制台别动，重定向到文件/管道才跟随 CP。"""
    try:
        import ctypes
        k = ctypes.windll.kernel32
        h = k.GetStdHandle(-11)
        mode = ctypes.c_uint32()
        if k.GetConsoleMode(h, ctypes.byref(mode)):
            return  # 真控制台：Python 自己处理 Unicode，不要 reconfigure
        cp = 'cp%d' % k.GetConsoleOutputCP()
        if sys.stdout.encoding and sys.stdout.encoding.lower() != cp:
            sys.stdout.reconfigure(encoding=cp, errors='replace')
    except Exception:
        pass


def find_prog_root():
    """程序根 = 装 versions / activation.record 的那一级（新布局是 <根>\\程序）。"""
    for cand in (os.path.join(ROOT, '程序'), ROOT):
        if os.path.isdir(os.path.join(cand, 'versions')):
            return cand
    return os.path.join(ROOT, '程序')


def read_record(prog):
    """返回 (当前版本, 状态行, 原始行列表)。格式：WB-ACTIVATION-1 / 1 / healthy / <ver> / - / 0"""
    for p in (os.path.join(prog, 'activation.record'), os.path.join(ROOT, 'activation.record')):
        if not os.path.isfile(p):
            continue
        try:
            lines = io.open(p, encoding='utf-8', errors='replace').read().splitlines()
        except OSError:
            continue
        if not lines:
            continue
        ver = lines[3].strip() if len(lines) > 3 else ''
        state = lines[2].strip() if len(lines) > 2 else ''
        if VER_RE.match(ver):
            return ver, state, lines, p
    return '', '', [], ''


def scan_versions(prog):
    vdir = os.path.join(prog, 'versions')
    out = []
    if not os.path.isdir(vdir):
        return out
    for name in sorted(os.listdir(vdir)):
        p = os.path.join(vdir, name)
        if not os.path.isdir(p):
            continue
        exe = os.path.join(p, 'WorkBuddy-app.exe')
        meta = os.path.join(p, '.versioned-layout-complete.json')
        item = {
            'name': name,
            'path': p,
            'valid_name': bool(VER_RE.match(name)),
            'has_exe': os.path.isfile(exe),
            'has_meta': os.path.isfile(meta),
            'meta_version': '',
            'size_mb': 0.0,
            'files': 0,
            'mtime': os.path.getmtime(p),
        }
        if item['has_meta']:
            try:
                d = json.load(io.open(meta, encoding='utf-8', errors='replace'))
                item['meta_version'] = str(d.get('version', ''))
            except Exception:
                item['meta_version'] = '(无法解析)'
        out.append(item)
    return out


def measure(items, quick=False):
    """统计体积/文件数。U 盘上遍历 7500 个文件约 3-6 秒，默认统计，--json 也统计。"""
    for it in items:
        n = 0
        sz = 0
        for r, ds, fs in os.walk(it['path']):
            n += len(fs)
            for f in fs:
                try:
                    sz += os.path.getsize(os.path.join(r, f))
                except OSError:
                    pass
        it['files'] = n
        it['size_mb'] = round(sz / 1048576.0, 1)


def verkey(name):
    m = VER_RE.match(name)
    return tuple(int(x) for x in m.groups()) if m else (0, 0, 0)


def is_reparse(p):
    try:
        import ctypes
        a = ctypes.windll.kernel32.GetFileAttributesW(os.path.abspath(p))
        return bool(a & 0x400)
    except Exception:
        return False


def junction_protected():
    """正在被运行时 junction 借用的版本目录名。

    本机实测：.workbuddy\\binaries\\python\\versions\\3.13.12 是指向
    <程序根>\\versions\\<ver>\\resources\\vendor\\python 的 junction。
    所以那个 <ver> 目录绝不能删 —— 删了 python 工具链立刻断。
    node / PortableGit 是从 zip 解出来的真实目录，不依赖版本目录。
    """
    keep = set()
    detail = []
    for name in ('python', 'node', 'PortableGit'):
        vd = os.path.join(ROOT, '.workbuddy', 'binaries', name, 'versions')
        if not os.path.isdir(vd):
            continue
        for v in os.listdir(vd):
            if v == 'current':
                continue
            p = os.path.join(vd, v)
            if not is_reparse(p):
                continue
            try:
                tgt = os.readlink(p)
            except OSError:
                continue
            m = re.search(r'[\\/]versions[\\/]([^\\/]+)[\\/]', tgt)
            if m:
                keep.add(m.group(1))
                detail.append((name, v, m.group(1), tgt))
    return keep, detail


def main():
    setup_stdout()
    args = sys.argv[1:]
    want_json = '--json' in args
    do_clean = '--clean' in args
    keep = 1
    if '--keep' in args:
        try:
            keep = max(0, int(args[args.index('--keep') + 1]))
        except (IndexError, ValueError):
            pass
    dry = '--dry-run' in args

    if not os.path.isfile(MARKER):
        print('VERSION err  不是便携程序根（缺 .workbuddy\\.wb-portable.marker）：%s' % ROOT)
        return 1

    prog = find_prog_root()
    cur, state, rec_lines, rec_path = read_record(prog)
    items = scan_versions(prog)
    measure(items)
    protected, jdetail = junction_protected()

    # 启动器会选哪个：record 命中优先，否则数值最大
    picked = ''
    for it in items:
        if it['name'] == cur and it['has_exe']:
            picked = cur
            break
    if not picked:
        cands = [i for i in items if i['has_exe']]
        if cands:
            picked = max(cands, key=lambda x: verkey(x['name']))['name']

    blocked = []
    bp = os.path.join(ROOT, '.workbuddy', 'blocked-update-versions.json')
    if os.path.isfile(bp):
        try:
            d = json.load(io.open(bp, encoding='utf-8', errors='replace'))
            if isinstance(d, dict):
                blocked = sorted(d.keys())
            elif isinstance(d, list):
                blocked = sorted(x for x in d if isinstance(x, str))
        except Exception:
            blocked = ['(文件无法解析)']

    upd_log = os.path.join(ROOT, '.workbuddy', 'logs', 'update')
    last_check = ''
    if os.path.isdir(upd_log):
        logs = sorted(f for f in os.listdir(upd_log) if f.endswith('.log'))
        if logs:
            try:
                tail = io.open(os.path.join(upd_log, logs[-1]), encoding='utf-8', errors='replace').read()[-2000:]
                m = [ln for ln in tail.splitlines() if 'State changed' in ln or 'status=' in ln]
                last_check = m[-1].strip() if m else ''
            except OSError:
                pass

    total_mb = round(sum(i['size_mb'] for i in items), 1)

    if want_json:
        print(json.dumps({
            'root': ROOT, 'prog': prog, 'current': cur, 'state': state,
            'picked': picked, 'record': rec_path, 'versions': items,
            'blocked': blocked, 'last_check': last_check, 'total_mb': total_mb,
        }, ensure_ascii=False, indent=2))
    else:
        print('版本体检  程序根 %s' % prog)
        print('  当前版本（activation.record）  %s   状态=%s' % (cur or '(缺失)', state or '-'))
        print('  启动器会启动                  %s' % (picked or '(找不到可用版本!)'))
        print('  版本总数 %d   合计 %.1f MB' % (len(items), total_mb))
        print()
        for it in sorted(items, key=lambda x: verkey(x['name']), reverse=True):
            flags = []
            if it['name'] == picked:
                flags.append('← 当前')
            if it['name'] in protected:
                flags.append('← 运行时借用，不能删')
            if not it['has_exe']:
                flags.append('缺 WorkBuddy-app.exe（解压中断）')
            if it['has_meta'] and it['meta_version'] and it['meta_version'] != it['name']:
                flags.append('清单版本不符:%s' % it['meta_version'])
            if not it['valid_name']:
                flags.append('目录名不是版本号')
            mark = '  ' if (it['has_exe'] and not [f for f in flags if not f.startswith('←')]) else '!! '
            print('  %s%-12s %8.1f MB  %5d 文件  %s' % (
                mark, it['name'], it['size_mb'], it['files'], ' / '.join(flags) if flags else '完整'))
        print()
        if jdetail:
            for name, v, drained_from, tgt in jdetail:
                warn = ''
                if drained_from and drained_from != picked:
                    warn = '  ← 指向的不是当前版本，重启一次会自动重指'
                print('  运行时借用  %-10s %-10s -> versions\\%s%s' % (name, v, drained_from, warn))
        else:
            print('  运行时借用                  无（python/node/git 都是独立目录）')
        if blocked:
            print('  被拉黑的版本（升级崩溃过，主程序不会再装）: %s' % ', '.join(blocked))
        else:
            print('  被拉黑的版本                  无')
        print('  最近一次更新检查              %s' % (last_check or '(日志里没有记录)'))
        print()
        print('  说明：status=204 表示服务器认为已是最新；出现 200 才会开始下载新版本。')
        print('  升级在 U 盘上的真实成本：写 1.2GB / 7500 个文件约 10-15 分钟，')
        print('  实测小文件 11.9 个/秒、连续写 3.5 MB/s。期间绝不能拔盘或强制关机。')

    if do_clean:
        olds = [i for i in items if i['name'] != cur and i['has_exe'] and i['name'] not in protected]
        olds.sort(key=lambda x: verkey(x['name']), reverse=True)
        victims = olds[keep:]
        if not victims:
            print()
            print('  无需清理：除当前版本外只有 %d 个旧版，已在 --keep %d 之内。' % (len(olds), keep))
        else:
            os.makedirs(TRASH, exist_ok=True)
            print()
            print('  清理旧版本（移入 data\\_trash，不直接删 —— U 盘删 1.2GB 要十几分钟）:')
            for it in victims:
                dst = os.path.join(TRASH, 'ver-%s' % it['name'])
                if os.path.exists(dst):
                    dst = dst + '-' + time.strftime('%H%M%S')
                if dry:
                    print('    [演练] %s (%.1f MB) -> %s' % (it['name'], it['size_mb'], dst))
                    continue
                try:
                    os.rename(it['path'], dst)
                    print('    %-12s %.1f MB -> %s' % (it['name'], it['size_mb'], dst))
                except Exception as e:
                    print('    %-12s 失败：%s（可能仍被进程占用，先完全退出 WorkBuddy）' % (it['name'], e))
            print()
            print('  移入后可用 tools\\清理残留.cmd（需管理员）真正删除。')
    return 0


if __name__ == '__main__':
    sys.exit(main() or 0)
