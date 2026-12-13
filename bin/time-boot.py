# -*- coding: utf-8 -*-
"""逐个测量启动器各步骤的墙钟耗时，找出真正拖慢启动的环节。
只读/幂等操作，不杀进程、不启动主程序。"""
import os, re, sys, time, subprocess, shutil

# 程序根由本文件位置推导（bin\ 的上一级），不写死盘符
ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
DATA = os.path.join(ROOT, ".workbuddy")
BIN = os.path.join(ROOT, "bin")


def _pick_appdir():
    """挑 versions 下版本号最大的、含 WorkBuddy-app.exe 的目录。"""
    root = os.path.join(ROOT, "程序", "versions")
    best = None
    if os.path.isdir(root):
        for n in os.listdir(root):
            d = os.path.join(root, n)
            if not os.path.isfile(os.path.join(d, "WorkBuddy-app.exe")):
                continue
            key = tuple(int(x) for x in re.findall(r"\d+", n)[:3])
            if best is None or key > best[0]:
                best = (key, d)
    return best[1] if best else os.path.join(root, "")


APPDIR = _pick_appdir()
TEMP = os.path.join(ROOT, "data", "temp")
PS = r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"
LOGDIR = os.path.join(DATA, "logs")

try:
    sys.stdout.reconfigure(errors="replace")
except Exception:
    pass


def run(label, cmd, timeout=180, cwd=None):
    t0 = time.perf_counter()
    try:
        p = subprocess.run(cmd, shell=isinstance(cmd, str), cwd=cwd or ROOT,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=timeout)
        rc = p.returncode
    except subprocess.TimeoutExpired:
        rc = "TIMEOUT"
    except Exception as e:
        rc = "ERR:%s" % e
    ms = (time.perf_counter() - t0) * 1000
    print("%8.0f ms  rc=%-8s %s" % (ms, rc, label))
    return ms


print("=" * 78)
print("U 盘启动耗时剖析   root=%s" % ROOT)
print("=" * 78)

print("\n-- 一次性的进程启动成本 --")
run("powershell 空启动（-NoProfile -Command exit）",
    [PS, "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", "exit"])
run("cmd /c exit", [os.environ.get("ComSpec", "cmd.exe"), "/c", "exit"])

print("\n-- 启动器实际调用的外部脚本 --")
run("repair-runtime.ps1（第 3 段 运行时自愈）",
    [PS, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
     os.path.join(BIN, "repair-runtime.ps1"), "-Root", ROOT])
run("portable-local.ps1（3.5 段 数据目录挂接）",
    [PS, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
     os.path.join(BIN, "portable-local.ps1"), "-Root", ROOT])

print("\n-- 预热段 --")
node = None
for d in sorted(os.listdir(os.path.join(DATA, "binaries", "node", "versions")), reverse=True):
    p = os.path.join(DATA, "binaries", "node", "versions", d, "node.exe")
    if os.path.isfile(p):
        node = p
        break
py = None
for d in sorted(os.listdir(os.path.join(DATA, "binaries", "python", "versions")), reverse=True):
    p = os.path.join(DATA, "binaries", "python", "versions", d, "python.exe")
    if os.path.isfile(p):
        py = p
        break
git = None
for d in sorted(os.listdir(os.path.join(DATA, "binaries", "PortableGit", "versions")), reverse=True):
    p = os.path.join(DATA, "binaries", "PortableGit", "versions", d, "cmd", "git.exe")
    if os.path.isfile(p):
        git = p
        break

print("   node    = %s" % node)
print("   python  = %s" % py)
print("   git     = %s" % git)
if node:
    run("node -e 0  （第 1 次）", [node, "-e", "0"])
    run("node -e 0  （第 2 次，热）", [node, "-e", "0"])
if py:
    run("python -V", [py, "-V"])
if git:
    run("git --version", [git, "--version"])

asar = os.path.join(APPDIR, "resources", "app.asar")
print("   app.asar = %.1f MB" % (os.path.getsize(asar) / 1048576.0))
if os.path.isdir(TEMP):
    dst = os.path.join(TEMP, "wb-warm.bin")
    t0 = time.perf_counter()
    shutil.copyfile(asar, dst)
    ms_copy = (time.perf_counter() - t0) * 1000
    print("%8.0f ms  %s" % (ms_copy, "copy /b app.asar -> TEMP（预热段那一步）"))
    t0 = time.perf_counter()
    os.remove(dst)
    print("%8.0f ms  %s" % ((time.perf_counter() - t0) * 1000, "del 那个 175MB 临时文件"))

print("\n-- 目录枚举与注册表 --")
run("dir /b /ad /o-n 程序\\versions", [os.environ.get("ComSpec", "cmd.exe"), "/c",
    'dir /b /ad /o-n "%s"' % os.path.join(ROOT, "程序", "versions")])
run("dir /b /ad /o-n binaries\\node\\versions", [os.environ.get("ComSpec", "cmd.exe"), "/c",
    'dir /b /ad /o-n "%s"' % os.path.join(DATA, "binaries", "node", "versions")])
run('reg query ProxyEnable', [os.environ.get("ComSpec", "cmd.exe"), "/c",
    'reg query "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings" /v ProxyEnable'])
run('reg query ProxyServer', [os.environ.get("ComSpec", "cmd.exe"), "/c",
    'reg query "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings" /v ProxyServer'])

print("\n-- 看守循环每轮开销 --")
run("tasklist /fi IMAGENAME | findstr", [os.environ.get("ComSpec", "cmd.exe"), "/c",
    'tasklist /fi "IMAGENAME eq WorkBuddy-app.exe" | findstr /i /c:"WorkBuddy-app.exe"'])
run("findstr 一次扫 main.log（现在每轮扫 4 次）", [os.environ.get("ComSpec", "cmd.exe"), "/c",
    'findstr /c:"renderer-mounted -> ready" "%s"' % os.path.join(LOGDIR, "main.log")])
run("ping -n 3（固定等 2 秒）", [os.environ.get("ComSpec", "cmd.exe"), "/c", "ping -n 3 127.0.0.1"])
run("ping -n 6（看守轮询间隔，等 5 秒）", [os.environ.get("ComSpec", "cmd.exe"), "/c", "ping -n 6 127.0.0.1"])

print("\n-- 启动卡 PowerShell 侧 --")
SPLASH = os.path.join(ROOT, "启动器", "WorkBuddy启动.ps1")
snap = os.path.join(ROOT, "data", "temp", "t-boot-snap.png")
run("启动卡 ps1：加载 WinForms + 画第一帧（--Snapshot 模式）",
    [PS, "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-File", SPLASH,
     "-Snapshot", snap, "-NoFade"])
print("=" * 78)
