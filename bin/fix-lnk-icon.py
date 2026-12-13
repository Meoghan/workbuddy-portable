# -*- coding: utf-8 -*-
"""修复 WorkBuddy 快捷方式（图标变白 / 双击无反应），并自证。

两个独立故障，历史上都踩过：
  1. IconLocation 写成 'x.ico,0' -> Windows 把整串当文件名 -> 白纸图标
     （2026-12-09 20:20）
  2. 手写 lnk 缺 LinkTargetIDList -> ShellExecute 解析不到目标 -> 双击完全无反应
     （2026-12-09 20:57，报 "No application is associated with the specified file"）

所以统一改用系统原生 IShellLinkW 生成（bin\\make-lnk-com.py），
一次性带全 IDList / LinkInfo / StringData，两个问题都不复存在。

用法：
    python bin\\fix-lnk-icon.py [--quiet] [--force]
"""
import ctypes
import ctypes.wintypes as wt
import importlib.util
import os
import shutil
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.normpath(os.path.join(HERE, '..'))
ROOT = os.path.dirname(APP)
DRIVE = os.path.splitdrive(APP)[0]

# 目标解析与 make-lnk-com.py 共用一处（lnk-target.py）：UI 启动卡优先，cmd 兜底
_spec = importlib.util.spec_from_file_location(
    'lnk_target', os.path.join(HERE, 'lnk-target.py'))
_lt = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_lt)
RES = _lt.resolve(APP)
LAUNCH_DIR = RES['workdir']
ICO = RES['icon']
TARGET = RES['target']
LNK_ARGS = RES['args']
LNK_SHOW = RES['show_cmd']
LNK_DESC = RES['desc']
BAK_DIR = os.path.join(APP, 'data', 'temp', 'lnk-backup')
LNKS = _lt.lnk_paths(APP)

QUIET = '--quiet' in sys.argv
FORCE = '--force' in sys.argv


def say(m):
    if not QUIET:
        print(m)


user32 = ctypes.WinDLL('user32', use_last_error=True)
gdi32 = ctypes.WinDLL('gdi32', use_last_error=True)
shell32 = ctypes.WinDLL('shell32', use_last_error=True)

SHGFI_ICON = 0x00000100
SHGFI_LARGEICON = 0x00000000
IMAGE_ICON = 1
LR_LOADFROMFILE = 0x0010
BI_RGB = 0
DIB_RGB_COLORS = 0
SHCNE_ASSOCCHANGED = 0x08000000
SHCNE_UPDATEITEM = 0x00002000
SHCNF_IDLIST = 0x0000
SHCNF_PATHW = 0x0005


class SHFILEINFOW(ctypes.Structure):
    _fields_ = [('hIcon', wt.HANDLE), ('iIcon', ctypes.c_int),
                ('dwAttributes', wt.DWORD),
                ('szDisplayName', wt.WCHAR * 260), ('szTypeName', wt.WCHAR * 80)]


class ICONINFO(ctypes.Structure):
    _fields_ = [('fIcon', wt.BOOL), ('xHotspot', wt.DWORD),
                ('yHotspot', wt.DWORD), ('hbmMask', wt.HBITMAP),
                ('hbmColor', wt.HBITMAP)]


class BITMAP(ctypes.Structure):
    _fields_ = [('bmType', ctypes.c_long), ('bmWidth', ctypes.c_long),
                ('bmHeight', ctypes.c_long), ('bmWidthBytes', ctypes.c_long),
                ('bmPlanes', wt.WORD), ('bmBitsPixel', wt.WORD),
                ('bmBits', ctypes.c_void_p)]


class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [('biSize', wt.DWORD), ('biWidth', ctypes.c_long),
                ('biHeight', ctypes.c_long), ('biPlanes', wt.WORD),
                ('biBitCount', wt.WORD), ('biCompression', wt.DWORD),
                ('biSizeImage', wt.DWORD), ('biXPelsPerMeter', ctypes.c_long),
                ('biYPelsPerMeter', ctypes.c_long), ('biClrUsed', wt.DWORD),
                ('biClrImportant', wt.DWORD)]


class BITMAPINFO(ctypes.Structure):
    _fields_ = [('bmiHeader', BITMAPINFOHEADER), ('bmiColors', wt.DWORD * 3)]


user32.GetIconInfo.argtypes = [wt.HANDLE, ctypes.POINTER(ICONINFO)]
user32.GetIconInfo.restype = wt.BOOL
user32.DestroyIcon.argtypes = [wt.HANDLE]
user32.LoadImageW.argtypes = [wt.HINSTANCE, wt.LPCWSTR, wt.UINT,
                              ctypes.c_int, ctypes.c_int, wt.UINT]
user32.LoadImageW.restype = wt.HANDLE
gdi32.GetObjectW.argtypes = [wt.HANDLE, ctypes.c_int, ctypes.c_void_p]
gdi32.GetObjectW.restype = ctypes.c_int
gdi32.DeleteObject.argtypes = [wt.HANDLE]
gdi32.CreateCompatibleDC.argtypes = [wt.HDC]
gdi32.CreateCompatibleDC.restype = wt.HDC
gdi32.DeleteDC.argtypes = [wt.HDC]
gdi32.GetDIBits.argtypes = [wt.HDC, wt.HBITMAP, wt.UINT, wt.UINT,
                            ctypes.c_void_p, ctypes.c_void_p, wt.UINT]
gdi32.GetDIBits.restype = ctypes.c_int
shell32.SHGetFileInfoW.argtypes = [wt.LPCWSTR, wt.DWORD,
                                   ctypes.POINTER(SHFILEINFOW), wt.UINT, wt.UINT]
shell32.SHGetFileInfoW.restype = ctypes.c_void_p
shell32.SHChangeNotify.argtypes = [ctypes.c_long, wt.UINT,
                                   ctypes.c_void_p, ctypes.c_void_p]
shell32.SHChangeNotify.restype = None


def icon_rgba(h):
    ii = ICONINFO()
    if not user32.GetIconInfo(h, ctypes.byref(ii)):
        return None
    try:
        bm = BITMAP()
        src = ii.hbmColor or ii.hbmMask
        if not gdi32.GetObjectW(src, ctypes.sizeof(BITMAP), ctypes.byref(bm)):
            return None
        w, hh = bm.bmWidth or 32, bm.bmHeight or 32
        hdc = gdi32.CreateCompatibleDC(None)
        bi = BITMAPINFO()
        bi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
        bi.bmiHeader.biWidth = w
        bi.bmiHeader.biHeight = -hh
        bi.bmiHeader.biPlanes = 1
        bi.bmiHeader.biBitCount = 32
        bi.bmiHeader.biCompression = BI_RGB
        buf = ctypes.create_string_buffer(w * hh * 4)
        ok = gdi32.GetDIBits(hdc, src, 0, hh, buf, ctypes.byref(bi),
                             DIB_RGB_COLORS)
        gdi32.DeleteDC(hdc)
        if not ok:
            return None
        raw = bytearray(buf.raw)
        for i in range(0, len(raw), 4):
            raw[i], raw[i + 2] = raw[i + 2], raw[i]
        return w, hh, bytes(raw)
    finally:
        if ii.hbmColor:
            gdi32.DeleteObject(ii.hbmColor)
        if ii.hbmMask:
            gdi32.DeleteObject(ii.hbmMask)


def icon_of_lnk(path):
    info = SHFILEINFOW()
    r = shell32.SHGetFileInfoW(path, 0, ctypes.byref(info),
                               ctypes.sizeof(info), SHGFI_ICON | SHGFI_LARGEICON)
    if not r or not info.hIcon:
        return None, -1
    try:
        return icon_rgba(info.hIcon), info.iIcon
    finally:
        user32.DestroyIcon(info.hIcon)


def icon_of_ico(path, size=32):
    h = user32.LoadImageW(None, path, IMAGE_ICON, size, size, LR_LOADFROMFILE)
    if not h:
        return None
    try:
        return icon_rgba(h)
    finally:
        user32.DestroyIcon(h)


def similarity(a, b, tol=48):
    if not a or not b:
        return 0.0
    wa, ha, ra = a
    wb, hb, rb = b
    if (wa, ha) != (wb, hb):
        return 0.0
    n = wa * ha
    same = 0
    for i in range(0, n * 4, 4):
        if (abs(ra[i] - rb[i]) <= tol and abs(ra[i + 1] - rb[i + 1]) <= tol
                and abs(ra[i + 2] - rb[i + 2]) <= tol
                and abs(ra[i + 3] - rb[i + 3]) <= tol):
            same += 1
    return same / float(n)


def load_com():
    spec = importlib.util.spec_from_file_location(
        'com', os.path.join(HERE, 'make-lnk-com.py'))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def needs_rebuild(path):
    """需要重建的三种情况：
      1. 没有 HasLinkTargetIDList（Shell 直接不执行）
      2. ARGUMENTS 与本应使用的启动目标不一致（例如从 cmd 切到 UI 启动卡）
      3. ShowCommand 不是期望值（双击时会把控制台弹到前台）
    """
    try:
        b = open(path, 'rb').read()
        if len(b) < 76 or struct.unpack('<I', b[:4])[0] != 0x4C:
            return True
        if not (struct.unpack('<I', b[20:24])[0] & 0x1):
            return True
        show = struct.unpack('<i', b[0x3C:0x40])[0]
        if show != LNK_SHOW:
            return True
        m = load_com()
        strs = dict(m.read_strings(path))
        if LNK_ARGS:
            if strs.get('ARGUMENTS', '').strip() != LNK_ARGS.strip():
                return True
        return False
    except Exception:
        return True


def main():
    if not os.path.isfile(TARGET):
        print('ERROR 找不到启动器: ' + TARGET)
        return 1
    if not os.path.isfile(ICO):
        print('ERROR 找不到图标: ' + ICO)
        return 1

    com = load_com()
    ref = icon_of_ico(ICO, 32)
    say('图标源 %s' % ICO)

    rc = 0
    com.ole32.CoInitialize(None)
    try:
        for p in LNKS:
            if not os.path.isfile(p):
                say('SKIP 不存在 %s' % p)
                continue

            if FORCE or needs_rebuild(p):
                try:
                    os.makedirs(BAK_DIR, exist_ok=True)
                    shutil.copy2(p, os.path.join(
                        BAK_DIR, os.path.basename(p) + '.bak'))
                except Exception as e:
                    say('WARN 备份失败 (%r)' % (e,))
                com.make_lnk(p, TARGET, LAUNCH_DIR, ICO, 0, LNK_DESC,
                             args=LNK_ARGS, show_cmd=LNK_SHOW)
                say('FIX  重建 %s  (%d B, 原生 IDList)'
                    % (p, os.path.getsize(p)))
            else:
                say('OK   结构正确 %s' % p)

            got, iicon = icon_of_lnk(p)
            sim = similarity(ref, got)
            if sim >= 0.85:
                say('     图标验证通过 相似度=%.3f iIcon=%d' % (sim, iicon))
            else:
                say('     !! 图标不对 相似度=%.3f iIcon=%d' % (sim, iicon))
                rc = 2
    finally:
        com.ole32.CoUninitialize()

    shell32.SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, None, None)
    for p in LNKS:
        if os.path.isfile(p):
            shell32.SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW,
                                   ctypes.c_wchar_p(p), None)
    say('已广播图标刷新')
    return rc


if __name__ == '__main__':
    sys.exit(main())
