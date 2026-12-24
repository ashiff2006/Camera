# Run once from this folder:  powershell -ExecutionPolicy Bypass -File .\setup.ps1
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
  throw 'flutter was not found in PATH.'
}

if (Test-Path 'android') {
  Write-Host 'android/ already exists - skipping flutter create.'
} else {
  # flutter create must not clobber our lib/ and pubspec.yaml, so back them up.
  $bak = Join-Path $env:TEMP ('camera_device_bak_' + [guid]::NewGuid())
  New-Item -ItemType Directory $bak | Out-Null
  Copy-Item 'lib' -Destination $bak -Recurse
  Copy-Item 'pubspec.yaml' -Destination $bak

  # Keep the camera app's Android application ID distinct from the Owner app.
  flutter create --org com.example --project-name camera_device --platforms android .

  Remove-Item 'lib' -Recurse -Force
  Copy-Item (Join-Path $bak 'lib') -Destination '.' -Recurse
  Copy-Item (Join-Path $bak 'pubspec.yaml') -Destination '.' -Force
  if (Test-Path 'test') { Remove-Item 'test' -Recurse -Force }
}

# Camera + internet permissions.
$manifest = 'android\app\src\main\AndroidManifest.xml'
$m = Get-Content $manifest -Raw
if ($m -notmatch 'android.permission.CAMERA') {
  $perm = '    <uses-permission android:name="android.permission.CAMERA"/>' + "`n" +
          '    <uses-permission android:name="android.permission.INTERNET"/>' + "`n"
  $m = $m -replace '<application', ($perm + '    <application')
  Set-Content $manifest $m -NoNewline
  Write-Host 'Added CAMERA and INTERNET permissions.'
}

# Firebase and mobile_scanner need a higher minSdk than the Flutter default.
foreach ($g in 'android\app\build.gradle.kts', 'android\app\build.gradle') {
  if (Test-Path $g) {
    $c = Get-Content $g -Raw
    $c = $c -replace 'minSdk\s*=\s*flutter\.minSdkVersion', 'minSdk = 24'
    $c = $c -replace 'minSdkVersion\s+flutter\.minSdkVersion', 'minSdkVersion 24'
    Set-Content $g $c -NoNewline
    Write-Host "Patched minSdk in $g"
  }
}

flutter pub get
Write-Host ''
Write-Host 'Done. Connect the camera phone and run:  flutter run'
