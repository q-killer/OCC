# llm.ps1 - one way to call a local model, shared by the planner and every skill.
#   Backend 'ollama' : Ollama's /api/chat (default, http://127.0.0.1:11434)
#   Backend 'openai' : any OpenAI-compatible server, e.g. llama-server or LM Studio (http://127.0.0.1:8081)
# With a JSON schema the answer is constrained to it and returned parsed; without one, plain text comes back.

function Invoke-LLM {
    param(
        [Parameter(Mandatory)][string]$System,
        [Parameter(Mandatory)][string]$User,
        [object]$Schema,                                  # hashtable JSON schema, or $null for plain text
        [string]$Model,
        [string]$Url,
        [ValidateSet('ollama', 'openai')][string]$Backend = $(if ($env:FK_BACKEND) { $env:FK_BACKEND } else { 'ollama' }),
        [switch]$Think,
        [int]$MaxTokens = 768,
        [int]$Ctx = 8192,
        [double]$Temperature = 0,
        [int]$TimeoutSec = 180
    )
    if (-not $Url) { $Url = if ($env:FK_OLLAMA) { $env:FK_OLLAMA } elseif ($Backend -eq 'openai') { 'http://127.0.0.1:8081' } else { 'http://127.0.0.1:11434' } }
    if (-not $Model -or $Model -eq 'cascade') { $Model = Select-Model -Role writer -Url $Url -Backend $Backend }
    # No graphics card: the model runs on the processor, several times slower, so it gets three times as long to answer.
    if ((Get-VramGB) -lt 2) { $TimeoutSec = $TimeoutSec * 3 }
    if ($Model -match '^(.+?)@(https?://.+)$') { $Model = $Matches[1]; $Url = $Matches[2] }   # "model@url" = that model on another PC
    $msgs = @(@{ role = 'system'; content = $System }, @{ role = 'user'; content = $User })
    if ($Backend -eq 'ollama') {
        $body = [ordered]@{ model = $Model; stream = $false; think = [bool]$Think; messages = $msgs
                            options = @{ temperature = $Temperature; num_ctx = $Ctx; num_predict = $MaxTokens } }
        if ($Schema) { $body.format = $Schema }
        $uri = "$Url/api/chat"
    } else {
        $body = [ordered]@{ model = $Model; stream = $false; messages = $msgs; temperature = $Temperature; max_tokens = $MaxTokens }
        if ($Schema) { $body.response_format = @{ type = 'json_schema'; json_schema = @{ name = 'answer'; strict = $true; schema = $Schema } } }
        $uri = "$Url/v1/chat/completions"
    }
    $json = $body | ConvertTo-Json -Depth 12
    $t0 = Get-Date
    try {
        $r = Invoke-RestMethod -Method Post -Uri $uri -ContentType 'application/json' `
                               -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec $TimeoutSec
    } catch {   # surface the server's own message (e.g. "model not found") instead of a bare HTTP code
        $msg = $_.ErrorDetails.Message
        if ($msg) { try { $e = $msg | ConvertFrom-Json; $msg = if ($e.error.message) { $e.error.message } else { $e.error } } catch { } ; throw "$Backend server: $msg" }
        throw
    }
    $wall = ((Get-Date) - $t0).TotalSeconds
    if ($Backend -eq 'ollama') {
        if ($r.done_reason -eq 'length') { throw "model talked past $MaxTokens tokens without finishing" }
        $text = $r.message.content
        $stats = [pscustomobject]@{
            LoadSec   = [math]::Round([double]$r.load_duration / 1e9, 1)
            TotalSec  = [math]::Round([double]$r.total_duration / 1e9, 1)
            TokPerSec = $(if ($r.eval_duration) { [math]::Round([double]$r.eval_count / ([double]$r.eval_duration / 1e9), 1) } else { 0 })
        }
    } else {
        $c = $r.choices[0]
        if ($c.finish_reason -eq 'length') { throw "model talked past $MaxTokens tokens without finishing" }
        $text = $c.message.content
        $stats = [pscustomobject]@{
            LoadSec   = 0
            TotalSec  = [math]::Round($wall, 1)
            TokPerSec = $(if ($r.timings.predicted_per_second) { [math]::Round([double]$r.timings.predicted_per_second, 1) } else { 0 })
        }
    }
    [pscustomobject]@{
        Text  = $text
        Data  = $(if ($Schema) { $text | ConvertFrom-Json } else { $null })
        Model = $Model
        Stats = $stats
    }
}

# Hardware detection (graphics memory, RAM) lives in platform.ps1 so it works on Windows, macOS and Linux.
. (Join-Path $PSScriptRoot 'platform.ps1')


# Models the kit knows, with what they need. Score = % on compare-models.ps1 -Suite all (73 points, the developer's test PC, Nov 29 2026;
# Score 0 = not yet run on that suite, so it ranks last). Picks go by Score, so updating a number re-ranks the model.
# gpuGB = graphics memory incl. an 8K context and a little headroom; ramGB = system RAM to run it on the processor instead.
$script:FkModelTable = @(
    [pscustomobject]@{ Name = 'gemma4:12b';  Score = 99; GpuGB = 10.5; RamGB = 22; Code = $true }
    [pscustomobject]@{ Name = 'lfm3:1.7b';   Score = 96; GpuGB = 1.8;  RamGB = 4;  Code = $false }
    [pscustomobject]@{ Name = 'qwen3.5:4b';  Score = 0;  GpuGB = 4.8;  RamGB = 10; Code = $false }   # 97% on the old 57-point suite
    [pscustomobject]@{ Name = 'bonsai-2:4b'; Score = 92; GpuGB = 3.2;  RamGB = 8;  Code = $false }
)
# With no graphics card for models (Get-VramGB under 2), only models up to this size are picked while one is
# installed: a 12B model on a processor takes minutes a step (seen 2026-12-18, RTX pulled: gemma4:12b on 6 cores).
$script:FkCpuMaxGB = 5
# The agent's models for a PC with no graphics card, best first. occ_agent.py CPU_PREFER is the same list
# (guards_test.py checks); frontdoor.ps1 shows the one the agent will use from it.
$script:FkCpuAgentModels = @('gemma4:e4b', 'qwen3-vl:4b-instruct', 'qwen3-vl:4b', 'qwen3.5:4b', 'bonsai-2:4b', 'qwen3-vl:2b-instruct', 'qwen3-vl:2b', 'lfm3:1.7b')

function Select-Model {
    param([ValidateSet('planner', 'coder', 'writer')][string]$Role = 'planner', [string]$Url, [string]$Backend = 'ollama')
    $cfgFile = Join-Path $PSScriptRoot 'models.json'
    if (Test-Path $cfgFile) {
        $cfg = Get-Content $cfgFile -Raw | ConvertFrom-Json
        $c = $cfg.$Role
        if ($c -is [string] -and $c) { return $c }
        if ($c -and $c.model) { return $(if ($c.url) { "$($c.model)@$($c.url)" } else { [string]$c.model }) }   # { "model": ..., "url": ... }
    }
    if ($Backend -ne 'ollama') { return 'default' }          # llama-server serves one model; the name is ignored
    if (-not $Url) { $Url = 'http://127.0.0.1:11434' }
    $installed = @()
    try { $installed = @((Invoke-RestMethod "$Url/api/tags" -TimeoutSec 5).models.name) } catch { }
    $has = { param($n) $installed | Where-Object { $_ -eq $n -or $_ -eq "${n}:latest" } | Select-Object -First 1 }
    $v = Get-VramGB; $ram = Get-RamGB
    # Best model that fits: on the graphics card if it fits there, else on the processor if RAM allows. With no
    # graphics card, small models first (FkCpuMaxGB): a big one only when no small one is installed.
    # Code-writing jobs need a model that passed the code tests; if none fits, the best fitting one is used anyway.
    $fits = @($script:FkModelTable | Sort-Object Score -Descending | Where-Object { (& $has $_.Name) -and ($_.GpuGB -le $v -or ($v -lt 2 -and $_.RamGB -le $ram)) })
    if ($v -lt 2) {
        $small = @($fits | Where-Object { $_.GpuGB -le $script:FkCpuMaxGB })
        if ($small.Count) { $fits = $small }
    }
    $pick = if ($Role -eq 'coder') { $fits | Where-Object Code | Select-Object -First 1 } else { $null }
    if (-not $pick) { $pick = $fits | Select-Object -First 1 }
    if ($pick) { return (& $has $pick.Name) }
    $any = $installed | Where-Object { $_ -notmatch 'embed' } | Select-Object -First 1
    if ($any) { return $any }
    ($script:FkModelTable | Sort-Object GpuGB | Select-Object -First 1).Name   # nothing installed: name the smallest, so the error says what to pull
}
