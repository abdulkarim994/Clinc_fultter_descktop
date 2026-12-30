# Run only on a disposable Windows Actions VM. Never touch an existing install.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Requires ephemeral runner' }
$name = 'com.dental.clinic'
if (Get-AppxPackage -Name $name) { throw 'Not an empty profile' }
$old = @(Get-ChildItem "$env:RUNNER_TEMP/previous/build/windows/x64/runner/Release/*.msix")
$new = @(Get-ChildItem 'build/signed-update/*.msix')
if ($old.Count -ne 1 -or $new.Count -ne 1) { throw 'Missing MSIX' }
$cert = (Get-AuthenticodeSignature -LiteralPath $new[0].FullName).SignerCertificate
if (!$cert -or (Get-AuthenticodeSignature -LiteralPath $old[0].FullName).SignerCertificate.Thumbprint -ne $cert.Thumbprint) {
  throw 'Signer mismatch'
}
$store = [System.Security.Cryptography.X509Certificates.X509Store]::new('TrustedPeople','LocalMachine')
$store.Open('ReadWrite')
$added = $false
try {
  if (!(Test-Path "Cert:\LocalMachine\TrustedPeople\$($cert.Thumbprint)")) {
    $store.Add($cert)
    $added = $true
  }
  Add-AppxPackage -Path $old[0].FullName
  $initial = Get-AppxPackage -Name $name
  if ([string]$initial.Version -ne '1.0.2445.0') { throw 'Baseline not installed' }
  $folder = Join-Path $env:LOCALAPPDATA "Packages\$($initial.PackageFamilyName)\LocalState"
  New-Item -ItemType Directory -Force -Path $folder | Out-Null
  $marker = Join-Path $folder 'continuity.txt'
  $testId = [guid]::NewGuid().ToString()
  Set-Content -Path $marker -Value $testId
  Add-AppxPackage -Path $new[0].FullName
  $current = Get-AppxPackage -Name $name
  if ($initial.PackageFamilyName -ne $current.PackageFamilyName -or [string]$current.Version -ne "1.0.$env:BUILD_NUM.0" -or
      (Get-Content $marker) -ne $testId) { throw 'Upgrade continuity failed' }
  Write-Host "Installed $($initial.Version) -> $($current.Version), LocalState retained"
} finally {
  try { Get-AppxPackage -Name $name | Remove-AppxPackage }
  finally { if ($added) { $store.Remove($cert) }; $store.Close() }
}
