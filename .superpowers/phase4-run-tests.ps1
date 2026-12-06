param([Parameter(Mandatory=$true)][string]$Label, [Parameter(Mandatory=$true)][string[]]$Tests)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$logs = Join-Path $PSScriptRoot 'phase4-verification'
[System.IO.Directory]::CreateDirectory($logs) | Out-Null
$lockPath = Join-Path $logs 'flutter.lock'
$handle = $null
try {
  while ($null -eq $handle) {
    try { $handle = [System.IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [System.IO.IOException] { Start-Sleep -Milliseconds 500 }
  }
  $safe = $Label -replace '[^a-zA-Z0-9_-]', '_'
  $log = Join-Path $logs ($safe + '-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmssfff') + '.log')
  Push-Location $root
  try {
    # Windows PowerShell wraps native stderr in ErrorRecord; expected RED tests
    # must finish and yield their real exit code rather than terminating piping.
    $ErrorActionPreference = 'Continue'
    & flutter test --no-pub @Tests --reporter expanded 2>&1 | Tee-Object -FilePath $log
    $code = $LASTEXITCODE
    Write-Output "PHASE4_TEST_RESULT label=$Label exit=$code log=$log"
    exit $code
  } finally { Pop-Location }
} finally { if ($null -ne $handle) { $handle.Dispose() } }
