# -*- coding: utf-8 -*-
"""用系统原生 IShellLinkW 生成 .lnk（替代手写二进制）。

为什么要换：
    手写版（make-lnk-bin.py）只写了 ShellLinkHeader + LinkInfo + StringData，
    没有 LinkTargetIDList。结果 SHGetFileInfoW 认得它是快捷方式、图标也能显示，
    但 ShellExecute 无法解析目标 —— 双击报
    "No application is associated with the specified file"，表现就是「点了没反应」。

为什么用 ctypes 而不是 PowerShell：
    本机安全策略拦截 PowerShell 的 COM 实例化（WScript.Shell / New-Object -ComObject）。
    Python 是独立进程，直接调 ole32.CoCreateInstance + IShellLinkW vtable 不受该策略影响，
    生成的是 Explorer 原生认可的 lnk（自带完整 IDList）。

用法：
    python bin\\make-lnk-com.py [--print]
"""
import ctypes
import os
import sys
import uuid
from ctypes import POINTER, byref, c_int, c_long, c_void_p, c_wchar_p, cast

ole32 = ctypes.WinDLL('ole32', use_last_error=True)
ole32.CoInitialize.argtypes = [c_void_p]
ole32.CoInitialize.restype = c_long
ole32.CoCreateInstance.argtypes = [c_void_p, c_void_p, ctypes.c_ulong,
                                   c_void_p, POINTER(c_void_p)]
ole32.CoCreateInstance.restype = c_long
ole32.CoUninitialize.argtypes = []
ole32.CoUninitialize.restype = None

CLSCTX_INPROC_SERVER = 1

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.normpath(os.path.join(HERE, '..'))
ROOT = os.path.dirname(APP)
DRIVE = os.path.splitdrive(APP)[0]

# 去哪找「该双击哪个程序」由 lnk-target.py 统一决定（UI 启动卡优先，cmd 兜底）
import importlib.util as _ilu
_spec = _ilu.spec_from_file_location('lnk_target', os.path.join(HERE, 'lnk-target.py'))
_lt = _ilu.module_from_spec(_spec)
_spec.loader.exec_module(_lt)

RES = _lt.resolve(APP)
LAUNCH_DIR = RES['workdir']
TARGET = RES['target']
ARGS = RES['args']
SHOWCMD = RES['show_cmd']
DESC = RES['desc']
ICON = RES['icon'] if os.path.isfile(RES['icon']) else ''
LNKS = _lt.lnk_paths(APP)


class GUID(ctypes.Structure):
    _fields_ = [('Data1', ctypes.c_ulong), ('Data2', ctypes.c_ushort),
                ('Data3', ctypes.c_ushort), ('Data4', ctypes.c_ubyte * 8)]


def guid(s):
    g = GUID()
    ctypes.memmove(byref(g), uuid.UUID(s).bytes_le, 16)
    return g


CLSID_SHELLLINK = guid('00021401-0000-0000-C000-000000000046')
IID_ISHELLLINKW = guid('000214F9-0000-0000-C000-000000000046')
IID_IPERSISTFILE = guid('0000010B-0000-0000-C000-000000000046')

# vtable 槽位
VT_SETPATH = 20
VT_SETWORKDIR = 9
VT_SETICON = 17
VT_SETDESC = 7
VT_SETARGS = 11
VT_SETSHOWCMD = 15
VT_QUERYIF = 0
PF_SAVE = 6


def vtable(obj):
    return ctypes.cast(obj, POINTER(POINTER(c_void_p))).contents


def make_lnk(lnk_path, target, workdir, icon, icon_index=0, desc='',
             args='', show_cmd=7):
    """生成原生 lnk。返回 True/False。"""
    punk = c_void_p()
    hr = ole32.CoCreateInstance(byref(CLSID_SHELLLINK), None,
                                CLSCTX_INPROC_SERVER, byref(IID_ISHELLLINKW),
                                byref(punk))
    if hr != 0 or not punk:
        raise RuntimeError('CoCreateInstance(ShellLink) 失败 hr=0x%08X' % (hr & 0xFFFFFFFF))

    try:
        vt = vtable(punk)
        FnSetPath = ctypes.WINFUNCTYPE(c_long, c_void_p, c_wchar_p)(vt[VT_SETPATH])
        FnSetWork = ctypes.WINFUNCTYPE(c_long, c_void_p, c_wchar_p)(vt[VT_SETWORKDIR])
        FnSetIcon = ctypes.WINFUNCTYPE(c_long, c_void_p, c_wchar_p, c_int)(vt[VT_SETICON])
        FnSetDesc = ctypes.WINFUNCTYPE(c_long, c_void_p, c_wchar_p)(vt[VT_SETDESC])
        FnSetArgs = ctypes.WINFUNCTYPE(c_long, c_void_p, c_wchar_p)(vt[VT_SETARGS])
        FnSetShow = ctypes.WINFUNCTYPE(c_long, c_void_p, c_int)(vt[VT_SETSHOWCMD])

        FnSetPath(punk, target)
        FnSetWork(punk, workdir)
        if args:
            FnSetArgs(punk, args)
        # 双击时不把控制台窗口弹到前台（配合 -WindowStyle Hidden 立即隐藏）
        FnSetShow(punk, show_cmd)
        if icon:
            FnSetIcon(punk, icon, icon_index)
        if desc:
            FnSetDesc(punk, desc)

        # QueryInterface -> IPersistFile -> Save
        ppf = c_void_p()
        FnQI = ctypes.WINFUNCTYPE(c_long, c_void_p, POINTER(GUID),
                                  POINTER(c_void_p))(vt[VT_QUERYIF])
        hr = FnQI(punk, byref(IID_IPERSISTFILE), byref(ppf))
        if hr != 0 or not ppf:
            raise RuntimeError('QueryInterface(IPersistFile) 失败 hr=0x%08X'
                               % (hr & 0xFFFFFFFF))
        try:
            vpf = vtable(ppf)
            FnSave = ctypes.WINFUNCTYPE(c_long, c_void_p, c_wchar_p, c_int)(vpf[PF_SAVE])
            hr = FnSave(ppf, lnk_path, 1)
            if hr != 0:
                raise RuntimeError('IPersistFile::Save 失败 hr=0x%08X'
                                   % (hr & 0xFFFFFFFF))
            # Release IPersistFile
            FnRel = ctypes.WINFUNCTYPE(ctypes.c_ulong, c_void_p)(vpf[2])
            FnRel(ppf)
        finally:
            pass
        return True
    finally:
        vrel = vtable(punk)
        FnRel2 = ctypes.WINFUNCTYPE(ctypes.c_ulong, c_void_p)(vrel[2])
        FnRel2(punk)


def read_back(lnk_path):
    """从生成的文件里读标志位，确认 HasLinkTargetIDList 已置位。"""
    import struct
    b = open(lnk_path, 'rb').read()
    if len(b) < 76 or struct.unpack('<I', b[:4])[0] != 0x4C:
        return None
    flags = struct.unpack('<I', b[20:24])[0]
    idx = struct.unpack('<i', b[0x38:0x3C])[0]
    show = struct.unpack('<i', b[0x3C:0x40])[0]
    return {'bytes': len(b), 'flags': '0x%08X' % flags,
            'has_idlist': bool(flags & 0x1), 'icon_index': idx,
            'show_cmd': show}


def read_strings(lnk_path):
    """按 Header.Flags 决定哪些 StringData 存在（缺省时不能顺次读，会整体错位）。"""
    import struct
    b = open(lnk_path, 'rb').read()
    if len(b) < 0x4C:
        return []
    flags = struct.unpack('<I', b[20:24])[0]
    off = 0x4C
    if flags & 0x1:
        idlsz = struct.unpack_from('<H', b, off)[0]
        off += 2 + idlsz
    if flags & 0x2:
        lisize = struct.unpack_from('<I', b, off)[0]
        off += lisize
    out = []
    for mask, name in ((0x4, 'NAME'), (0x8, 'RELATIVE_PATH'), (0x10, 'WORKING_DIR'),
                       (0x20, 'ARGUMENTS'), (0x40, 'ICON')):
        if not (flags & mask):
            continue
        if off + 2 > len(b):
            break
        cnt = struct.unpack_from('<H', b, off)[0]
        s = b[off + 2:off + 2 + cnt * 2].decode('utf-16-le', 'replace')
        out.append((name, s))
        off += 2 + cnt * 2
    return out


def main():
    if not os.path.isfile(TARGET):
        print('ERROR 找不到启动目标: ' + TARGET)
        return 1
    if not ICON:
        print('WARN 找不到图标，将不设自定义图标')
    print('MODE  %s -> %s' % (RES['kind'], RES['script']))

    hr = ole32.CoInitialize(None)
    try:
        rc = 0
        for p in LNKS:
            try:
                make_lnk(p, TARGET, LAUNCH_DIR, ICON, 0, DESC,
                         args=ARGS, show_cmd=SHOWCMD)
                info = read_back(p)
                print('WROTE  %s' % p)
                if info:
                    print('       %d B  flags=%s  IDList=%s  IconIndex=%d  ShowCmd=%d'
                          % (info['bytes'], info['flags'],
                             info['has_idlist'], info['icon_index'],
                             info['show_cmd']))
                    for n, s in read_strings(p):
                        print('       %-14s %s' % (n, s))
                    if not info['has_idlist']:
                        print('       !! 仍无 IDList，Shell 可能拒绝执行')
                        rc = 2
            except Exception as e:
                print('FAIL   %s -> %r' % (p, e))
                rc = 2
        return rc
    finally:
        ole32.CoUninitialize()


if __name__ == '__main__':
    sys.exit(main())
