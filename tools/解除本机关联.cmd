@echo off
setlocal
chcp 936 >nul 2>nul
title 解除本机关联
set "DOT=%USERPROFILE%\.workbuddy"

echo.
echo   解除 C 盘用户目录下 .workbuddy 与 U 盘的目录联接
echo   本机路径：%DOT%
echo   ------------------------------------------------------------
if not exist "%DOT%" (
    echo   本机没有 .workbuddy，无需处理。
    echo.
    pause
    exit /b 0
)
if not exist "%DOT%\.wb-portable.marker" (
    echo   它不是本 U 盘建立的联接，或目标已不可读。
    echo   为避免误删，什么也没有做。
    echo.
    pause
    exit /b 0
)
rd "%DOT%" >nul 2>nul
if exist "%DOT%" (
    echo   解除失败：请先退出所有 WorkBuddy 进程，再重试。
) else (
    echo   已解除。U 盘里的数据一个都没动。
)
echo.
pause
exit /b 0
