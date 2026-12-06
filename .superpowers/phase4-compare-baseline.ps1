param([string]$Manifest = '.superpowers/phase4-verification/integrated-manifest.json')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
function Read-Failures([string]$Path) {
  $counts = @{}
  $seen = @{}
  foreach ($line in [System.IO.File]::ReadLines($Path)) {
    if ($line -match 'test[/\\](?<file>[^:]+?_test\.dart):\s*(?<name>.*?)\s*\[E\]\s*$') {
      $file = $Matches['file'].Replace('\','/')
      $key = $file + ':' + $Matches['name']
      if ($seen.ContainsKey($key)) { continue }
      $seen[$key] = $true
      if (-not $counts.ContainsKey($file)) { $counts[$file] = 0 }
      $counts[$file]++
    }
  }
  return $counts
}
function Read-FailureCases([string]$Path) {
  $cases = @{}
  foreach ($line in [System.IO.File]::ReadLines($Path)) {
    if ($line -match 'test[/\\](?<file>[^:]+?_test\.dart):\s*(?<name>.*?)\s*\[E\]\s*$') {
      $file = $Matches['file'].Replace('\','/')
      $name = $Matches['name']
      $key = $file + ':' + $name
      $cases[$key] = [pscustomobject]@{file=$file;name=$name}
    }
  }
  return $cases
}
$baselinePath = Join-Path $root '.superpowers/sdd/2026-12-05-phase3-patients-visits/corrective-20261206-final-full-suite.log'
$manifestPath = if ([System.IO.Path]::IsPathRooted($Manifest)) { $Manifest } else { Join-Path $root $Manifest }
# Windows PowerShell preserves ConvertFrom-Json's array as one pipeline object;
# wrapping that pipeline in @() nests it and selects every log through .label.
$runs = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
$full = @($runs | Where-Object { $_.label -eq 'full-suite' })
if ($full.Count -ne 1) { throw 'Require exactly one completed full-suite entry; do not compare partial logs.' }
$old = Read-Failures $baselinePath
$new = Read-Failures $full[0].log
$files = @(@($old.Keys) + @($new.Keys) | Sort-Object -Unique)
$rows = @(foreach ($file in $files) {
  $before = if ($old.ContainsKey($file)) { $old[$file] } else { 0 }
  $after = if ($new.ContainsKey($file)) { $new[$file] } else { 0 }
  [pscustomobject]@{file=$file;baseline=$before;current=$after;delta=($after-$before);classification= $(if ($before -eq 0) {'new-failing-file'} elseif ($after -eq 0) {'not-failing-this-run'} elseif ($after -gt $before) {'additional-failures'} else {'still-failing-review-case-identities'})}
})
$output = Join-Path $root '.superpowers/phase4-verification/baseline-comparison.json'
$rows | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $output -Encoding utf8
$rows | Format-Table -AutoSize
$oldCases = Read-FailureCases $baselinePath
$newCases = Read-FailureCases $full[0].log
$caseKeys = @(@($oldCases.Keys) + @($newCases.Keys) | Sort-Object -Unique)
$caseRows = @(foreach ($key in $caseKeys) {
  $before = $oldCases.ContainsKey($key)
  $after = $newCases.ContainsKey($key)
  $case = if ($after) { $newCases[$key] } else { $oldCases[$key] }
  [pscustomobject]@{
    file=$case.file;name=$case.name;baseline=$before;current=$after
    classification=$(if ($before -and $after) {'same-raw-case-identity'} elseif ($after) {'new-or-encoding-mismatch-review-source'} else {'not-seen-or-encoding-mismatch-review-source'})
  }
})
$caseOutput = Join-Path $root '.superpowers/phase4-verification/baseline-case-comparison.json'
ConvertTo-Json -InputObject $caseRows -Depth 4 | Set-Content -LiteralPath $caseOutput -Encoding utf8
$caseRows | Group-Object classification | Select-Object Name,Count | Format-Table -AutoSize
Write-Output 'File/count comparison is triage only. Raw case matching does not prove historical root causes. If log encodings differ, unmatched names require individual source/stack review; do not attribute failures from counts alone.'
