param([switch]$SourcesFrozen)
$ErrorActionPreference = 'Stop'
if (-not $SourcesFrozen) { throw 'Run only after every worker has released source ownership; pass -SourcesFrozen explicitly.' }
$root = Split-Path -Parent $PSScriptRoot
$logs = Join-Path $PSScriptRoot 'phase4-verification'
[System.IO.Directory]::CreateDirectory($logs) | Out-Null
$lock = $null
$path = Join-Path $root 'lib/features/patients/patients_logic.dart'
$stamp = [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')
$backup = Join-Path $logs ('mutation-original-' + $stamp + '.bytes')
$manifest = Join-Path $logs ('mutation-' + $stamp + '.json')
$results = @()
$mutated = $false
function Run-Witness([string]$Label) {
  $log = Join-Path $logs ('mutation-' + $stamp + '-' + $Label + '.log')
  $ErrorActionPreference = 'Continue'
  & flutter test --no-pub test/phase4_search_association_test.dart --plain-name 'only P1 code A holder' --reporter expanded 2>&1 | Out-File -LiteralPath $log -Encoding utf8
  $code = $LASTEXITCODE
  $lines = [System.IO.File]::ReadAllText($log)
  return [pscustomobject]@{label=$Label;exit=$code;log=$log;behavioralFailures=([regex]::Matches($lines,'\[E\]')).Count;compilationFailure=($lines -match 'Compilation failed|Failed to load|Error:')}
}
try {
  while ($null -eq $lock) {
    try { $lock = [System.IO.File]::Open((Join-Path $logs 'flutter.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [System.IO.IOException] { Start-Sleep -Milliseconds 500 }
  }
  Push-Location $root
  try {
    $original = [System.IO.File]::ReadAllBytes($path)
    $originalHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    [System.IO.File]::WriteAllBytes($backup, $original)
    $text = [System.Text.Encoding]::UTF8.GetString($original)
    $needle = 'if (!exactPid) continue;'
    if ([regex]::Matches($text, [regex]::Escape($needle)).Count -ne 1) { throw 'Mutation anchor is not unique; inspect source rather than guessing.' }
    $results += Run-Witness 'baseline'
    if ($results[-1].exit -ne 0 -or $results[-1].behavioralFailures -ne 0) { throw 'Unmutated witness must pass first.' }
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $originalHash) { throw 'Source drift before mutation; not modifying it.' }
    $mutant = $text.Replace($needle, 'if (exactPid) continue;')
    [System.IO.File]::WriteAllBytes($path, [System.Text.Encoding]::UTF8.GetBytes($mutant))
    $mutantHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    $mutated = $true
    try {
      $results += Run-Witness 'inverted-exact-pid'
    } finally {
      if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $mutantHash) { throw "Concurrent source drift: refusing to overwrite foreign changes; original bytes preserved at $backup" }
      [System.IO.File]::WriteAllBytes($path, $original)
      $mutated = $false
    }
    $restoredHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    if ($restoredHash -ne $originalHash) { throw 'Original source byte restoration failed.' }
    $results += Run-Witness 'restored'
    $evidence = [pscustomobject]@{source=$path;originalHash=$originalHash;mutantHash=$mutantHash;restoredHash=$restoredHash;backup=$backup;results=$results}
    $evidence | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifest -Encoding utf8
    $results | Format-Table -AutoSize
    if ($results[1].exit -eq 0 -or $results[1].behavioralFailures -lt 1 -or $results[1].compilationFailure) { throw 'Mutation was not killed by behavioral assertions; investigate test coverage.' }
    if ($results[2].exit -ne 0 -or $results[2].behavioralFailures -ne 0) { throw 'Restored witness did not pass.' }
    Write-Output "Mutation killed by behavioral assertions; source bytes restored exactly. Evidence: $manifest"
  } finally { Pop-Location }
} finally {
  if ($null -ne $lock) { $lock.Dispose() }
  if ($mutated) { Write-Warning "Mutation restoration requires manual inspection; original bytes: $backup" }
}
