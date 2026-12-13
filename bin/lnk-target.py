# -*- coding: utf-8 -*-
"""快捷方式目标的唯一判定处。

两个布局下都要能给出「双击该走哪个程序」：
    - 新版：启动器\\WorkBuddy启动.ps1（无窗口 GUI 启动卡，powershell -WindowStyle Hidden 承载）
    - 旧版/兜底：启动器\\启动 WorkBuddy.cmd（黑框，但永远可用）

调用方：make-lnk-com.py / fix-lnk-icon.py / verify-layout.py
新增或搬动启动器时，只改这里。
"""
import os

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.normpath(os.path.join(HERE, '..'))
DRIVE = os.path.splitdrive(APP)[0]

UI_SCRIPT = 'WorkBuddy启动.ps1'
CMD_SCRIPT = '启动 WorkBuddy.cmd'
ICO_NAME = 'workbuddy-mono-bw.ico'
DESC = 'WorkBuddy 便携版'

# 双击时不弹黑框：SW_SHOWMINNOACTIVE，配合 -WindowStyle Hidden 立即隐藏
SHOW_MINNOACTIVE = 7


def launch_dir(app=None):
    app = app or APP
    for d in (os.path.join(app, '启动器'), app):
        if (os.path.isfile(os.path.join(d, UI_SCRIPT))
                or os.path.isfile(os.path.join(d, CMD_SCRIPT))):
            return d
    return os.path.join(app, '启动器')


def powershell_exe():
    root = os.environ.get('SystemRoot') or r'C:\Windows'
    return os.path.join(root, 'System32', 'WindowsPowerShell', 'v1.0',
                        'powershell.exe')


def resolve(app=None):
    """返回 dict(target, args, workdir, icon, kind, show_cmd, desc)。

    kind='ui'  -> 无窗口启动卡
    kind='cmd' -> 纯 cmd 兜底
    """
    app = app or APP
    d = launch_dir(app)
    ico = os.path.join(d, ICO_NAME)
    ps = os.path.join(d, UI_SCRIPT)
    cmd = os.path.join(d, CMD_SCRIPT)

    if os.path.isfile(ps):
        return {
            'target': powershell_exe(),
            'args': ('-NoProfile -NonInteractive -ExecutionPolicy Bypass '
                     '-WindowStyle Hidden -File "%s"' % ps),
            'workdir': d,
            'icon': ico,
            'kind': 'ui',
            'script': ps,
            'show_cmd': SHOW_MINNOACTIVE,
            'desc': DESC,
        }
    return {
        'target': cmd,
        'args': '',
        'workdir': d,
        'icon': ico,
        'kind': 'cmd',
        'script': cmd,
        'show_cmd': SHOW_MINNOACTIVE,
        'desc': DESC,
    }


def lnk_paths(app=None):
    app = app or APP
    out = []
    for p in (os.path.join(app, 'WorkBuddy.lnk'),
              os.path.join(os.path.splitdrive(app)[0] + os.sep, 'WorkBuddy.lnk')):
        if p not in out:
            out.append(p)
    return out


if __name__ == '__main__':
    import json
    print(json.dumps(resolve(), ensure_ascii=False, indent=2))
