@echo off
rem Windows entrypoint for the LiteRT Redact bridge.
setlocal
set "script=%~dp0redact-session.py"
set "venv=%LOCALAPPDATA%\ai-export\redact-venv"

if exist "%venv%\Scripts\python.exe" (
  "%venv%\Scripts\python.exe" -c "import ai_edge_litert, tokenizers, numpy" >nul 2>nul
  if not errorlevel 1 (
    "%venv%\Scripts\python.exe" "%script%"
    exit /b %ERRORLEVEL%
  )
)

where uv >nul 2>nul
if not errorlevel 1 (
  if not exist "%venv%\Scripts\python.exe" (
    uv venv --python 3.14 "%venv%" >nul 2>nul
    if errorlevel 1 exit /b 1
  )
  uv pip install --python "%venv%\Scripts\python.exe" ai-edge-litert tokenizers numpy >nul 2>nul
  if errorlevel 1 exit /b 1
  "%venv%\Scripts\python.exe" "%script%"
  exit /b %ERRORLEVEL%
)

python -c "import ai_edge_litert, tokenizers, numpy" >nul 2>nul
if errorlevel 1 (
  echo redact-session: install uv, or Python 3 with ai-edge-litert, tokenizers, and numpy 1>&2
  exit /b 1
)
python "%script%"
exit /b %ERRORLEVEL%
