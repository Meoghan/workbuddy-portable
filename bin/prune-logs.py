# -*- coding: utf-8 -*-
"""
prune-logs.py —— 日志与临时文件轮转（U 盘友好，只碰 logs 与 temp）

背景：2026-12-11 体检发现 .workbuddy\\logs 涨到 111 MB，其中 sandbox 日志 72 MB、
两天前的日期目录 34 MB。这些不清理会一直累积，而 U 盘的删除是很慢的，
所以策略是「小步常清」而不是「攒大了再删」：
  * 日期目录 / sandbox/YYYYMMDD 超过 --days 天 → 整目录删
  * 日志目录下的其它零散文件超过 --days 天 → 删除
  * 单个日志超过 --cap-mb → 只保留尾部 32 KB（文件是被追加写的，截断比删除安全）
  * data\\temp 超过 --days 天的残留 → 删除（排除 lnk-backup / *.stamp / 正在写入的）

安全边界（写死，不提供参数）：
  只处理 <Root>\\.workbuddy\\logs、<Root>\\logs、<Root>\\data 下的一级 *.log、
  和 <Root>\\data\\temp。绝不进 workspace / projects / plugins / binaries / app。

用法：
  python bin\\prune-logs.py                 # 正常清理，天数 7、单文件上限 8 MB
  python bin\\prune-logs.py --dry-run       # 只报告，不动手
  python bin\\prune-logs.py --days 3        # 临时收紧保留天数
  python bin\\prune-logs.py --json out.json # 额外落一份机器可读结果
退出码：0 = 正常（有无清理都算正常）；1 = 参数/路径错误
"""

import argparse
import ctypes
import json
import os
import re
import shutil
import sys
import time

TAIL_KEEP = 32 * 1024          # 大文件截断后保留的尾部字节
RECENT_LOCK = 15 * 60          # 15 分钟内改过的文件视为"可能正在写"，不截断
DATE_DIR = re.compile(r"^\d{4}-\d{2}-\d{2}$")
DATE_SUB = re.compile(r"^\d{8}$")
TEMP_KEEP_NAMES = {"lnk-backup", "prep.stamp", "prune.stamp"}


def setup_stdout():
    """真控制台走 WriteConsoleW（utf-8），只有被重定向时才跟随控制台代码页。"""
    try:
        k = ctypes.windll.kernel32
        mode = ctypes.c_uint()
        if k.GetConsoleMode(k.GetStdHandle(-11), ctypes.byref(mode)):
            return
    except Exception:
        pass
    try:
        cp = "cp%d" % ctypes.windll.kernel32.GetConsoleOutputCP()
        sys.stdout.reconfigure(encoding=cp, errors="replace")
    except Exception:
        try:
            sys.stdout.reconfigure(errors="replace")
        except Exception:
            pass


def human(n):
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return "%.1f %s" % (n, unit) if unit != "B" else "%d B" % n
        n /= 1024.0


def dir_size(path):
    total = 0
    for r, _ds, fs in os.walk(path):
        for f in fs:
            try:
                total += os.path.getsize(os.path.join(r, f))
            except OSError:
                pass
    return total


class Pruner:
    def __init__(self, root, days, cap_mb, dry):
        self.root = root
        self.days = days
        self.cap = int(cap_mb * 1024 * 1024)
        self.dry = dry
        self.now = time.time()
        self.cutoff = self.now - days * 86400
        self.freed = 0
        self.removed_dirs = []
        self.removed_files = []
        self.trimmed = []
        self.skipped = []
        self.errors = []

    # ---------------- 基本动作 ----------------
    def rm_dir(self, path, why):
        try:
            size = dir_size(path)
        except Exception:
            size = 0
        if self.dry:
            self.removed_dirs.append((path, size, why))
            self.freed += size
            return True
        ok = False
        # 先整目录 rename 到盘根短名：同卷瞬间完成，且能绕开 >260 字符路径的 rd 限制
        short = None
        for i in range(10):
            cand = "%s\\_pl%d" % (os.path.splitdrive(path)[0] + "\\", i)
            if not os.path.exists(cand):
                short = cand
                break
        if short:
            try:
                os.rename(path, short)
                ok = subprocess_rd(short)
                if ok:
                    size = dir_size(short) if os.path.exists(short) else size
            except Exception:
                short = None
        if not ok:
            try:
                shutil.rmtree(path, ignore_errors=False)
                ok = True
            except Exception as e:
                self.errors.append("%s: %s" % (path, e))
                return False
        if ok:
            self.removed_dirs.append((path, size, why))
            self.freed += size
        return ok

    def rm_file(self, path, why):
        try:
            size = os.path.getsize(path)
        except OSError:
            return False
        if self.dry:
            self.removed_files.append((path, size, why))
            self.freed += size
            return True
        try:
            os.remove(path)
            self.removed_files.append((path, size, why))
            self.freed += size
            return True
        except Exception as e:
            self.skipped.append("%s（占用中：%s）" % (path, type(e).__name__))
            return False

    def trim_file(self, path):
        """大文件只留尾部，避免把还在被追加写的句柄彻底弄坏。"""
        try:
            st = os.stat(path)
        except OSError:
            return
        if st.st_size <= self.cap:
            return
        if self.now - st.st_mtime < RECENT_LOCK:
            self.skipped.append("%s（刚被写过，跳过）" % path)
            return
        keep = min(TAIL_KEEP, st.st_size)
        if self.dry:
            self.trimmed.append((path, st.st_size, keep))
            self.freed += st.st_size - keep
            return
        try:
            with open(path, "rb") as f:
                f.seek(-keep, os.SEEK_END)
                tail = f.read()
            with open(path, "wb") as f:
                f.write(b"...[prune-logs: older content dropped]...\n")
                f.write(tail)
            self.trimmed.append((path, st.st_size, keep))
            self.freed += st.st_size - keep - 40
        except Exception as e:
            self.skipped.append("%s（截断失败：%s）" % (path, type(e).__name__))

    # ---------------- 各段策略 ----------------
    def dated_dirs(self, parent, pattern, label):
        if not os.path.isdir(parent):
            return
        for name in sorted(os.listdir(parent)):
            p = os.path.join(parent, name)
            if not os.path.isdir(p) or not pattern.match(name):
                continue
            try:
                mt = os.path.getmtime(p)
            except OSError:
                continue
            if mt < self.cutoff:
                self.rm_dir(p, "%s 超 %d 天" % (label, self.days))

    def stale_files(self, base, label):
        """按 mtime 清掉超过保留天数的零散文件（只下探该 base 内部）。"""
        if not os.path.isdir(base):
            return
        for r, ds, fs in os.walk(base):
            # 日期目录由 dated_dirs 整段处理，这里跳过以免重复计数
            ds[:] = [d for d in ds if not (DATE_DIR.match(d) or DATE_SUB.match(d))]
            for f in fs:
                p = os.path.join(r, f)
                try:
                    if os.path.getmtime(p) < self.cutoff:
                        self.rm_file(p, "%s 超 %d 天" % (label, self.days))
                except OSError:
                    pass

    def cap_files(self, base):
        """大小上限：只对 *.log / *.jsonl / *.txt。"""
        if not os.path.isdir(base):
            return
        for r, _ds, fs in os.walk(base):
            for f in fs:
                low = f.lower()
                if not low.endswith((".log", ".jsonl", ".txt")):
                    continue
                self.trim_file(os.path.join(r, f))

    def loose_root_logs(self, base, pattern_re):
        if not os.path.isdir(base):
            return
        for name in os.listdir(base):
            p = os.path.join(base, name)
            if os.path.isfile(p) and pattern_re.search(name):
                self.trim_file(p)

    def stale_temp(self):
        temp = os.path.join(self.root, "data", "temp")
        if not os.path.isdir(temp):
            return
        for name in os.listdir(temp):
            if name in TEMP_KEEP_NAMES:
                continue
            p = os.path.join(temp, name)
            try:
                mt = os.path.getmtime(p)
            except OSError:
                continue
            if mt >= self.cutoff:
                continue
            if os.path.isdir(p):
                self.rm_dir(p, "temp 残留超 %d 天" % self.days)
            else:
                self.rm_file(p, "temp 残留超 %d 天" % self.days)

    # ---------------- 主流程 ----------------
    def run(self):
        logs = os.path.join(self.root, ".workbuddy", "logs")
        self.dated_dirs(logs, DATE_DIR, "日志日期目录")
        self.dated_dirs(os.path.join(logs, "sandbox"), DATE_SUB, "沙盘日志")
        self.stale_files(logs, "日志")
        self.cap_files(logs)

        # 启动器自己写的两份日志
        proj_logs = os.path.join(self.root, "logs")
        self.stale_files(proj_logs, "启动日志")
        self.cap_files(proj_logs)
        self.loose_root_logs(os.path.join(self.root, "data"), re.compile(r"\.log$", re.I))

        self.stale_temp()


def subprocess_rd(path):
    """用 rd /s /q 删已改名为短路径的目录；失败返回 False 交给 rmtree。"""
    import subprocess
    try:
        p = subprocess.run(["cmd.exe", "/c", "rd", "/s", "/q", path],
                           capture_output=True, timeout=1800)
        return p.returncode == 0 and not os.path.exists(path)
    except Exception:
        return False


def main():
    setup_stdout()
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--root", default="")
    ap.add_argument("--days", type=int, default=7)
    ap.add_argument("--cap-mb", type=float, default=8.0)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--stat", action="store_true", help="只报告占用，不清理")
    ap.add_argument("--quiet", action="store_true")
    ap.add_argument("--json", default="")
    a = ap.parse_args()

    root = a.root or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    root = root.rstrip("\\")
    if not os.path.isdir(os.path.join(root, ".workbuddy")):
        print("PRUNE err  不是预期的程序根：%s" % root)
        return 1

    if a.stat:
        print("占用统计  程序根 %s" % root)
        for label, rel in (("运行日志", ".workbuddy/logs"),
                           ("沙盘日志", ".workbuddy/logs/sandbox"),
                           ("临时目录", "data/temp"),
                           ("回收暂存", "data/_trash"),
                           ("旧版连接器源", ".workbuddy/connectors-marketplace-sources/legacy")):
            p = os.path.join(root, rel.replace("/", "\\"))
            if os.path.isdir(p):
                n = 0
                for _r, _d, fs in os.walk(p):
                    n += len(fs)
                print("  %-12s %9s  %d 个文件" % (label, human(dir_size(p)), n))
        try:
            import shutil as _sh
            total, used, free = _sh.disk_usage(root[:2] + "\\")
            print("  磁盘 %s  已用 %s / 总 %s，剩余 %s"
                  % (root[:2], human(used), human(total), human(free)))
        except Exception:
            pass
        return 0

    t0 = time.perf_counter()
    p = Pruner(root, a.days, a.cap_mb, a.dry_run)
    p.run()
    ms = (time.perf_counter() - t0) * 1000

    if not a.quiet:
        tag = "（演练）" if a.dry_run else ""
        print("PRUNE%s 保留 %d 天 / 单文件上限 %.0f MB / 用时 %.0f ms"
              % (tag, a.days, a.cap_mb, ms))
        for path, size, why in p.removed_dirs:
            print("  删目录  %-8s %s   [%s]" % (human(size), os.path.basename(path), why))
        shown = 0
        for path, size, why in p.removed_files:
            if shown >= 12:
                print("  ... 另有 %d 个文件" % (len(p.removed_files) - shown))
                break
            print("  删文件  %-8s %s   [%s]" % (human(size), os.path.basename(path), why))
            shown += 1
        for path, before, keep in p.trimmed:
            print("  截断    %-8s %s  留尾部 %s" % (human(before), os.path.basename(path), human(keep)))
        for s in p.skipped:
            print("  跳过  %s" % s)
        for s in p.errors:
            print("  错误  %s" % s)
        print("PRUNE done  释放 %s（%d 目录 / %d 文件 / %d 截断）"
              % (human(p.freed), len(p.removed_dirs), len(p.removed_files), len(p.trimmed)))

    if a.json:
        try:
            with open(a.json, "w", encoding="utf-8") as f:
                json.dump({
                    "root": root, "days": a.days, "cap_mb": a.cap_mb,
                    "dry_run": a.dry_run, "freed": p.freed,
                    "dirs": [[x[0], x[1], x[2]] for x in p.removed_dirs],
                    "files": [[x[0], x[1], x[2]] for x in p.removed_files],
                    "trimmed": [[x[0], x[1], x[2]] for x in p.trimmed],
                    "skipped": p.skipped, "errors": p.errors,
                }, f, ensure_ascii=False, indent=1)
        except Exception:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
