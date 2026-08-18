@echo off
REM Starts the Tethr Flutter app in Chrome (make sure run_backend.bat is running first)
cd /d "%~dp0frontend"
flutter run -d chrome
