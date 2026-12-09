<#
  setup-android-build.ps1 - everything needed to build OCC's Android app on this PC, in one folder, without admin.
    & "$env:OCC_KIT\tools\android\setup-android-build.ps1" -AcceptLicenses              into %LOCALAPPDATA%\OCC-android
    ... -Dir Q:\OCC-android                                                             somewhere else (about 2 GB)
  What it downloads (each from its maker; nothing is installed system-wide, nothing runs as a service):
    Java 17 (Eclipse Temurin JDK zip, api.adoptium.net), Gradle (services.gradle.org), and Google's Android command-line
    tools (dl.google.com), which then fetch platform-tools, the Android 36 platform and build-tools 36.
  Google's SDK packages are under the Android SDK License: -AcceptLicenses means you have read and accept it
  (https://developer.android.com/studio/terms); without it, the script stops before the SDK packages.
  Re-running it skips what is already there. Then build the app: tools\android\build-apk.ps1
#>
param([string]$Dir = (Join-Path $env:LOCALAPPDATA 'OCC-android'), [switch]$AcceptLicenses)
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$fetch = Join-Path $Kit 'tools\fetch.ps1'
New-Item -ItemType Directory -Force $Dir | Out-Null
$GradleVersion = '8.14.3'      # matches the Android Gradle Plugin pinned in android\settings.gradle.kts
function Say([string]$m) { Write-Host $m }
function Get-Zip([string]$url, [string]$into, [string]$sha) {
    $dl = Join-Path $Dir '_downloads'; New-Item -ItemType Directory -Force $dl | Out-Null
    $zip = Join-Path $dl ([IO.Path]::GetFileName(([Uri]$url).AbsolutePath))
    if (-not (Test-Path $zip)) { if ($sha) { & $fetch $url -Out $zip -Sha256 $sha } else { & $fetch $url -Out $zip } }
    $tmp = "$into.unpack"; Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Expand-Archive $zip $tmp -Force
    $inner = @(Get-ChildItem $tmp); $src = if ($inner.Count -eq 1 -and $inner[0].PSIsContainer) { $inner[0].FullName } else { $tmp }
    Remove-Item $into -Recurse -Force -ErrorAction SilentlyContinue; Move-Item $src $into
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

# ---- Java 17 ------------------------------------------------------------------------------------------------------
$jdk = Join-Path $Dir 'jdk'
if (-not (Test-Path "$jdk\bin\java.exe")) {
    Say 'Java 17 (Temurin) ...'
    $a = Invoke-RestMethod 'https://api.adoptium.net/v3/assets/latest/17/hotspot?architecture=x64&image_type=jdk&os=windows&vendor=eclipse'
    $pkg = $a[0].binary.package
    Get-Zip $pkg.link $jdk $pkg.checksum
}
Say "  java: $((Get-Item "$jdk\bin\java.exe").VersionInfo.ProductVersion)"

# ---- Gradle -------------------------------------------------------------------------------------------------------
$gradle = Join-Path $Dir 'gradle'
if (-not (Test-Path "$gradle\bin\gradle.bat")) {
    Say "Gradle $GradleVersion ..."
    $sha = (Invoke-WebRequest "https://services.gradle.org/distributions/gradle-$GradleVersion-bin.zip.sha256" -UseBasicParsing).Content
    if ($sha -is [byte[]]) { $sha = [Text.Encoding]::ASCII.GetString($sha) }
    Get-Zip "https://services.gradle.org/distributions/gradle-$GradleVersion-bin.zip" $gradle $sha.Trim()
}
Say "  gradle: $gradle"

# ---- Android command-line tools and SDK packages ------------------------------------------------------------------
$sdk = Join-Path $Dir 'sdk'
$sdkm = Join-Path $sdk 'cmdline-tools\latest\bin\sdkmanager.bat'
if (-not (Test-Path $sdkm)) {
    Say 'Android command-line tools ...'
    [xml]$repo = (Invoke-WebRequest 'https://dl.google.com/android/repository/repository2-3.xml' -UseBasicParsing).Content
    $p = $repo.SelectNodes('//remotePackage') | Where-Object { $_.path -eq 'cmdline-tools;latest' } | Select-Object -First 1
    $arc = $p.archives.archive | Where-Object { $_.'host-os' -eq 'windows' } | Select-Object -First 1
    $sha1 = $arc.complete.checksum.'#text'; if (-not $sha1) { $sha1 = $arc.complete.checksum }
    $url = 'https://dl.google.com/android/repository/' + $arc.complete.url
    $dl = Join-Path $Dir '_downloads'; New-Item -ItemType Directory -Force $dl | Out-Null
    $zip = Join-Path $dl $arc.complete.url
    if (-not (Test-Path $zip)) { & $fetch $url -Out $zip }
    $got = (Get-FileHash $zip -Algorithm SHA1).Hash.ToLower()
    if ($sha1 -and $got -ne ([string]$sha1).ToLower()) { Remove-Item $zip -Force; throw "Command-line tools checksum mismatch (expected sha1 $sha1, got $got). Run again." }
    Get-Zip $url (Join-Path $sdk 'cmdline-tools\latest') $null
}
$env:JAVA_HOME = $jdk; $env:ANDROID_HOME = $sdk; $env:ANDROID_SDK_ROOT = $sdk
if (-not $AcceptLicenses) { throw 'Stopped before the Android SDK packages: they need the Android SDK License. Run again with -AcceptLicenses if you accept it (https://developer.android.com/studio/terms).' }
Say 'Accepting the Android SDK licenses (you agreed with -AcceptLicenses) ...'
$yes = (1..40 | ForEach-Object { 'y' }) -join "`n"
# sdkmanager writes progress to stderr; Windows PowerShell would treat that as an error, so let it through as text
$ErrorActionPreference = 'Continue'
$yes | & $sdkm --sdk_root=$sdk --licenses 2>&1 | Where-Object { "$_" -notmatch 'RemoteException|no longer needed' } | Select-Object -Last 2 | ForEach-Object { Say "  $_" }
Say 'SDK packages: platform-tools, platforms;android-36, build-tools;36.0.0 ...'
# sdkmanager is a .bat: cmd splits arguments at ';', so each package name goes in its own double quotes
$yes | & $sdkm --sdk_root=$sdk '"platform-tools"' '"platforms;android-36"' '"build-tools;36.0.0"' 2>&1 | Select-Object -Last 3 | ForEach-Object { Say "  $_" }
$ErrorActionPreference = 'Stop'
foreach ($need in 'platform-tools\adb.exe', 'platforms\android-36\android.jar', 'build-tools\36.0.0\apksigner.bat') {
    if (-not (Test-Path (Join-Path $sdk $need))) { throw "Missing after setup: $need" }
}
@{ jdk = $jdk; gradle = $gradle; sdk = $sdk } | ConvertTo-Json | Set-Content (Join-Path $Dir 'paths.json') -Encoding UTF8
Say "Ready: $Dir (Java, Gradle, Android SDK). Build with tools\android\build-apk.ps1 -Dir `"$Dir`""
