# Build once in the workflow with the production defines. Only that build
# can be signed. An unsigned developer package cannot generate an update feed.
$ErrorActionPreference = 'Stop'
$version = "1.0.$env:BUILD_NUM.0"
$argsMsix = @('pub','global','run','msix:create','--version',$version,
  '--build-windows','false','--install-certificate','false')
$signed = $env:HAS_CERT -eq 'true'
if ($signed) {
  $pfx = Join-Path $env:RUNNER_TEMP 'dental_signing.pfx'
  $secret = ConvertTo-SecureString $env:CERT_PASS -AsPlainText -Force
  $leaves = @((Get-PfxData -FilePath $pfx -Password $secret).EndEntityCertificates)
  if ($leaves.Count -ne 1) { throw 'Expected one signing certificate' }
  $cert = $leaves[0]
  # Windows displays X.500 RDNs in its own order, which can differ from OpenSSL.
  $argsMsix += @('--publisher',$cert.Subject,'--certificate-path',$pfx,'--certificate-password',$env:CERT_PASS)
} else {
  $argsMsix += @('--sign-msix','false')
}
dart @argsMsix
if ($LASTEXITCODE) { throw 'MSIX generation failed' }
$files = @(Get-ChildItem 'build/windows/x64/runner/Release/*.msix')
if ($files.Count -ne 1) { throw 'Expected one MSIX' }
$file = $files[0].FullName
if (-not $signed) {
  'signed=false' >> $env:GITHUB_OUTPUT
  return
}

# On the isolated build runner trust only the pinned leaf for this check.
# Never install a signing key or root certificate on a user's computer.
$store = [System.Security.Cryptography.X509Certificates.X509Store]::new('TrustedPeople','LocalMachine')
$store.Open('ReadWrite')
$temporary = $false
try {
  if (-not (Test-Path "Cert:\LocalMachine\TrustedPeople\$($cert.Thumbprint)")) {
    $store.Add([System.Security.Cryptography.X509Certificates.X509Certificate2]::new($cert.RawData))
    $temporary = $true
  }
  $signature = Get-AuthenticodeSignature -LiteralPath $file
  if ($signature.SignerCertificate.Thumbprint -ne $cert.Thumbprint) { throw 'Wrong package signer' }
  $signTool = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin\*\x64\signtool.exe' |
    Sort-Object FullName -Descending | Select-Object -First 1
  & $signTool.FullName verify /pa $file
  if ($LASTEXITCODE) { throw 'Package signature failed verification' }
} finally {
  if ($temporary) { $store.Remove($cert) }
  $store.Close()
}
$archive = [IO.Compression.ZipFile]::OpenRead($file)
try {
  $stream = $archive.GetEntry('AppxManifest.xml').Open()
  $manifest = [xml]::new()
  $manifest.Load($stream)
  $id = $manifest.Package.Identity
  if ($id.Name -cne 'com.dental.clinic' -or $id.Publisher -cne $cert.Subject -or
      $id.Version -ne $version -or $id.ProcessorArchitecture -ne 'x64') {
    throw 'Unexpected package identity or version'
  }
} finally { $archive.Dispose() }
'signed=true' >> $env:GITHUB_OUTPUT

# Absolute versioned package URL, stable launcher URL. No forced downgrades.
if (-not $env:UPDATE_BASE) { Write-Host 'No release host configured. Signed MSIX only.'; return }
$base = [uri]$env:UPDATE_BASE
if ($base.Scheme -ne 'https' -or $base.Query -or $base.Fragment -or $base.UserInfo) { throw 'Invalid release URL' }
$root = $base.AbsoluteUri.TrimEnd('/')
$out = New-Item -ItemType Directory -Path 'build/signed-update' -Force
$name = "DentShine-$version.msix"
Copy-Item $file (Join-Path $out $name)
[xml]$feed = '<AppInstaller xmlns="http://schemas.microsoft.com/appx/appinstaller/2018"><MainPackage/><UpdateSettings><OnLaunch HoursBetweenUpdateChecks="0" ShowPrompt="true" UpdateBlocksActivation="false"/><AutomaticBackgroundTask/></UpdateSettings></AppInstaller>'
$feed.AppInstaller.SetAttribute('Uri',"$root/DentShine.appinstaller")
$feed.AppInstaller.SetAttribute('Version',$version)
$package = $feed.DocumentElement.FirstChild
foreach ($field in 'Name','Publisher','Version','ProcessorArchitecture') {
  $package.SetAttribute($field,$id.GetAttribute($field))
}
$package.SetAttribute('Uri',"$root/$name")
$feed.Save((Join-Path $out.FullName 'DentShine.appinstaller'))
'feed=true' >> $env:GITHUB_OUTPUT
