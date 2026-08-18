@echo off
REM Starts the Tethr Agent backend on http://127.0.0.1:8000
cd /d "%~dp0backend"
"..\.venv\Scripts\python.exe" -m uvicorn app:app --port 8000 --reload
