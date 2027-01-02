@echo off
setlocal EnableExtensions EnableDelayedExpansion
cd /d "%~dp0"

set "APP_VERSION=v2.4.7"
set "ZIP_NAME=handheld-emu-%APP_VERSION%-win11-x64.zip"
set "CLOUD_EXE_URL=https://github.com/liceolearning/handheld-emulator/releases/download/%APP_VERSION%/%ZIP_NAME%"
set "CLOUD_SHA256_URL=https://github.com/liceolearning/handheld-emulator/releases/download/%APP_VERSION%/%ZIP_NAME%.sha256"
set "EXPECTED_SHA256="
set "SOURCE_REPO_URL=https://github.com/liceolearning/handheld-emulator"

title Handheld Emulator %APP_VERSION% - Windows 11 x64 Launcher ^& Builder

echo ============================================================
echo   Handheld Emulator %APP_VERSION% - Windows 11 (x64)
echo   Beginner All-in-One Launcher / Verified Cloud EXE Downloader
echo   Working Folder: %CD%
echo ============================================================
echo.

REM 0. Launch handheld_emulator.exe in current folder ONLY if version.txt matches APP_VERSION
if exist "%CD%\handheld_emulator.exe" (
  call :check_installed_version "%CD%\version.txt"
  if "!VERSION_MATCH!"=="1" (
    echo [OK] Found matching %APP_VERSION% handheld_emulator.exe in current folder.
    start "" "%CD%\handheld_emulator.exe"
    exit /b 0
  )
  echo [INFO] Existing handheld_emulator.exe in current folder does not match %APP_VERSION%; checking for updated package...
)

REM 1. Launch dist_win11\handheld_emulator.exe ONLY if dist_win11\version.txt matches APP_VERSION
if exist "%CD%\dist_win11\handheld_emulator.exe" (
  call :check_installed_version "%CD%\dist_win11\version.txt"
  if "!VERSION_MATCH!"=="1" (
    echo [OK] Found matching %APP_VERSION% in dist_win11\handheld_emulator.exe
    start "" "%CD%\dist_win11\handheld_emulator.exe"
    exit /b 0
  )
  echo [INFO] Existing dist_win11 build is outdated ^(not %APP_VERSION%^); updating...
)

REM 2. Check for EXACT target-version ZIP in current folder or Downloads (never older wildcard ZIPs)
for %%Z in ("%CD%\%ZIP_NAME%" "%USERPROFILE%\Downloads\%ZIP_NAME%") do (
  if exist "%%~fZ" (
    echo [OK] Found exact-version package: %%~fZ
    call :verify_and_extract "%%~fZ" "%CLOUD_SHA256_URL%" "%EXPECTED_SHA256%"
    if "!EXTRACT_OK!"=="1" (
      echo [OK] Verified SHA-256 and extracted %APP_VERSION%. Launching...
      start "" "%CD%\dist_win11\handheld_emulator.exe"
      exit /b 0
    )
    echo [ERROR] Package verification failed for %%~fZ. Aborting extraction for safety.
    pause
    exit /b 1
  )
)

REM 3. Download exact target-version Cloud EXE ZIP and verify SHA-256 before extraction
if not "%CLOUD_EXE_URL%"=="" (
  echo [Cloud Mode] Downloading %ZIP_NAME% from GitHub Release %APP_VERSION%...
  set "DL_URL=%CLOUD_EXE_URL%"
  set "DL_OUT=%CD%\%ZIP_NAME%"
  powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; try { Invoke-WebRequest -Uri $env:DL_URL -OutFile $env:DL_OUT -UseBasicParsing; exit 0 } catch { Write-Host $_.Exception.Message; exit 1 }"
  if not errorlevel 1 if exist "%CD%\%ZIP_NAME%" (
    call :verify_and_extract "%CD%\%ZIP_NAME%" "%CLOUD_SHA256_URL%" "%EXPECTED_SHA256%"
    if "!EXTRACT_OK!"=="1" (
      echo [OK] Cloud EXE %APP_VERSION% verified and ready! Launching...
      start "" "%CD%\dist_win11\handheld_emulator.exe"
      exit /b 0
    )
    echo [ERROR] Downloaded package failed SHA-256 verification and was removed.
    del /f /q "%CD%\%ZIP_NAME%" >nul 2>nul
    pause
    exit /b 1
  )
  echo [WARN] Automatic cloud download failed.
)

REM 4. Manual URL fallback (kept OUTSIDE parentheses so !MANUAL_URL! expands reliably)
:manual_url_prompt
echo.
echo [INFO] Automatic download did not succeed.
echo You can:
echo   1. Place %ZIP_NAME% in this folder or your Downloads folder and run again.
echo   2. Paste a direct ZIP URL below ^(leave blank to check local source build^).
echo.
set "MANUAL_URL="
set /p "MANUAL_URL=Cloud ZIP URL (or press Enter to skip): "
if not defined MANUAL_URL goto :check_local_build
if "!MANUAL_URL!"=="" goto :check_local_build

set "MANUAL_SHA="
set /p "MANUAL_SHA=Expected SHA-256 (leave blank to fetch .sha256 sidecar): "
set "DL_URL=!MANUAL_URL!"
set "DL_OUT=%CD%\%ZIP_NAME%"
echo Downloading from manual URL...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; try { Invoke-WebRequest -Uri $env:DL_URL -OutFile $env:DL_OUT -UseBasicParsing; exit 0 } catch { Write-Host $_.Exception.Message; exit 1 }"
if errorlevel 1 (
  echo [ERROR] Download from manual URL failed.
  pause
  exit /b 1
)
call :verify_and_extract "%CD%\%ZIP_NAME%" "!MANUAL_URL!.sha256" "!MANUAL_SHA!"
if "!EXTRACT_OK!"=="1" (
  echo [OK] Verified and extracted! Launching Handheld Emulator...
  start "" "%CD%\dist_win11\handheld_emulator.exe"
  exit /b 0
)
echo [ERROR] SHA-256 verification failed for manual download. Removing unverified file.
del /f /q "%CD%\%ZIP_NAME%" >nul 2>nul
pause
exit /b 1

REM 5. Local source build fallback: MUST verify pubspec.yaml exists first
:check_local_build
if not exist "%CD%\pubspec.yaml" (
  echo.
  echo [ERROR] Local source code ^(pubspec.yaml^) was not found in %CD%.
  echo A standalone build_win11.bat or portable EXE folder cannot compile without source files.
  echo.
  echo To build locally from source:
  echo   1. Download handheld-emu-%APP_VERSION%-src.zip from Google Drive, OR clone:
  echo      git clone %SOURCE_REPO_URL%.git
  echo   2. Extract the source folder ^(containing lib\, android\, windows\, native\, pubspec.yaml^).
  echo   3. Run build_win11.bat inside that source folder.
  echo.
  echo See README.zh-TW.md ^(Traditional Chinese^) or README.md ^(English^) for details.
  pause
  exit /b 1
)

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
      set "PATH=%%~D;!PATH!"
      goto :flutter_ready
    )
  )
)

:flutter_ready
where flutter >nul 2>nul
if errorlevel 1 (
  echo [ERROR] Flutter SDK was not found on this PC.
  echo Install Flutter SDK for Windows or download the pre-built %ZIP_NAME%.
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
echo [4/4] Packaging dist_win11...
if exist "%CD%\dist_win11" rmdir /s /q "%CD%\dist_win11"
mkdir "%CD%\dist_win11"
xcopy /E /I /Y "build\windows\x64\runner\Release\*" "%CD%\dist_win11\" >nul
echo %APP_VERSION%> "%CD%\dist_win11\version.txt"
if exist "%CD%\dist_win11\handheld_emulator.exe" (
  echo [OK] Local build succeeded! Launching Handheld Emulator %APP_VERSION%...
  start "" "%CD%\dist_win11\handheld_emulator.exe"
  exit /b 0
)
echo [ERROR] Expected executable not found after build.
pause
exit /b 1

REM ============================================================
REM Subroutine: Check if version.txt matches APP_VERSION
REM ============================================================
:check_installed_version
set "VERSION_MATCH=0"
if not exist "%~1" exit /b 0
set "FOUND_VER="
set /p FOUND_VER=<"%~1"
for /f "tokens=* delims= " %%V in ("!FOUND_VER!") do set "FOUND_VER=%%V"
if /i "!FOUND_VER!"=="%APP_VERSION%" set "VERSION_MATCH=1"
exit /b 0

REM ============================================================
REM Subroutine: Verify SHA-256 and extract ZIP into dist_win11
REM Args: %1 = zip path, %2 = sha256 sidecar url, %3 = pinned sha256
REM ============================================================
:verify_and_extract
set "EXTRACT_OK=0"
set "V_ZIP=%~1"
set "V_SHA_URL=%~2"
set "V_EXPECTED=%~3"
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ProgressPreference='SilentlyContinue';" ^
  "$zip = $env:V_ZIP; $expected = ($env:V_EXPECTED).Trim().ToUpperInvariant();" ^
  "if (-not $expected -and $env:V_SHA_URL) {" ^
  "  try {" ^
  "    $txt = (Invoke-WebRequest -Uri $env:V_SHA_URL -UseBasicParsing).Content.Trim();" ^
  "    if ($txt -match '([0-9A-Fa-f]{64})') { $expected = $Matches[1].ToUpperInvariant(); }" ^
  "  } catch { Write-Host ('[ERROR] Could not fetch SHA-256 checksum: ' + $_.Exception.Message); exit 2 }" ^
  "}" ^
  "if (-not ($expected -match '^[0-9A-F]{64}$')) { Write-Host '[ERROR] Missing valid SHA-256 checksum; refusing to extract unverified archive.'; exit 3 }" ^
  "$actual = (Get-FileHash -Path $zip -Algorithm SHA256).Hash.ToUpperInvariant();" ^
  "if ($actual -ne $expected) {" ^
  "  Write-Host ('[ERROR] SHA-256 MISMATCH! Expected: ' + $expected + ' Actual: ' + $actual);" ^
  "  exit 4" ^
  "}" ^
  "Write-Host ('[OK] SHA-256 verified: ' + $actual);" ^
  "$dest = Join-Path (Get-Location) 'dist_win11';" ^
  "if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }" ^
  "Expand-Archive -Path $zip -DestinationPath $dest -Force;" ^
  "Set-Content -Path (Join-Path $dest 'version.txt') -Value $env:APP_VERSION -Encoding ASCII;" ^
  "exit 0"
if errorlevel 1 exit /b 1
if exist "%CD%\dist_win11\handheld_emulator.exe" set "EXTRACT_OK=1"
exit /b 0
