@echo off
rem Windows entrypoint. Python names include the Store alias, so probe it before use.
python -c "import sys" >nul 2>nul
if not errorlevel 1 (
  python -c "import cryptography" >nul 2>nul
  if not errorlevel 1 (
    python "%~dp0kagi-session.py" %*
    exit /b %ERRORLEVEL%
  )
)

py -3 -c "import sys" >nul 2>nul
if not errorlevel 1 (
  py -3 -c "import cryptography" >nul 2>nul
  if not errorlevel 1 (
    py -3 "%~dp0kagi-session.py" %*
    exit /b %ERRORLEVEL%
  )
)

where uv >nul 2>nul
if not errorlevel 1 (
  uv run --with cryptography python "%~dp0kagi-session.py" %*
  exit /b %ERRORLEVEL%
)

echo kagi-session: install Python 3 with the cryptography package, or install uv >&2
exit /b 1
