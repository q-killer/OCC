<#
  voice.ps1 - OCC speaks and listens with what Windows already has (System.Speech): nothing to download, no network,
  no server. Speaking uses the Windows voices; listening uses the Windows speech recognizer, offline, on this PC.
    voice.ps1 -Mode test                         what this PC has: voices, recognizers, a default microphone
    voice.ps1 -Mode say -Text "Done."            speak (or put the text in the OCC_VOICE_TEXT environment variable)
    voice.ps1 -Mode listen -Seconds 8            listen for free speech; prints {"text","confidence"} as JSON
    voice.ps1 -Mode listen -Choices "yes do it|no"   listen for one of these phrases only (much more reliable)
  Listening engines: "windows" (default, built in) or "whisper" (more accurate; add it with tools\voice\setup-whisper.ps1).
  -Engine picks one; without it, settings.json "agent": {"voice_engine": ...}. Whisper records the microphone with
  Windows' own recorder (winmm) for a few seconds, then reads it offline; with -Choices only an exact phrase counts.
  Dot-source it for Invoke-OccSay / Invoke-OccListen / Test-OccVoice.
#>
param([ValidateSet('', 'test', 'say', 'listen')][string]$Mode = '', [string]$Text = '', [int]$Seconds = 8,
      [string]$Choices = '', [int]$Rate = 1, [ValidateSet('', 'windows', 'whisper')][string]$Engine = '')

Add-Type -AssemblyName System.Speech

$OccKit = Split-Path $PSScriptRoot -Parent

function Get-OccWhisper {
    # The installed whisper.cpp and model (tools\voice\whisper\whisper.json), or $null.
    $j = Join-Path $OccKit 'tools/voice/whisper/whisper.json'
    try { $w = Get-Content $j -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $null }
    $cli = Join-Path $OccKit $w.cli; $model = Join-Path $OccKit $w.model
    if ((Test-Path $cli) -and (Test-Path $model)) { [pscustomobject]@{ Cli = $cli; Model = $model; Size = $w.size } } else { $null }
}

function Get-OccVoiceEngine {
    try { $e = [string](Get-Content (Join-Path $PSScriptRoot 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json).agent.voice_engine } catch { $e = '' }
    if ($e -eq 'whisper' -and (Get-OccWhisper)) { 'whisper' } else { 'windows' }
}

function Save-OccRecording([string]$Path, [int]$Seconds) {
    # The default microphone for $Seconds, as 16 kHz mono WAV (what Whisper wants), with Windows' own MCI recorder.
    if (-not ('Occ.Mci' -as [type])) {
        Add-Type -Namespace Occ -Name Mci -MemberDefinition '[DllImport("winmm.dll", CharSet = CharSet.Unicode)] public static extern int mciSendString(string command, System.Text.StringBuilder buffer, int size, IntPtr hwnd);'
    }
    $mci = { param($c) [Occ.Mci]::mciSendString($c, $null, 0, [IntPtr]::Zero) }
    $null = & $mci 'close occrec'
    if ((& $mci 'open new type waveaudio alias occrec') -ne 0) { return $false }
    try {
        $null = & $mci 'set occrec bitspersample 16 channels 1 samplespersec 16000 bytespersec 32000 alignment 2'
        if ((& $mci 'record occrec') -ne 0) { return $false }
        Start-Sleep -Milliseconds ([math]::Max(1000, $Seconds * 1000))
        $null = & $mci 'stop occrec'
        (& $mci "save occrec `"$Path`"") -eq 0
    } finally { $null = & $mci 'close occrec' }
}

function Invoke-WhisperListen([int]$Seconds, [string[]]$Phrases) {
    $w = Get-OccWhisper; if (-not $w) { return $null }
    $wav = Join-Path ([IO.Path]::GetTempPath()) "occ-listen-$PID.wav"
    try {
        if (-not (Save-OccRecording $wav $Seconds)) { return $null }
        $out = & { $ErrorActionPreference = 'Continue'; & $w.Cli -m $w.Model -f $wav -nt -np -l en 2>$null | ForEach-Object { "$_" } }
        $t = (($out -join ' ') -replace '\[[^\]]*\]|\([^)]*\)', ' ' -replace '\s+', ' ').Trim()   # [BLANK_AUDIO], (music)
        if (-not $t -or $t -match '^(?i)(thank you|thanks for watching|you)\.?$') { return $null }       # what it "hears" in silence
        if ($Phrases) {
            $k = ($t -replace '[^\p{L}\p{N} ]', ' ' -replace '\s+', ' ').Trim().ToLower()
            if ($Phrases -contains $k) { return [ordered]@{ text = $k; confidence = 0.9 } }
            return [ordered]@{ text = $k; confidence = 0 }                                       # heard, but not one of them
        }
        [ordered]@{ text = $t; confidence = 0.8 }
    } finally { Remove-Item $wav -Force -ErrorAction SilentlyContinue }
}

function Test-OccVoice {
    $s = New-Object System.Speech.Synthesis.SpeechSynthesizer
    $voices = @($s.GetInstalledVoices() | Where-Object Enabled | ForEach-Object { $_.VoiceInfo.Name })
    $s.Dispose()
    $recs = @([System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers() | ForEach-Object { "$($_.Name) ($($_.Culture))" })
    $mic = $true
    try { $e = New-Object System.Speech.Recognition.SpeechRecognitionEngine; $e.SetInputToDefaultAudioDevice(); $e.Dispose() } catch { $mic = $false }
    $w = Get-OccWhisper
    [ordered]@{ speak = [bool]$voices.Count; voices = $voices; listen = [bool]($recs.Count -and $mic); recognizers = $recs; microphone = $mic
                whisper = [bool]$w; whisper_model = $(if ($w) { $w.Size } else { '' }); engine = (Get-OccVoiceEngine) }
}

function Invoke-OccSay([string]$Text, [int]$Rate = 1) {
    $Text = ($Text -replace '\s+', ' ').Trim()
    if (-not $Text) { return }
    $s = New-Object System.Speech.Synthesis.SpeechSynthesizer
    try { $s.SetOutputToDefaultAudioDevice(); $s.Rate = [math]::Max(-10, [math]::Min(10, $Rate)); $s.Speak($Text) } finally { $s.Dispose() }
}

function Invoke-OccListen([int]$Seconds = 8, [string[]]$Choices = @(), [string]$Engine = '') {
    # The recognizer for the PC's language if there is one, else any. $null = nothing heard (or no recognizer/microphone).
    $phrases = @($Choices | ForEach-Object { ($_ -replace '[^\p{L}\p{N} ]', ' ' -replace '\s+', ' ').Trim().ToLower() } | Where-Object { $_ } | Select-Object -Unique)
    if (-not $Engine) { $Engine = Get-OccVoiceEngine }
    if ($Engine -eq 'whisper') { return Invoke-WhisperListen $(if ($phrases) { [math]::Min($Seconds, 4) } else { $Seconds }) $phrases }
    $all = @([System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers())
    if (-not $all) { return $null }
    $ri = @($all | Where-Object { $_.Culture.Name -eq [Globalization.CultureInfo]::CurrentUICulture.Name }) + $all | Select-Object -First 1
    $e = New-Object System.Speech.Recognition.SpeechRecognitionEngine($ri)
    try {
        if ($phrases) {
            $gb = New-Object System.Speech.Recognition.GrammarBuilder
            $gb.Culture = $ri.Culture
            $gb.Append((New-Object System.Speech.Recognition.Choices -ArgumentList (, [string[]]$phrases)))
            $e.LoadGrammar((New-Object System.Speech.Recognition.Grammar $gb))
        } else {
            $e.LoadGrammar((New-Object System.Speech.Recognition.DictationGrammar))
        }
        $e.SetInputToDefaultAudioDevice()
        $e.InitialSilenceTimeout = [TimeSpan]::FromSeconds([math]::Max(2, $Seconds))
        $e.EndSilenceTimeout = [TimeSpan]::FromSeconds(0.8)
        $e.BabbleTimeout = [TimeSpan]::FromSeconds([math]::Max(4, $Seconds * 2))
        $r = $e.Recognize([TimeSpan]::FromSeconds([math]::Max(4, $Seconds * 3)))
        if (-not $r) { return $null }
        [ordered]@{ text = [string]$r.Text; confidence = [math]::Round([double]$r.Confidence, 2) }
    } catch { $null } finally { $e.Dispose() }
}

if ($Mode -eq 'test') { Test-OccVoice | ConvertTo-Json -Compress }
elseif ($Mode -eq 'say') { Invoke-OccSay $(if ($Text) { $Text } else { [string]$env:OCC_VOICE_TEXT }) $Rate }
elseif ($Mode -eq 'listen') {
    $r = Invoke-OccListen $Seconds @($Choices -split '\|' | Where-Object { $_.Trim() }) $Engine
    if ($r) { $r | ConvertTo-Json -Compress } else { '{"text":"","confidence":0}' }
}
