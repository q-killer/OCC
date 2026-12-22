# Open Cruise Control: features, and the code behind each

One numbered list of what OCC does. Every file in the kit should serve one of these; a file that serves none is a
candidate to remove. Line counts are as of 7.10.24 (2026-12-21). The kit runs only on what a Windows PC already
trusts: Windows PowerShell 5.1 (built in, signed by Microsoft) and the kit's own embedded Python (signed by the
Python Software Foundation). Nothing compiled of our own, so nothing for Smart App Control to judge as unknown.

## A. The assistant itself

1. **Do what you ask, on this PC** (the agent). Sees the screen, uses mouse, keyboard, browser and files, one checked
   step at a time; risky steps (send, delete, buy, install) wait for your OK. Long runs keep a short record of the
   earlier steps and everything you told it; it checks the files it changed before it says done; it can look up what
   earlier runs did (past_runs, or `occ_agent.py --search-runs`); long output is saved whole; each step shows the
   model's speed in tokens a second; it answers in the language you wrote in. A short request that names a
   ready-made task ("play minesweeper on hard") runs it at once, with no model step; without screen control the
   model is never offered the screen actions.
   `openadapt/agent/occ_agent.py` (3141), `openadapt/agent/soul.md` (who OCC is), `openadapt/agent-run.ps1` (63),
   `skills/figure-it-out.ps1` (56)
2. **Honesty checks** on what the agent reports: no price, link, number, name or photo detail it never actually saw;
   no reopening what it already wrote down; no repeating a failed step; no saying it restarted or replugged
   something it didn't. A restart, shutdown or sign-out always waits for a yes; a delete that would reach a drive
   root or system folder is refused outright; curly quotes and hidden characters are fixed before a command runs.
   inside `occ_agent.py` (the guards), proven by `tools/occ-test/guards_test.py` (866)
3. **See and control Windows** with Windows' own parts: UI Automation, SendInput, screenshots, OCR. When UI
   Automation sees almost nothing on a browser page or remote desktop, OCC reads the screen with OCR on its own
   (no skill per site). Citrix and remote desktops: no copy and paste (often blocked there); text and files go
   through a shared folder both sides can see (Settings > Citrix and remote desktops), and typing goes slower.
   `openadapt/hands.ps1` (1176), `openadapt/logins.ps1` (Get-BrowserUrl, Get-BrowserPage, Close-BrowserTab),
   `occ_agent.py` (_needs_vision, look() fallback)
4. **Saved sign-ins** the agent can fill but never see (Windows Credential Manager), only on the site they belong to.
   `openadapt/logins.ps1` (248), `tools/logins.bat`
5. **Ready-made tasks** ("journeys"): one card each (what it does, its settings, its risk), run by a skill script.
   `openadapt/journeys/*/journey.json` (30), `openadapt/skills/*` (27)
6. **Picking a task from plain words** (the planner), and a ladder of models: small first, bigger only when needed.
   `openadapt/ask.ps1` (365), `planner.ps1` (180), `cascade.ps1` (232), `llm.ps1` (122, the one way to call a model)
7. **Learning**: a task the agent worked out can be saved and replayed (taught tasks); a recorded task replays exactly.
   One made only of commands and files saves as a playbook and replays with no model step (playbook.json).
   inside `occ_agent.py` (learned-*, macro-*), `skills/learn-tool.ps1` (202, teach it a command-line tool)
8. **Trust ladder**: each task earns watch → preview → automatic from its own clean record; irreversible ones never
   reach automatic. Nothing extra stored: worked out from the log each time.
   `openadapt/trust.ps1` (66), `stats.ps1` (134), `skills/task-stats.ps1` (39)
9. **Choosing the model** for this PC, and checking a new model before switching to it. With no graphics card
   (card pulled, built-in graphics only) it picks a small model, gives it more time and says so; a broken
   nvidia-smi no longer stops it. qwen3-vl's -instruct editions are installed and preferred (the plain ones think
   at length before every answer); a thinker that is all there is gets its thinking closed. `platform.ps1` (Get-VramGB, Get-GpuKind), `llm.ps1` (Select-Model),
   `occ_agent.py` (pick_model, check_placement), proven by `tools/occ-test/gpu-fallback-test.ps1`
   `openadapt/compare-models.ps1` (318), `bench-models.ps1` (99), `skills/gpu-vram.json`, `models.json`
10. **Admin mode**: one task as administrator, only after Windows' own prompt, never unattended.
    `openadapt/admin-task.ps1` (93)
11. **Voice**: OCC speaks and listens with Windows' own speech (whisper.cpp optional).
    `openadapt/voice.ps1` (119), `tools/voice/setup-whisper.ps1` (69)

## B. Where you talk to it

12. **The page**: OCC's window in your browser, served only to this computer (localhost, a token on every request).
    Settings lists every check at once and fills each in as it is done; a setup that is under way shows as such.
    `openadapt/frontdoor.ps1` (1128), `frontdoor.html` (994), `qr.js` (166)
13. **The terminal**: the same agent without a browser.  `openadapt/console.ps1` (58)
14. **The tray icon**: starts at sign-in, shows how OCC is doing, restarts the model engine, watches for restarts.
    A live dot (working, waiting for you, a problem) with step N of M, Stop and Show log; Ask OCC; Quick tasks
    (Tune-up, Assess, Wi-Fi, your taught tasks with their trust); Portable apps by category with recent and search;
    Tools; Recent tasks; Settings (model engine, updates, Citrix mode, start at sign-in). Loads the model at start.
    `tools/occ-tray.ps1` (543), `openadapt/status.ps1` (91)
15. **Telegram, in plain words**: the local model answers, a request runs at once (one that sends, replies as you,
    deletes, buys or submits waits for Run it), a run's questions come as buttons, results come back; connect with
    "Is this you?". `openadapt/tg-doorman.ps1` (160), `tg-chat.ps1` (157), `tg-relay.ps1` (87), `tg-phone.ps1` (189),
    `telegram.ps1` (74)
16. **Away mode**: while you're away it watches your messages and sends what it can't settle to your phone as
    A/B/C choices. `openadapt/away.ps1` (559), `away-lib.ps1` (106)
17. **Message watcher**: new email / Teams messages that ask for a trained task: it does it or asks first.
    `openadapt/watch.ps1` (296), `watch-sources.ps1` (227), `tools/ms365/setup-ms365.ps1`, `tools/test-watch.ps1`
18. **Notices**: tell you things wherever you asked (Telegram, email, Discord...).  `openadapt/notify.ps1` (94)
19. **Schedules**: run a taught task on a schedule, as you (Task Scheduler / launchd / cron).  `openadapt/schedule.ps1` (67)
20. **Android app**: the agent on the phone itself (Gemma on the phone, Accessibility), nothing leaves the phone.
    `android/` (566 Kotlin), `tools/android/build-apk.ps1`, `setup-android-build.ps1`

## C. What it can do for you (skills and tools)

21. **Look things up on the web** in your own browser, reading only the tab in front.  `skills/web-search.ps1` (113)
22. **Flights** (Skiplagged), **Marketplace** (Facebook), **deals** (RSS), **trends** (Google Trends).
    `skills/flight-search.ps1` (176), `marketplace.ps1` (63), `deal-watch.ps1` (212), `deal-detail.ps1` (157),
    `trends.ps1` + `trends.py` (281)
23. **Watch a web page / check sites are up**.  `skills/page-watch.ps1` (155) with `tools/changedetection/`,
    `skills/site-check.ps1` (78)
24. **Documents**: read, search, fill, convert PDF / Word / Excel / PowerPoint, OCR on scans, review a spreadsheet.
    `tools/office.py` (765), `office.ps1`, `office-com.ps1`, `read-doc.ps1`, `ocr-image.ps1`, `setup-office.ps1`,
    `skills/review-sheet.ps1` + `sheet_review.py` (404)
25. **Files**: download and verify, copy to shares and prove it arrived.  `tools/fetch.ps1` (112), `put.ps1` (108)
26. **Field-engineer reports**: PC health check, hardware inventory, Wi-Fi and network surveys, visit closeout notes,
    screenshots explained.  `skills/assess.ps1` (271), `tools/hw-inventory.ps1` (114), `wifi-survey.ps1` (71),
    `network-survey.ps1` (166), `skills/closeout.ps1` (123), `skills/screenshot.ps1` (62)
27. **Records of what it did**: daily digest, activity report for a manager or an audit.
    `skills/digest.ps1` (43), `activity-report.ps1` (56)
28. **Make and print parts**: describe a part, get STL + STEP (CadQuery), send G-code to the printer.
    `skills/make-part.ps1` (145), `print-part.ps1` (66), `tools/cad/` (190)
29. **Small command-line tools on demand** (Scoop, no admin).  `tools/get.ps1` (119), `tools/catalog.json`
30. **PC fixes**: Tune-up (restore point, cleanup, app and Windows updates, drivers, drive optimizing, a report;
    `skills/tune-up.ps1` (251)), mouse misclicks, pointer settings, qBittorrent hogging the line, too many Explorer windows.
    `tools/mouse-check.ps1` (88), `click-steady.ps1` (231), `pointer-check.ps1` (39), `qbt-qos.ps1` (103),
    `tidy-windows.ps1` (46)
31. **Games**: survey installed games, well-known mods, Playnite library, the game demo (plays Minesweeper,
    Solitaire, SkiFree). `tools/game-survey.ps1` (140), `game-mods.ps1` (227), `tools/playnite/` (142),
    `skills/game-demo.ps1` (108), `openadapt/demo/` (1150)
32. **Field Nation helper** (Chrome extension): watches work orders by your rules.  `tools/fn-assist/chrome/` (15 files)

## D. Keeping the kit itself healthy

33. **Install** from the internet, no USB, no admin, into your own account's folder; models already in the folder it
    runs from are brought over, not downloaded again.  `install-occ.ps1` (919), `install-occ.bat`
34. **Update** from GitHub, with rollback.  `openadapt/update.ps1` (187)
35. **One kit for Windows, macOS, Linux** (the USB stick).  `openadapt/platform.ps1` (440), `setup-platform.ps1` (183),
    `test-platform.ps1` (91)
36. **The kit's own Python**, in its folder.  `openadapt/setup-openadapt.ps1` (71), `tools/prune-python.py` (80)
37. **Integrity and signing**: every file's SHA-256, who signed what, signing with your Artifact Signing account.
    `tools/manifest.ps1` (143), `MANIFEST.txt`, `tools/audit-signatures.ps1` (131), `tools/sign-kit.ps1` (56)
38. **Tests**: one release check over everything.  `tools/test-all.ps1` (64), `tools/occ-test/` (umbrella, guards,
    Telegram, install race, restart, no graphics card, models brought over), `tools/test-files.ps1`,
    `tools/tidy.ps1` (107, clears what the kit no longer uses)

## Overlaps to trim (minimal, one way to do each thing)

- **Two "brains"**: the planner (6: `ask.ps1` picks a ready-made task) and the agent (1: works anything out). The
  agent already calls ready-made tasks itself (use_task). Candidate: the page, Telegram and away mode all go through
  the agent; the planner stays only for the model benchmark (9).
- **Two Telegram front ends**: away mode (16) and the plain-words bot (15) each read the bot and have their own
  buttons. Candidate: one reader (the tray), away mode becomes a setting of it (also watch messages, also decide).
- **Memory in five places**: `logs/away/phone/memory.jsonl` (facts from Telegram), `logs/notes.jsonl` (the agent's
  "remember"), `logs/away/phone/chat.jsonl`, run results in `runs.json`, and nothing the page or terminal adds.
  See "One memory file" below.
- **Two QR makers**: `openadapt/qr.js` and `tools/fn-assist/chrome/qr.js` are byte-for-byte the same file (a Chrome
  extension can only load files inside its own folder, so the copy may have to stay; then the manifest should say so).
- **Many small processes**: each Telegram message starts PowerShell for the chat worker, each run starts one for its
  relay. Candidate: the tray does both in-process (1-3 s saved each time, no file locks between them).
- **Goose** (`tools/goose/`, a second agent from 2026-08): setup-platform.ps1 can still fetch it, test-all.ps1
  -Goose tests it and sign-kit.ps1 signs it, but no OCC feature calls it while running. Candidate to remove,
  with those references.

## One memory file (proposed)

`you.md`: one plain-text file, kept next to `soul.md` in spirit (soul.md says who OCC is; you.md says who you are),
but in your own data, never in the kit's files, so updates, GitHub and the manifest never touch it.

```
# About you            name, how you like answers (short, US units), what you do
# People               Lisa: travels with you, has an Alaska Airlines companion pass
# Going on now         Trip: Chicago -> LAX about Jan 12 2027; Seattle -> Chicago Jan 17/18; 2 people; 1 free carry-on
# This PC              the Realtek RTL8187 shows as a phantom device; Chrome is the browser
# Found before         newest results, short, with dates (older ones roll up into one line)
```

- Everything reads it: the agent's prompt, the Telegram chat, away mode, the page.
- Everything writes to it the same way: the model proposes a fact, the code files it under its heading, drops exact
  duplicates, and replaces a fact that a newer one corrects. Facts you only mentioned in passing are not filed.
- You can open and edit it in Notepad; your edits win. The page gets a "What OCC remembers" view with Forget.
- Size-capped (about 8 KB) so it always fits in the model's prompt: "Found before" is trimmed first.
- Replaces memory.jsonl, notes.jsonl and the run results in runs.json; chat.jsonl stays as the short-term
  conversation only.

## Installing without Smart App Control trouble

A self-extracting installer (IExpress, built into Windows; NSIS from Nullsoft; Inno Setup) is itself a new unsigned
.exe, so Smart App Control blocks it on a machine where it is on, the same as a compiled OCC would be. Signed
installers from those tools can still be blocked until they build reputation. Smart App Control also blocks script
files that come from the internet (.bat, .cmd, .ps1 with the download mark). The way through is signing (37) with
your Artifact Signing account. No packager gets around it.
