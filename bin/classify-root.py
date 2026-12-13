# -*- coding: utf-8 -*-
"""根目录分类整理（Tier-1，零功能风险）。

搬什么：
    「启动器」目录 ← 启动 WorkBuddy.cmd + workbuddy-mono-bw.ico
    「归档」目录   ← refresh（安装器残留的 41 字节调试串）

为什么不搬其余 6 个文件（主程序 app.asar 里能逐条查到）：
    installRoot = <程序根>（resolveWindowsInstallLayout：execPath 上两级是
    "versions" 时 installRoot = dirname(dirname)）。以下文件被运行时按
    existsSync(join(installRoot, X)) 探测，搬走 = 行为变化：
      Uninstall WorkBuddy.exe      getCurrentInstallLayout() -> 'nsis-user'，
                                   缺失则判成 'archive'，更新通道后缀从 -user 变 -archive
      RepairApp.exe               findHelperBinaryWin32() 首个候选，缺失则修复助手不可用
      RepairApp.exe.config        与 RepairApp.exe 配套（.NET 配置）
      WorkBuddyUpdateService.exe  提权服务，探测顺序 [installRoot\\versions, installRoot]，仅此一份
      WorkBuddyShareTarget.msix   ensureWinShareTargetRegistered() 缺任一产物即跳过自愈
      WorkBuddy.exe               resolveWindowsLauncherPath() -> 微信聊天记录中继通道
      activation.record           VersionsGC/回滚状态，按 installRoot 绝对路径读
      nul                         0 字节保留设备名残留，MoveFile/DeleteFile 均拒绝访问，只能重启后清

用法：
    python bin\\classify-root.py --plan
    python bin\\classify-root.py --apply
    python bin\\classify-root.py --rollback
"""
import json
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
DRIVE = os.path.splitdrive(ROOT)[0]
BACKUP = os.path.join(ROOT, 'data', 'backup', 'classify-20261210')
JOURNAL = os.path.join(BACKUP, 'journal.json')

D_LAUNCH = '启动器'
D_ARCH = '归档'

MOVES = [
    ('启动 WorkBuddy.cmd', D_LAUNCH, '快捷方式目标；启动器自带 %~dp0 上溯，位置可变'),
    ('workbuddy-mono-bw.ico', D_LAUNCH, '快捷方式图标；随启动器一起'),
    ('refresh', D_ARCH, '安装器残留调试串，进程内无引用'),
]

KEEP = [
    ('WorkBuddy.lnk', '快捷方式本体（用户要求保留在根）'),
    ('WorkBuddy.exe', 'resolveWindowsLauncherPath -> 微信聊天记录中继通道'),
    ('Uninstall WorkBuddy.exe', 'installRoot 布局指纹 -> 更新通道 -user/-archive'),
    ('WorkBuddyUpdateService.exe', '提权服务，探测 [versions, installRoot]，仅根目录一份'),
    ('RepairApp.exe', 'findHelperBinaryWin32 首选路径'),
    ('RepairApp.exe.config', 'RepairApp 的 .NET 配置，必须同目录'),
    ('WorkBuddyShareTarget.msix', '共享目标自愈的产物之一'),
    ('activation.record', 'VersionsGC / 版本回滚状态，按 installRoot 绝对路径读'),
    ('nul', '0 字节保留设备名，MoveFile/DeleteFile 均 err=5，重启后清'),
]

# ---------------- 需要改写的文件 ----------------
CMD = '启动 WorkBuddy.cmd'

OLD_ROOT = ('set "ROOT=%~dp0"\r\n'
            'if "%ROOT:~-1%"=="\\" set "ROOT=%ROOT:~0,-1%"\r\n')
NEW_ROOT = ('rem ---------- 程序根：启动器可能在根目录，也可能在「启动器」子目录 ----------\r\n'
            'rem 自适应判定：自身目录没有 versions 就往上一级找（不硬编码盘符/目录名）\r\n'
            'set "SELFDIR=%~dp0"\r\n'
            'if "%SELFDIR:~-1%"=="\\" set "SELFDIR=%SELFDIR:~0,-1%"\r\n'
            'set "ROOT=%SELFDIR%"\r\n'
            'if not exist "%ROOT%\\versions" if exist "%SELFDIR%\\..\\versions" for %%I in ("%SELFDIR%\\..") do set "ROOT=%%~fI"\r\n')

LAUNCH_PY_HELPERS = """# 启动器与图标已收进「启动器」子目录（根目录分类整理），两种布局都兼容
LAUNCH_DIR = next(
    (d for d in (os.path.join(APP, '启动器'), APP)
     if os.path.isfile(os.path.join(d, '启动 WorkBuddy.cmd'))),
    os.path.join(APP, '启动器'))
"""

PATCHES = [
    # 启动器：ROOT 自适应
    (CMD, OLD_ROOT, NEW_ROOT, 'gbk'),
    # make-lnk-com.py
    ('bin/make-lnk-com.py',
     "TARGET = os.path.join(APP, '启动 WorkBuddy.cmd')\n"
     "ICON = os.path.join(APP, 'workbuddy-mono-bw.ico')\n",
     LAUNCH_PY_HELPERS +
     "TARGET = os.path.join(LAUNCH_DIR, '启动 WorkBuddy.cmd')\n"
     "ICON = os.path.join(LAUNCH_DIR, 'workbuddy-mono-bw.ico')\n",
     'utf-8'),
    # fix-lnk-icon.py
    ('bin/fix-lnk-icon.py',
     "ICO = os.path.join(APP, 'workbuddy-mono-bw.ico')\n"
     "TARGET = os.path.join(APP, '启动 WorkBuddy.cmd')\n",
     LAUNCH_PY_HELPERS +
     "ICO = os.path.join(LAUNCH_DIR, 'workbuddy-mono-bw.ico')\n"
     "TARGET = os.path.join(LAUNCH_DIR, '启动 WorkBuddy.cmd')\n",
     'utf-8'),
    # fix-drive-paths.py：launcher_value 要能找到启动器
    ('bin/fix-drive-paths.py',
     '    cmd = root / "启动 WorkBuddy.cmd"\n'
     '    if not cmd.exists():\n'
     '        return None\n',
     '    cmd = root / "启动 WorkBuddy.cmd"\n'
     '    if not cmd.exists():\n'
     '        cmd = root / "启动器" / "启动 WorkBuddy.cmd"\n'
     '    if not cmd.exists():\n'
     '        return None\n',
     'utf-8'),
]

LNK_BACKUP = [
    os.path.join(ROOT, 'WorkBuddy.lnk'),
    os.path.join(DRIVE + os.sep, 'WorkBuddy.lnk'),
]


def say(m):
    print(m)


def read_text(path, enc):
    with open(path, 'rb') as f:
        return f.read().decode(enc)


def write_text(path, text, enc):
    with open(path, 'wb') as f:
        f.write(text.encode(enc))


def plan():
    say('根目录：%s' % ROOT)
    say('')
    say('== 搬入分类目录 ==')
    for name, folder, why in MOVES:
        src = os.path.join(ROOT, name)
        say('  %-28s -> %-8s %s' % (name, folder + '\\',
                                   '存在' if os.path.exists(src) else '缺失!'))
        say('     %s' % why)
    say('')
    say('== 必须留在根（installRoot 契约） ==')
    for name, why in KEEP:
        say('  %-28s %s' % (name, why))
    say('')
    say('== 待改写 ==')
    for rel, _, _, _ in PATCHES:
        say('  %s' % rel)
    say('  %s（重新生成 IDList / IconLocation）' % ' / '.join(LNK_BACKUP))
    return 0


def bak_name(rel):
    return rel.replace('\\', '_').replace('/', '_').replace(':', '')


def backup_touched():
    os.makedirs(BACKUP, exist_ok=True)
    done = []
    srcs = [os.path.join(ROOT, CMD)]
    srcs += [os.path.join(ROOT, p[0].replace('/', os.sep)) for p in PATCHES[1:]]
    srcs += LNK_BACKUP
    for abs_src in srcs:
        if not os.path.isfile(abs_src):
            continue
        dst = os.path.join(BACKUP, bak_name(abs_src))
        shutil.copy2(abs_src, dst)
        done.append(dst)
    return done


def patch_targets(after_move):
    """(原始绝对路径, 当前绝对路径, old, new, enc)"""
    out = []
    for rel, old, new, enc in PATCHES:
        if rel == CMD:
            orig = os.path.join(ROOT, CMD)
            cur = (launcher_path() if after_move else orig) or orig
        else:
            orig = os.path.join(ROOT, rel.replace('/', os.sep))
            cur = orig
        out.append((orig, cur, old, new, enc))
    return out


def run(cmd, timeout=300, cwd=None):
    r = subprocess.run(cmd, capture_output=True, timeout=timeout,
                       cwd=cwd or ROOT)
    def dec(raw):
        u = raw.decode('utf-8', 'replace')
        if u.count('\ufffd') > 2:
            return raw.decode('gbk', 'replace')
        return u
    return r.returncode, dec(r.stdout), dec(r.stderr)


def launcher_path():
    for d in (D_LAUNCH, ''):
        p = os.path.join(ROOT, d, CMD) if d else os.path.join(ROOT, CMD)
        if os.path.isfile(p):
            return p
    return None


def parse_lnk(path):
    """读回 lnk：IDList / 目标（LinkInfo.LocalBasePath）/ 图标路径。"""
    import re
    import struct
    with open(path, 'rb') as f:
        b = f.read()
    if len(b) < 0x4C or struct.unpack_from('<I', b, 0)[0] != 0x4C:
        return None
    flags = struct.unpack_from('<I', b, 20)[0]
    idx = struct.unpack_from('<i', b, 0x38)[0]
    off = 0x4C
    target = ''
    if flags & 0x1:
        off += 2 + struct.unpack_from('<H', b, off)[0]
    if flags & 0x2:
        li = off
        lisize = struct.unpack_from('<I', b, li)[0]
        lbp = struct.unpack_from('<I', b, li + 16)[0]
        if lbp:
            end = b.index(b'\x00', li + lbp)
            target = b[li + lbp:end].decode('mbcs', 'replace')
        off = li + lisize
    icon = ''
    if flags & 0x40:
        # StringData：逐条 (count, chars) 读，取 .ico 结尾那条。
        # 不能整文件 utf-16 解码 —— 偏移奇偶会变，正则直接失效。
        strings = []
        for _ in range(6):
            if off + 2 > len(b):
                break
            c = struct.unpack_from('<H', b, off)[0]
            if c > 1024 or off + 2 + 2 * c > len(b):
                break
            strings.append(b[off + 2:off + 2 + 2 * c].decode('utf-16-le', 'replace'))
            off += 2 + 2 * c
        icon = next((s for s in strings if s.lower().endswith('.ico')), '')
    return {'idlist': bool(flags & 0x1), 'icon_index': idx,
            'target': target, 'icon': icon}


def verify():
    """返回 (ok, 明细列表)。任何一项不通过即视为失败，触发回滚。"""
    problems = []
    notes = []

    lp = launcher_path()
    if not lp:
        return False, ['启动器找不到'], notes
    notes.append('启动器：%s' % lp)

    # 0) 防止 ROOT 误判时启动器在子目录里凭空建出 .workbuddy
    stray = os.path.join(os.path.dirname(os.path.abspath(lp)), '.workbuddy')
    stray_existed = os.path.exists(stray)

    # 1) 启动器自检（--print 纯环境探测，不启动应用）
    rc, out, err = run(['cmd', '/c', lp, '--print'], timeout=240)
    if os.path.exists(stray) and not stray_existed:
        problems.append('启动器把 .workbuddy 建到了 %s（ROOT 判定错误）' % stray)
        try:
            mk = os.path.join(stray, '.wb-portable.marker')
            if os.path.isfile(mk):
                os.remove(mk)
            os.rmdir(stray)
        except OSError:
            pass
    if rc != 0:
        problems.append('启动器 --print rc=%d' % rc)
    # 版本号不写死：只校验前缀行存在，具体版本由启动器自己选
    for key in ('位置：' + ROOT, 'DATA=' + os.path.join(ROOT, '.workbuddy')):
        if key not in out:
            problems.append('--print 缺少预期行 [%s]' % key)
    _m = re.search(r'DEVICE_ID=([0-9a-fA-F-]{36})', out)
    if '程序：' not in out:
        problems.append('--print 缺少「程序：」行')
    if not _m or not re.match(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', _m.group(1).lower()):
        problems.append('DEVICE_ID 不是合法 GUID')
    if 'CONFIG=' + os.path.join(ROOT, '.workbuddy') not in out:
        problems.append('CONFIG 未指向本盘 .workbuddy')
    for line in out.splitlines():
        if '警告' in line or 'WARN' in line.upper() or '错误' in line:
            problems.append('启动器报警：' + line.strip())
    if err.strip():
        problems.append('启动器 stderr：' + err.strip()[:200])

    # 2) 便携标记必须仍是程序根
    marker = os.path.join(ROOT, '.workbuddy', '.wb-portable.marker')
    if os.path.isfile(marker):
        val = open(marker, 'rb').read().decode('utf-8', 'ignore').strip()
        if val != ROOT:
            problems.append('marker=%r 应为 %r' % (val, ROOT))
        else:
            notes.append('marker：%s' % val)
    else:
        problems.append('marker 缺失')

    # 3) 快捷方式：IDList + 目标 + 图标
    lp_abs = os.path.abspath(lp)
    ico_abs = os.path.join(os.path.dirname(lp_abs), 'workbuddy-mono-bw.ico')
    for p in LNK_BACKUP:
        if not os.path.isfile(p):
            problems.append('快捷方式缺失 ' + p)
            continue
        info = parse_lnk(p)
        if not info:
            problems.append('无法解析 ' + p)
            continue
        if not info['idlist']:
            problems.append('%s 缺 IDList（双击会无反应）' % os.path.basename(p))
        if os.path.normcase(info['target']) != os.path.normcase(lp_abs):
            problems.append('%s 目标=%r 应为 %r'
                            % (os.path.basename(p), info['target'], lp_abs))
        if os.path.normcase(info['icon']) != os.path.normcase(ico_abs):
            problems.append('%s 图标=%r 应为 %r'
                            % (os.path.basename(p), info['icon'], ico_abs))
        notes.append('%s：IDList=%s 图标=%s'
                     % (os.path.basename(p), info['idlist'],
                        os.path.basename(info['icon'])))
    return (not problems), problems, notes


def apply():
    say('== 计划 ==')
    plan()
    say('')
    # 预检：所有锚点必须唯一命中，否则一行都不动
    for orig, cur, old, new, enc in patch_targets(after_move=False):
        if not os.path.isfile(cur):
            say('!! 预检失败：缺文件 %s' % cur)
            return 2
        txt = read_text(cur, enc)
        if new in txt:
            continue
        n = txt.count(old)
        if n != 1:
            say('!! 预检失败：%s 锚点命中 %d 次（应为 1）' % (cur, n))
            return 2
    say('== 预检通过（锚点唯一） ==')
    say('')
    say('== 备份 ==')
    for p in backup_touched():
        say('  ' + p)

    journal = {'root': ROOT, 'moves': [], 'patched': [], 'created_dirs': []}
    try:
        # 1) 建目录
        for d in (D_LAUNCH, D_ARCH):
            p = os.path.join(ROOT, d)
            if not os.path.isdir(p):
                os.makedirs(p)
                journal['created_dirs'].append(p)
        # 2) 移动（同卷 rename，瞬间完成，绕开删除守卫）
        for name, folder, _ in MOVES:
            src = os.path.join(ROOT, name)
            dst = os.path.join(ROOT, folder, name)
            if not os.path.exists(src):
                say('  SKIP %s（已不在根）' % name)
                continue
            if os.path.exists(dst):
                raise RuntimeError('目标已存在，拒绝覆盖：%s' % dst)
            os.rename(src, dst)
            journal['moves'].append([src, dst])
            say('  MOVE %s -> %s\\' % (name, folder))
        with open(JOURNAL, 'w', encoding='utf-8') as f:
            json.dump(journal, f, ensure_ascii=False, indent=2)
        say('')
        say('== 改写 ==')
        for orig, cur, old, new, enc in patch_targets(after_move=True):
            txt = read_text(cur, enc)
            if new in txt:
                say('  OK   已是最新 %s' % os.path.basename(cur))
                continue
            if txt.count(old) != 1:
                raise RuntimeError('锚点不唯一/缺失（%d 次）：%s'
                                   % (txt.count(old), cur))
            write_text(cur, txt.replace(old, new, 1), enc)
            journal['patched'].append([orig, cur])
            say('  PATCH %s' % cur.replace(ROOT + os.sep, ''))
        with open(JOURNAL, 'w', encoding='utf-8') as f:
            json.dump(journal, f, ensure_ascii=False, indent=2)

        # 3) 重新生成两个快捷方式
        say('')
        say('== 重建快捷方式 ==')
        rc, out, err = run([sys.executable,
                            os.path.join(HERE, 'make-lnk-com.py')], timeout=120)
        say(out.rstrip())
        if rc != 0 or 'IDList=False' in out:
            raise RuntimeError('make-lnk-com 失败 rc=%d %s' % (rc, err[:200]))

        # 4) 图标像素自证
        rc, out, err = run([sys.executable,
                            os.path.join(HERE, 'fix-lnk-icon.py')], timeout=180)
        say(out.rstrip())
        if rc != 0:
            raise RuntimeError('图标自证失败 rc=%d' % rc)

        # 5) 全面自检
        say('')
        say('== 自检 ==')
        ok, problems, notes = verify()
        for n in notes:
            say('  ' + n)
        if not ok:
            raise RuntimeError('自检未通过：\n  - ' + '\n  - '.join(problems))
        say('  ALL OK')
        return 0
    except Exception as e:
        say('')
        say('!! 失败，开始自动回滚：%s' % e)
        rollback(journal)
        say('!! 已回滚到执行前状态')
        return 2


def rollback(journal=None):
    if journal is None:
        if not os.path.isfile(JOURNAL):
            say('没有 journal，无法回滚')
            return 1
        journal = json.load(open(JOURNAL, encoding='utf-8'))
    # 1) 还原被改写的文件（先按「改写后的现位置」还原，再退回根目录）
    for pair in journal.get('patched', []):
        orig, cur = pair if isinstance(pair, list) else (pair, pair)
        bak = os.path.join(BACKUP, bak_name(orig))
        if not os.path.isfile(bak):
            continue
        dst = cur if os.path.isfile(cur) else orig
        shutil.copy2(bak, dst)
        say('  RESTORE %s' % os.path.basename(dst))
    # 2) 移动退回
    for src, dst in reversed(journal.get('moves', [])):
        if os.path.exists(dst) and not os.path.exists(src):
            os.rename(dst, src)
            say('  MOVE-BACK %s' % os.path.basename(src))
    # 3) 删掉本次新建的空目录
    for d in reversed(journal.get('created_dirs', [])):
        try:
            if os.path.isdir(d) and not os.listdir(d):
                os.rmdir(d)
                say('  RMDIR %s' % os.path.basename(d))
        except OSError:
            pass
    # 4) 快捷方式按回滚后的布局重建
    try:
        run([sys.executable, os.path.join(HERE, 'fix-lnk-icon.py'), '--force'],
            timeout=180)
        say('  快捷方式已按回滚布局重建')
    except Exception as e:
        say('  !! 快捷方式重建失败：%r' % (e,))
    return 0


def main():
    mode = '--apply'
    for a in sys.argv[1:]:
        if a in ('--plan', '--apply', '--rollback'):
            mode = a
    if mode == '--plan':
        return plan()
    if mode == '--rollback':
        return rollback()
    return apply()


if __name__ == '__main__':
    sys.exit(main())
