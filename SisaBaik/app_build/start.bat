@echo off
echo ========================================================
echo   Starting E-Commerce Customer Support Chat Server...
echo ========================================================
cd /d "%~dp0"

where node >nul 2>nul
if %errorlevel% equ 0 (
    if not exist node_modules (
        echo Installing dependencies (express, socket.io, cors)...
        call npm install
    )
    echo Starting Node.js server...
    call npm start
    pause
    exit /b 0
)

echo Node.js not detected; starting native Windows PowerShell WebSocket server...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0server.ps1"
pause
