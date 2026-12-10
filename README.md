# Open Cruise Control (OCC)

A local AI assistant for field engineers, IT and office work. It runs on your own PC with local models (Ollama), so
nothing you type leaves the machine. Ask for something in your own words and it works it out one checked step at a
time. Or record a task once and it repeats it exactly, earning trust with each clean run.

- **No servers, no admin.** Everything runs as you. The only thing listening is Ollama on `127.0.0.1`.
- **On Windows and Android.** The Android app runs its model on the phone ([android](android/README.md)).
- **Asks before anything it can't undo**, and a "no" stays a no. A refused change can't be made another way.
- **Keeps itself up to date** from this repository, checking every file before it uses it, with one-step rollback.
- **Shows every step.** One box and one live log, with every command it ran saved as a readable file.
- **Windows first**, with Mac and Linux launchers. It sees and uses the screen through Windows' own UI Automation,
  input and OCR, with nothing extra to install.

> **New here?** Read [GETTING-STARTED.md](GETTING-STARTED.md). It walks you through install and your first requests, step by step.

## Quick start (Windows)

1. Download the zip from the [latest release](https://github.com/q-killer/OCC/releases/latest) (or **Code** > **Download ZIP**) and unzip it to your Desktop or Documents (right-click > Extract All).
2. Optional: double-click `tools\verify-kit.bat` to check every file against `MANIFEST.txt` (SHA-256).
3. Double-click `install-occ.bat`. If Windows warns about it, choose **More info** > **Run anyway**. It installs into `%LOCALAPPDATA%\OCC` for your user only and doesn't need an
   administrator. It also sets up Ollama, a small Python and the models that fit your PC.
4. Open it from the desktop icon, or with `Open-Cruise-Control.bat` (`.command` on Mac, `.sh` on Linux).

Full instructions are in [START-HERE.txt](START-HERE.txt).

## What it can do

| | |
|---|---|
| **The agent** | Plain-language requests carried out with PowerShell, Python, the kit's tasks and the screen ([openadapt/agent](openadapt/agent)). Its brief is [soul.md](openadapt/agent/soul.md). |
| **Recorded tasks** | Do a task once and it replays it, finding things that moved and waiting for slow windows. The agent finishes any step that goes differently. |
| **Sign-ins** | Saved in Windows Credential Manager, filled in only on the sites or programs you allow; the AI never sees the password. "Sign in with Google" (Microsoft, Apple, GitHub) and "Sign in with your browser" work too, after your yes, on the real provider's page only. |
| **Ready-made tasks** | Web search, Facebook Marketplace search (in your own browser, with filters), Google Trends (what's trending where, and where a term is hot), flight search on Skiplagged (you book), deal watching, site checks, page watching, reading documents, downloads, share copies, hardware/Wi-Fi/network surveys, activity reports, 3D parts ([openadapt/journeys](openadapt/journeys)). |
| **Admin mode** | For installers, updaters and other programs that run as administrator: one task, after Windows' own prompt, in its own window that still asks before anything that can't be undone (`tools\admin-task.bat` or **As administrator** on the page). |
| **Documents** | `tools\office.ps1` reads, fills, converts and compares PDF, Word, Excel, PowerPoint, HTML, email and scanned images. |
| **Away mode** | Keeps watch while you're away. Anything it can't settle on its own waits for your OK on your phone. Telegram connects by scanning two QR codes. |
| **Field Nation assistant** | A Chrome extension that filters Field Nation work orders by distance, rate and schedule and texts you the good ones, with a counter-offer, and looks after your assigned work: holds, buyer messages, confirmations, late starts, parts returns and closeouts, with a daily summary ([tools/fn-assist/chrome](tools/fn-assist/chrome/README.txt)). |
| **Android** | OCC on your phone: a sideloaded app that reads the screen through Android's accessibility service and taps for you, with Gemma 4 E2B running on the phone. No root, no server ([android](android/README.md)). |
| **Tray icon & terminal** | An icon next to the clock shows what OCC is doing and opens it; `tools\occ-terminal.bat` runs the agent in a console when there's no browser. It tells you before Windows restarts for updates and when it's back after. |
| **PC care** | `tools\qbt-qos.bat` keeps qBittorrent from starving other traffic; `tools\playnite-import.bat` fills Playnite with your games and box art; `tools\pointer-check.ps1` keeps mouse trails out of the agent's screenshots. |
| **Test bench** | `tools\occ-test.bat` runs eight everyday requests through the agent with nobody answering; `tools\umbrella-test.bat` is the release check ([tools/occ-test](tools/occ-test/README.txt)). |

## How careful it is

- **Read-only or reversible steps** run straight away and are logged.
- **Anything that can't be undone** asks first: deleting, overwriting, sending, buying, or closing a window someone
  else is using. Two unanswered asks in a row end the run with "waiting for your OK".
- **Tasks earn trust.** A new task runs while you watch, gets one OK after 3 clean runs, and runs on its own after
  8. Any failure sends it back to the start.
- **IT can set limits** with `openadapt\policy.json`. [IT-ADMIN.txt](IT-ADMIN.txt) lists every file, connection
  and permission.

## Layout

```
install-occ.ps1 / .bat     installer (per user, no admin)        START-HERE.txt   using it
Open-Cruise-Control.*      launchers                             IT-ADMIN.txt     for IT and security teams
MANIFEST.txt               every file with its SHA-256           removed-files.txt  cleaned up on update
openadapt\                 the engine: front door page, agent, tasks, skills, away mode, schedules
  agent\occ_agent.py       the agent (standard-library Python); soul.md is its brief
  hands.ps1                seeing and using the screen with Windows' own tools
  journeys\                ready-made tasks (journey.json each)      skills\  the steps they run
tools\                     documents, downloads, surveys, signing, tests, the Field Nation extension, the Android build
android\                   OCC for Android (Kotlin; built by tools\android\build-apk.ps1)
assets\                    icons
```

## Docs

- [GETTING-STARTED.md](GETTING-STARTED.md): first install and first requests, for newcomers
- [START-HERE.txt](START-HERE.txt): the full user guide
- [IT-ADMIN.txt](IT-ADMIN.txt): what it touches, network hosts, policy, signing
- [openadapt/README.md](openadapt/README.md): what each file does, and the full version history (newest first)
- [tools/occ-test/README.txt](tools/occ-test/README.txt): the test bench
- [tools/fn-assist/chrome/README.txt](tools/fn-assist/chrome/README.txt): the Field Nation assistant
- [android/README.md](android/README.md): OCC for Android

## Development

- Release check: `tools\umbrella-test.bat` (syntax, guard tests, manifest, then test-all; `-Android` builds the app). GitHub runs its static half on every push (`.github/workflows/release-check.yml`).
- Check the kit: `tools\test-all.ps1` (everything functional), `test-platform.ps1` (this computer), `tools\test-hands.bat`
  (the screen), `tools\occ-test.bat` (the agent end to end).
- Field Nation rules: `node tools/fn-assist/chrome/test_rules.mjs`, `test_normalize.mjs` and `test_assigned.mjs`.
- Release: bump `VERSION`, run `pwsh tools/manifest.ps1 -Make -Version <x.y>` to rewrite `MANIFEST.txt`, and add the
  paths of any files the release drops to `removed-files.txt`. Installed kits pick it up from `VERSION` on `main`
  (within a day), so push `VERSION` last, after everything else is in.

Version 7.10. History is in [openadapt/README.md](openadapt/README.md).

## License

MIT. See [LICENSE](LICENSE).
