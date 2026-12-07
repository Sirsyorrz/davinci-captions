@echo off
setlocal
set "FUSION=%APPDATA%\Blackmagic Design\DaVinci Resolve\Support\Fusion"
set "SRC=%~dp0src"

if not exist "%SRC%\captions\ui.lua" (
  echo Run this from the davinci-captions folder you downloaded.
  pause
  exit /b 1
)

if not exist "%FUSION%\Scripts\Utility" mkdir "%FUSION%\Scripts\Utility"
if not exist "%FUSION%\Modules\Lua\captions" mkdir "%FUSION%\Modules\Lua\captions"

copy /y "%SRC%\DaVinci Captions.lua" "%FUSION%\Scripts\Utility\" >nul
xcopy /e /i /y /q "%SRC%\captions" "%FUSION%\Modules\Lua\captions" >nul

echo Installed. In Resolve: Workspace ^> Scripts ^> DaVinci Captions
echo (restart Resolve if it was open and the script is not listed)
pause
