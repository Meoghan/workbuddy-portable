#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""便携版换机器/换盘符后的路径归一 + 设备身份自检。

【问题一】换盘符后历史对话「能读不能发」
  便携版把会话、工作区、项目目录全部按绝对路径记录。换机器后 U 盘盘符会变
  （机房 F:、家里 E:），于是历史对话的 jsonl 还能读到，但 sessions.cwd 指向
  不存在的旧盘符目录，主进程把 cwd 解析成 "/"，发送即报
  「抱歉，发生未知错误暂无响应」，从此无法继续任何旧对话。
  本脚本在应用启动前把这些写死的旧盘符统一改到当前盘符：
    1) workbuddy.db：sessions.cwd / workspaces.path / spaces.* / space_folders.path
       / workspace_trust_decisions.workspace_key，并把因路径失效残留的 error
       状态复位为 active；
    2) .workbuddy\\projects\\<盘符键> 目录改名到当前盘符；
    3) 侧栏快照、storage 快照等 json 里的旧盘符前缀（正斜杠/反斜杠两种写法）。

【问题二】设备身份自检
  服务端「设备」认的是 machineId，默认取自主机 MachineGuid；只有启动器的
  CLIENT_INFO_MACHINE_ID / WORKBUDDY_DEVICE_ID 才能把它钉成 U 盘专属值。
  --check 会把 device-id、启动器 WB_DEVID、当前进程环境变量、主机 MachineGuid
  以及日志里最近一次真实上报的 machineId 一起打出来，便于确认是否真的独立。

用法：
  python fix-drive-paths.py --root D:\\WorkBuddy            # 修正（启动器每次启动前调用）
  python fix-drive-paths.py --root D:\\WorkBuddy --check     # 只体检，不写盘
正常时零输出、零改动。幂等，可重复执行。
"""

import argparse
import os
import re
import sqlite3
import sys
from pathlib import Path

# 需要做盘符归一的文本列；表/列不存在时自动跳过（版本差异）
TEXT_COLUMNS = [
    ("sessions", "cwd"),
    ("sessions", "project_id"),
    ("workspaces", "path"),
    ("spaces", "name"),
    ("spaces", "primary_folder_path"),
    ("spaces", "create_folder_path"),
    ("space_folders", "path"),
    ("workspace_trust_decisions", "workspace_key"),
]

# 只改写 json 的目录（相对 root），避免扫 cache / binaries / workspace 大文件
JSON_DIRS = [
    ".workbuddy",
    ".workbuddy/app",
    ".workbuddy/storage",
    ".workbuddy/skills",
    ".workbuddy/plugins",
    ".workbuddy/extensions",
    ".workbuddy/connectors",
]

DRY = False
actions = []

# Windows 控制台是 cp936：把输出编码对齐，否则中文全部乱码
if os.name == "nt":
    try:
        if (sys.stdout.encoding or "").lower() not in ("gbk", "cp936", "gb2312"):
            sys.stdout.reconfigure(encoding="gbk", errors="replace")
    except Exception:
        pass


def note(kind: str, msg: str) -> None:
    actions.append("%-7s %s" % (kind, msg))


def build_path_re(leaf: str):
    # 匹配 <盘符>:(\\+|/+ )+<leaf>，例如 F:\WorkBuddy、F:/WorkBuddy、F:\\WorkBuddy
    return re.compile(
        r"(?i)^([A-Za-z]):((?:\\+|/+))" + re.escape(leaf) + r"(?=[\\/]|$)"
    )


def remap(value, cur_drive: str, path_re):
    if not isinstance(value, str):
        return value
    m = path_re.match(value)
    if not m:
        return value
    if m.group(1).upper() == cur_drive.upper():
        return value
    return cur_drive.upper() + ":" + m.group(2) + value[m.end(2):]


def fix_db(db_path: Path, cur_drive: str, path_re) -> None:
    if not db_path.exists():
        return
    try:
        con = sqlite3.connect(str(db_path), timeout=8)
    except Exception as e:
        note("WARN", "db open failed: %s (%s)" % (db_path.name, e))
        return

    try:
        con.execute("PRAGMA busy_timeout=8000")
        tables = {
            r[0] for r in con.execute(
                "select name from sqlite_master where type='table'"
            ).fetchall()
        }

        # ---- 1. 文本列里的旧盘符 ----
        for table, col in TEXT_COLUMNS:
            if table not in tables:
                continue
            cols = {r[1] for r in con.execute("PRAGMA table_info(%s)" % table).fetchall()}
            if col not in cols:
                continue
            try:
                rows = con.execute('select rowid, "%s" from "%s"' % (col, table)).fetchall()
            except sqlite3.Error:
                continue
            for rowid, old in rows:
                new = remap(old, cur_drive, path_re)
                if new == old:
                    continue
                kind = "NEED" if DRY else "DB"
                if table == "workspaces" and col == "path" and not DRY:
                    # path 是主键，先合并已存在的同路径记录，避免主键冲突
                    dup = con.execute(
                        "select last_opened_at from workspaces where path=?", (new,)
                    ).fetchone()
                    if dup is not None:
                        con.execute(
                            "update workspaces set last_opened_at=? where path=?",
                            (max(int(dup[0] or 0), _workspace_ts(con, old)), new),
                        )
                        con.execute("delete from workspaces where path=?", (old,))
                        note(kind, "workspaces.path  merge %s -> %s" % (old, new))
                        continue
                    con.execute(
                        'update "workspaces" set "path"=? where rowid=?', (new, rowid)
                    )
                    note(kind, "%s.%s  %s -> %s" % (table, col, old, new))
                    continue
                if not DRY:
                    con.execute(
                        'update "%s" set "%s"=? where rowid=?' % (table, col), (new, rowid)
                    )
                note(kind, "%s.%s  %s -> %s" % (table, col, old, new))

        # ---- 2. 失效路径残留的 error 状态复位 ----
        if "sessions" in tables:
            rows = con.execute(
                "select rowid, cwd from sessions where status in ('error','failed')"
            ).fetchall()
            for rowid, cwd in rows:
                target = remap(cwd, cur_drive, path_re)
                if target and os.path.isdir(target):
                    kind = "NEED" if DRY else "DB"
                    if not DRY:
                        con.execute(
                            "update sessions set status='active' where rowid=?", (rowid,)
                        )
                    note(kind, "sessions.status -> active (%s)" % target)

        if not DRY:
            con.commit()
    except Exception as e:
        note("WARN", "db patch failed: %s" % e)
    finally:
        con.close()


def _workspace_ts(con, path: str) -> int:
    try:
        r = con.execute(
            "select last_opened_at from workspaces where path=?", (path,)
        ).fetchone()
        return int(r[0]) if r and r[0] is not None else 0
    except sqlite3.Error:
        return 0


def fix_aux_db(db_path: Path, cur_drive: str, path_re, pairs) -> None:
    """附属库（会话提交索引等）：同样是绝对路径主键，换盘符后要跟着改。"""
    if not db_path.exists():
        return
    try:
        con = sqlite3.connect(str(db_path), timeout=8)
    except Exception as e:
        note("WARN", "db open failed: %s (%s)" % (db_path.name, e))
        return
    try:
        con.execute("PRAGMA busy_timeout=8000")
        tables = {
            r[0] for r in con.execute(
                "select name from sqlite_master where type='table'"
            ).fetchall()
        }
        for table, col in pairs:
            if table not in tables:
                continue
            try:
                rows = con.execute('select rowid, "%s" from "%s"' % (col, table)).fetchall()
            except sqlite3.Error:
                continue
            for rowid, old in rows:
                new = remap(old, cur_drive, path_re)
                if new == old:
                    continue
                kind = "NEED" if DRY else "DB"
                if not DRY:
                    dup = con.execute(
                        'select 1 from "%s" where "%s"=?' % (table, col), (new,)
                    ).fetchone()
                    if dup is not None:
                        con.execute('delete from "%s" where rowid=?' % table, (rowid,))
                        note(kind, "%s.%s  drop dup %s" % (table, col, old))
                        continue
                    con.execute(
                        'update "%s" set "%s"=? where rowid=?' % (table, col), (new, rowid)
                    )
                note(kind, "%s.%s  %s -> %s" % (table, col, old, new))
        if not DRY:
            con.commit()
    except Exception as e:
        note("WARN", "db patch failed: %s (%s)" % (db_path.name, e))
    finally:
        con.close()


def fix_projects(root: Path, cur_drive: str, leaf: str) -> None:
    """projects\\F-WorkBuddy-workspace-xxx -> projects\\E-WorkBuddy-workspace-xxx"""
    proj = root / ".workbuddy" / "projects"
    if not proj.is_dir():
        return
    prefix_rest = leaf + "-"
    for d in sorted(proj.iterdir()):
        if not d.is_dir():
            continue
        m = re.match(r"^([A-Za-z])-(.+)$", d.name)
        if not m or m.group(1).upper() == cur_drive.upper():
            continue
        if not m.group(2).startswith(prefix_rest):
            continue
        new_name = cur_drive.upper() + "-" + m.group(2)
        target = proj / new_name
        if target.exists():
            note("SKIP", "projects\\%s  (target exists)" % d.name)
            continue
        if DRY:
            note("NEED", "projects\\%s -> %s" % (d.name, new_name))
            continue
        try:
            d.rename(target)
            note("DIR", "projects\\%s -> %s" % (d.name, new_name))
        except OSError as e:
            note("WARN", "rename %s failed: %s" % (d.name, e))


def fix_json(root: Path, cur_drive: str, leaf: str) -> None:
    # 前面不能是字母/数字：否则 workbuddy://workbuddy、https://... 里的 "y:" "s:"
    # 会被当成盘符，替换后把 URL 写坏（product-snapshots 里的 mcpSchemaUrl 就踩过）
    text_re = re.compile(r"(?i)(?<![A-Za-z0-9_])([A-Za-z]):((?:\\+|/+))" + re.escape(leaf))
    seen = set()

    def handle(p: Path):
        try:
            if p.stat().st_size > 1024 * 1024 or p.name.endswith(".bak"):
                return
            raw = p.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            return
        if leaf not in raw:
            return
        new = text_re.sub(
            lambda m: (
                m.group(0)
                if m.group(1).upper() == cur_drive.upper()
                else cur_drive.upper() + ":" + m.group(2) + leaf
            ),
            raw,
        )
        if new == raw:
            return
        if DRY:
            note("NEED", str(p))
            return
        try:
            p.write_text(new, encoding="utf-8")
            note("JSON", str(p))
        except OSError as e:
            note("WARN", "write %s failed: %s" % (p, e))

    for rel in JSON_DIRS:
        base = root / rel
        if not base.is_dir():
            continue
        depth = 3 if rel == ".workbuddy" else 4
        for dirpath, dirnames, filenames in os.walk(base):
            base_depth = str(dirpath).count(os.sep) - str(base).count(os.sep)
            if base_depth >= depth:
                dirnames[:] = []
            dirnames[:] = [x for x in dirnames if x.lower() != "cache"]
            for fn in filenames:
                if not fn.lower().endswith(".json"):
                    continue
                p = Path(dirpath) / fn
                if p in seen:
                    continue
                seen.add(p)
                handle(p)


# ---------------------------------------------------------------- 身份自检


def launcher_value(root: Path, key: str):
    """从启动器里读某个 set "KEY=value"（启动器是 GBK，不能按 UTF-8 读）"""
    cmd = root / "启动 WorkBuddy.cmd"
    if not cmd.exists():
        cmd = root / "启动器" / "启动 WorkBuddy.cmd"
    if not cmd.exists():
        return None
    try:
        txt = cmd.read_bytes().decode("cp936", errors="ignore")
    except OSError:
        return None
    m = re.search(r'set\s+"' + re.escape(key) + r'=([^"]*)"', txt)
    return m.group(1).strip() if m else None


def launcher_devid(root: Path):
    return launcher_value(root, "WB_DEVID")


def read_text(p: Path):
    try:
        return p.read_text(encoding="utf-8", errors="ignore").strip()
    except OSError:
        return ""


def last_reported_machine_id(root: Path):
    """从最近一天的日志里找最后一条真实上报的 machineId。"""
    logs = root / ".workbuddy" / "logs"
    if not logs.is_dir():
        return None, None
    days = sorted([d for d in logs.iterdir() if d.is_dir() and d.name[:2] == "20"])
    for day in reversed(days):
        files = sorted(
            [f for f in day.glob("*.log") if f.is_file()],
            key=lambda f: f.stat().st_mtime,
            reverse=True,
        )
        for f in files[:6]:
            try:
                txt = f.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            hits = re.findall(r'"machineId":"([0-9a-fA-F-]{8,})"', txt)
            if hits:
                return hits[-1], f.name
    return None, None


def last_reported_device_name(root: Path):
    """从 edge-sync 日志里取最后一次真正上报的 deviceName —— 手机端「设备」显示的就是它。"""
    logs = root / ".workbuddy" / "logs"
    if not logs.is_dir():
        return None, None
    days = sorted([d for d in logs.iterdir() if d.is_dir() and d.name[:2] == "20"])
    for day in reversed(days):
        f = day / "edge-sync.log"
        if not f.is_file():
            continue
        try:
            txt = f.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        hits = re.findall(r"CHANNEL-CREDS: fetching .*?deviceName=(\S+)", txt)
        if hits:
            return hits[-1], f.name
    return None, None


def host_machine_guid():
    try:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Cryptography"
        ) as k:
            return winreg.QueryValueEx(k, "MachineGuid")[0]
    except Exception:
        return None


def identity_report(root: Path) -> None:
    devid = read_text(root / ".workbuddy" / "device-id")
    devid_m = read_text(root / ".workbuddy" / "device-id.machine")
    launch = launcher_devid(root)
    env_id = os.environ.get("CLIENT_INFO_MACHINE_ID", "")
    env_dev = os.environ.get("WORKBUDDY_DEVICE_ID", "")
    guid = host_machine_guid()
    reported, src = last_reported_machine_id(root)

    def ok(flag):
        return "OK  " if flag else "FAIL"

    print("---- 设备身份 ----")
    print("  %s device-id                %s" % (ok(bool(devid)), devid or "(缺失)"))
    print("  %s device-id.machine        %s" % (ok(devid_m == devid and bool(devid)),
                                                devid_m or "(缺失)"))
    print("  %s 启动器 WB_DEVID          %s" % (ok(launch == devid), launch or "(未读到)"))
    if env_id:
        print("  %s CLIENT_INFO_MACHINE_ID  %s" % (ok(env_id == devid), env_id))
    else:
        print("  --  CLIENT_INFO_MACHINE_ID  (当前进程未设置；从启动器启动时才有)")
    if env_dev:
        print("  %s WORKBUDDY_DEVICE_ID     %s" % (ok(env_dev == devid), env_dev))
    if guid:
        same = (guid or "").lower() == (devid or "").lower()
        print("  %s 主机 MachineGuid         %s%s"
              % (ok(not same), guid, "   <= 与 U 盘 identity 相同，会被服务端当成主机" if same else ""))
    if reported:
        same = reported.lower() == (devid or "").lower()
        print("  %s 日志最近上报 machineId   %s  (%s)" % (ok(same), reported, src))
        if not same:
            print("        -> 说明仍有一路用主机 MachineGuid 上报；确认是从启动器启动的")
    else:
        print("  --  日志最近上报 machineId   (尚未产生)")

    # 设备显示名：手机端「设备」列表认的是 edge-sync 上报的 deviceName
    dev_name = (os.environ.get("WORKBUDDY_OHOS_DEVICE_NAME", "").strip()
                or (launcher_value(root, "WB_DEVICE_NAME") or ""))
    edge_name, edge_src = last_reported_device_name(root)
    if dev_name:
        print("  OK   期望设备显示名          %s" % dev_name)
    else:
        print("  --   期望设备显示名          (启动器里没读到；手机端会用主机名)")
    if edge_name:
        same = edge_name == dev_name
        print("  %s 日志上报 deviceName      %s  (%s)"
              % ("OK  " if same else "FAIL", edge_name, edge_src))
        if not same:
            print("        -> 说明本次不是从启动器启动的，或启动器里没设 WORKBUDDY_OHOS_DEVICE_NAME")
    else:
        print("  --   日志上报 deviceName      (尚未产生)")


def main() -> int:
    global DRY
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--check", action="store_true", help="只体检不写盘")
    args = ap.parse_args()
    DRY = args.check

    root = Path(args.root.rstrip("\\/"))
    if not root.is_dir():
        print("ROOT missing: %s" % root)
        return 1

    cur_drive = root.drive[:1] or "C"
    # leaf 必须是「盘根下第一段目录名」，不能是 root.name。
    # 2026-12-09 事故后程序搬进 app\，root.name 变成 "app"：
    #   - build_path_re("app") 匹配不到 <盘符>:\WorkBuddy\app\...
    #   - fix_projects 的键名前缀变成 "app-"，匹配不到 E-WorkBuddy-app-workspace-xxx
    #   换盘后历史会话会打不开，且这里不报错（静默失效）。
    _parts = [p for p in root.parts if not p.endswith(':') and not p.endswith(':\\')]
    leaf = _parts[0] if _parts else (root.name or "WorkBuddy")
    path_re = build_path_re(leaf)

    if DRY:
        identity_report(root)
        print("---- 路径体检（当前盘 %s:） ----" % cur_drive.upper())

    fix_db(root / ".workbuddy" / "workbuddy.db", cur_drive, path_re)
    fix_aux_db(
        root / ".workbuddy" / "workspace" / "sessions" / "gc_index.sqlite",
        cur_drive,
        path_re,
        [("commits", "path")],
    )
    fix_projects(root, cur_drive, leaf)
    fix_json(root, cur_drive, leaf)

    if actions:
        print("\n".join(actions))
        stale = sum(1 for a in actions if a.startswith("NEED"))
        if DRY:
            print("体检结果：%d 处旧盘符待修正（双击“启动 WorkBuddy.cmd”会自动修）"
                  % stale if stale else "体检结果：路径已全部指向当前盘")
            return 2 if stale else 0
        print("DRIVEFIX drive=%s changed=%d" % (cur_drive.upper(), len(actions)))
    elif DRY:
        print("  路径全部指向当前盘 %s:，无旧盘符残留。" % cur_drive.upper())
    return 0


if __name__ == "__main__":
    sys.exit(main())
