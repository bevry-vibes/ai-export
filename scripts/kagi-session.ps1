#!/usr/bin/env pwsh
# Windows entrypoint for the Kagi session helper.
$script = Join-Path $PSScriptRoot 'kagi-session.py'

if (Get-Command python -ErrorAction SilentlyContinue) {
	& python -c "import sys" 2>$null
	if ($LASTEXITCODE -eq 0) {
		& python -c "import cryptography" 2>$null
		if ($LASTEXITCODE -eq 0) {
			& python $script @args
			exit $LASTEXITCODE
		}
	}
}

if (Get-Command py -ErrorAction SilentlyContinue) {
	& py -3 -c "import sys" 2>$null
	if ($LASTEXITCODE -eq 0) {
		& py -3 -c "import cryptography" 2>$null
		if ($LASTEXITCODE -eq 0) {
			& py -3 $script @args
			exit $LASTEXITCODE
		}
	}
}

if (Get-Command uv -ErrorAction SilentlyContinue) {
	& uv run --with cryptography python $script @args
	exit $LASTEXITCODE
}

[Console]::Error.WriteLine('kagi-session: install Python 3 with the cryptography package, or install uv')
exit 1
