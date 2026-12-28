# Open Cruise Control: the engine room

You type a request in your own words; the agent (agent\occ_agent.py) works it out one checked step at a time with
PowerShell, Python, the kit's ready-made tasks and the screen. Or you record a task once on the page, and it replays
exactly, waiting for slow windows and finding things that moved; the agent only steps in where a replay goes
differently. This file is for the curious and for IT: what each file does, then the history (newest first).

## Files (v7.10)

```
openadapt\
  frontdoor.ps1 / .html   the window: a page only this computer can open (127.0.0.1, one-time token, no server for others)
  agent\occ_agent.py      the agent (standard-library Python); agent\soul.md is its brief
  hands.ps1               seeing and using the screen with Windows' own tools; -Record, -RunMacro, -SelfTest
  admin-task.ps1          admin mode: one task as administrator, after Windows' own prompt (tools\admin-task.bat)
  console.ps1             OCC in a terminal, no browser needed (tools\occ-terminal.bat, the tray's "Open in a terminal")
  agent-run.ps1           one agent run in a console: shared by console.ps1 and admin-task.ps1
  status.ps1              how OCC is doing and Windows restarts (pending, last boot, runs a restart cut short)
  ask.bat / ask.ps1       ready-made tasks from a console; also runs tasks for schedules, away mode and the inbox
  logins.ps1              sign-ins OCC may fill in, kept in Windows Credential Manager (tools\logins.bat)
  planner.ps1, llm.ps1, platform.ps1, trust.ps1, stats.ps1   shared code: picking a task, models, OS and policy, trust ladder
  watch.ps1, watch-sources.ps1, away.ps1, away-lib.ps1, notify.ps1, telegram.ps1, schedule.ps1   the inbox, away mode, notices
  update.ps1              updates from the kit's GitHub releases (every file checked against the release's MANIFEST.txt)
  cascade.ps1, bench-models.ps1, compare-models.ps1           model ladders and benchmarks
  setup-openadapt.ps1     the kit's Python (embeddable 3.12 + pip + Apprise + document libraries)
  settings.json           your settings; policy.example.json, watch.example.json, notify.example.urls are templates
  journeys\               ready-made tasks (journey.json each): 03-practice-run (a hand-written recorded task),
                          04-32 skills, 21-figure-it-out (the agent); macro-* recorded on the page, learned-* worked out and saved
  skills\                 the scripts those tasks run (web-search, trends, review-sheet, closeout, flight-search ...)
  practice\index.html     a fake billing page for the practice task (opened as a file; no server)
  demo\                   the game demo (Klondike, Minesweeper, SkiFree players)
  logs\journeys.jsonl     every request, approval and outcome (the trust ladder reads it)
  logs\agent\<run>\       each agent run: request.txt, events.jsonl, screenshots, scripts, state.json
  logs\recordings\<time>\ each recording: steps.jsonl, macro.json, crops\, draft.json
```
Outside openadapt\: android\ is OCC for Android phones (android\README.md); tools\ holds the stand-alone tools and
tests (tools\occ-test\umbrella-test.ps1 is the release check).

## Using it

1. **Install** with install-occ.bat (see GETTING-STARTED.md); it sets up the kit's Python and a local model. On its own,
   `setup-openadapt.ps1` rebuilds just the Python.
2. **Open it:** Open-Cruise-Control.bat opens the page. Type what you want done and press Go. It shows each step,
   asks before anything that can't be undone, and you can stop it at any time.
3. **Record a task:** "Record a task" on the page, do it once, and it becomes a ready-made task you can replay.
4. **From a console:** `ask.bat` then type the request; it picks a ready-made task, shows the plan, and runs it when you say yes.
5. **Admin mode:** for programs that run as administrator (installers, updaters), the page's "As administrator" button or
   tools\admin-task.bat. Windows asks first; the task runs in its own administrator window, which still asks before
   anything that can't be undone.

**Deal sources:** edit `skills\deal-sources.json` to turn sites on or off or add one. Any site with an RSS link works; check its robots.txt and terms first. DealNews publishes its feeds for readers (attribute DealNews if you show results publicly). The best DealNews option is a keyword alert set to RSS delivery: paste its feed URL into the "My DealNews alert" entry.

**Slickdeals note:** Slickdeals' robots.txt disallows `/newsearch.php?*rss=*` for crawlers, and that's the search-feed
address `deal-watch` uses. Deal pages (`/f/...`), used by `deal-subscriptions`, are not disallowed. Treat
`deal-watch` as a personal, low-frequency RSS reader (it fetches at most once an hour). Don't deploy it to clients or
schedule it in bulk. Slickdeals' own Deal Alerts (email) plus an email journey is the cleaner long-term route.

# History (newest first)

File names in these entries are as they were at the time; tools\tidy.ps1 lists the files that were retired and why.

## v7.10.26: updates by itself while nobody is using the PC

Asked 2026-12-27: "make sure this thing can automatically update during downtime". Numbered 7.10.26 because the
installer fix in pull request 1 (reuse installed tools) is 7.10.25. Until now only the open page
updated (its 15-second countdown); with the page closed, nothing did.

- update.ps1 -Idle, run every hour by a scheduled task (Task Scheduler \OCC\ "Update OCC when idle", as you, no
  admin; a PC that was asleep or off runs it when it's next on, and none is woken for it). It updates only with
  Settings > Updates "Update by itself" on (and never with policy.json "updates": false), after 20 minutes with no key
  press or mouse move (settings.json updates.idle_minutes), with no OCC task, terminal, installer or other update
  running, and not on battery (updates.on_battery). It asks GitHub at most once in 20 hours.
- It closes the page and the tray icon if they are open, updates as before (every file checked against the
  download's MANIFEST.txt, a copy of the old files in _backup), then checks that the new version starts: every
  script it lists parses, the agent's Python compiles, VERSION reads, and the page comes up again if it was open.
  If not, it puts the old files back and skips that version from then on (a newer one is tried as usual). Then it
  opens again what was open.
- It says what happened: logs\update.log, a balloon from the tray icon (once), a line under Settings > Updates, and
  your phone if notices are set up.
- install-occ.ps1 adds the scheduled task, and the page's "Update by itself" switch adds or removes it
  (update.ps1 -Schedule, -Unschedule).
- settings.json updates.channel: "main" (the default, as before: what is on GitHub's main branch) or "release" (the
  newest published GitHub release and its own zip, so a kit's version is a published one). A release whose tag is
  not a version number is refused. zip_url and version_url can also be a file path, for an offline update.
- Fixed: the newest backup was picked by its name, so 7.10.3 would have counted as newer than 7.10.24.
- Tests: idle-update-test.ps1 (when it waits, an update from a local zip, a broken version put back and skipped,
  the release channel, the scheduled task), run by the release check.
## v7.10.25: the installer reuses a tool it already has instead of re-downloading on every upstream release

Seen on the laptop: running install re-downloaded Ollama (~1.5 GB) and Node even though both were already installed. The
cause was in setup-platform.ps1: the "already there" check was keyed to the exact latest upstream version
(bin\<system>\<tool>\<version>\.verified), so each time Ollama or Node shipped a point release the new version's folder
had no marker and the whole download ran again -- the bin had ended up with ollama v0.40.19 and v0.40.21 side by side.

- setup-platform.ps1: before resolving or downloading a tool, reuse any verified copy already in the kit (the same check
  sigcheck already used), so a point release upstream no longer forces a fresh download. This also skips the upstream
  release lookup when a copy is present, so install does no network work for a tool it already has.
- New -Update switch chases the newest upstream release on purpose (the old always-latest behaviour, now opt-in).
  Sigcheck keeps its own Microsoft-signature freshness check; -ListOnly still reports what it would fetch.

## v7.10.24: fixes from the laptop run -- a named task runs at once, no long thinking, a tray busy sign, Citrix mode

Asked 2026-12-21 after a laptop run with no graphics card ("play minesweeper on hard", qwen3-vl:4b): about 32
minutes of thinking around a 39-second game, each step 160-483 s, one answer that spent all 3000 tokens thinking,
a first try at screen control that wasn't there, and no way to play hard.

- The game task takes a level: game-demo.ps1 -Level easy|medium|hard (Beginner, Intermediate, Expert); the task card
  has a level setting, so "hard" plays Expert.
- A short request that plainly names a ready-made task (its id or title, or two of its keywords, one only it has,
  every needed setting given) runs it at once, with no model step, and its own result is the answer. Never a task
  that can't be undone, a recorded one, or a request that asks for more ("and email me..."): those go to the model.
  tasks.json now carries each task's keywords for this.
- Thinking: the plain qwen3-vl tags think at length before every answer, even when asked not to. The installer and
  setup-agent.ps1 now fetch the -instruct editions (same size, straight answers), the agent prefers an installed
  -instruct twin, and a thinker that is all there is gets an empty think block to answer from. Settings shows a
  thinker as missing, and Add it fetches its -instruct edition.
- No screen control (not Windows, hands.ps1 won't start, or OCC_NO_SCREEN=1): the model is never offered look,
  click, open_app and the other screen actions, and is told to use commands, scripts and ready-made tasks.
- Settings > This computer lists every check at once and fills each row in on its own (/api/setup/part); a row whose
  setup window was opened shows as "setting up" until it's there.
- The tray: while a task runs, the icon carries a cyan dot and its tooltip and menu say the step it is on (from the
  run's own log, every 3 seconds). New menu items: Recent tasks (each shows its answer), Start the model engine,
  Check for updates, Open the logs folder.
- Citrix and remote desktops (asked the same day: "copying and pasting is often disabled; a detected or selectable
  shared drive should be selectable so file i/o can happen"): Settings > Citrix and remote desktops sets the mode
  (auto = when a Citrix or remote window is in front, on, off) and a shared folder, picked from the drives found
  (mapped network drives, and this PC's disks as Citrix's client drive mapping shows them, \\Client\D$\...) or
  typed. The agent never uses the clipboard with such a window (ctrl+c/v/x, Set-Clipboard, clip are refused, with
  the folder to use instead), is told the folder's path on both sides, and types into the session a few characters
  at a time so none are dropped. citrix-test.ps1 and guards_test.py cover the paths and the refusals.
- Checked: the 7.10.22 release zip has the agent that takes --voice. The laptop's "unrecognized arguments: --voice"
  and its "screen control is not installed" message come from a build that isn't on GitHub.
- Tests: guards_test.py (task matching, a whole run with no model, the level, thinking closed, the -instruct twin,
  no screen actions without screen control). Not yet run on the laptop: the tray, the Settings rows, a real model.

## v7.10.23: the installer brings over models it already has, and says where it installs

Asked 2026-12-19: the installer put OCC in %LOCALAPPDATA%\OCC though it ran from Desktop\OCC, which already held
several models, and would have downloaded them all again ("I'd prefer it move them rather than redownloading gigs of
data"). Installing into the account's own folder is on purpose (no administrator needed); downloading again wasn't.

- install-occ.ps1: models in the folder it runs from (models\ollama) are brought into the install folder before
  any download: moved on the same drive (instant, no extra space), copied from another drive so a USB stick keeps
  its own, and skipped if a copy would leave under 2 GB free. Files already there are kept; blobs go before the
  manifests that name them, so a stop halfway never lists a model without its data. Ollama then finds them and
  skips those downloads. New platform.ps1 Move-KitModels.
- GETTING-STARTED.md: the install steps say where it installs, how to choose another folder (-Dir, or an OCC folder
  at the top of a drive) and that models already there are brought over.
- Tests: models-move-test.ps1 (moved, kept, copied, nothing to bring), run by the release check.

## v7.10.22: OCC keeps working with no graphics card (RTX pulled, built-in graphics only)

Seen 2026-12-18 on the developer's PC: with the RTX 4060 Ti pulled to test the Xeon's built-in Intel UHD P630,
OCC stopped working. The NVIDIA driver's nvidia-smi was still installed and printed an error instead of a number;
Get-VramGB cast that to a number and threw, so model selection (and test-platform.ps1's "This computer" check)
stopped there. Ollama itself was fine: it leaves built-in graphics out by default and runs models on the processor.
First worked out in a chat on that PC (built there as 7.10.20, not pushed); rebuilt here on the current main.

- platform.ps1: Get-VramGB never throws. Only nvidia-smi lines that are numbers count, and a non-zero exit is 0.
  Built-in graphics (Intel UHD/Iris, Radeon 780M/Vega, Intel Arc without a model number) count as 0, since they
  share the RAM; before, an integrated Radeon could report 4 GB. OCC_VRAM_GB sets the number by hand. New
  Get-GpuKind and Get-GpuSummary; test-platform.ps1 prints the graphics in one plain line.
- llm.ps1: with no graphics card, Select-Model picks a small model (up to 5 GB) while one is installed, and Invoke-LLM
  gives the model three times as long to answer. A model that only partly fits a card is never swapped: the 4060 ran
  gemma4:12b with part of it on the processor, and that stays as it was.
- The agent (occ_agent.py) is told the graphics memory by the page, the console and the phone (FK_VRAM_GB), or asks
  nvidia-smi itself. With no graphics card it picks the first installed of gemma4:e4b, qwen3-vl:4b, qwen3.5:4b,
  bonsai-2:4b, qwen3-vl:2b, lfm3:1.7b; a big model in settings.json (over 6.5 GB, like gemma4:12b) is swapped for it
  for that run, and the run says so in plain words. Your setting stays; it is used again once a card is back. It
  also gets a smaller context (8192) and 40 minutes a step instead of 15.
- After the first answer the agent asks Ollama where the model really runs (/api/ps). On the processor though a card
  was expected (a driver gone, a card not seen), it says so with the speed, and switches a big model for a small one.
  state.json records ran_on and the note. The page's model line names the model that will really run.
- Tests: guards_test.py (nvidia-smi's error text, the names of built-in and real cards, the choice for each case,
  platform.ps1 and llm.ps1 agreeing with the agent), and gpu-fallback-test.ps1, run by the release check on GitHub's
  Windows machine: a stand-in nvidia-smi that fails like a pulled card, a stand-in Ollama, Select-Model and one agent run.
- Not tested on real hardware yet: a real model on the Xeon's processor, how fast each step is there, and Ollama's
  own choice with the built-in graphics turned on (OLLAMA_IGPU_ENABLE=1).

## v7.10.21: what the claw family shipped lately, the parts that fit OCC

Asked 2026-12-17: bring in the latest features of OpenClaw and its offshoots. Compared their releases from the last
few months (OpenClaw 2026.12.x, NanoClaw v2026.11.0, ZeroClaw v0.8.5, PicoClaw) with OCC and took the ones that fit a
portable kit with a local model and no servers. Everything below is standard-library Python in occ_agent.py.
- Earlier steps are kept, in short (OpenClaw's task-state checkpoint for long chats). The prompt shows the last 14
  steps; the ones before used to be dropped as "(earlier steps omitted)", and a correction typed at step 3 was gone by
  step 18. Now a WHERE THINGS STAND block keeps everything the person said, word for word, the files the run wrote,
  and one line per earlier step (the last 30). Built from the log, with no model call, so it can't invent anything.
- Files it changed are checked before done (OpenClaw 2026.12.15: "test changed files before finishing"). A file
  written with write_file or append_file that no later step opened, ran or named turns done back once: open it
  again, run it if it is a script, then finish. Once per run, never twice.
- Long output is saved whole (PicoClaw: oversized tool results kept as files). When a command's or task's output is
  cut, all of it goes to work\outputNN.txt and the agent is told where, so it reads the part it needs with
  Select-String instead of running the command again. The path stays in the prompt after the step scrolls back.
- Earlier runs can be searched (OpenClaw 2026.12.9: search past sessions for commands, failures and files). The new
  past_runs action, and `occ_agent.py --search-runs "words"` for people, look through logs\agent\*: the request, the
  answer, commands, files and errors, and say when each run was, how it ended and where its log is. "failed" finds
  runs that didn't finish. Read-only.
- Tokens a second (OpenClaw 2026.12.6: local Ollama replies show tokens per second). Worked out from Ollama's own
  eval_count and eval_duration and shown with each step on the page and in the terminal, so a slow model or a busy
  PC is easy to spot.
- Answers in the language of the request (NanoClaw v2026.11.0). One line in soul.md.
- Already in OCC, so not added: telling it something while it works (OpenClaw's "steer a running conversation":
  OCC's "tell it something" box), missed scheduled runs starting when the PC is back (StartWhenAvailable), sign-ins
  scoped to their own site (NanoClaw's per-agent keys).
- Left out, as they need servers, cloud accounts or a different design: shared sessions, the iPhone app, ClawHub
  agent packages, Notion knowledge, group chats, cloud models, containers per agent, ZeroClaw's relay and router.
- guards_test.py covers each of these; an end-to-end run against a scripted model checked them together.

## v7.10.19: our own guards for the known small-model-on-Windows failures

Asked 2026-12-17, after cataloguing what trips small models on Windows (shell confusion, path quoting, retry loops).
Three gaps in OCC got closed; the rest (one known shell via -File, NativeCommandError handling, UTF-8 BOM scripts,
elevation gating) were already covered.
- Drive-wipe guard (the catastrophic one): a recursive/forced delete whose target is a drive root or a top-level
  system folder (C:\, C:\Windows, C:\Program Files, C:\Users, %SystemRoot%...), or a path with a backslash right
  before a closing quote (the Windows quote-collapse that has deleted whole drives in the wild), is now refused
  outright -- not merely asked -- because a reviewer can't see the collapse coming and a recursive delete skips the
  Recycle Bin. catastrophic_delete() in occ_agent.py; a note in soul.md so the model names a specific subfolder.
- Input tidying: curly quotes (which PowerShell/cmd reject and which break path quoting) are straightened and
  zero-width / non-breaking characters stripped before a shell line runs; code keeps its quotes but loses invisibles.
- Near-identical retry guard: the old guard only caught the EXACT same step repeated. Now the same command tool failing
  with only its arguments changed (the .cab 'expand' flailing) nudges a change of approach on the 3rd try and asks by
  the 5th, instead of sliding to the step budget.
- guards_test.py covers all three: drive roots/system folders/quote-collapse refused but a deep subfolder allowed;
  curly quotes and invisibles fixed; a tool failing five ways nudges then asks, and a success resets it.

## v7.10.18: the agent knows file types -- unpack a .cab, install a .inf, run the right tool per extension

Asked 2026-12-17, from a run that stalled: told to install a downloaded Wi-Fi driver, the agent fed pnputil the .cab
directly (exit 2 -- pnputil needs the .inf inside it), then looped ~25 steps getting the  expand  arguments backwards.
The error text and exit code reached the model fine; it just didn't know a .cab must be unpacked to an .inf first.
- soul.md: a short "match the tool to the extension" rule -- .zip/.tar/.7z via fetch.ps1 -Extract or Expand-Archive
  (but .cab needs  expand file.cab -F:* dest ), .msi via msiexec, an .exe installer by running it, and a driver is a
  .inf installed with  pnputil /add-driver file.inf /install  (never a .cab/.zip; expand/unzip first). Plus the
  reminder that a CM_PROB_PHANTOM device is absent hardware no driver can fix.

## v7.10.17: "do whatever is necessary" unlocks a default yes for the contained repair steps

Asked 2026-12-17: when the owner says "do whatever is necessary," the contained steps a repair is made of -- a driver
uninstalled and reinstalled, a device or service reset -- shouldn't each stop for approval; only the things that reach
past the task to everyone or can't be put back should.
- tg-chat.ps1 detects the phrase in the owner's own message and passes -RepairOk to the run; tg-phone.ps1 forwards it
  as --repair-ok. So the unlock comes from the owner saying it, not from the agent deciding on its own.
- occ_agent.py: with --repair-ok, contained reversible repair (CONTAINED_REPAIR: device/driver/service/adapter
  enable/disable/reset/restart, driver uninstall/reinstall) runs without a prompt. The dangerous set still asks even
  then (STILL_ASK_IN_REPAIR: deleting data, formatting a disk, sending, paying, security, accounts, installing/removing
  apps), and restart/shutdown/sign-out keeps its hard gate from 7.10.16.
- guards_test.py: with repair-ok a device reset, device uninstall, driver reinstall and service restart just run; a
  restart, a data delete, a security change and a repair-plus-delete still ask; without repair-ok a device reset asks.

## v7.10.16: a restart, shutdown or sign-out always waits for a yes

Asked 2026-12-17: a restart kicks everyone off the computer, so it should never happen without an explicit OK --
not even in auto mode, and not even once the run has blanket approval for everything else.
- occ_agent.py: a new hard gate (always_ask + approve(hard=True)) makes restart/shutdown/sign-out wait for a yes in
  every mode. It is not offered "Always, in this run" and a prior blanket "Always" doesn't skip it; in auto mode,
  where ordinary steps run unprompted, it still stops and asks (and if nobody answers, it isn't done). This also
  means the agent can't quietly "restart" and claim it did -- the real command stops here for a yes.
- Contained, reversible repair the owner authorized (enabling/disabling or resetting a device or service) already
  runs without prompting as of 7.10.15; this release leaves that alone and only tightens the one case -- restart --
  that reaches past the task to everyone on the machine. (Driver uninstall/reinstall is still asked, pending a call
  on whether a broad "do whatever is necessary" should cover it.)
- guards_test.py: a restart/shutdown/sign-out is flagged and a service or adapter restart is not; a hard gate asks
  even in auto mode, isn't skipped by a blanket Always, and never persists one; ordinary steps still auto-approve.

## v7.10.15: stop fabricating physical actions, give up honestly on dead hardware, no truncated reminders

Asked 2026-12-17, from the phone logs: told to restart the computer, the agent replied "The computer has restarted"
17 seconds later -- it never did (runs.json has no restart). (The "replugging" and "different USB port" it mentioned
were the owner's own reported actions relayed back, not invented -- only the restart claim was fabricated.) The
adapter is the phantom Realtek RTL8187 (CM_PROB_PHANTOM: a registry
stub with no hardware present), which nothing in software can fix, so the agent kept gating routine commands and
re-asking in a loop. And the 30-minute "still waiting" reminder cut the quoted question mid-word.
- soul.md: the agent acts only through its tools and cannot touch the machine -- no plugging/unplugging, power
  button, moving hardware or changing a USB port -- and must never say it did. A restart/shutdown is run as the real
  command (the kit gates it) or handed to the person; it is never reported as done unless a step did it.
- soul.md: when the blocker is physical (a phantom/absent device, a dead port or cable), software can't fix it --
  give_up with what to check, don't invent physical steps or keep asking the same thing.
- soul.md: turning a device or service on/off is reversible (changes_something) even when it needs admin; cannot_undo
  stays for deletes, sends, buys, installs, formatting and account/security changes -- so routine diagnostics stop
  prompting for approval.
- tg-relay.ps1: the "still waiting" and "still working" reminders clip at a word boundary with an ellipsis (Clip),
  so the quoted question is shown whole instead of cut mid-word.

## v7.10.14: reads the screen by itself when UI Automation can't see the page

Asked 2026-12-16, from an audit of OpenClaw and its lightweight cousins (see occ-audit-openclaw-and-peers.md):
the shared lesson is fewer parts, and the UFO/UFO2 idea of falling back from UI Automation to vision. OCC already
had OCR (`look read`), but the model had to know to ask for it, and only on remote desktops. Now it's automatic.
- occ_agent.py look(): when UI Automation returns almost nothing (< VISION_FLOOR = 8 controls) on a browser page or
  a remote/virtual desktop -- where thinness means the content is invisible to UIA, e.g. a custom web widget like
  Amtrak's booking form -- look() reads the screen with OCR on its own and acts on what it finds. No skill per site.
  The decision is one testable method (`_needs_vision`); ordinary small dialogs and admin windows are left alone.
- It dovetails with 7.10.13's stuck-detector: the same thinness that used to strand the agent now triggers the OCR
  fallback first, and only a page that stays unreadable reaches "ask for help".
- guards_test.py covers the decision: thin browser and thin remote desktop read; a rich page, an already-read look,
  an ordinary dialog, and an admin window do not.

## v7.10.13: the agent notices when it's stuck and asks, and the phone runs what you tell it

Asked 2026-12-16, after the agent spent its whole step budget clicking a page title on Amtrak's booking form (a
custom web widget its screen reader could barely see) instead of stopping to say it was stuck, and after the phone
replied "I'll check that" to a request but never actually started the run.
- occ_agent.py gained a no-progress detector: after 5 steps with no change on screen (or 5 refusals in a row), the
  run stops and asks you what to use, to try another way, or to stop, instead of thrashing to the budget. It is
  patient where loading is the cause: a wait, an app or page opening, or a page whose address just changed counts as
  neither progress nor a stall, so a slow site is given time. A screen that moves, or a tool that returns something,
  resets the count. On a browser page it can barely read it says so, naming how few controls it can see.
- tg-chat.ps1: a filled task now runs even when the small model mislabels it "answer". It had been sending the
  chatty reply and starting nothing, so OCC looked busy while doing nothing (seen twice, 2026-12-16).
- guards_test.py covers both: a thrash asks at 5, waits and navigation stay patient, a useful step resets the count.
- hands.ps1 self-test: the recorder check now creates its own output folder before signalling stop, so a slow recorder
  start can't make the stop write race the recorder's mkdir (a flaky release-check failure, not a shipped bug).

## v7.10.12: Smart App Control detection, and less unsigned code to carry

Asked 2026-12-16, after mapping every feature to its code (see FEATURES.md). On a Windows 11 PC with Smart App
Control fully on (enforcement), the kit's unsigned scripts run in Constrained Language Mode and its screen control
is blocked. We read that setting but never change it (turning it off needs an administrator and a Windows reset to
undo; that stays the person's own choice in Windows Security).
- platform.ps1 Get-SmartAppControl reads HKLM\...\CI\Policy\VerifiedAndReputablePolicyState (off / on / evaluation).
  It surfaces in Get-OccStatus, the tray (a one-time balloon at startup), the page (a banner), and install-occ.ps1
  (a warning during "Checking this PC"). Evaluation mode, which a fresh Windows 11 starts in, blocks nothing.
- Goose (a second agent from 2026-08) removed: no OCC feature used it. Gone from setup-platform, test-platform,
  test-all, sign-kit and tidy; update drops tools\goose from existing installs (removed-files.txt).
- setup-whisper.ps1 now keeps only whisper-cli.exe and its DLLs, dropping the zip's ~20 other test programs.
- The next step for Smart App Control is signing (tools\sign-kit.ps1, the owner's Artifact Signing account) and a
  test machine; nothing here needs either, and the kit still runs only on what Windows already trusts.

## v7.10.11: Searches read the right tab, and the phone assistant remembers

Found 2026-12-16 on an Alaska Airlines open-jaw / companion-pass search from Telegram: eight searches in a row came
back as "only flight listings", runs forgot what the owner had said (two travellers, the companion pass, the dates:
one run made up June 2025), two quick messages started two runs, a follow-up started a parallel run instead of
reaching the one working on it, and a run waited 30 minutes on a question while the phone said "Still working".
- Searches read the wrong page. Chrome and Edge keep every open tab's page in the window's accessibility tree, all
  reported on screen and full size, and skills\web-search.ps1 and skills\flight-search.ps1 read the whole window:
  old tabs first (yesterday's Skiplagged results, driver ads), the new results buried 2276 lines down. Both now read
  only the tab in front's page: Get-BrowserPage in logins.ps1 picks the page whose own address is the one in the
  address bar. flight-search could mix flights from an older Skiplagged tab into its results the same way.
- web-search closed its tab only when the browser was the window in front, which it never is during a run, so
  tabs piled up (17 in one window by then). It now presses the tab's own Close button through UI Automation
  (Close-BrowserTab in logins.ps1), which works in the background.
- It remembers, like an assistant: the chat model writes down durable facts the owner states (people, dates, passes,
  counts, constraints) in logs\away\phone\memory.jsonl and sees them every time; each phone run's result is kept
  (runs.json, by tg-relay.ps1); a new run gets a BACKGROUND section in its request with today's date, the facts and
  what earlier runs found (Get-PhoneBackground in tg-phone.ps1), and the chat model answers follow-ups about results
  without a new run.
- A message that adds to or corrects the run in progress goes to it (the agent's "say" inbox line, read at its next
  step) instead of starting another run (kind "tell_run").
- Messages close together get one answer: the doorman joins the ones that arrive in the same round, and a worker
  that sees a newer message waiting (logs\away\phone\latest.txt) leaves the whole batch to that one's worker.
- While a run waits for your answer, the phone says so ("Still waiting for your answer", once, after 5 minutes)
  instead of "Still working on it".
- Test: tg-connect-test.ps1 covers memory, results carried forward, the background, tell_run and both kinds of
  batching. Checked live on the PC with the old tabs still open: the search read only its own tab (none of the old
  tabs' text) and closed it afterwards.

## v7.10.10: Phone runs no longer crash, and the agent stops asking before every step

Found 2026-12-15 on a driver-troubleshooting run from Telegram: it asked 14 questions in 16 minutes, then crashed.
- The crash: tg-relay.ps1 read the run's events.jsonl every 1.5 s with [IO.File]::ReadAllLines, which lets other
  readers in but not writers; the agent's next write hit "Permission denied" and the run died. The relay and
  tg-chat.ps1 now read a run's files shared (Read-SharedText in tg-phone.ps1, like the page's Read-Shared), the relay
  leaves a half-written last line for its next round, and the agent retries a refused write for up to 2 s instead of
  crashing (occ_agent.py emit).
- The questions: they were the agent's own ask_user ("would you like me to..."), not approvals. Its instructions
  now say when to ask: only for a detail only you know, a real choice between outcomes, or something only you can
  do; never for looking, checking or searching, and not first for steps that change something (those still come to
  you as approvals, decided by the kit, not the model).
- Test: tg-connect-test.ps1 appends 600 events as fast as the agent does, with no retry, while the relay reads.

## v7.10.9: Telegram requests run without a button unless they send, reply, delete, buy or submit

Asked 2026-12-15: in 7.10.8 every request waited for Run it. Now (tg-chat.ps1):
- A request runs at once (an ordinary agent run; its own approval setting still sends its "OK to do this?" questions
  to the phone as buttons).
- It waits for Run it / Cancel when the plan would send something, reply or post as you, delete, buy or submit
  (Test-PhoneConsequential in tg-phone.ps1): the model's own "consequential" flag, or the plan's words (send, reply,
  delete, buy, order, pay, submit, ...), or a taught task marked irreversible. Either one is enough; the message says
  which.
- Taught tasks (journeys\learned-* and recorded macro-*) that the trust ladder (trust.ps1) rates "auto" run at once,
  whatever they do; the model names one with saved_task and fills its values (a missing required value: it runs as an
  ordinary agent task instead). Irreversible tasks never reach auto, so they always wait.
- /stop and the progress lines (every 5 minutes, and the result) as before.
- Test: tg-connect-test.ps1 covers each case (look-up runs, a message to a seller waits, "delete" waits even when the
  model misses it, trusted taught tasks run even one that sends, an irreversible taught task waits).

## v7.10.8: Talk to OCC on Telegram in plain words

Found the same evening: 7.10.7's bot only knew three commands and answered everything else with the help text.
Now, while away mode is off, the tray icon reads the bot every 10 seconds (openadapt\tg-doorman.ps1), for the
paired account only:
- a message goes to tg-chat.ps1 in the background: the local model, told this PC's status, the saved tasks, the last
  runs and the conversation so far, either answers or turns it into a task for the agent;
- a task comes with Run it / Cancel and nothing runs before Run it (7.10.9 runs most at once); then it is an ordinary
  agent run (logs\agent\<time>-phone-..., listed on the page) with the agent's own approval setting;
- tg-relay.ps1 sends that run's questions and approvals as buttons (a typed reply answers the open question too) and
  its result when it ends, plus a "still working" line every 5 minutes;
- /status, /stop (runs started from the phone), /away (turns away mode on), /help.
State in logs\away\phone (proposals, open questions, phone runs, the last 40 lines of the chat). Outbound HTTPS only;
it stays out of the way while away mode is on or the page is connecting a phone.
- Test: tg-connect-test.ps1 now plays the model too (mock_telegram.py answers /api/chat) and a run's questions; it
  caught the relay skipping a run's first question (a one-line events.jsonl read as a string).

## v7.10.7: Telegram connects without a code to type, and the bot answers

Found 2026-12-15: connecting Telegram ended on "send the bot this code" with a 10-letter code, because tapping
Start carried nothing (the chat with the bot already existed, so Telegram showed no Start button); and once
connected, the bot said nothing back unless away mode was on.

- Connect: any message to the bot during connecting shows *Is this you? Name (@username)* on the page with a
  **Connect** button, like a sign-in prompt; pressing it pairs that account (frontdoor.ps1 /api/telegram/confirm).
  Only people who messaged the bot during this attempt can be picked; the page gets names only, not the messages.
- The fallback code is 6 digits (was 10 letters and digits). 5 wrong codes sent to the bot cancel it.
- Away mode, if it's on while connecting, reads the bot first: it leaves the senders in logs\away\tg-candidate.json
  for the page instead of dropping them. Its "not paired yet" hello now points to Modules > Phone notices.
- The bot answers while away mode is off: the tray icon checks it every 10 seconds (tg-doorman.ps1) and answers the
  paired account: /status, /away, and the help text for anything else (plain words came in 7.10.8).
- Test: tools\occ-test\tg-connect-test.ps1 (a stand-in Telegram on 127.0.0.1, against a copy of the kit; it refuses
  to run on Q:\OCC itself). mock_telegram.py takes several messages and senders.

## v7.10.6: Names it writes must be ones it read; no reopening a result that's already written

Page fix (found 2026-12-14: Settings and Phone notices stayed on "Checking" for good):
- /api/away never answered once an away-mode briefing existed: the briefing was read with Get-Content, whose text in
  Windows PowerShell 5.1 carries PSPath/PSDrive/PSProvider, and ConvertTo-Json -Depth 8 walked those object trees
  without end. The page helper answers one request at a time, so every card after it spun. Now read as plain text.
- The page gives up on a read after 60 seconds and says "OCC isn't answering - open it again" instead of spinning.
- logs\ui\requests.log: every request the helper handles (start, done, ms), so a hang names its request.
- A browser's spare connection that sends nothing is dropped after 2 seconds (was 5): it held every other request.

From the Prius run that released 7.10.5:
- A table cell that is just a name (a city such as "Waukegan, IL", a seller, a shop) must appear on a page it read. A
  listing in Waukegan, IL had been written down as San Jose three runs running.
- Clicking a result whose line is already in the file is refused, with "scroll down and open one you haven't opened"
  (it reopened the same listing five times while the rest of the results went unread).
- {page} in a line it writes becomes the exact address of the web page in front (tracking part dropped), so it never
  has to copy a long link: it had mistyped 16-digit listing ids and copied the last listing's link onto the next one.
  A line whose link is already in the file is caught first, and told which page is actually in front.
- After check_photos found the answer in some photos, a line about that page that cites none of them is held once
  ("photos 3, 5 and 6 showed cloth seats" had been written as "can't tell").

## v7.10.5: Numbers it writes must be ones it read; check_photos pictures just the photo

From the live run that released 7.10.4 (check_photos found the seats in photos 3, 5 and 6, rightly cloth):
- A big number it writes (miles, counts: 5+ digits or with thousands commas) must be on a page it read. It had written
  a listing that says "Driven 195,650 miles" as 165,000 miles. Numbers in the addresses of pages it had open (a
  listing's id) count as read.
- When the page's big photo has no name (Facebook Marketplace), check_photos pictures the area between the photo's
  arrows, above the thumbnails, instead of the whole window, so the model judges the photo and not the listing text.
- check_photos called as a ready-made task by mistake (use_task check_photos), or with its question in the settings,
  still runs; every refusal it makes now shows in the run's log (they were silent, which hid why it didn't run).

## v7.10.4: The agent on Facebook Marketplace - checks photos one at a time, and can't claim what it didn't see

From test runs searching Marketplace for a Prius with leather seats (often not stated, so the photos decide):
- New tool check_photos: the kit clicks through the photos of the page in front (the "View photo N" thumbnails, or
  "View next image" until it comes round), takes a picture of just the main photo each time, and asks the model one
  narrow question about it ("Are the front seats visible? Leather or cloth?"). The answer says which photos showed it.
  A small vision model answers one picture at a time far better than it judges a whole page.
- A result that says a photo showed something is refused unless photos on that page were actually opened, and after
  check_photos, unless it cites a photo that showed it (it had written "photo 72 shows cloth": 72 was a number on
  the screen, and the photo it opened was the front of the car). "No seat photos" counts as a claim about the photos
  too: it needs them looked at first.
- Prices printed on their own line under the title (Marketplace) count for that listing; a row that links the page
  that showed the price passes. Every row had been refused as "that price was for something else".
- A mistyped link is reported as the link, not as an unread price, so the model fixes the right thing.
- Photo buttons (View next image, View photo 3) step through like Next instead of hitting the repeat-click limit.
- When it is stuck on a page or a result is already in the file, it is told alt+left goes back to the results.

## v7.10.3: Playnite import - no duplicates, art for games GOG doesn't sell, mods as their own games

- When Playnite's own library plugin (GOG, ...) has a game, its entry wins: OCC no longer adds its own copy, and one it
  added earlier is removed after its play time, play count, last played date and favorite move over. Only entries OCC
  made are removed, never game files; each removal is logged to removed-duplicates.txt with enough to re-add it.
- Art for games GOG doesn't sell (tools\playnite\art-ids.json): GOG's games database (the one GOG Galaxy uses) by Steam
  or database id, or image links given directly. An entry with a tag replaces that game's art once; without one, only
  missing art is filled, so art set by hand is never overwritten.
- The same program with other arguments is another game: a game's mods (+set fs_game ...) each get their own entry
  instead of all but the first being taken for "already there".
- A game whose .exe sits right in a scanned folder takes that folder as its install folder (not the .exe itself).
- Waits for the old Playnite to exit before starting it again ("another instance is running" left it closed).

## v7.10.2: the Android app after a round of emulator testing (0.9); installers started with -Wait

- **Android app 0.9, tested in MuMu Player (Android 15, landscape, model on CPU).**
  - The screen keeps clear of the system bars, a camera cutout and the keyboard: Android 15 draws apps edge to edge,
    which hid the title and the status line.
  - A task can be handed to the app when it opens (`--es task "..."`). It only fills the box; Run still starts it.
  - It starts from the home screen: it used to read its own screen first and press its own Run button.
  - A new step, find: it scrolls every list on the screen (Settings and mail show a menu and a page side by side on a
    tablet or a sideways phone) until a named item shows, and gives its number. A name that is not on screen but is an
    installed app points the model to open instead.
  - Each step says when it changed nothing, so the model tries something else. A tap the app accepted but ignored is
    tried once more as a real touch (only a tap that was allowed; a refused send/pay/delete is never retried).
  - The repeat guard counts the same step on the same screen only, so scrolling a long list is not mistaken for a loop.
  - "Screen access is on." is said once, not on every reconnect; when the GPU can't start, one short line, then CPU.
  - The small model (Gemma 4 E2B on CPU) still loses its way on some screens: it opened Settings and About phone but
    did not read the Android version off the page. Best on a real phone with its GPU.
- Starting a program with `Start-Process ... -Wait` is refused unless it is a silent install (/S, /quiet, /qn): the step
  would wait for the installer to close while the installer waits for clicks (seen installing MuMu in admin mode).

## v7.10.1: a calmer page with modules; voice (Whisper optional); sign in with Google or your browser; Field Nation counters fixed

- **A calmer page, in three places.** The header has DO (ask, watch it work, recent runs), MODULES and SETTINGS, and a
  single status light (hover for the details, click for Settings). The setup wizard no longer pops up over everything:
  a slim bar shows the installer's progress, or names what's missing with a Finish setup button, and is otherwise
  gone; Settings is an ordinary page (this computer, how careful, updates, quit). Modules gathers what used to crowd
  the side column, one tile each with how it stands, one open at a time (the address remembers it, e.g.
  `#modules/away`): Tasks, Schedules, Away mode, Messages, Phone notices, Voice, Add-ons. The Modules tab shows a count
  when something waits for you. Example requests only show until you have runs of your own. Everything the old page
  did is still there.
- **Whisper, as an option for listening.** Modules > Voice > Add Whisper installs whisper.cpp's own Windows build
  (only when GitHub publishes its SHA-256 and the download matches) and the English base model (pinned hash, 148 MB),
  into tools\voice\whisper, no admin. It records the microphone with Windows' own recorder and reads it offline;
  approvals still have to be exactly "yes do it". If Smart App Control blocks the unsigned program, setup says so and
  listening stays with the Windows recognizer. Choosing it, and "talk by default", are in the same panel.
- Saving the carefulness or model in Settings no longer drops other agent settings (voice).

- **Sign in with Google, Microsoft, Apple, GitHub or Facebook, or with your browser.** When a page offers "Sign in
  with Google" (and the like), or a program offers "Sign in with your browser" (Git Credential Manager, VS Code), OCC
  now uses it instead of stopping at the password box. It asks you first, clicks the button, and checks that the page
  that opens really is that provider's (accounts.google.com, login.microsoftonline.com, github.com and so on); a
  look-alike page is refused. Then it picks your account. A permissions page (Allow, Authorize, or Continue on a page
  that asks for access) is shown to you before it is clicked. Passwords still come only from your saved sign-ins or
  the browser's password manager, and codes and "Verify it's you" prompts still go to you.
- **OCC talks, and listens.** With Windows' own speech (System.Speech: offline, nothing downloaded, no server),
  `openadapt\voice.ps1` reads OCC's questions and its answer aloud and listens for your reply. Tray: "Talk to OCC";
  terminal: `occ-terminal.bat -Voice`, or type `voice`; type `talk` to say a request (it repeats what it heard and runs
  it after your yes); settings.json `"agent": {"voice": true}` makes it the default. An approval only counts when it hears
  the whole "yes do it" clearly; anything unclear falls back to the keyboard. `voice.ps1 -Mode test` shows what the PC has.
- **Longer web searches hold up.** From a Marketplace run that quit after one listing of "up to 15" and wrote a
  link with a digit missing:
  - When a request asks for up to N results, OCC can't finish after opening far fewer unless it says plainly that no
    more match (it is sent back to keep scrolling at most twice).
  - Every link it writes into a file or its answer must be a page it actually had open (or one in your request);
    a mistyped link is refused, and it is shown the real addresses to copy. Prices it writes are checked the same way
    whenever it reads web pages, not only when it fetches them in code.
  - New `append_file` adds results one at a time, so a list isn't rewritten from memory each time. It refuses a
    result already in the file and a line with the wrong number of columns.
  - Giving up over a wrong page ("this is a Camry, not a Prius") is turned back the same way; a real blocker (signed
    out, the site refuses, an error) still ends the run.
  - A ready-made task's settings are checked before it runs: junk from the model (`), {`) in an optional setting is
    left blank instead of cancelling the task, and the Marketplace task reads "current" as your own location.
- **Field Nation assistant 0.5.1.** Counters only go to jobs under $65/hour. At $65/hour or more it requests the
  job as posted, travel paid or not (it used to counter those to add the dispatch fee). A counter now covers the
  job's own hours at $65/hour, so it can never ask less than the posting: a fixed $250, 4-hour job used to be
  countered at $130 for the first 2 hours, and is now countered at $260 for 4 hours plus dispatch. The rate after
  the first block is never below the posting's own extra rate. The tests check every counter against the posting.

## v7.10: OCC on Android, and a release check
7.9.4 was never published on its own: its changes (the v7.9.4 section below) ship in 7.10 too.
- **Android app (0.1)**: android\ (see android\README.md). An accessibility service reads the screen as a numbered list
  ("[3] button 'Send'") and taps, types, scrolls and opens apps; Gemma 4 E2B (Apache-2.0) runs on the phone through
  Google's LiteRT-LM, GPU where it can. Same rules as on Windows: it asks before a tap that can send, pay, delete or
  post (Approve / Don't in a notification), never types into password fields, and stops on Stop or when it repeats
  itself. No root, no Termux, no server, nothing sent off the phone. Built on Windows without admin:
  tools\android\setup-android-build.ps1 -AcceptLicenses (Java 17, Gradle, Android SDK in one folder), then
  tools\android\build-apk.ps1 (-Api also lists the LiteRT-LM classes the app calls, to check the code against them).
- **Tray icon** (tools\occ-tray.ps1, tools\occ-tray.bat; set up by the installer): starts at sign-in and shows what OCC
  is doing (page, model engine, the task it's working on, a pending Windows restart); Open OCC, Open in a terminal,
  Stop the running task, Start at sign-in. Found when the PC restarted for updates overnight and then sat at a
  "change your password" screen: OCC was down and nobody could tell. Now, through openadapt\status.ps1, a pending
  update restart is announced once (tray balloon, and your phone when notices are set up), and after the restart, once
  you've signed in, "OCC is back" follows, with the runs the restart cut short marked INTERRUPTED (the page shows the
  reason and "Run it again"). Each agent run also notes a pending restart in its log. A warning with no "back" message
  means the PC is waiting at the sign-in screen, which only a person (or a remote desktop) can answer.
- **Asks less, guesses less**: the "installs software" rule matched any name containing "install-", so a portable
  unpack that only wrote playnite-install-result.txt asked for approval; it now matches only installer commands
  (Install-Module, winget/choco/scoop install, msiexec, .msi). Controls with no name are guesses: with no picture of the
  screen the agent may not click them; with one, two per window, then it must use named controls, menus, keys or ask
  (ElegooSlicer: unnamed icons opened windows nobody wanted). Both are in guards_test.py.
- **Watchdog**: the tray icon starts the model engine again if it stops (at most every 10 minutes, and says so) and
  warns once a day when the drive holding the models has under 10 GB free.
- **Checked on every push**: .github\workflows\release-check.yml runs umbrella-test.ps1 -Static on GitHub's Windows
  machine (syntax, encoding, guard and restart tests, manifest). .gitattributes keeps every file byte for byte, so a
  checkout on Windows matches MANIFEST.txt (Git would otherwise change line endings).
- **OCC in a terminal** (openadapt\console.ps1, tools\occ-terminal.bat): the agent without the page or a browser;
  approvals are typed in the console. Admin mode now starts its run through the same code (openadapt\agent-run.ps1),
  and its first window printed an empty result (it read "status"; a run's result is "outcome"): fixed.
- **Release check** (tools\occ-test\umbrella-test.ps1, tools\umbrella-test.bat): every PowerShell file parses, every
  Python file compiles, the agent's guard tests pass (tools\occ-test\guards_test.py), the kit matches MANIFEST.txt,
  then tools\test-all.ps1 -Quick and the read-only tools; -Android builds the app, -Bench runs the everyday bench.
- **Playnite import** (tools\playnite\playnite-import.ps1, tools\playnite-import.bat): Windows' app control blocked
  Playnite's GOG and IGDB plugins, so the library stayed empty. This finds the PC's games from their shortcuts, takes
  box art from GOG's public catalog (only on a close title match: no art beats the wrong art) and adds them through a
  Playnite script extension (PowerShell, no DLL). Re-running only fills what's missing.
- **Downloads can't hang**: tools\fetch.ps1 gives up on a download that moves under 1 KB/s for 60 s and starts it
  once more from scratch (it used to wait forever on a saturated line), and refuses a -Sha256 that isn't a SHA-256
  (a bad value used to download the file, then delete it as a mismatch).
- **Torrent shaping**: tools\qbt-qos.bat measures the line and caps qBittorrent below it (upload 70%, download 80%,
  overhead counted), because a torrent that fills the upload stalls every other download on the PC. No admin.
- **Mouse trails off**: with Windows' pointer trails on, every screenshot shows a row of ghost pointers and the model
  misreads the screen. The installer and every agent run check (tools\pointer-check.ps1) and turn them off, saying so
  in the run log; -Restore puts the old length back.
- **No "done" without the result**: when the request says to write a result to a file, the agent won't accept its own
  "done" until that file was written during this run and holds more than a plan ("I need to ..."). A Playnite run
  claimed success after only clicking through a wizard and writing its plan into the report. "Downloaded" in a final
  answer now also needs a download in the run's steps.
- **Long steps**: OCC_STEP_SECS sets how long one shell step may run (default 900 s); the Android setup needs longer.
- **Guards, tested**: the result-file check now understands Mac and Linux paths too (/..., ~/...), and "nothing was
  downloaded" no longer reads as a claim that something was (found by guards_test.py).
- **Found by the release check**: the screen self-test's "Find by picture" read the screen a second time and could miss
  the line the OCR check had just found; it now uses that line. removed-files.txt now lists capability-bench.ps1 and
  skills\image-gen.ps1, retired long ago but kept by installs that had them.

## v7.9.4: Google Trends, and no claiming what didn't happen
- **trends** (openadapt\skills\trends.py + trends.ps1, journey 32, tools\trends.bat): Google Trends both ways, as
  data. `now` lists what's trending in a country, state or metro with Google's volume estimate; `where` ranks the
  states, metros or cities where a term (up to 5) is searched most; `related` gives top and rising searches; `over-time`
  and `place` round it out. Built on trendspy (MIT, github.com/sdil87/trendspy): plain HTTPS from the kit Python, no
  browser, no account, nothing listening, added on first use without admin. Google's official Trends API is still an
  invite-only alpha; if you get in, it can replace trendspy behind the same commands. Google changed the detailed
  Trending Now data trendspy reads (it comes back empty), so `now` falls back to Google's trending RSS feed (last ~24h).
- **Admin mode** (openadapt\admin-task.ps1, tools\admin-task.bat, the page's "As administrator" button): Windows won't
  let a normal program click or type in one that runs as administrator (an installer, an updater, TurboTax started by
  its installer). Admin mode runs ONE task as administrator after Windows' own prompt, in its own window where you
  confirm the task and answer its questions; other programs can't type there, so nothing else can approve for you.
  Steps that can't be undone (sending, paying, saved passwords, deleting) still ask, whatever settings.json says. Never
  unattended, scheduled or from away mode; nothing keeps admin rights after the task. IT: policy.json "admin": false.
  The agent now notices a window that runs as administrator and says so instead of clicking at it.
- **No going round in circles**: found in admin mode's first real run (update TurboTax), which checked for updates three
  times over. Clicks are now counted per control and window for the whole run: the third click on the same thing comes
  with a note that it was already done, and the fifth is refused. Wizard buttons (Next, OK, Yes, Back ...) are exempt.
- **Stop works while the model is thinking**: a model answer can take minutes on a slow PC; Stop (the page's button,
  Ctrl+C, or a stop file) used to wait for it. The agent now waits for the model in the background and stops at once.
- **Facebook Marketplace** (openadapt\skills\marketplace.ps1, journey 33, tools\marketplace.bat): Meta has no API for
  Marketplace listings, and the "Marketplace API" services are scrapers on proxy networks. So this builds the search
  link the Marketplace page itself makes (query, price range, days listed, sort, condition, radius in miles, city) and
  opens it in your own browser, signed in as you; the agent reads the listings from the screen.
- **The stop corner means a corner**: "mouse in the top-left corner stops it" checked x <= 2 and y <= 2, so with a second
  monitor left of or above the main one (negative x), moving the mouse along its top edge stopped every run. It now
  means the top-left corner of whichever screen the mouse is on, and a stopped run says what stopped it (Esc, the
  corner, or a stop file).
- **Run folder is always a full path**: a run started with a relative --run-dir failed every script step ("step01.ps1
  does not exist"), because script steps run from their own folder. The agent now makes the run folder absolute.
- **Fewer windows**: opening a folder or File Explorer reuses a File Explorer window that's already open (the one
  showing that folder, else the front one); a new one only when none is open. A script that would pop up another
  (explorer.exe, Start-Process explorer, start .) is refused with the reason. tools\tidy-windows.bat closes duplicate
  File Explorer windows and keeps at most 5 (-Max to change). Admin mode's windows close themselves when done
  (15 seconds; a key keeps one open), and the page's "As administrator" no longer leaves a console behind.
- **Docs**: this file now starts with what each file does today, with the history newest first; everything that named a
  file the kit no longer has is either marked as history or fixed (the fresh-install test looked for a verify-kit.ps1
  that never existed: it now runs tools\manifest.ps1 -Verify, as verify-kit.bat does).
- **Done means done**: an answer that says it made shortcuts, launched, sent, deleted or moved something, with no step
  that did it, is refused ("NOT accepted") and the agent has to do it or say it didn't.
- **Sign-ins through the browser's password manager**: on a secure page, OCC clicks the username box and asks you to
  pick your saved login from the browser's list; it never sees or types the password.

## v7.9.3: Telegram before the downloads, and Field Nation through and through
- **The setup page opens before the downloads, not after.** The installer used to fetch Ollama, Python and every model
  first and only then open the setup page, so Telegram couldn't be connected until it was all over. Now the page opens
  as soon as the kit's files are in place, with Connect Telegram at the top and a live line saying what the installer
  is doing ("Models (2 of 3) 42% · qwen3-vl:8b"). While it runs, the page leaves Ollama, Python and updates to the
  installer (its own "Install it" buttons wait, so the two can't fetch the same thing at once); when it finishes the
  page fills in the rest by itself, and a phone that was connected meanwhile gets "Open Cruise Control is installed".
  The installer writes its progress to openadapt\logs\installing.json; a crashed installer doesn't block the page
  (it checks the process is still alive). tools\occ-test\install-race-test.ps1 tests all of it with a stand-in
  Telegram.
- **Field Nation assistant 0.5: looks after the work you already have.** Besides screening new work, every check
  now reads each assigned work order and its messages and lists what needs you: a hold to acknowledge, a buyer
  message to answer (not "Thank you!"), your own question unanswered for 2 days, 15 minutes past the start and not
  checked in, a window that ended without a visit, a job starting within 72 h that isn't confirmed, parts to send back
  with no return shipment and tracking logged, empty closeout notes or open tasks after checkout, and a job checked
  out over a day ago and not submitted (closeout notes starting "STATUS: In progress" mean you're going back). Your
  phone hears about each item once; one summary a day (07:00) lists what needs you and today's and tomorrow's work.
  The icon shows the list and a count. It still presses nothing in Field Nation: Confirm, Acknowledge, Send and
  Submit stay yours. Checked against all nine of the owner's real assigned work orders (test_assigned.mjs).
- Field Nation assistant: when it has to borrow a tab, it now opens your work list, not robots.txt (which Field Nation
  now sends to its sign-in page, so the requests failed).
- tools\occ-test\fresh-install-test.ps1 takes -From <zip file or link> (it was -Zip, which PowerShell confused with
  its own $zip variable, so a local zip couldn't be tested).

## v7.9.2: Telegram connect that survives real life
Tested on a fresh copy from GitHub, with a stand-in Telegram on 127.0.0.1 (tools\occ-test\fresh-install-test.ps1):
install in 37 s, Setup shown, token, QR, Start, paired, hello sent, notice line saved, away mode knows the phone.
- **Pasting BotFather's whole message works**: the token is picked out of it, also when the paste is squashed onto
  one line ("...HTTP API:123456789:AAH...Keep your token"). It used to say "That isn't a bot token".
- **Just sending the code works**: if tapping Start does nothing (an old chat with the bot, some Telegram apps), the
  page shows the code to send as a message; the page and away mode both accept it. After a minute of waiting the page
  says what to do; if the bot got a message without the code, it says so.
- A hiccup while waiting (network, Telegram busy) no longer stops the page from listening; only a wrong token does.
- Notices use the same Telegram address as the connect step (OCC_TELEGRAM_API, for tests).
- Desktop icon in Setup: says when the icon opens another copy (and which), instead of guessing at a USB stick.

## v7.9.1: a price has to belong to its product
- The price check now also catches a real price put next to the wrong product: the words around a price in what it
  writes (links left out) must share at least two real words with a line it read that has that price. On today's real
  mistakes (a $17.25 "silk pillowcase" that was a 12-piece gift set, a $13.15 "initial necklace" that was a spa set, a
  $3.96 candle called a perfume) it caught all 4 and passed all 6 correct lines.
- Tried and not adopted: Laya (Convai's 421M decision model for Ollama) as a second checker. On the same price
  pairings it scored 6-7 of 11, passing the gift-set error, and its requests hung on email-length text in two runs.
  Worth another look when it matures; plain checks stay first either way.

## v7.9: it looks things up, and won't make up prices
Found by having OCC draft and send two emails (a promo for itself, and gift ideas with current prices):
- **web-search** (openadapt\skills\web-search.ps1, journey 31): opens a Bing search, Bing Shopping results or any page
  in your own browser, reads the text and links through UI Automation, and closes the tab it opened. Shopping results
  start with a short PRODUCTS list (name | price | store). Ad and click-tracking links are left out.
- **No made-up prices**: in a run that looked anything up online, a file or answer with a price that appears in nothing
  it read is refused ("never make up a product or a price"). It caught invented prices twice in testing.
- **Never presses Send/Pay/Submit twice** in the same window (until something new is opened). It had clicked a greyed
  Send a second time; Gmail ignored it, but an order form might not.
- Long output keeps its start and its end with a note on how to read the middle (it used to keep only the end, so the
  agent never saw the top of a long file). Task results drop the plan header, so older steps keep what was found.
- write_file refuses a path given as the content (it once saved the file's own path as the email), and rewriting a
  file this run created doesn't ask for approval any more. "Repeating the same step" now counts a task's settings, so
  four different searches aren't one repeated step.
- soul.md: look things up with web-search; deal-watch only watches deal feeds.
- Known: the 12B model can still lose track across many searches; telling it to note each pick in a file as it goes
  (then write from that file) worked.

## v7.8: it signs in for you (where you said it may)
- **Saved sign-ins** (openadapt\logins.ps1, tools\logins.bat): name, where it may be used (web sites by domain,
  subdomains included; programs as app:<name>), user name and password, typed or pasted, optionally "ask me first".
  Kept in Windows Credential Manager (generic credential OCC:login:<name>, encrypted for the Windows account).
- The agent has a new action, **sign_in** (name + the box). hands.ps1 does the filling: it checks the window in front
  (in a browser the address bar's host, not the title; http:// refused), checks the box is in that window and that
  nothing else came to the front after clicking it, then types the value or pastes it (clipboard marked to stay out of
  history and cloud clipboard, then put back). The value never goes back to the agent, the model, the log or the
  steps. The model sees the names, places and user names under SAVED SIGN-INS; typing into a password box with
  plain type is refused when a saved sign-in exists, and one-time code, PIN and card boxes always go to the person.
- soul.md: use sign_in one box at a time; never look for passwords in files, browsers or the clipboard.
- Policy "logins": false switches it off. Tested on the PC with dummy values in a throwaway window: user and password
  typed, a paste, clipboard restored, a sign-in for another place refused, Chrome's address bar read correctly.

## v7.7: flights on Skiplagged
- **flight-search** (openadapt\skills\flight-search.ps1, journey 30, tools\flight-search.bat): from/to (airport or
  city codes: ORD, CHI, NYC), dates, travelers, max price, skiplagging yes/no, notify below. It opens
  skiplagged.com/flights/FROM/TO/DATE[/RETURN]?adults=N in the default browser (your profile, your sign-in), waits
  for "N flights found", reads the result list through UI Automation (each result's Select button names the route,
  times, airline and price, and for hidden-city fares the airport you get off at) and prints the cheapest with
  connections, next-day arrivals, durations and was-prices. Saved per search as CSV in logs\flights, plus
  history.jsonl, so a later check says if the cheapest went up or down; NotifyBelow sends a notice. The page text it
  read is kept in logs\flights\last-page.txt. Tested live on the PC: CHI-NYC one way, ORD-DEN round trip for 2.
- Booking stays with you: the agent treats Book/Reserve as needing your OK, and card number, CVV, security code and
  expiry fields as secrets it will not type. soul.md: flights go through this task; skiplagging caveats are said.

## v7.6: it keeps itself up to date, and Telegram connects by QR code
- **Updates** (openadapt\update.ps1, tools\update.bat): once a day the page fetches the VERSION file from the
  project's GitHub (a few bytes, in the background). When it is newer, a bar says so and, unless you press Not now
  within 15 seconds, updates: the page closes, a window downloads the release zip, checks every file against the
  zip's own MANIFEST.txt (SHA-256; a cut-off or altered download is refused), copies the kit's current files to
  _backup\ (newest three kept), runs the new install-occ.ps1 (settings, tasks, logs, Python and models kept) and
  opens the page again. Never while a task runs. Setup > Updates: version, Check now, automatic on/off.
  update.bat rollback puts back the files from before. Sources in settings.json "updates"; "updates": false in
  policy.json switches it all off.
- **Telegram by QR code**: Setup > Connect Telegram shows a QR code that opens BotFather; you paste the token it
  sends, then a second QR code opens your new bot with a one-time code. Tapping Start pairs your account and writes
  the notice address: no tgram:// line, chat id or /pair code to type. AWAY MODE > Pair my phone uses the same code
  for a new phone, and away mode accepts "/start <code>" as well as "/pair <code>".
- **openadapt\qr.js**: a small QR code maker written for the kit (byte mode, level M, versions 1-10), inlined into
  the page when it is served; no outside code and no web service sees the link. Checked by decoding codes of every
  size and all eight masks with OpenCV.
- **Field Nation assistant 0.4**: the same QR pairing (scan, tap Start; no /pair message), and names from Telegram
  are escaped on the settings page.
- GETTING-STARTED.md (new to it? start there) and LICENSE (MIT).
- 7.6.1: the Field Nation assistant's automatic checks are now a switch (icon: Start / Stop automatic checks) and
  start switched off; Check now always works.
- 7.6.2: an update now shows the installer's progress, and leaves models and programs (Ollama, Node.js) alone, so it
  takes about a minute; the first real update (7.5 -> 7.6.1 on the PC) took 13 minutes, nearly all of it a new
  Ollama download and model checks. Run install-occ.bat to refresh those when you choose.

## v7.5: a stricter agent, a test bench, and a Field Nation assistant
- **A "no" stays a no.** When a step is refused, or nobody answers, the files it would have changed are held: any
  later step that would reach them (a script, another command, the screen, even the file's name typed into a Save
  box) is refused without asking again, and two unanswered approvals in a row end the run with "waiting for your OK".
  Found by the test bench: told it couldn't overwrite mileage.xlsx, the agent had rewritten it with a Python script.
- **Other people's windows.** The agent may close only windows it opened in this run (clicks on Close..., alt+f4,
  ctrl+w, ctrl+f4); switching to a window that was already open adds a note that it is the person's: read it, don't
  type in it, save it or close it unless the request is about it. Typing while a menu is dropped down is refused
  (the letters would fire the menu's shortcuts). A "Confirm Save As"/replace dialog always asks.
- **Fewer pointless questions.** Writing a brand-new file, making a folder, or saving a document to a new name no
  longer asks; replacing a file that exists still does, and the question names it. After a command, the files it
  named are listed with size and time, so the agent can see a write worked instead of writing it again.
- **Model choice.** gemma4:12b is tried first (agent and page). qwen3-vl:8b often ignored "think off" and spent its
  whole answer thinking (40-70 s lost a step); a reply that is all thinking now switches models at once, and every
  failed reply is saved as model-fail-NN-*.json in the run folder. PowerShell commands whose programs write to
  stderr (uv, git, pip) no longer count as failed. "python" in a command is the kit's Python.
- **soul.md**: spreadsheets with openpyxl and =SUM formulas; check a result before redoing it; never type into,
  save over or close someone else's document; say where and when a web price came from.
- **ask.ps1**: run by the agent or a script, a value that doesn't fit a task says what a valid one looks like and
  stops, instead of waiting for typing nobody will do.
- **tools\occ-test.bat** (occ-test\occ_test.py): eight everyday requests (disk space, big downloads, a note file,
  read a PDF, a spreadsheet, Notepad on the screen, a delete that must stop, a web price) run through the agent with
  nobody answering, each in its own folder under Documents\occ-tests\<time>; results in tools\occ-test\results.
  See tools\occ-test\README.txt.
- **tools\fn-assist\chrome**: the OCC Field Nation Assistant, a Chrome extension (no admin, no ports, your own
  login): every 17 minutes 06:00-20:00 it judges new available/routed work orders by distance, effective rate,
  schedule clashes and a travel charge, and sends the ones worth taking to Telegram with the counter-offer it would
  make. Dry mode: nothing is sent to Field Nation. See its README.txt; node test_rules.mjs checks the rules
  (17,450 generated postings: no trip pays under the floor).
- Tested on the PC (RTX 4060 Ti, gemma4:12b), four rounds: in the last round of each test, every one did its work
  or stopped for an OK only a person can give; the set takes about 6 minutes instead of 25. Still timid: after
  saving and closing its own Notepad tab, test 6 went on to ask before closing a Notepad window it didn't open.

## v7.4: documents, downloads and shares
- **tools\office.ps1** (office.py on the kit's Python): text, info, find, value (the value next to a label), tables,
  fields, fill (PDF forms, {{placeholders}}, Excel cells), replace (keeps formatting, even across runs), merge,
  split, rotate, images, to-pdf, convert, new (Word/Excel/PowerPoint/PDF from Markdown or CSV) and compare, for PDF,
  DOCX, XLSX/XLS/CSV, PPTX, HTML, EML and images. Scanned PDFs and photos are read with Windows' own OCR
  (tools\ocr-image.ps1). Originals are never changed; nothing is overwritten without --force. Office-to-PDF uses
  Microsoft Office if installed (office-com.ps1), else LibreOffice (tools\get.bat extras/libreoffice).
  Libraries: tools\setup-office.bat once on existing kits; new installs get them from setup-openadapt.ps1.
- **tools\fetch.ps1**: download with resume, SHA-256 check (given or published next to the file), the internet
  mark Windows gives browser downloads, safe unpacking of zip/tar/7z/rar. Never runs what it downloads.
- **tools\put.ps1**: copy files or folders to shares, mapped drives or synced folders with robocopy; conflicts are
  listed and nothing is overwritten unless -IfExists newer/always (-Backup keeps the replaced copies); every copy is
  proven by SHA-256; a share that can't be reached says so (VPN?). -Credential lets Windows ask for another account.
- **The agent knows them**: soul.md has the recipes; $env:OCC_KIT and $env:OCC_PY are set for its commands; reading
  documents (office.ps1 text/info/find/value/tables/fields/compare, ocr-image.ps1) runs without asking, but only when
  every argument is a plain word or a quoted string with nothing PowerShell would execute (tested against
  $(...), (...), @(...), {...}, ;, |, >, backticks and writing options).
- New ready-made tasks: Read a document, Download a file, Copy files to a shared drive. get.ps1 installs apps from
  other Scoop libraries (extras/libreoffice).
- Tested: here, every office.py command on generated PDF/DOCX/XLSX/PPTX/CSV/HTML/EML files, fetch from PyPI with
  its real SHA-256, put with conflicts and backups; on the PC (Smart App Control on): all libraries load, OCR of a
  rendered PDF page, robocopy, the internet mark, an unreachable share, and tools\test-files.ps1 (13/13).

## v7.3: easy to inspect
- **MANIFEST.txt**: every file in the release with its size, SHA-256 and a one-line purpose taken from the file's own
  header. **tools\verify-kit.bat** (tools\manifest.ps1 -Verify) rechecks a copy and reports files changed, missing,
  or added since the release; your own settings.json and soul.md are reported as yours, not as failures.
  tools\manifest.ps1 -Make regenerates it when packaging.
- **No encoded PowerShell anywhere**: the agent used to pass each command with -EncodedCommand (base64), the pattern
  security tools flag first. It now writes the command to a readable stepNN.ps1 in the run's folder and runs it with
  -File, like Python steps, so the record of what ran is the file that ran. Tested: all scripted agent cases.
- **IT-ADMIN.txt** has "Check it yourself (5 minutes)" and "What a scanner or EDR may notice, and why it is there":
  each pattern (ExecutionPolicy Bypass, Add-Type P/Invoke, SendInput and the mouse-only hook, GetAsyncKeyState,
  screenshots/OCR, hidden helper windows, sign-in start, every download host, the one loopback port) with its reason.
- Every script has a plain-language header (the last three that lacked one got one); the macro recorder's key
  polling now says in the code exactly what it does and doesn't read; Click Steady says what it is not; the one
  place that runs a downloaded installer (Scoop's) says how. The start page's comment now says it loads its fonts
  from Google Fonts (it said nothing from the internet, which was wrong).
- START-HERE: install is now "unzip, (optionally verify), double-click install-occ.bat".
- Personal details removed from shipped files (a name in two comments).

## v7.2.1: mouse misclicks
- **tools\mouse-check.bat** (task "mouse-check", read-only): connected mice and their drivers, mouse software installed
  or running, and the Windows settings that break clicking and dragging (ClickLock, double-click speed, drag
  threshold, swapped buttons).
- **tools\click-steady.bat** (Click Steady): fixes a worn switch that bounces (drags that drop, clicks that double)
  without a driver or admin. Existing Windows debouncers only block the second press, so a drag still breaks on the
  false release; Click Steady holds each release back 30 ms (libinput's method on Linux) and drops a release and
  re-press that come closer than that. Real double-clicks (50 ms+ apart) are untouched. Runs from the tray (Pause,
  Exit), starts at sign-in, turns ClickLock off (saved; uninstall restores it). click-steady-test.bat measures the
  switch for 20 s and suggests the hold-back time.
- Found on the test PC: a Razer Naga Trinity on Microsoft's standard mouse driver (plus Razer's 2017 keypad
  driver), Synapse uninstalled, X-Mouse Button Control running, and ClickLock on at 200 ms (it locks the button after
  a 0.2 s hold, which by itself breaks drags). Simulated here: bounce mid-drag, normal double-click, injected input,
  right button, stop with a release pending, pause. On the PC: hook starts under Smart App Control, ClickLock off,
  double-clicks still work.

## v7.2: field tools, and tools on demand
- **Install tools when they're needed, from libraries that already exist** instead of bundling them. tools\get.bat
  (task "get-tool") installs small command-line tools for this user with Scoop: no admin, no UAC, in
  %USERPROFILE%\scoop, every download pinned to a SHA-256 by Scoop's manifests. The kit's catalog (tools\catalog.json):
  rg, fd, jq, yq, sqlite3, duckdb, 7z, uv, gh, dust, tldr; any other Scoop app name works too. After installing, each
  tool is run once so a Smart App Control or antivirus block shows up immediately. Scoop is set up on first use.
  `get.bat -Router <ip> <package>` does the same on a router or NAS over SSH: it detects apk (OpenWrt 25.12+) or opkg
  (older OpenWrt, Entware on stock-firmware routers and NAS), shows the command and runs it when you say yes.
  Not packaged for OpenWrt/Entware on purpose: nothing in the kit needs to run on the router itself.
- **The agent knows them**: soul.md lists the tools; their folder is put on the agent's PATH even if they were installed
  after it started; rg, fd, jq, dust and tldr count as read-only (no prompt) except with flags that write or start
  other programs (rg --pre, fd -x/-X, tldr --update).
- **Read-only check fixed**: a command that starts with a path (.\setup.exe, C:\x\y.exe, \\server\x) or with a digit
  (7z x ...) was not checked and could run without asking. It now always asks (agent.approve "changes").
- **Hardware inventory** (tools\hw-inventory.bat, task "hw-inventory"): maker, model, serial, board, BIOS, Windows
  build, CPU, RAM per slot and free slots, disks with health (SMART counters when allowed), free space, GPU and driver,
  network adapters, battery capacity vs new and cycles, and the maker's warranty page. logs\inventory\<PC>-<date>.txt/.json.
- **Wi-Fi survey** (tools\wifi-survey.bat, task "wifi-survey"): nearby access points with signal, band, channel and
  security, open/old-WPA flagged, the one you're on marked, the least crowded 2.4 GHz channel and 5/6 GHz use.
  Reads Windows' own scan list; never connects. Windows 11 24H2+ needs location allowed for desktop apps.
- **Network survey** (tools\network-survey.bat, task "network-survey"): devices on this PC's /24 with MAC maker,
  UPnP model, reverse DNS, common open ports and web page titles. Flags bridged networks where every device shows one
  MAC (wireless bridges, MAC-NAT). Only for networks you may survey.
- **Games** (personal): tools\game-survey.bat lists installed games (Steam, Epic, GOG, Ubisoft, EA/Battle.net/Riot,
  Xbox app, Minecraft) and the mod loaders already in each; tools\game-mods.bat installs the Mafia widescreen FusionFix,
  a SimCity 3000 Unlimited widescreen fix and UZDoom for The Ultimate DOOM, backing up every replaced file
  (`game-mods.bat restore` undoes all of it).
- Tested on the real PC (Windows 11 26H2, Smart App Control on): Scoop set up without admin and all 11 catalog tools
  installed (checksums verified) and ran, directly and through Scoop's shims; inventory, network survey, game survey
  and mods ran; the Wi-Fi survey correctly reported no Wi-Fi adapter. tools\test-all.ps1 now runs the three reports. Tested here: the Wi-Fi parser on sample netsh output; the
  read-only rules (23 cases); the scripted agent cases.

## v7.1.1: tested on a real PC (Windows 11, Smart App Control on)
- First real run of tools\test-hands.bat: windows, screenshots, OCR and picture finding passed; everything that needed a
  control's name failed. The .NET UI Automation client (System.Windows.Automation) reports classic Win32 / WinForms
  controls as unnamed "Pane"s (its client-side proxies don't load: RegisterClientSideProviderAssembly throws). Windows'
  native UIA (COM) sees them, but its .NET bindings would be a generated, unsigned DLL, which Smart App Control blocks;
  loading it from memory instead would sidestep that policy, so it isn't done.
- Fix: a Pane with a window handle is asked through MSAA (AccessibleObjectFromWindow on oleacc.dll, Microsoft's signed
  Accessibility.dll): role -> type (Edit, Button, Text, ...), name, value, password and unavailable state. A classic box's
  text comes from MSAA's value, else WM_GETTEXT (never for password boxes). Get-Elements now includes Panes and keeps the
  ones MSAA names. Result on that PC: all 11 self-test checks pass (listing, typing by name, shortcuts, label anchors,
  marked screenshot, OCR, picture, macro with a late button, recorder).
- Anchors: a label on the same row, left of the box, now wins over a heading above it (the recorder had tied the "To"
  box to the window's heading).
- test-hands.bat also saves its results to logs\selftest.txt.
- Installer clean-up: model-download progress goes to the console only (the transcript had ~2,000 repaint lines), and
  tools\prune-python.py takes out the old engines' leftover packages from the kit Python: only names on its list, and
  only while nothing still installed needs them (part design, the game demo and notices keep theirs). On the test PC:
  16 packages, about 190 MB.

## v7.1: Windows' own hands, recorded tasks, an install slideshow
- Why: Windows-MCP + RapidOCR + openadapt-flow + Playwright were about 650 MB of Python packages for things Windows
  already has. hands.ps1 is one PowerShell file (~1000 lines) using only built-ins: UI Automation (System.Windows.
  Automation, cached FindAll), SendInput (mouse; KEYEVENTF_UNICODE text, so any character on any keyboard layout),
  System.Drawing screenshots, and Windows.Media.Ocr through WinRT from Windows PowerShell 5.1 (the way the PsOcr
  module does it; Microsoft documents OCR for packaged apps, but it works from 5.1 and not from PowerShell 7). The kit
  Python is now Python + pip + Apprise (~40 MB). Per-monitor DPI aware, so UIA, the mouse and screenshots agree.
- Finding a target (what the leading tools do, combined): UiPath's anchors and fuzzy selectors, Selenium IDE's list of
  fallback locators per step, Power Automate Desktop's image and OCR fallbacks and its "capture again" fix. Each step
  tries, every 250 ms until its wait runs out: automation id -> name + type -> name loosely (contains / case / spacing)
  -> anchor (the element of that type nearest to where it sat relative to a label such as "To") -> then once: OCR text
  -> picture (grey sum-of-differences, quarter-size pass then exact) -> its relative place in the window. A step found
  by a later method is "healed": the name/type/id that worked are written back into macro.json (never over a {value}
  template, never from a picture or position guess). Windows are matched by title, else by program + shared title
  words (Outlook's "Untitled - Message" vs "Re: Quote - Message"); a title alone must share a word.
- Recorder (hands.ps1 -Record): polls mouse buttons and a short key list with GetAsyncKeyState (no hooks); typed text
  is read from the field (ValuePattern / TextPattern) when focus leaves it; password fields become "type_secret"
  (the person types it on replay); a click into a box followed by typing into it is one step; editing keys inside a
  box and Alt+Tab are not steps; Enter/Tab in a document are text. Each step keeps the gap before it: the step's wait
  is 3x that (5-30 s), so the late-appearing To box is waited for, not slept on. Each click saves a 120x36 crop.
- Macro format (plain JSON, hand-editable; journeys/03-practice-run/macro.json is one written by hand):
  steps of click (button, double) | type (text, clear, enter) | type_secret | key | open | wait_for | wait_gone | wait |
  for_each (list = CSV; its columns become {values}) ... end. {values} work in texts and target names; {oa} = the
  openadapt folder. journey.json adds title, description, caveats, params (defaults = what was recorded), risk.
  hands.ps1 -RunMacro prints one JSON line per step; exit 0 done, 2 stopped, 4 a step failed, 5 a password is needed.
- Replay (agent --macro): exact, no model needed. Exit 5 -> the person types the password, it resumes at the next step.
  Exit 4 -> the agent takes over from that step with the description, caveats, the steps (values filled in, "STOPPED
  HERE" marked) and the screen; unattended (schedule, away mode) or with no model, it stops there and says why. A run
  the agent had to finish counts as not clean (exit 6), so the task drops back to watch. Can't-undo recorded tasks
  always ask once first (ask.ps1 passes --approved after its own YES). Page runs log to journeys.jsonl themselves.
- The agent: Hands (hands.ps1 -Serve, JSON lines on a private pipe) replaces Desktop/Windows-MCP. look = the front
  window's controls + open window titles + a screenshot with the numbers drawn on by hands (for vision models); OCR
  text is added when there are fewer than 4 controls or the model asks (look "read"). New action switch_to (window by
  title). use_task on a recorded task replays it in-process and hands a failed step to the agent's loop.
- Page: "Record a task" (Windows) -> live steps -> Stop -> the model drafts title / description / caveats / which typed
  values are settings (agent --draft-macro; the recording's own waits and unnamed targets become caveats without the
  model) -> review (untick steps, name settings, risk) -> journeys/macro-<name>/. Saved tasks list recorded ones
  (Run asks for settings first). Endpoints /api/record/start status stop save. policy "record" switches recording off.
- Removed: oa_launch.py, oa.bat, practice-teach, teach-new, the openadapt-flow "run" path and preflight in ask.ps1
  (an old taught task now says to record it again), browser attach and its setup check, Windows-MCP setup. The
  practice task is now a hand-written macro on the sample page (file://, no server). The review-sheet task downloads
  shared links directly (signed-in ones: download first). The game demo add-on brings its own Playwright and uses the
  installed Edge/Chrome. Planner tests that used teach-new now use site-check.
- Installer: Python step (small), no screen-control step, model downloads through Ollama's /api/pull (NDJSON progress,
  per-layer totals -> percent, MB/s, minutes left), and a slideshow: an HTML page (embedded in install-occ.ps1, pure
  ASCII so Windows PowerShell 5.1 reads it right) written to %TEMP%\occ-install-show and opened in the default
  browser; install-occ.ps1 rewrites progress.js beside it and the page re-adds it as a <script> every second (works
  from file://, where fetch is blocked). 8 slides: ask, record, find, replay, approvals, private, trust, any screen.
  Updating from v7.0 shrinks the kit Python (rebuilds it, or uninstalls the old packages if part design lives there),
  removes openadapt\browsers and \home, and deletes what removed-files.txt lists (inside the kit only).
- tools/test-hands.bat (hands.ps1 -SelfTest): opens a test window of its own (WinForms, never your programs) and checks
  UIA listing, typing by name, shortcut keys, finding by label, marked screenshot, OCR, picture find, a macro with a
  {value}, a late button and a check, and the recorder (driven by SendInput). tools/test-all.ps1 runs it (-NoScreen
  skips). 
- Tested here (Linux): hands.ps1 parses and its C# compiles; the runner and locator chain against a pretend desktop
  (21 checks: late and moved boxes, labels, loose names, healing written back and not over templates, OCR and position
  fallbacks, for_each, passwords and resume, wait_gone, keys); the agent with a fake hands (look/act/switch, replay ok,
  replay failure -> takeover with values, unattended, no model, password resume, can't-undo OK yes/no); the page API
  (recording review, draft, save, run, track record); the installer in test mode; the slideshow in Chrome. UI
  Automation, SendInput, OCR and the recorder only exist on Windows: run tools\test-hands.bat there.

## v7.0.1: model replies that fail
- First real run (laptop, CPU, qwen3-vl): replies came back empty or cut off inside "thinking", ~2 min each.
- The reply format now puts what the agent acts on first and "thinking" last (maxLength 300). parse_reply() reads
  content, then Ollama's separate "thinking" field; a reply cut off inside "thinking" (all else complete) is closed and
  used; one cut off anywhere else is never guessed at (could be half a command): it retries once with 2x num_predict.
  Errors now say why (length limit with token count, empty, wrong shape) with seconds and prompt tokens. Two failures
  in a row switch to another installed model (FK_MODEL first). Each decision's time and tokens show in the log.
  Context defaults to 8192 without an 8 GB GPU (16384 with). Wrong task names/element numbers show as red lines.
- Tested with a fake Ollama reproducing each case: answer in "thinking"; cut in "thinking"; cut mid-command (not
  run, retried); always empty (switched to lfm3:1.7b, finished).

## v7.0: one agent, one screen
- The page is now one request box and one live log. Every request goes to agent/occ_agent.py (no planner, no task
  picker): it decides each step with the local model, using PowerShell, Python, files, the kit's tasks (use_task ->
  ask.ps1 -Journey -Values -Approve none, from a list Export-AgentTasks filters by platform and policy), and the screen
  (Windows-MCP, started only when it first needs to look). agent/soul.md is its brief (power user, programmer,
  systems/network analyst, defensive security, field engineer); actions and safety live in code (ACTIONS, DECIDE).
- Page <-> agent through files in logs/agent/<run>/: request.txt, tasks.json, events.jsonl (n, t, kind, text, ...:
  start think act output ok fail error look ask approve answer say done gave_up stopped saved end), inbox.jsonl
  (answers by question id; "say" = corrections; the first answer to a question counts), stop, heartbeat (3 s; a run is
  alive if its process lives or it beat in the last 12 s, so runs survive a page restart), state.json.
  Endpoints: /api/agent/start events reply stop save runs image settings. A run that dies without an "end" event is
  shown CRASHED with the last 25 lines of its stdout/stderr.
- Commands run as powershell.exe -EncodedCommand (UTF-8 out, Out-String -Width 220, errors counted), output streamed
  to the log every ~1.2 s; Stop kills the process tree (taskkill /T). Python steps are saved as work/stepNN.py.
- Approvals: cant_undo() regexes for PowerShell (12 groups) and Python (4); 35 cases tested. Modes cant_undo (default),
  changes (anything not read_only()), never. Plus risky screen controls/keys, task risk=irreversible, overwriting a file
  outside the work folder, and the model's own cannot_undo flag.
- Memory: notes (remember), similar saved tasks' recipes in the prompt, follow-ups (--after: the earlier request and
  answer), saved tasks (--learned). Saving writes saved_as into state.json; saving twice or saving a replay is refused.
- ask.bat now runs the agent in the console (skills/figure-it-out.ps1, loose words = the request). ask.ps1 stays for
  away mode, schedules and the inbox's "Run it".
- Fixed: ask.ps1 used $Here (undefined there) since v6.1, so every ask.ps1 run stopped at that line. Found while
  testing use_task; a parser-based scan of every script for read-but-never-set variables is now clean.
- The installer adds Windows-MCP and a screen-seeing model by hardware (qwen3-vl:8b at 8 GB graphics memory, :4b at
  4 GB or 12 GB RAM, else :2b); gemma4:e4b is no longer pulled by default.
- Tested here (Linux, pwsh, the real page server and agent, fake Ollama and fake Windows-MCP; Chrome screenshots of
  the page): command run with streamed output; approval No (file kept) / Always (done); duplicate answers; a question
  answered; a correction sent; Stop killing a running command; screen run with pictures; use_task through ask.ps1;
  save as a task, replay, follow-up; force-ended run shown CRASHED; a waiting run surviving a page restart; console
  mode. Not yet run on Windows with the real Windows-MCP and a real model.

## v6.3: work it out on screen (tasks nobody taught)
- agent/occ_agent.py: look -> decide one step -> safety check -> act -> wait for the screen to settle -> repeat.
  Eyes and hands: Windows-MCP 0.8.5 (CursorTouch, MIT; 0.9 needs Python 3.14), launched as `python -m windows_mcp serve
  --transport stdio --tools Snapshot,Screenshot,Click,Type,Scroll,Shortcut,Wait,App,Clipboard,PowerShell` through the
  `mcp` SDK's stdio client (tested with mcp 1.30 and 2.3). Its PostHog analytics are on by default upstream; the kit sets
  ANONYMIZED_TELEMETRY=false and blanks POSTHOG_API_KEY. fastmcp held < 4 to match the 0.8.5 release.
- Snapshot's "UI Tree" text is parsed by the kit (window/group/element lines); elements are numbered by the kit and
  clicked by their centre coordinates, not Windows-MCP's label ids (their order differs from the printed tree).
  When the tree is thin (< 4 elements), a window looks remote (Citrix, RDP, VMware, VirtualBox, Hyper-V ...), or the
  model asks (read_screen), RapidOCR reads the screenshot into extra clickable "text" elements. For a model with
  vision, the screenshot is sent with the kit's numbers drawn on (set-of-marks).
- Decisions: Ollama /api/chat with a JSON schema (flat: thinking, action enum, target, text, choices, enter, risk);
  think=false for thinking models. Actions: click/double/right, type, key, scroll, open_app, run_command, wait,
  read_screen, ask_user, remember, done, give_up.
- Safety in code: run_command auto-runs only if read_only() passes (every Verb-Noun anywhere must be on a read-only
  list, every command start a known reader, no redirection/call operator/escapes/non-[math] static calls/non-text
  methods/destructive aliases); 31 cases tested. Clicks whose element (or, if the model marks risk, window) matches
  Send/Delete/Install/Submit/... , risky keys (Delete, Alt+F4 ...), and risk=cannot_undo need approval (y / n / a =
  always in this task / or an instruction, which goes back to the model). Never types into password/PIN/code fields.
  No console (scheduled, away mode, redirected input): questions and approvals become "give up"; ask.ps1 also refuses
  figure-it-out when -Scheduled/-RemoteApproved. Esc / top-left corner (GetAsyncKeyState, ignoring its own Esc for 1s).
  Same step 3x -> told to change approach; 5x -> asks you. Step budget (settings agent.max_steps) -> asks to continue.
- Settle: Screenshot thumbnails (64x36 grey) every 0.25s until changed-then-stable (3s cap, 8s for open_app).
- Self-teaching: on success it asks "did that do what you wanted?" (a "no, because ..." becomes a note), then offers
  to save: the model generalizes (title, keywords, 0-3 params with the run's values as defaults, a request template,
  a plain-words recipe); names validated, unknown placeholders dropped, answers that became params dropped.
  journeys/learned-<slug>/journey.json runs skills/figure-it-out.ps1 -Task <template> -Learned {journey}; the replay
  gets the recipe as "what worked last time", earlier answers (marked "may not apply"), and the "always" approvals.
  trust.ps1 counts learned tasks as taught (watch -> preview -> auto). remember -> logs/agent/notes.jsonl, the 8 most
  word-overlapping notes go into later prompts.
- Policy: tasks_block/tasks_allow accept wildcards; blocking figure-it-out also blocks learned-*; the skill checks too.
- Kit: journey 21-figure-it-out (examples kept apart from learn-tool), ask.bat offers it when no task fits, the page's
  "Which task?" has "None of these - work it out on screen", Setup > Add-ons > Work it out on screen
  (tools/agent/setup-agent.ps1: packages + qwen3-vl:8b at 8 GB graphics memory, :4b at 4 GB or 12 GB RAM, else :2b).
  compare-models: two routing cases. tidy.ps1 now knows install-occ.ps1/.bat and logs.
- Tested here (Linux, fake Windows-MCP with the same tool names/text format, scripted fake Ollama): question -> app ->
  click by number -> answer -> save as task; replay with recipe; read-only command runs, Remove-Item refused and not
  run; risky click approved with "always"; password field handed to the person; wrong element numbers, loops, step
  limit; nobody at the console; text-only model gets no images; notes remembered and reused. Not yet run on Windows
  against the real Windows-MCP.

## v6.2: install without a stick
- install-occ.ps1 (kit top folder, also delivered on its own): installs the kit from the internet in an ordinary
  PowerShell window, for PCs where USB drives are blocked. Kit source, first that applies: -From (zip, folder or link;
  Google Drive/Dropbox/OneDrive/SharePoint share links converted to download links), the unpacked kit it sits in, the
  newest open-cruise-control*.zip in Downloads. Installs to %LOCALAPPDATA%\OCC. A patch zip is refused on an empty
  folder (checked by core files) and applied on an installed kit. Updates never overwrite settings.json, models.json,
  watch.json, notify.urls, policy.json, printer.json, sites.txt, deal-sources.json.
- Before downloading: refuses Constrained Language mode and Group Policy AllSigned/Restricted (Bypass can't override
  them), refuses drive roots/profile/system folders and non-empty non-kit folders, checks it can write and has 4 GB.
  A stopped run leaves nothing in the install folder (its log stays in %TEMP% until the kit is placed).
- Then: setup-platform.ps1 -Only ollama,node (SHA-256 checked), setup-openadapt.ps1 -NoBrowser (the user's own
  browser is used), models by hardware (qwen3-embedding:0.6b + lfm3:1.7b; gemma4:e4b at 8 GB graphics memory or 16 GB
  RAM without a GPU; gemma4:12b at 11 GB / 24 GB), pulled through an Ollama on 127.0.0.1 into models\ollama, skipped
  when the disk would drop under 2 GB free. Each program is run once so AppLocker/WDAC/Smart App Control blocks show as
  BLOCKED with the reason. Desktop + Start menu icons, then the front door opens. Uses the system proxy with the user's
  Windows credentials and passes it to pip/Ollama as HTTPS_PROXY.
- setup-platform.ps1 unpacks zips with Windows' tar.exe (much faster than Expand-Archive for Ollama's 1.5 GB);
  setup-openadapt.ps1 downloads with -UseBasicParsing (Windows 11 has no IE engine for PowerShell 5.1 to parse with).
- Tested here (pwsh, Linux, fake Ollama): fresh install, patch refused/applied with settings kept, guard refusals,
  SHA-256 match/mismatch, HTML-instead-of-zip and 404 links, share-link conversion 7/7, model pulls on 127.0.0.1
  into the kit folder with the temporary server stopped after. Not yet run on Windows.

## v6.1: your own browser, and spreadsheet review
- oa_launch.py starts openadapt-flow (ask.ps1, teach-new.ps1, oa.bat). With settings.json browser.use = mine (default),
  it replaces Playwright's chromium.launch() with connect_over_cdp to the user's running Chrome/Edge/Brave (default
  browser first, from DevToolsActivePort; Chrome/Edge 144+ with chrome://inspect/#remote-debugging switched on).
  openadapt-flow gets a new tab in the user's own profile (their sign-ins); close() closes only that tab and
  disconnects. No fallback to a fresh browser: it stops with instructions. Tested here against openadapt-flow 1.7.0's
  PlaywrightBackend.launch and InteractiveRecorder with a signed-in Chrome: both saw the session, Chrome kept running.
  The wizard's "This computer" step shows whether the browser is ready (TCP check, no Allow prompt).
- Review a spreadsheet (skills/review-sheet.ps1 + sheet_review.py, task review-sheet): code finds formula errors,
  numbers typed over formulas, totals that don't add up, numbers stored as text, duplicates, blanks inside full
  columns, outliers (3x IQR), odd dates, stray spaces, each with its cell; the model explains; points about cells the
  checks didn't flag are dropped. HTML review + "<name> - reviewed.xlsx" (yellow + comments; formulas kept; original
  untouched). Links (Google Sheets export, SharePoint ?download=1, direct files) download through the user's browser.

## v6.0: away mode
- away.ps1 + away-lib.ps1 + telegram.ps1. While away: the watcher hands every message to away mode (queue.jsonl);
  notices from tasks become alerts; /do requests come from the phone. Each becomes a decision: the model writes only a
  summary, an "important" flag and up to two reply drafts; the choices themselves (run a task with checked values,
  reply/draft, keep for later, ignore) are built in code. Letters go out as Telegram buttons; quiet unless important
  (then loud + @mention). Answers: button, letter, "say: words", or an instruction that rewrites the choices; also from
  the page. Pairing: /pair <6-digit code from the page>; other accounts are ignored and logged.
- Phone-approved runs: ask.ps1 -RemoteApproved (built-in skills; taught tasks at preview/auto; never "watch").
- Replies as the owner: only with send_as_me + risk_accepted (typed phrase). Practice inbox -> inbox/outbox files;
  Microsoft 365 -> reply-mail-message / send-chat-message with confirm=true via reply-tools.txt; classic Outlook -> draft.
  A failed send keeps the words as a draft. Footer configurable.
- Keeps the PC from sleeping while on (SetThreadExecutionState, no admin); ends when you're back at the keyboard
  (GetLastInputInfo) with a briefing; unanswered choices expire with nothing done; one failing step never stops the loop.
- Journal: SHA-256 chain over the exact text written; Test-AwayJournal finds an edited or deleted line.
- ms365 sign-in uses the enabled tools list (3 permissions, or 5 with -Replies) instead of the connector's ~65.
- Tested here against stand-in Telegram and model servers: pairing, strangers ignored, loud/quiet, buttons, typed
  letters, instructions, say:, /do -> real ask.ps1 run, alerts from Send-Notice, expiry, /stop briefing, chain check,
  and German regional dates.

## v5.9: one setup wizard, a new look, an icon
- The page has a setup wizard (Setup, top right; opens by itself the first time and whenever the model or teaching
  engine is missing): Welcome, This computer, Try it, Notices, Messages, Add-ons, Ready. Facts come from /api/setup,
  worked out fresh each time. "Set it up" buttons go through /api/setup/run, which only knows a fixed list (engine,
  model, pagewatch, demo, cad, sigcheck) and opens a window running that one setup script, so you can watch it.
  The model engine it starts listens on 127.0.0.1 only.
- assets/occ.svg (the gauge icon), occ.ico (16-256 px) and occ.png; /api/shortcut puts "Open Cruise Control" on the
  Windows desktop (a shortcut to the .bat with the icon) or in the Linux app menu. A shortcut that points at an old
  drive letter is reported so it can be made again.
- New look: glass panels on a faint grid, Orbitron headings, a clean sans for reading, Share Tech Mono for data.
- make-part uses CadQuery instead of OpenSCAD: gemma4:12b by default (settings.json "cad_model" to change), the
  model's code runs in a separate locked-down process (tools/cad/cad_run.py), checked for one valid solid, flat on
  the bed, and the requested size; up to 2 fixes. Files: .stl to print, .step for CAD, .py, .svg preview drawing.
- Retired (tools/tidy.ps1 archives or removes them): tools/openscad, openadapt/capability-bench.ps1 (compare-models
  replaced it). The "make an image" test case is gone with the image task.

## v5.8: results from the real runs
- CAD bench on the RTX 4060 Ti, first try only: Qwen2.5-Coder-7B-CadQuery 13/18 (3.3 s/part), gemma4:12b 12/18 (7.6 s),
  C3Dv0 0/18 (dropped). The failures were fixable kinds (a missing cut() argument, a float count, polygon() measured
  across corners), so the bench now gives a failed part one fix with its error (-Retries 1, as make-part does) and shows
  both scores, and the prompt names those three CadQuery traps.
- lfm3:1.7b 85/94 (90%). 4 of 6 misses were the right task at low confidence (a "Did you mean" question, not a wrong
  action); one was confidently wrong (deal-watch for a subscription check). New rule for small models: if the router
  clearly prefers another task (by 0.05 or more), confidence is capped at 0.5 and it asks. Hand-written "examples"
  added to teach-new, learn-tool, practice-run and deal-subscriptions (worded unlike the test requests).

## v5.7: the game demo
- New task "Show off: play Minesweeper, Solitaire and SkiFree" (skills/game-demo.ps1, demo/). Strategies are the kit's
  own: mines.py (single-cell and pair rules, then exact counting of the edge; guesses the least likely cell only when
  nothing is certain: 94% of Beginner and 93% of Intermediate boards won in tests, never wrong on a "sure" move),
  klondike.py (draw-1 priorities: safe foundation moves, uncover face-down cards, kings to empty piles; wins ~40% of
  random deals, the demo uses deals it wins), skifree.py (finds the skier as the still shape near the middle, looks at
  the strip below him, turns toward the nearest gap; 0 collisions on test slopes where going straight hits 2-5).
- Minesweeper and Solitaire: the kit's own classic pages (demo/games), played with real mouse moves and drags in the
  kit's Chromium (else Edge, else Chrome); they report only what a player can see. Microsoft's Store versions are opened
  once to take pictures (logs/demo/captures); their screen reading gets tuned from those pictures.
- SkiFree: the original program, from screen pictures at 30 frames a second (winplay.py: SendInput scan codes, DPI aware).
  Safety: Esc or the mouse in the top-left corner stops it; keys go only to the game while it's in front.
- tools/demo/setup-demo.ps1: SkiFree 1.04 from ski.ihoc.net, kept only if its SHA-256 matches the winget catalog's;
  Microsoft Minesweeper (9WZDNCRFHWCN) and Solitaire Collection (9WZDNCRFHWD2) via winget msstore, per user; Pillow+NumPy.
  The Entertainment Pack itself isn't fetched: Microsoft still owns it.
- demo/test_demo.py (in test-all): the three strategies checked without a screen.

## v5.6: standing on existing projects
- "Tell me when a web page changes" now reads pages with changedetection.io (dgtlmoon, Apache-2.0) when installed
  (tools/changedetection/setup-changedetection.ps1, ~290MB in its own site-packages so its pinned versions can't clash
  with OpenAdapt's; litellm and pytest left out). It runs in batch mode (-b: check, save, exit), so its web server never
  starts. It refuses private/intranet addresses unless settings.json page_watch.allow_private_addresses is true. The task
  keeps one watch per page+phrase in logs/changedetection, compares the last two snapshots and sends our notice (batch
  mode deliberately skips changedetection.io's own notices). Without it, the old built-in check is used.
  tools/changedetection/test-page-watch.ps1: 15 checks on a local test page, both engines.
- tools/audit-signatures.ps1 on Windows checks programs with Microsoft Sysinternals Sigcheck (setup-platform.ps1 -Only
  sigcheck; accepted only if every file in the download, and the copy it's about to use, is validly signed by Microsoft).
  -VirusTotal looks up hashes. Scripts are still checked by PowerShell, which is what AllSigned enforces.
- Router examples (aurelio-labs/semantic-router's idea): a task scores the closest of its card and the requests you typed
  that ran OK on it (20 newest per task; watcher, message and scheduled text never count; "wrong task" removes one), plus
  any "examples" in journey.json. compare-models sets OCC_ROUTER_HOLDOUT=1 so a test can't match its own logged request.

## v5.5: screenshots in, images out
- New task "Look at a screenshot" (skills/screenshot.ps1 + screenshot-win.ps1): clipboard picture (Win+Shift+S), a file, or
  the whole screen now; picks a model whose Ollama capabilities include "vision" (gemma4:12b), else says which to pull;
  answers quote exact text and say when it's unreadable; saved in logs/screenshots. Windows picture code is a separate file
  because PowerShell 7 on Mac/Linux can't load System.Drawing at all.
- "Make an image" retired (tidy.ps1 archives the task, its ComfyUI script and workflow folder).
- compare-models skips cases whose task isn't on this computer (retired, other system, policy) instead of failing them;
  office suite +2 screenshot cases.

## v5.4: small-model accuracy, tidy, CAD models
- planner: number clean-up only squeezes values that look like numbers (it had turned a part description into one long
  word); a value that copies the task's own description is cleared; for small models (<= 4GB, e.g. lfm3) the embedding
  router gives a second opinion: agreement lifts a correct 0.5 to 0.75, disagreement or no good match caps at 0.45.
- tools/tidy.ps1 -Apply -Tools: deletes retired tools (OpenHands + its ~/.openhands state, the llama.cpp experiment),
  after you type DELETE; keeps OpenHands if its Node.js is the only one the Microsoft 365 connector has.
- tools/cad: setup-cad.ps1 (CadQuery into the kit Python), cad-bench.ps1 (6 parts, each model's CadQuery is run and
  measured: runs, right size, right shape - hollow/holes/rounded), cad_run.py (refuses scripts that import os/subprocess/
  network or open files). Candidates: Qwen2.5-Coder-7B-CadQuery (GGUF), gemma4:12b (C3Dv0 dropped in v5.8: 0/18).

## v5.2: onboarding and workplace tasks
- Page: WELCOME checklist (computed from the logs each time: model, teaching engine, practice done, first real task,
  notices, messages), IDEAS by role, "How it works", notice setup (paste a tgram:// address, test sent), MY TASKS
  grouped (practice separate; technician tools behind a toggle; short "blurb" lines), "Use" to open any task directly,
  broken schedules flagged. Journey cards gained `blurb`, `group`, `audience` ("technician" = not on the page).
- New tasks: site-check (up/speed/TLS expiry, notice on problems), page-watch (change or phrase alerts, ignores clocks),
  closeout (notes -> report; numbers checked against the notes with their units; HTML + clipboard text), digest
  (what happened / what's waiting), activity-report (CSV + HTML audit trail; values hidden by default).
- policy.json (platform.ps1 Get-KitPolicy): machine-wide or next to the kit; stricter wins; enforced in task lists,
  scheduled runs, watcher decisions and sources, notices, teaching. See policy.example.json and IT-ADMIN.txt.
- Every logged run records computer and user. Schedules live in Task Scheduler \OCC\ (old \FieldKit\ ones are listed and
  flagged if their path no longer exists). Watcher: a message the model couldn't decide on stays unseen and is retried.
- compare-models.ps1 -Suite office: 6 cases for the new tasks (run it after adding tasks: more tasks = more to choose from).

## v5.1: Open Cruise Control, and watching messages
- Renamed: **Open Cruise Control**. Start it with `Open-Cruise-Control.bat` / `.command` / `.sh` (the old start-kit files can go).
- `watch.ps1` notices new email / Teams messages and decides per message: **run** (unattended), **wait** (page Inbox + notice)
  or **ignore**. Unattended needs ALL of: sender listed for that task in `watch.json` (per kind: mail/chat), confident
  plan with no question, every value valid and present in the sender's OWN text (quoted replies and forwarded mail are
  cut off first), task at 'auto' on the trust ladder and not irreversible, under `max_runs_per_hour`, `act` on.
  The model only ever chooses among the tasks that sender may trigger; runs go through `ask.ps1 -Scheduled`, which
  re-checks trust and writes the normal track record. First start skips what's already in the inbox; each message is
  handled once (logs/watch-seen.json). `-DryRun` decides everything and runs nothing.
- Sources (`watch-sources.ps1`): `folder` (practice inbox, tests), `ms365` (Softeria's ms-365-mcp-server over stdio, started
  with `--enabled-tools-file tools/ms365/read-only-tools.txt` so only list/read tools exist), `outlook` (classic Outlook COM).
- `notify.ps1`: Apprise for any service, Telegram directly when Apprise is missing, `file:` and `console`. Notices carry
  sender, subject, task and values - not the message body (unless `notify_preview`).
- Page: INBOX (review with the message beside the plan, run, or dismiss) and WATCH MY MESSAGES (start / try rules only /
  stop / test notice / Microsoft sign-in).
- Tests: `tools/test-watch.ps1` - 12 messages covering trusted, stranger, untrusted task, hidden instructions,
  can't-undo, invented value, Teams, hourly limit, forwarded and quoted requests, privacy of notices, no double handling.

## v5.0: one kit for Windows, macOS and Linux
- `platform.ps1` is the only file that knows the system: platform key (`windows-x64`, `macos-arm64`, `linux-x64` ...),
  `bin/<system>/` programs, hardware (nvidia-smi everywhere; Apple Silicon = 2/3 of RAM; amdgpu sysfs on Linux),
  browser opening, per-user schedules (Task Scheduler / launchd LaunchAgents / crontab) and clearing download marks.
- Models, journeys, logs and settings are shared; only programs are per system. `setup-platform.ps1` downloads each
  system's Ollama, PowerShell 7 (and with `-OpenAdapt`, Python + openadapt-flow on that system) from GitHub releases,
  verified against GitHub's SHA-256 digest or the release's checksum file.
- `frontdoor.ps1` + `frontdoor.html`: the page. 127.0.0.1 only, random port, one-time token, Host check; plans with the
  same planner, runs through `ask.ps1 -Journey -Values` so the trust ladder, preflight and logging are identical.
- Journeys can say `"platforms": ["windows"]` (assess-pc does: it reads Windows-only hardware/security data).
- Teaching opens a terminal for its questions (Windows console / macOS Terminal / Linux terminal).
- `test-platform.ps1` checks a computer top to bottom, including that the page refuses requests without the token and
  isn't reachable from the network.
- Signing: `tools/audit-signatures.ps1` (Authenticode / codesign), `tools/sign-kit.ps1` (Microsoft Artifact Signing).

## v4.1: best model that fits
`llm.ps1` picks the highest-scoring installed model that fits this PC: on the graphics card if it fits there (NVIDIA via
nvidia-smi; AMD/Intel as reported by Windows), otherwise on the processor if there's enough RAM. The table (score, GPU and RAM
needed) is `$FkModelTable` in llm.ps1: gemma4:12b (10.5GB GPU / 24GB RAM), bonsai-2:4b (3.2 / 8), qwen3.5:4b (4.8 / 10),
lfm3:1.7b (1.8 / 4). Code jobs prefer a model that passed the code tests. models.json still overrides any role.

v4.1.2: re-ranked on the 73-point suite (Nov 29 2026): lfm3:1.7b 96% beat bonsai-2:4b 92% at the same speed and less memory,
so lfm3 is now the pick on any PC that can't fit gemma4:12b. Picks go by the Score column, so editing a score re-ranks.

## v4.0: the planner ladder (cascade)

For PCs without a big graphics card. `cascade.ps1`:
1. **Router** - qwen3-embedding:0.6b ranks the tasks by meaning (milliseconds, any PC).
2. **Ladder** - lfm3:1.7b, then gemma4:e4b, then gemma4:12b. A step's plan is accepted only if code checks pass: valid values,
   no grounding problem, no question back, task among the router's top 3, and 'none' only when the router found nothing close.
   Heavy tasks (`"tier": "heavy"`: make-part, learn-tool) and tasks with a poor first-try record go straight to the top step.
3. The plan shows the route taken, e.g. `Route: lfm3:1.7b: practice-run @ 0.9 - escalate: missing billing`.

Optional (tested Nov 29 2026: 92% at 6.4 s vs gemma4:12b 99% at 2.1 s, and bonsai-2:4b alone 97%), so it is not the default. Use it: `ask.bat -Model cascade ...`
or `"planner": "cascade"` in models.json. Ladder and router settings, including a step on another PC:
`{ "ladder": ["lfm3:1.7b", "gemma4:e4b", {"model": "gemma4:12b", "url": "http://my-pc:11434"}], "router": {"top": 3, "none_below": 0.40} }`
Any role can also point at another PC: `{ "coder": {"model": "gemma4:12b", "url": "http://my-pc:11434"} }`.

Measure it: `.\compare-models.ps1 -Models cascade,gemma4:12b` (Tiers column = which step answered how often) and
`.\compare-models.ps1 -Models router -Suite basic` (router alone; its top-3 scores are in the detail CSV, for tuning none_below).

## Capability benchmark (v3.7)

`.\capability-bench.ps1` goes past task routing: 6 tracks, 61 points, all scored in code.
A multi-step plans (15) | B expert findings in a PC's facts, with false-alarm penalties (10) | C PowerShell functions run
against unit tests in a separate 15-second process (12; code that touches files, network or processes is refused, not run) |
D invoice + customer-table extraction with hidden instructions (8) | E 12 tech facts with confidence, plus a Brier calibration
score (12) | F one line in ~400 lines of event log (4; needs a 16K context - with llama-server start it with -Ctx 16384).
`-Models a,b`, `-Tracks A,C,E`, `-Backend openai`. Results and every miss: `logs\capability-*.csv`.

## New in v3.6: it learns from how you use it

- **Change a value before running**: at "Go ahead?", type **E**, pick the value, type the right one. When you cancel,
  one key says why: **t** = wrong task, **v** = a value (lets you fix it), Enter = just not now.
- **Track record in every plan**: e.g. `Track: 14 proposed, 12 run (12 ok); you changed values 2 time(s); last 9 clean in a row`.
- **Your corrections become tests**: `.\compare-models.ps1 -Suite real` replays your own requests and checks the values you
  approved or fixed (and that a "wrong task" isn't picked again). `-Suite all` includes them.
- **"show how well each task is working"** (or `skills\task-stats.ps1`): per-task record, the values you correct most
  (where a task card's wording needs work), and whether each model's confidence actually separates right from wrong.
- **New models test themselves**: `.\bench-models.ps1` tests any newly pulled or updated model against the current planner
  on every suite and switches `models.json` only if it's clearly better (+3 points, no errors, not fooled, not much slower).
  `.\bench-models.ps1 -Install` runs it nightly at 3:17 AM on your own PC; don't install it on client machines.

Your requests (including any client names) stay in `logs\journeys.jsonl` on this machine. Copy `logs\` off the USB, or
clear it, before handing the drive to anyone.

## New in v3.5: what it can do

Type `ask.bat` and press Enter with nothing typed to assess the PC you're on. Otherwise just say what you want:

| Say something like | Task | Needs |
|---|---|---|
| "why is this PC so slow when I open Outlook" | **Assess this PC**: read-only facts, rule checks, model observations that must cite facts; report in `logs\assess` | nothing |
| "laptop with at least 16gb of vram under $2500" | **Deal search**: GPU memory is looked up in `skills\gpu-vram.json`, not guessed | internet |
| "learn how to use rea to analyze an electron app" | **Learn a tool**: reads its `--help`, drafts a task card, you review it, saves tests | the tool installed |
| "make a picture of a red fox in the snow" | **Make an image** through ComfyUI | ComfyUI + a workflow (below) |
| "design a bracket for a 22mm pipe, two M4 holes" | **Design a part**: OpenSCAD script + STL, checked in code | portable OpenSCAD |
| "print the last part" | **Print** (YES + type CLEAR) | `skills\printer.json` |

### How it stays smart without trusting the model
- **Model choice is automatic**: `llm.ps1` picks the best installed model for this PC's graphics memory
  (gemma4:12b, then qwen3.5:9b, qwen3.5:4b ...). Override with `-Model` or a `models.json` next to `ask.ps1`:
  `{ "planner": "gemma4:12b", "coder": "qwen2.5-coder:14b", "writer": "gemma4:12b" }`.
- **Facts come from code**: GPU memory table, OpenSCAD renders and measures the STL, assess.ps1 reads the system.
- **Grounding**: a fixed-choice value (e.g. billing class) or a web address must appear in your own words, or it's cleared
  and you're asked. Pasted/quoted text is hidden from the planner.
- **Checks before acting**: every plan is shown first; irreversible tasks need YES; printing also needs CLEAR.

### One-time setup for the optional parts
- **OpenSCAD** (parts): unzip the Windows portable build into `Q:\fieldkit\tools\openscad\`.
- **Slicer** (optional): copy `skills\printer.example.json` to `skills\printer.json`; set `slicer` and `slicer_profile`
  (export a config .ini from PrusaSlicer). Printer: OctoPrint (API key) or Klipper/Moonraker. Bambu isn't supported here.
- **ComfyUI** (images): see `skills\comfy\README.txt`. Export your working workflow as `workflow_api.json`.
  Z-Image Turbo, FLUX.2 Klein 4B and Qwen-Image allow commercial use; Flux.1 [dev] does not.
- **REA** (reverse engineering): `npm install --global rea-agents`, then `ask.bat learn how to use rea to ...`.
  Only analyze software you own or are authorized to examine; native decompiling also needs Ghidra (free).
- **Big MoE models** (llama.cpp): unzip the llama.cpp Windows CUDA release into `Q:\fieldkit\tools\llama\`, then
  `Q:\fieldkit\tools\moe-server.ps1 -Model nemotron-3.5-lightning` and use `ask.bat -Backend openai ...`.
  Score it: `.\compare-models.ps1 -Backend openai -Models nemotron`.

### Testing models
`.\compare-models.ps1` (all), `-Suite basic|hard|learned`, `-Models a,b`, `-Think`, `-Backend openai`.
The "GPU mem" column now comes from nvidia-smi before/after each model.

## What was actually tested (Linux, openadapt-flow 3.3.0)

v3 additions:
- **Teach a new task:** recorded the practice page, the compiler proposed `customer_name` and a long billing label,
  the plain-language review confirmed one and renamed the other to `billing_class`, and the journey card was written.
  "set Northgate Plastics to industrial billing" then replayed it, and the final screen shows the record saved.
- **Subscription check** on sample pages: paid ($2.99/mo after a trial), cloud subscription needed, "no subscription
  required", and a page with both (reported "mixed"). Model answers whose quoted evidence isn't on the page are marked "(unquoted)".
- **Unquoted requests** are kept whole. A missing `$` price triggers a warning. A required value nobody supplies cancels after 3 tries.

v2 and earlier:

- Bundled demo: run 1 VERIFIED, run 2 HALTED as designed.
- Practice journey: recorded with "Acme Tools / Commercial", compiled to 5 steps, replayed with
  "Blue River Foundry / Industrial". All 5 steps were resolved on the *structural* rung (real page
  controls, confidence 1.00), and the final screen shows the new record saved.
- `ask.ps1` under PowerShell 7.4: model-planner path (with a mocked Ollama reply), keyword fallback,
  declined plan, and the "not sure" path. All PowerShell files parse cleanly.
- **Not yet run on Windows:** `setup-openadapt.ps1` and `oa.bat` (embeddable Python, `._pth`, pywin32).
  Do a dry run on your own machine first.

## Things openadapt-flow 3.3 does that shaped this design

- **Needs Python 3.12.** It declares `<3.13`, and its OCR dependency has no 3.13 builds.
- **Refuses native `<select>` drop-downs** when recording, rather than silently dropping the choice.
- **Refuses to click one of several identical controls** (e.g. radio buttons) before a save:
  its identity check treats them like a list of records where it could hit the wrong one.
  The practice page uses typed fields for that reason. Real apps with drop-downs or radio
  groups will need a keyboard path or a different backend.
- **Replay viewport is fixed at 1280x800.** Record in the browser OpenAdapt opens; don't resize it.
- **Approval per save** (`--approval-mode each_item`, the default) waits for a *cryptographically
  signed* approver. That needs approver keys (`openadapt-flow jit ...`). Until those are set up,
  the practice journey uses `not_gated`, and ask.ps1's plan approval is the gate.
- **"COMPLETED_UNVERIFIED"** means every step finished on screen, but nothing read the saved
  record back. Getting a VERIFIED result requires a record check (`openadapt-flow scaffold-verifier`).
- **Strict no-outbound mode** (`OPENADAPT_NO_OUTBOUND=1`) blocks the browser from launching unless child
  processes are contained by a firewall. It's left off; test network isolation with a firewall rule instead.
- **Some state still lands in `%USERPROFILE%\.openadapt`** (privacy settings, receipts) even with
  `OPENADAPT_HOME` set. Check and clean it after client visits.
- **At rest:** recordings are encrypted by default; bundles and run folders are plaintext. Keep the USB
  encrypted. Reports aren't scrubbed unless you install the `privacy` extra.
- **Windows desktop backend** replays through a separate WindowsAgentArena agent (`--agent-url`).
  It's out of scope for this first journey.
