<#
  build-apk.ps1 - build OCC's Android app (android\) into android\OCC.apk. No admin. Needs setup-android-build.ps1 first.
    & "$env:OCC_KIT\tools\android\build-apk.ps1" -Dir Q:\OCC-android          build
    ... -Api                                                                  also list the LiteRT-LM classes and methods
                                                                              the app calls (to check the code against them)
  Gradle's downloads (the Android plugin, LiteRT-LM, Kotlin) go to <Dir>\gradle-home, not your profile.
  Log: logs\android-build.txt. Install on a phone: copy OCC.apk over and open it, or adb install -r OCC.apk.
#>
param([string]$Dir = (Join-Path $env:LOCALAPPDATA 'OCC-android'), [switch]$Api)
$ErrorActionPreference = 'Stop'
$Kit = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$proj = Join-Path $Kit 'android'
$p = Get-Content (Join-Path $Dir 'paths.json') -Raw | ConvertFrom-Json
$env:JAVA_HOME = $p.jdk; $env:ANDROID_HOME = $p.sdk; $env:GRADLE_USER_HOME = Join-Path $Dir 'gradle-home'
$env:Path = "$($p.jdk)\bin;$env:Path"
Set-Content (Join-Path $proj 'local.properties') ('sdk.dir=' + ($p.sdk -replace '\\', '\\')) -Encoding ASCII
$log = Join-Path $Kit 'logs\android-build.txt'; New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
Push-Location $proj
$ErrorActionPreference = 'Continue'   # Gradle and javap write to stderr; Windows PowerShell would stop on that
try {
    & "$($p.gradle)\bin\gradle.bat" --no-daemon --console=plain assembleDebug *> $log
    $ok = $LASTEXITCODE -eq 0
} finally { Pop-Location }
if ($Api) {
    $aar = Get-ChildItem $env:GRADLE_USER_HOME -Recurse -Filter 'litertlm-android*.aar' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
    if ($aar) {
        $t = Join-Path $Dir 'api'; Remove-Item $t -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory $t | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($aar.FullName, $t)
        $classes = Join-Path $t 'classes.jar'
        $names = & "$($p.jdk)\bin\jar.exe" tf $classes | Where-Object { $_ -match '^com/google/ai/edge/litertlm/[^/$]+\.class$' } | ForEach-Object { ($_ -replace '\.class$', '') -replace '/', '.' }
        "`n==== LiteRT-LM API ($($aar.Name))" | Add-Content $log
        & "$($p.jdk)\bin\javap.exe" -cp $classes -public $names 2>&1 | Add-Content $log
    } else { "`n(no litertlm aar in $env:GRADLE_USER_HOME)" | Add-Content $log }
}
if (-not $ok) { Get-Content $log -Tail 40; throw "The build failed; the whole log is in $log" }
$apk = Join-Path $proj 'app\build\outputs\apk\debug\app-debug.apk'
Copy-Item $apk (Join-Path $proj 'OCC.apk') -Force
"Built $(Join-Path $proj 'OCC.apk') ($([math]::Round((Get-Item $apk).Length / 1MB, 1)) MB)" | Tee-Object -Append $log
