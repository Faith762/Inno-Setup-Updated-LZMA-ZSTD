@echo off
rem  Builds Files\isflzma2(-x64).dll from Fast-LZMA2 sources, tested at commit 967306d.
rem  Run from an "x64 Native Tools" or "x86 Native Tools" Visual Studio prompt:
rem    build-flzma2.bat x:\path\to\fast-lzma2
setlocal
cd /d %~dp0
if "%~1"=="" (echo Pass the Fast-LZMA2 source directory & exit /b 1)
set NAME=isflzma2
if /I "%VSCMD_ARG_TGT_ARCH%"=="x64" set NAME=isflzma2-x64
set OUT=%CD%\Files\%NAME%.dll
set OBJ=%TEMP%\%NAME%
if not exist "%OBJ%" mkdir "%OBJ%"
pushd "%~1"
cl /nologo /O2 /MT /LD /DFL2_DLL_EXPORT=1 /Fo"%OBJ%\\" *.c /Fe"%OUT%" /link /IMPLIB:"%OBJ%\%NAME%.lib"
set ERR=%ERRORLEVEL%
popd
exit /b %ERR%
