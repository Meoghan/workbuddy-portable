# -*- coding: utf-8 -*-
"""
布局校验器（只读）。
用法：
    python bin\\verify-layout.py          检查当前布局是否自洽
    python bin\\verify-layout.py --quiet  只输出结论行（供脚本调用）

判定「程序根」与主程序完全一致：execPath 上两级目录名是 versions 时，
installRoot = 上两级；否则 installRoot = execPath 所在目录。
"""
import importlib.util
import os
import re
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..'))
QUIET = '--quiet' in sys.argv


def _setup_stdout():
    """真控制台走 WriteConsoleW（别动编码）；被重定向时才跟随控制台代码页。
    这样 `一键维护.cmd` 里 `%PY% verify-layout.py` 的输出不会是乱码。"""
    if sys.stdout.isatty():
        if hasattr(sys.stdout, 'reconfigure'):
            sys.stdout.reconfigure(errors='replace')
        return
    try:
        import ctypes
        cp = 'cp%d' % ctypes.windll.kernel32.GetConsoleOutputCP()
        sys.stdout.reconfigure(encoding=cp, errors='replace')
    except Exception:
        try:
            sys.stdout.reconfigure(errors='replace')
        except Exception:
            pass


_setup_stdout()

PROG_FILES = [
    'WorkBuddy.exe',
    'Uninstall WorkBuddy.exe',
    'WorkBuddyUpdateService.exe',
    'RepairApp.exe',
    'RepairApp.exe.config',
    'WorkBuddyShareTarget.msix',
    'activation.record',
]

ok = []
bad = []
warn = []


def good(msg):
    ok.append(msg)
    if not QUIET:
        print('  [OK]   ' + msg)


def fail(msg):
    bad.append(msg)
    print('  [FAIL] ' + msg)


def notice(msg):
    warn.append(msg)
    if not QUIET:
        print('  [WARN] ' + msg)


def _verkey(name):
    """把 '5.13.1' / '22.23.4-6' 之类拆成整数列表，用于数值比较。

    为什么必须这么做：字符串降序会把 '9.9.9' 排在 '10.0.0' 前面（'1' < '9'），
    于是校验器算出的版本与启动器不同，报一个假 FAIL。启动器侧早已按数值比较，
    校验器侧必须同口径 —— 两边答案不一致，校验本身就失去意义。
    """
    return [int(x) if x.isdigit() else -1 for x in re.split(r'[._\-]', name)]


def find_app(versions_dir, record=None):
    """选出「当前版本」目录，口径与 启动器\\启动 WorkBuddy.cmd 完全一致：

      1. activation.record 第 4 行 = 主程序自己维护的当前健康版本（升级/回滚都改它）
      2. 该文件缺失或无效时，枚举 versions\\* 按「主.次.修订」数值取最大
      3. 没有 WorkBuddy-app.exe 的目录一律跳过（解压中断的残留）

    绝不能只用 os.listdir 排序：字符串降序在 10.x 会选回旧版，校验器就会
    和启动器得出不同结论，白白报错。
    """
    if not os.path.isdir(versions_dir):
        return None

    # 1) activation.record 第 4 行
    if record and os.path.isfile(record):
        try:
            with open(record, 'r', encoding='utf-8', errors='replace') as fh:
                lines = fh.read().splitlines()
            if len(lines) >= 4:
                v = lines[3].strip()
                cand = os.path.join(versions_dir, v) if v else None
                if cand and os.path.isdir(cand) and \
                        os.path.isfile(os.path.join(cand, 'WorkBuddy-app.exe')):
                    return cand
        except OSError:
            pass

    # 2) 数值兜底
    try:
        names = sorted(os.listdir(versions_dir), key=_verkey, reverse=True)
    except OSError:
        return None
    for n in names:
        cand = os.path.join(versions_dir, n)
        if os.path.isdir(cand) and os.path.isfile(os.path.join(cand, 'WorkBuddy-app.exe')):
            return cand
    return None


def launcher_path():
    for p in (os.path.join(ROOT, '启动器', '启动 WorkBuddy.cmd'),
              os.path.join(ROOT, '启动 WorkBuddy.cmd')):
        if os.path.isfile(p):
            return p
    return None


def lnk_flags(path):
    """返回 (has_idlist, show_cmd, 可读文本) 或 None。
    lnk 里的 UTF-16 字符串不保证 2 字节对齐，必须 0/1 两个起点都试。"""
    if not os.path.isfile(path):
        return None
    b = open(path, 'rb').read()
    if len(b) < 0x4C:
        return None
    flags = struct.unpack_from('<I', b, 20)[0]
    show = struct.unpack_from('<i', b, 0x3C)[0]
    parts = []
    for off in (0, 1):
        parts.append(b[off:].decode('utf-16-le', 'ignore'))
    try:
        parts.append(b.decode('mbcs', 'ignore'))
    except Exception:
        pass
    return bool(flags & 0x01), show, ''.join(parts)


def main():
    if not QUIET:
        print('WorkBuddy 布局校验')
        print('  程序根：%s' % ROOT)
        print('  ' + '-' * 56)

    # ---------- 1. 判定布局 ----------
    # record 的候选位置与启动器一致：先 程序\activation.record，再 根\activation.record
    _new_rec = os.path.join(ROOT, '程序', 'activation.record')
    _old_rec = os.path.join(ROOT, 'activation.record')
    app_new = find_app(os.path.join(ROOT, '程序', 'versions'), _new_rec)
    app_old = find_app(os.path.join(ROOT, 'versions'), _old_rec)

    if app_new:
        layout = 'new'
        good('布局：新（程序\\versions）—— 根目录已整理')
    elif app_old:
        layout = 'old'
        notice('布局：旧（根\\versions）—— 整理尚未执行，下次启动会自动整理')
    else:
        layout = 'none'
        fail('两种布局都找不到 WorkBuddy-app.exe（%s / %s）'
             % (os.path.join(ROOT, '程序', 'versions'), os.path.join(ROOT, 'versions')))
        return finish()

    prog_root = os.path.join(ROOT, '程序') if layout == 'new' else ROOT
    app_dir = app_new or app_old

    # ---------- 2. 程序附属文件 ----------
    for f in PROG_FILES:
        p = os.path.join(prog_root, f)
        if os.path.isfile(p):
            good('附属文件 %s' % f)
        elif os.path.isfile(os.path.join(ROOT, f)) and layout == 'old':
            good('附属文件 %s（根目录，旧布局正常位置）' % f)
        else:
            fail('附属文件缺失：%s（应在 %s）' % (f, prog_root))
            continue

    st = os.path.join(prog_root, 'share-target', 'WorkBuddyShareTarget.exe')
    if os.path.isfile(st):
        good('share-target\\WorkBuddyShareTarget.exe')
    else:
        fail('share-target 缺失：%s' % st)

    if os.path.isfile(os.path.join(app_dir, 'resources', 'app.asar')):
        good('app.asar')
    else:
        fail('app.asar 缺失：%s' % os.path.join(app_dir, 'resources', 'app.asar'))

    # ---------- 3. 根目录残留 ----------
    # 开源初始版在根目录多出这些仓库文件，都属正常，不算「未归类残留」
    allowed = {'WorkBuddy.lnk', 'nul',
               '.gitignore', '.gitattributes', 'LICENSE', 'README.md',
               '首次使用.cmd'}
    if layout == 'old':
        allowed |= set(PROG_FILES) | {'share-target'}
    try:
        stray = [n for n in os.listdir(ROOT)
                 if os.path.isfile(os.path.join(ROOT, n)) and n not in allowed]
    except OSError as e:
        fail('无法列出根目录：%s' % e)
        stray = []
    if stray:
        notice('根目录还有未归类文件：%s' % ', '.join(sorted(stray)))
    else:
        present = sorted(n for n in allowed
                         if os.path.isfile(os.path.join(ROOT, n)))
        good('根目录文件：%s' % ', '.join(present))

    # ---------- 4. 便携标记 ----------
    marker = os.path.join(ROOT, '.workbuddy', '.wb-portable.marker')
    if os.path.isfile(marker):
        val = open(marker, 'rb').read().decode('utf-8', 'replace').strip()
        if os.path.normcase(val).rstrip('\\') == os.path.normcase(ROOT):
            good('便携标记指向本根：%s' % val)
        else:
            fail('便携标记内容不符：%r（应为 %r）' % (val, ROOT))
    else:
        fail('便携标记缺失：%s' % marker)

    # ---------- 4.5 维护件齐全 ----------
    # 这些不是启动必需，但少了就意味着「日志无人回收 / 没法自检 / 快捷方式不会自愈」，
    # 属于要提前发现的问题，所以按失败处理。
    maint = [
        ('启动准备器', os.path.join(HERE, 'boot-prep.ps1')),
        ('日志回收器', os.path.join(HERE, 'prune-logs.py')),
        ('布局校验器', os.path.join(HERE, 'verify-layout.py')),
        ('快捷方式目标判定', os.path.join(HERE, 'lnk-target.py')),
        ('图标自愈', os.path.join(HERE, 'fix-lnk-icon.py')),
    ]
    missing = [n for n, p in maint if not os.path.isfile(p)]
    if missing:
        fail('维护脚本缺失：%s' % ', '.join(missing))
    else:
        good('维护脚本齐全（%d 件）' % len(maint))

    # ---------- 5. 启动器 --print ----------
    lp = launcher_path()
    if not lp:
        fail('找不到启动器')
    else:
        good('启动器：%s' % lp)
        try:
            r = subprocess.run(['cmd', '/c', lp, '--print'],
                               capture_output=True, timeout=300)
            out = r.stdout.decode('gbk', 'replace')
            kv = {}
            for line in out.splitlines():
                s = line.strip()
                for key in ('位置：', '程序：', '数据：', 'CONFIG=', 'DEVICE_ID='):
                    if s.startswith(key):
                        kv[key.rstrip('：=')] = s[len(key):].strip()
            if r.returncode != 0:
                fail('启动器 --print 返回 %d' % r.returncode)
            if os.path.normcase(kv.get('位置', '')) != os.path.normcase(ROOT):
                fail('启动器识别的位置=%r，应为 %r' % (kv.get('位置'), ROOT))
            else:
                good('启动器识别位置：%s' % kv['位置'])
            if os.path.normcase(kv.get('程序', '')) != os.path.normcase(app_dir):
                fail('启动器识别的程序=%r，应为 %r' % (kv.get('程序'), app_dir))
            else:
                good('启动器识别的程序：%s' % kv['程序'])
            if os.path.normcase(kv.get('数据', '')) != os.path.normcase(os.path.join(ROOT, '.workbuddy')):
                fail('启动器识别的数据目录=%r' % kv.get('数据'))
            else:
                good('数据目录：%s' % kv['数据'])
            # 开源版身份由本盘首次运行随机生成，这里只校验「是合法 GUID」
            # 且 device-id 与 device-id.machine 同值 —— 不再比对某个固定常量。
            _dev = (kv.get('DEVICE_ID') or '').strip().lower()
            _guid = re.match(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', _dev)
            if not _guid:
                fail('DEVICE_ID=%r 不是合法 GUID（应为首次运行生成的 UUID）' % _dev)
            else:
                good('DEVICE_ID：%s' % _dev)
        except subprocess.TimeoutExpired:
            fail('启动器 --print 超时')

    # ---------- 6. 两个快捷方式 ----------
    # 期望的启动目标由 lnk-target.py 决定：UI 启动卡优先，cmd 兜底
    try:
        _spec = importlib.util.spec_from_file_location(
            'lnk_target', os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                       'lnk-target.py'))
        _lt = importlib.util.module_from_spec(_spec)
        _spec.loader.exec_module(_lt)
        want = _lt.resolve(ROOT)
    except Exception as e:
        want = None
        fail('无法解析期望的启动目标：%r' % (e,))

    # 位置由 lnk-target.lnk_paths() 决定（程序根一个 + 盘根一个）。
    # 不能写成 ROOT + '.lnk' —— 那只在原项目目录名恰为 WorkBuddy 时才碰巧对上。
    try:
        lnk_list = _lt.lnk_paths(ROOT)
    except Exception:
        lnk_list = [os.path.join(ROOT, 'WorkBuddy.lnk')]
    for p in lnk_list:
        info = lnk_flags(p)
        if info is None:
            notice('快捷方式不存在：%s' % p)
            continue
        has_idl, show, text = info
        name = os.path.basename(p)
        if not has_idl:
            fail('%s 缺 IDList（双击可能无反应）' % name)
        else:
            good('%s：IDList 完整' % name)
        if '.ico' not in text:
            fail('%s 未设置图标' % name)
        else:
            good('%s：已设图标' % name)
        if want:
            needle = os.path.basename(want['script'])
            if needle not in text:
                fail('%s 未指向 %s' % (name, needle))
            else:
                good('%s：指向 %s' % (name, needle))
            if show != want['show_cmd']:
                fail('%s ShowCommand=%d，应为 %d（否则双击会弹控制台）'
                     % (name, show, want['show_cmd']))
            else:
                good('%s：ShowCommand=%d（不弹黑框）' % (name, show))

    return finish()


def finish():
    if bad:
        print('')
        print('结论：%d 项失败，%d 项告警。' % (len(bad), len(warn)))
        return 1
    print('')
    print('结论：通过（%d 项 OK%s）。'
          % (len(ok), '，%d 项告警' % len(warn) if warn else ''))
    return 0


if __name__ == '__main__':
    sys.exit(main())
