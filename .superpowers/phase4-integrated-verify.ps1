param([switch]$SkipFullSuite)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$logs = Join-Path $PSScriptRoot 'phase4-verification'
[System.IO.Directory]::CreateDirectory($logs) | Out-Null
$lockPath = Join-Path $logs 'flutter.lock'
$handle = $null
$results = @()
$driftFound = $false
function Read-SourceHashes {
  $hashes = @{}
  $sources = @(Get-ChildItem -Path 'lib','test','supabase' -File -Recurse | Where-Object { $_.Extension -in @('.dart','.sql') })
  $sources += @(Get-Item -LiteralPath 'pubspec.yaml','pubspec.lock','windows/flutter/generated_plugin_registrant.cc','windows/flutter/generated_plugin_registrant.h','windows/flutter/generated_plugins.cmake')
  foreach ($source in $sources) {
    $hashes[$source.FullName] = (Get-FileHash -Algorithm SHA256 -LiteralPath $source.FullName).Hash
  }
  return $hashes
}
try {
  while ($null -eq $handle) {
    try { $handle = [System.IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [System.IO.IOException] { Start-Sleep -Milliseconds 500 }
  }
  Push-Location $root
  try {
    $phase4 = @(Get-ChildItem -LiteralPath 'test' -Filter 'phase4_*_test.dart' | Sort-Object Name | ForEach-Object { $_.FullName })
    $phase3 = @(Get-ChildItem -LiteralPath 'test' -Filter 'phase3_*_test.dart' | Sort-Object Name | ForEach-Object { $_.FullName })
    $regressions = @(
      'test/p1_unified_search_session_test.dart', 'test/p1_search_normalize_parity_test.dart',
      'test/app_skeleton_and_pagination_test.dart', 'test/b1_search_top_parity_test.dart',
      'test/finance/m306_trigram_search_test.dart', 'test/finance/m307_db_search_test.dart',
      'test/m472_scoped_search_test.dart', 'test/m472_scoped_list_test.dart',
      'test/m473_search_equiv_test.dart', 'test/m475_server_search_test.dart',
      'test/m475_active_patients_test.dart', 'test/p4_debts_cloud_search_test.dart',
      'test/p4_orphan_debt_cards_test.dart', 'test/m90_same_name_same_clinic_test.dart',
      'test/m410_patient_identity_guard_test.dart', 'test/m438_patient_identity_test.dart',
      'test/m181_identity_isolation_test.dart', 'test/m189_identity_phone_form_test.dart',
      'test/m277_shared_phone_identity_test.dart', 'test/m263_clinic_rows_memo_test.dart',
      'test/m261_debts_phone_lazy_test.dart', 'test/r2_and_sql_0133_guard_test.dart',
      'test/desktop_records_test.dart', 'test/m399_ui_identity_test.dart',
      'test/m392_ui_polish_test.dart', 'test/m383_file_code_card_test.dart',
      'test/finance/m299_clinic_cards_scoped_test.dart', 'test/m470_clinic_cards_scoped_test.dart',
      'test/m390_code_on_add_test.dart', 'test/m3_screens_test.dart',
      'test/m41_max_font_no_clip_test.dart', 'test/m10_records_section_test.dart',
      'test/m101_profile_teeth_repro_test.dart', 'test/m104_tooth_summary_test.dart',
      'test/m11_visual_parity_test.dart', 'test/m28_record_card_geometry_test.dart',
       'test/m4_records_test.dart', 'test/m4c_tooth_xray_labs_archive_test.dart',
       'test/patient_profile_test_readiness_test.dart'
    )
    foreach ($p in $regressions) { if (-not (Test-Path -LiteralPath $p)) { throw "Missing planned regression: $p" } }
    if ($phase4.Count -lt 10) { throw "Expected all ten owning Phase4 test files before frozen verification; found $($phase4.Count)" }
    $frozen = Read-SourceHashes
    $frozen | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $logs 'integrated-source-freeze.json') -Encoding utf8
    $jobs = @(
      @{label='phase4'; arguments=@('test','--no-pub')+$phase4+@('--reporter','expanded')},
      @{label='phase3'; arguments=@('test','--no-pub')+$phase3+@('--reporter','expanded')},
      @{label='search-regressions'; arguments=@('test','--no-pub')+$regressions+@('--reporter','expanded')},
      @{label='analyze'; arguments=@('analyze','--no-pub','--fatal-infos','--fatal-warnings')}
    )
    if (-not $SkipFullSuite) { $jobs += @{label='full-suite'; arguments=@('test','--no-pub','--reporter','expanded')} }
    foreach ($job in $jobs) {
      $started = [DateTime]::UtcNow
      $log = Join-Path $logs ('integrated-' + $job.label + '-' + $started.ToString('yyyyMMdd-HHmmss') + '.log')
      $arguments = $job.arguments
      $ErrorActionPreference = 'Continue'
      & flutter @arguments 2>&1 | Out-File -LiteralPath $log -Encoding utf8
      $code = $LASTEXITCODE
      $finished = [DateTime]::UtcNow
      $summary = @(Get-Content -LiteralPath $log -Tail 12)
      $current = Read-SourceHashes
      $drift = @(@($frozen.Keys) + @($current.Keys) | Sort-Object -Unique | Where-Object { $frozen[$_] -ne $current[$_] })
      if ($drift.Count -gt 0) { $driftFound = $true }
      $results += [pscustomobject]@{label=$job.label;command=('flutter '+($arguments -join ' '));exit=$code;started=$started.ToString('o');finished=$finished.ToString('o');seconds=($finished-$started).TotalSeconds;tail=$summary;log=$log;sourceDrift=$drift}
      $results | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $logs 'integrated-manifest.json') -Encoding utf8
      Write-Output "$($job.label) completed: exit=$code; log=$log"
      $summary | Select-Object -Last 3 | Write-Output
      if ($drift.Count -gt 0) { throw "Frozen sources changed during verification ($($drift.Count) paths); stop and review, do not certify this run." }
    }
  } finally { Pop-Location }
} finally { if ($null -ne $handle) { $handle.Dispose() } }
if ($driftFound -or @($results | Where-Object { $_.exit -ne 0 }).Count -gt 0) { exit 1 }
exit 0
