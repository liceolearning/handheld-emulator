@echo off
setlocal EnableExtensions
cd /d "%~dp0"
title Handheld Emulator v2.4.2 - Windows 11 x64 Launcher & Builder

REM Optional Cloud-Built Portable EXE ZIP URL (auto-filled after GitHub Actions release)
set "CLOUD_EXE_URL=https://github.com/liceolearning/handheld-emulator/releases/download/v2.4.2/handheld-emu-v2.4.2-win11-x64.zip"

echo ============================================================
echo   Handheld Emulator v2.4.2 - Windows 11 (x64)
echo   Beginner All-in-One Launcher / Cloud EXE Downloader / Builder
echo   Working Folder: %CD%
echo ============================================================
echo.

REM 0. If handheld_emulator.exe is right next to this .bat, launch immediately!
if exist "%CD%\handheld_emulator.exe" (
  echo [OK] Found handheld_emulator.exe in current folder!
  echo Launching Handheld Emulator...
  start "" "%CD%\handheld_emulator.exe"
  exit /b 0
)

REM 1. If portable EXE already exists locally, launch immediately!
if exist "%CD%\dist_win11\handheld_emulator.exe" (
  echo [OK] Found ready-to-run dist_win11\handheld_emulator.exe
  echo Launching Handheld Emulator...
  start "" "%CD%\dist_win11\handheld_emulator.exe"
  exit /b 0
)

REM 2. Auto-detect a downloaded Cloud-Built EXE ZIP in current folder or Downloads
for %%Z in ("%CD%\handheld-emu-*win11-x64*.zip" "%USERPROFILE%\Downloads\handheld-emu-*win11-x64*.zip") do (
  if exist "%%~fZ" (
    echo [OK] Found Cloud-Built EXE package: %%~fZ
    echo Extracting to dist_win11 ...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Expand-Archive -Path '%%~fZ' -DestinationPath '%CD%\dist_win11' -Force"
    if exist "%CD%\dist_win11\handheld_emulator.exe" (
      echo [OK] Ready! Launching Handheld Emulator...
      start "" "%CD%\dist_win11\handheld_emulator.exe"
      exit /b 0
    )
  )
)

REM 3. If CLOUD_EXE_URL is configured, auto-download Cloud-Built EXE with zero dev tools!
if not "%CLOUD_EXE_URL%"=="" (
  echo [Cloud Mode] Downloading pre-built Windows 11 EXE from cloud...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Invoke-WebRequest -Uri '%CLOUD_EXE_URL%' -OutFile '%CD%\handheld-emu-win11-x64.zip'"
  if exist "%CD%\handheld-emu-win11-x64.zip" (
    echo Extracting portable Windows 11 EXE to dist_win11 ...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Expand-Archive -Path '%CD%\handheld-emu-win11-x64.zip' -DestinationPath '%CD%\dist_win11' -Force"
    if exist "%CD%\dist_win11\handheld_emulator.exe" (
      echo [OK] Cloud EXE ready! Launching Handheld Emulator...
      start "" "%CD%\dist_win11\handheld_emulator.exe"
      exit /b 0
    )
  )
)

REM 4. Fallback: Local build (auto-detect Flutter in PATH or common install paths)
where flutter >nul 2>nul
if errorlevel 1 (
  for %%D in (
    "C:\flutter\bin"
    "C:\src\flutter\bin"
    "%USERPROFILE%\flutter\bin"
    "%USERPROFILE%\develop\flutter\bin"
    "%LOCALAPPDATA%\flutter\bin"
  ) do (
    if exist "%%~D\flutter.bat" (
      echo [INFO] Auto-detected Flutter SDK at %%~D
      set "PATH=%%~D;%PATH%"
      goto :flutter_ready
    )
  )
)

:flutter_ready
where flutter >nul 2>nul
if errorlevel 1 (
  echo [INFO] No pre-built EXE found yet, and Flutter SDK is not installed on this PC.
  echo.
  echo For beginners ^(zero install^):
  echo   1. Download the Cloud-Built ZIP ^(handheld-emu-v2.4.2-win11-x64.zip^) into
  echo      your Downloads folder or this folder.
  echo   2. Double-click build_win11.bat again - it will auto-extract and launch!
  echo.
  echo Or paste a Cloud EXE ZIP URL right now ^(leave blank to exit^):
  set /p MANUAL_URL=Cloud ZIP URL: 
  if not "%MANUAL_URL%"=="" (
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Invoke-WebRequest -Uri '%MANUAL_URL%' -OutFile '%CD%\handheld-emu-win11-x64.zip'; Expand-Archive -Path '%CD%\handheld-emu-win11-x64.zip' -DestinationPath '%CD%\dist_win11' -Force"
    if exist "%CD%\dist_win11\handheld_emulator.exe" (
      start "" "%CD%\dist_win11\handheld_emulator.exe"
      exit /b 0
    )
  )
  echo.
  echo See README.zh-TW.md ^(Traditional Chinese^) or README.md ^(English^) for full guide.
  pause
  exit /b 1
)

echo [1/4] Enabling Flutter Windows desktop support...
call flutter config --enable-windows-desktop
if errorlevel 1 ( pause & exit /b 1 )

echo.
echo [2/4] Downloading Dart/Flutter dependencies ^(flutter pub get^)...
call flutter pub get
if errorlevel 1 ( pause & exit /b 1 )

echo.
echo [3/4] Building Windows 11 x64 Release ^(handheld_emulator.exe + libretro_host.dll^)...
call flutter build windows --release
if errorlevel 1 (
  echo [ERROR] Local build failed. Ensure Visual Studio 2022 "Desktop development with C++" is installed.
  call flutter doctor
  pause
  exit /b 1
)

echo.
echo [4/4] Packaging portable folder: dist_win11 ...
if exist "dist_win11" rmdir /s /q "dist_win11"
xcopy /e /i /y "build\windows\x64\runner\Release" "dist_win11" >nul

echo.
echo ============================================================
echo   BUILD SUCCEEDED!
echo   Portable EXE: %CD%\dist_win11\handheld_emulator.exe
echo ============================================================
echo.
set /p RUNNOW=Launch Handheld Emulator now? [Y/N]: 
if /i "%RUNNOW%"=="Y" start "" "%CD%\dist_win11\handheld_emulator.exe"
pause
