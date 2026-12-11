@echo off
setlocal
cd /d "%~dp0"
set "ELECTRON_RUN_AS_NODE="
set "MOCK_MODE=true"
if not exist "node_modules\electron\package.json" (
  call npm ci --prefer-offline --no-fund --no-audit
  if errorlevel 1 exit /b 1
)
node launch.cjs
