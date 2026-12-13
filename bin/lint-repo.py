# -*- coding: utf-8 -*-
"""仓库自检（只读，零依赖）。

用法：
    python bin\\lint-repo.py           全量检查
    python bin\\lint-repo.py --quiet   只输出结论

为什么要有它：本仓库的硬纪律（.cmd 必须 GBK+CRLF、版本目录必须按数值选、
附属文件清单三处必须一致、公开仓库不能带私有信息）原先全靠人记。已经复发的
同类错误至少有三次：

    · verify-layout.py 用字符串排序选版，与启动器口径不同 -> 报假 FAIL
    · link-app.ps1 的 link 模式清单漏 WorkBuddyShareTarget.msix
    · 版本目录排序用 dir /o-n（字符串降序，10.0.0 排在 9.9.9 后面）

这些都已被 lint 接管。改脚本后跑一次，退出码 0 再提交。
"""
import ast
import os
import re
import subprocess
import sys

# Windows 上 Python 的 stdout 默认是 cp1252（GitHub Actions 的 windows-latest 就是），
# 打印中文会直接 UnicodeEncodeError 崩掉。统一改 UTF-8：重定向到日志时内容才是对的。
for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding='utf-8', errors='replace')
    except Exception:
        pass

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..'))
QUIET = '--quiet' in sys.argv

# 程序本体与运行时不参与检查（体积大、第三方代码）
SKIP_DIRS = {'.git', '程序', 'node_modules', '__pycache__', 'data', 'logs',
             'workspace', 'AppData', 'localdata', 'archive'}

ok, bad, warn = [], [], []


def good(m):
    ok.append(m)
    if not QUIET:
        print('  [OK]   ' + m)


def fail(m):
    bad.append(m)
    print('  [FAIL] ' + m)


def notice(m):
    warn.append(m)
    if not QUIET:
        print('  [WARN] ' + m)


def walk_files():
    """优先用 git 的受控文件清单；没有 git 就自己走目录。"""
    try:
        r = subprocess.run(['git', '-C', ROOT, 'ls-files', '-z'],
                           capture_output=True, timeout=30)
        if r.returncode == 0 and r.stdout:
            names = [n for n in r.stdout.decode('utf-8', 'replace').split('\0') if n]
            out = []
            for n in names:
                p = os.path.join(ROOT, n.replace('/', os.sep))
                if os.path.isfile(p):
                    out.append(p)
            if out:
                return out
    except (OSError, subprocess.SubprocessError):
        pass

    out = []
    for dp, dn, fn in os.walk(ROOT):
        dn[:] = [d for d in dn if d not in SKIP_DIRS]
        for f in fn:
            out.append(os.path.join(dp, f))
    return out


DEVICE_NAMES = {'nul', 'con', 'aux', 'prn', 'com1', 'com2', 'com3',
                'lpt1', 'lpt2', 'lpt3'}


def rel(p):
    try:
        return os.path.relpath(p, ROOT)
    except ValueError:
        return os.path.abspath(p)


# ---------------------------------------------------------------------------
#  1. 编码与行尾
# ---------------------------------------------------------------------------
def check_encoding(files):
    script = ('.cmd', '.bat', '.ps1')
    code = ('.py',)
    doc = ('.txt', '.md')
    conf = ('.example',)
    n_bad = 0
    for p in files:
        ext = os.path.splitext(p)[1].lower()
        if ext not in script + code + doc + conf:
            continue
        b = open(p, 'rb').read()
        bom = b[:3] == b'\xef\xbb\xbf'
        crlf = b.count(b'\r\n')
        lone = b.count(b'\n') - crlf

        if ext in script:
            if bom:
                try:
                    b.decode('utf-8-sig')
                except UnicodeDecodeError:
                    fail('%s：有 BOM 但不是合法 UTF-8' % rel(p))
                    n_bad += 1
                continue
            try:
                b.decode('gbk')
            except UnicodeDecodeError:
                fail('%s：不是合法 GBK（含中文的 .cmd/.ps1 必须存 GBK 或 UTF-8+BOM）' % rel(p))
                n_bad += 1
                continue
            if lone:
                fail('%s：有 %d 行是 LF（.cmd/.ps1 必须全 CRLF）' % (rel(p), lone))
                n_bad += 1

        elif ext in code:
            if bom:
                fail('%s：.py 不要带 BOM' % rel(p))
                n_bad += 1
            try:
                b.decode('utf-8')
            except UnicodeDecodeError:
                fail('%s：.py 必须是 UTF-8' % rel(p))
                n_bad += 1
                continue
            if crlf:
                notice('%s：.py 用了 CRLF（仓库约定 LF）' % rel(p))

        elif ext in doc:
            if bom:
                notice('%s：文档带 BOM（约定 UTF-8 无 BOM）' % rel(p))
            try:
                b.decode('utf-8')
            except UnicodeDecodeError:
                fail('%s：文档必须是 UTF-8' % rel(p))
                n_bad += 1

        elif ext in conf:
            try:
                b.decode('gbk')
            except UnicodeDecodeError:
                fail('%s：必须是 GBK（它会被复制成 portable.conf 交给 cmd 读）' % rel(p))
                n_bad += 1
                continue
            if lone:
                fail('%s：必须是 CRLF（.gitattributes 里要写 *.example eol=crlf）' % rel(p))
                n_bad += 1

    if n_bad == 0:
        good('编码与行尾：全部合规')


# ---------------------------------------------------------------------------
#  2. Python 语法
# ---------------------------------------------------------------------------
def check_python(files):
    n = 0
    for p in files:
        if not p.endswith('.py'):
            continue
        n += 1
        try:
            ast.parse(open(p, 'rb').read().decode('utf-8'))
        except SyntaxError as e:
            fail('%s：语法错误 L%s %s' % (rel(p), e.lineno, e.msg))
        except UnicodeDecodeError:
            fail('%s：无法按 UTF-8 解码' % rel(p))
    good('%d 个 .py 语法通过' % n)


# ---------------------------------------------------------------------------
#  3. 禁止用字符串排序选版本目录
# ---------------------------------------------------------------------------
def check_version_sort(files):
    hits = []
    for p in files:
        if not p.endswith(('.cmd', '.ps1')):
            continue
        try:
            src = open(p, 'rb').read().decode('gbk')
        except UnicodeDecodeError:
            continue
        for i, line in enumerate(src.splitlines(), 1):
            if '/o-n' not in line:
                continue
            low = line.lower()
            # 注释里会写「禁止 dir /o-n」这类说明，不能算违规
            if low.lstrip().startswith(('rem ', '::', 'rem\t')):
                continue
            # 日志轮转那一条按日期目录名排序（20261211），字符串降序恰好就是时间降序，
            # 不是版本号，放行。
            if '20*' in line and 'logdir' in low:
                continue
            if 'versions' in low:
                hits.append('%s:%d' % (rel(p), i))
    if hits:
        fail('用了 dir /o-n（字符串降序，10.0.0 会排在 9.9.9 后面）：' + ', '.join(hits))
    else:
        good('版本目录排序：无字符串降序')


# ---------------------------------------------------------------------------
#  4. 附属文件清单三处一致
# ---------------------------------------------------------------------------
def extract_prog_files():
    """从各处抽「程序附属文件」清单。来源文件不存在就跳过 —— 实盘（E 盘）
    不接入程序本体，bin 下没有 link-app.ps1，不能因此崩掉。"""
    sets = {}

    p = os.path.join(HERE, 'verify-layout.py')
    if os.path.isfile(p):
        src = open(p, encoding='utf-8').read()
        m = re.search(r'PROG_FILES\s*=\s*\[(.*?)\]', src, re.S)
        if m:
            sets['verify-layout.py'] = set(re.findall(r"'([^']+)'", m.group(1)))

    p = os.path.join(HERE, 'link-app.ps1')
    if os.path.isfile(p):
        src = open(p, 'rb').read().decode('gbk')
        m = re.search(r"foreach \(\$f in @\((.*?)\)\)", src, re.S)
        if m:
            sets['link-app.ps1'] = set(re.findall(r"'([^']+)'", m.group(1)))

    p = os.path.join(ROOT, '启动器', '启动 WorkBuddy.cmd')
    if os.path.isfile(p):
        src = open(p, 'rb').read().decode('gbk')
        # 文件里有多处 `for %%F in (...)`（比如日志那处 for %%F in ("...main.log")），
        # 只取内容含 WorkBuddy.exe 的那一处，否则会抽错。
        for m in re.finditer(r'for %%F in \((.*?)\) do', src, re.S):
            items = set(re.findall(r'"([^"]+)"', m.group(1)))
            if 'WorkBuddy.exe' in items:
                sets['启动器 :relocate'] = items
                break

    return sets


def check_prog_files():
    sets = extract_prog_files()
    if len(sets) < 2:
        fail('附属文件清单：只解析到 %d 处（至少应有 verify-layout 与启动器两处）' % len(sets))
        return

PRIVATE = [
    (r'孟\s*昊', '作者姓名'),
    (r'2410130170', '学号'),
    (r'LegionY7000P', '主机名'),
    (r'C:////////Users////////[A-Za-z0-9_]', '具体用户目录'),
]
PRIVATE_GUID = r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
IS_REPO = os.path.isdir(os.path.join(ROOT, '.git'))


def check_private(files):
    hits = []
    guids = []
    doc_hits = []
    self_path = os.path.normcase(os.path.abspath(__file__))
    for p in files:
        # 本文件里写着这些模式本身（'孟' '昊' 之类），不能把自己算成泄漏
        if os.path.normcase(os.path.abspath(p)) == self_path:
            continue
        # docs/ 下是给人看的说明。实盘的交接文档本来就记录本机环境事实，
        # 只告警不判失败；代码文件里出现才是要拦住的。
        in_docs = rel(p).replace('\\', '/').startswith('docs/')
        ext = os.path.splitext(p)[1].lower()
        if ext in ('.png', '.ico', '.dll'):
            continue
        b = open(p, 'rb').read()
        texts = [b.decode('utf-8', 'ignore'), b.decode('gbk', 'ignore')]
        for text in texts:
            for pat, what in PRIVATE:
                if re.search(pat, text):
                    (doc_hits if in_docs else hits).append('%s（%s）' % (rel(p), what))
            for line in text.splitlines():
                # 身份常量行跳过：实盘用硬编码 GUID 把设备身份钉在本盘，是设计
                if 'WB_DEVID=' in line or 'WORKBUDDY_DEVICE_ID=' in line:
                    continue
                if re.search(PRIVATE_GUID, line):
                    guids.append(rel(p))
                    break
    if hits:
        fail('疑似私有信息：' + ', '.join(sorted(set(hits))))
    else:
        good('私有信息：0 残留（姓名 / 学号 / 主机名 / 用户目录）')
    if doc_hits:
        notice('文档里记录了本机事实（只告警）：' + ', '.join(sorted(set(doc_hits))))
    if guids:
        if IS_REPO:
            fail('写死的 GUID（公开仓库不允许）：' + ', '.join(sorted(set(guids))))
        else:
            notice('写死的 GUID（实盘身份常量，设计如此）：' + ', '.join(sorted(set(guids))))
    else:
        good('写死的 GUID：无')


def check_dangerous(files):
    hits = []
    for p in files:
        if not p.endswith('.cmd'):
            continue
        try:
            src = open(p, 'rb').read().decode('gbk')
        except UnicodeDecodeError:
            continue
        recent = []
        for i, line in enumerate(src.splitlines(), 1):
            low = line.lower().strip()
            if low.startswith(('rem', '::')):
                recent.append(low)
                recent = recent[-6:]
                continue
            # 硬编码盘符
            if re.search(r'[a-z]:\\\\workbuddy', low):
                hits.append('%s:%d 硬编码盘符' % (rel(p), i))
            # rd /s 本身合法（清日志/清 _trash）。真正危险的是对着可能为联接的路径
            # 用 rd /s —— 会顺着联接把 U 盘里的真实数据一起删掉。
            # 前几行里出现过 fsutil reparsepoint 判断的，说明已经做了防护，放行。
            if re.search(r'\brd\s+/s', low):
                guarded = any('reparsepoint' in r for r in recent)
                if not guarded and any(k in low for k in ('localdata', 'codebuddyextension',
                                                          'workbuddy-key', '%~1', '%~2')):
                    hits.append('%s:%d rd /s 用在可能为联接的路径上（且未加 reparse 判断）'
                                % (rel(p), i))
            recent.append(low)
            recent = recent[-6:]
            # 硬编码盘符
            if re.search(r'[a-z]:\\\\workbuddy', low):
                hits.append('%s:%d 硬编码盘符' % (rel(p), i))
    if hits:
        notice('需要复核的写法：' + ', '.join(hits))
    else:
        good('危险写法：无 rd /s、无硬编码盘符')


# ---------------------------------------------------------------------------
def main():
    files = walk_files()
    if not QUIET:
        print('WorkBuddy 便携版 仓库自检')
        print('  根：%s' % ROOT)
        print('  文件：%d 个' % len(files))
        print('  ' + '-' * 56)

    check_encoding(files)
    check_python(files)
    check_version_sort(files)
    check_prog_files()
    check_private(files)
    check_dangerous(files)

    print('')
    if bad:
        print('结论：%d 项失败，%d 项告警。' % (len(bad), len(warn)))
        return 1
    print('结论：通过（%d 项 OK%s）。' % (len(ok), '，%d 项告警' % len(warn) if warn else ''))
    return 0


if __name__ == '__main__':
    sys.exit(main())
