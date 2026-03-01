@echo off
setlocal EnableExtensions

echo Checking required tools: Python 3, Git, Claude Code
echo.

call :ensure_python3
if errorlevel 1 goto :failed

call :ensure_tool "git --version" "Git" "winget install --source winget --id Git.Git --accept-package-agreements --accept-source-agreements"
if errorlevel 1 goto :failed

call :ensure_tool "claude --version" "Claude Code" "winget install --source winget --id Anthropic.ClaudeCode --accept-package-agreements --accept-source-agreements"
if errorlevel 1 goto :failed

echo.
echo All required tools are installed or available.
exit /b 0

:ensure_python3
python3 --version >nul 2>&1
if not errorlevel 1 (
  echo [OK] Python 3 is already installed.
  exit /b 0
)

echo [MISSING] Python 3 not found. Installing...
call :require_winget
if errorlevel 1 exit /b 1

winget install --source winget --id Python.Python.3.13 --accept-package-agreements --accept-source-agreements
if errorlevel 1 (
  echo [ERROR] Failed to install Python 3.
  exit /b 1
)

python3 --version >nul 2>&1
if not errorlevel 1 (
  echo [OK] Python 3 installed.
  exit /b 0
)

python --version >nul 2>&1
if not errorlevel 1 (
  echo [OK] Python is installed as 'python'. Open a new terminal if 'python3' is not recognized yet.
  exit /b 0
)

py -3 --version >nul 2>&1
if not errorlevel 1 (
  echo [OK] Python 3 launcher is available as 'py -3'. Open a new terminal if 'python3' is not recognized yet.
  exit /b 0
)

echo [ERROR] Python 3 could not be verified.
exit /b 1

:ensure_tool
set "CHECK_CMD=%~1"
set "LABEL=%~2"
set "INSTALL_CMD=%~3"

call %CHECK_CMD% >nul 2>&1
if not errorlevel 1 (
  echo [OK] %LABEL% is already installed.
  exit /b 0
)

echo [MISSING] %LABEL% not found. Installing...
call :require_winget
if errorlevel 1 exit /b 1

call %INSTALL_CMD%
if errorlevel 1 (
  echo [ERROR] Failed to install %LABEL%.
  exit /b 1
)

call %CHECK_CMD% >nul 2>&1
if not errorlevel 1 (
  echo [OK] %LABEL% installed.
  exit /b 0
)

echo [OK] %LABEL% installation completed. Open a new terminal if the command is not recognized yet.
exit /b 0

:require_winget
where winget >nul 2>&1
if not errorlevel 1 exit /b 0
echo [ERROR] winget is not available. Please install dependencies manually.
exit /b 1

:failed
echo.
echo One or more required tools could not be installed or verified.
exit /b 1
