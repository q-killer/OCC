<#
  setup-ms365.ps1 - connect Open Cruise Control to Microsoft 365 (Outlook mail, and Teams with a work/school account),
  using Softeria's open-source ms-365-mcp-server (MIT, github.com/softeria/ms-365-mcp-server). It does the Microsoft
  sign-in and the Graph calls; the watcher only asks it to LIST and READ (see read-only-tools.txt).

    setup-ms365.ps1                 install (or update) the connector into tools/ms365, then sign in
    setup-ms365.ps1 -Teams          sign in with Teams access too (work/school accounts)
    setup-ms365.ps1 -Login          sign in again (e.g. on another PC)
    setup-ms365.ps1 -Login -Replies sign in with permission to send replies (away mode's "send replies as me")
    setup-ms365.ps1 -Logout         remove this PC's sign-in - do this before leaving a client's PC
    setup-ms365.ps1 -Version 0.x.y  install a specific version (default: newest; the installed one is then kept)

  Sign-in is a device code: open https://login.microsoft.com/device in any browser (even your phone) and type the code.
  No admin needed. The sign-in is kept in this PC's credential store (Windows Credential Manager / macOS Keychain),
  not on the stick, so losing the stick doesn't give anyone your mailbox. Some company tenants make an admin approve
  new apps first; if Microsoft says "Need admin approval", that's a tenant policy for their IT to decide.
#>
[CmdletBinding()]
param([switch]$Teams, [switch]$Login, [switch]$Logout, [string]$Version, [switch]$Replies)
$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
$Kit = Split-Path (Split-Path $Here -Parent) -Parent
. (Join-Path $Kit 'openadapt/platform.ps1')
. (Join-Path $Kit 'openadapt/watch-sources.ps1')
$node = Get-KitNode
if (-not $node) { throw "Node.js isn't on the stick for $((Get-KitPlatform).Key). Run: setup-platform.ps1 -Only node" }
$entry = Get-Ms365Entry

if (-not $Login -and -not $Logout) {
    # npm ships with Node; run its CLI through the same node so nothing depends on PATH.
    $nodeDir = Split-Path $node -Parent
    $npm = @((Join-Path $nodeDir 'node_modules/npm/bin/npm-cli.js'), (Join-Path (Split-Path $nodeDir -Parent) 'lib/node_modules/npm/bin/npm-cli.js')) |
           Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $npm) { throw "npm not found next to $node" }
    $spec = '@softeria/ms-365-mcp-server' + $(if ($Version) { "@$Version" } elseif ($entry) { "@$($entry.Version)" } else { '' })
    Write-Host "Installing $spec into $Here ..." -ForegroundColor Cyan
    & $node $npm install --prefix $Here $spec --no-fund --no-audit --omit=dev
    if ($LASTEXITCODE -ne 0) { throw 'npm install failed' }
    $entry = Get-Ms365Entry
    Write-Host "Installed ms-365-mcp-server $($entry.Version)" -ForegroundColor Green
}
if (-not $entry) { throw 'The connector is not installed yet: run setup-ms365.ps1 without -Login/-Logout first.' }
$a = @($entry.Script)
# Sign in for exactly the tools the kit uses, so Microsoft is asked only for those permissions (without a list the
# connector would ask for all ~65 it could ever need). -Replies adds sending (away mode's "send replies as me").
$list = Join-Path $Here $(if ($Replies) { 'reply-tools.txt' } else { 'read-only-tools.txt' })
$a += '--enabled-tools-file', $list
if ($Teams) { $a += '--org-mode' }
if ($Logout) { & $node @a --logout; Write-Host 'Signed out on this PC.' -ForegroundColor Green; return }
Write-Host "`nSign in: a web address and a code will appear below. Open the address in any browser and type the code." -ForegroundColor Cyan
& $node @a --login
if ($LASTEXITCODE -eq 0) {
    Write-Host "`nConnected. Turn it on in openadapt/watch.json: the ms365 source -> `"enabled`": true$(if ($Teams) { ', "teams": true' })." -ForegroundColor Green
} else { Write-Host 'Sign-in did not finish. Run setup-ms365.ps1 -Login to try again.' -ForegroundColor Yellow }
