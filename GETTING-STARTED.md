# Getting started with Open Cruise Control

This guide is for someone who has never used OCC before. It takes about 10 minutes of your time plus a download of
15 to 60 minutes. You don't need to be an administrator on the PC, and you don't need to know any programming.

## What it is, in one paragraph

OCC is an assistant that runs **on your own PC**. You type what you want done ("how much free space do I have?",
"make a spreadsheet of these jobs") and it works it out step by step, showing you everything it does. It uses an AI
model that lives on your computer, so what you type never goes to the internet. It **asks you first** before
anything that can't be undone, like deleting or overwriting a file.

## What you need

- **Windows 10 or 11.** (There are Mac and Linux launchers, but Windows is the main platform.)
- **About 25 GB of free disk space** for the programs and AI models. It needs at least 4 GB to start at all.
- **A graphics card helps a lot.** It picks models that fit your PC:

  | Your PC | What you get |
  |---|---|
  | NVIDIA card with 12 GB+ of memory | the best experience (it installs gemma4:12b, which did best in testing) |
  | NVIDIA card with 8 GB | works, but slower, and some steps may take an extra try |
  | No graphics card (or built-in graphics only), 16 GB+ RAM | works with a smaller model; each step takes longer |

- An internet connection for the install. After that it works offline.

## Install it

1. **Download it.** Open the [latest release](https://github.com/q-killer/OCC/releases/latest) and click
   **OCC-<version>.zip** under *Assets*. (Or: green **Code** button > **Download ZIP**, which gets the newest
   files.)
2. **Unzip it to your Desktop or Documents.** Right-click the zip in Downloads, choose **Extract All...**, click
   **Browse...**, pick **Desktop** (or **Documents**), then **Extract**. You get a folder like
   `Desktop\OCC-7.10.22`. This is just the installer; you can delete it after step 5.
3. **Run the installer.** In the folder that opens, double-click **install-occ.bat**.
   - If Windows asks whether you want to run it, click **Run**. If it shows a blue box saying *"Windows protected
     your PC"*, click **More info**, then **Run anyway**. Windows warns like this about any unsigned script that came
     from the internet.
   - Don't right-click and "Run as administrator". It's meant to run as you.
   - It installs into your own account's folder, `%LOCALAPPDATA%\OCC` (for example
     `C:\Users\<you>\AppData\Local\OCC`), so it never needs administrator rights. To put it somewhere else, open
     a command window in the unpacked folder and run `install-occ.bat -Dir D:\OCC`; with that folder itself as
     `-Dir`, it sets up in place. A folder named `OCC` at the top of any drive is found and used by itself.
   - Models already in the folder you run it from (`models\ollama`, from a kit you used before or a USB stick) are
     brought over instead of downloaded again: moved if it's the same drive, copied from another drive.
4. **Connect your phone while it downloads.** As soon as its files are in place (a minute or two), Open Cruise
   Control's page opens: connect Telegram now under **Modules > Phone notices** (see *Get notices on your phone* below).
   Meanwhile it downloads the model engine (Ollama), a small Python and the AI models that fit your PC; the setup
   page shows how far along it is. This is the 15-60 minute part. You can use your PC meanwhile.
5. When it's done there's an **Open Cruise Control** icon on your desktop and in the Start menu, the setup page fills
   in the rest, and, if you connected Telegram, your phone gets a message saying it's ready.

It installs into `%LOCALAPPDATA%\OCC` (your own user folder), so it doesn't touch other users or system settings.

## The first time you open it

The **Setup** page shows a checklist of what your PC has: the model engine, a model, the Python engine, a model that
can see the screen, and so on. Anything missing has a button next to it. Click it and wait for the green check. You
can open Setup again any time from the top right.

Setup also has **How careful**. Leave it on the default while you're getting to know it: it asks before anything that
can't be undone.

## Try these first

Type one into the box and press **Go** (or Ctrl+Enter). Watch the log underneath: it shows what it's thinking and
every command it runs.

1. `How much free space is on each drive of this PC?`
2. `What are the 10 biggest files in my Downloads folder?`
3. `Make an Excel file in my Documents folder called test.xlsx with columns Date, Job, Miles, three example rows and a total of the Miles column.`
4. `Open Notepad and type hello from OCC.`
5. `Check deal sites for a gaming laptop under $800.`
6. `Find flights from Chicago to New York on January 15.`

The first two only read, so they won't ask you anything. The others make something new, so they shouldn't ask
either. If it ever asks **Yes / No**, read what it wants to do first. **No** always stops that step.

## Looking things up

Ask for anything current, like prices, products, gift ideas or opening hours: OCC searches Bing (or Bing Shopping) in your
own browser, reads the results and closes the tab. It only passes on prices it actually read, with the store, and it
refuses to write down a price it never saw.

## Flights (Skiplagged)

Ask in plain words: `Find flights from ORD to Denver Feb 3, back Feb 6, for 2, under $400.` OCC opens the search on
skiplagged.com in your own browser, reads the results off the page and lists the cheapest. It flags **skiplagging**
fares (hidden city: you get off at the connection, so carry-on only, one way, and don't do it often with the same
airline). The page stays open: press **Select** and book there yourself. OCC never fills in traveler or card details
and never presses Book or Pay. Without the page: double-click `tools\flight-search.bat`.

To be told when a fare drops, save the task with a price in "notify below" and schedule it; each check is kept in
`openadapt\logs\flights\`.

## Let it sign in for you (optional)

Double-click `tools\logins.bat` and choose **Add**. Give each sign-in a short name (`intuit`), say where it may be
used (a web site like `intuit.com`, or a program like `app:TurboTax`), then type the user name and password. They
are kept in Windows Credential Manager, encrypted for your Windows account. When OCC meets that sign-in box it
fills it in (typed, or pasted if you chose that) without the AI ever seeing the password, and only on the site or
program you listed: in a browser it checks the address bar, so a look-alike page gets nothing. One-time codes from
a text or an authenticator app still come to you. Remove a sign-in the same way, or in Windows' Credential Manager
(entries named `OCC:login:...`).

## Get notices on your phone (optional, 3 minutes)

OCC can tell you on your phone, through Telegram, when something needs you. Nothing to type except one paste:

1. Open **Modules** (the tab at the top), find the **Phone notices** card and press **Connect Telegram**.
2. **Scan the first QR code** with your phone's camera. It opens BotFather in Telegram (install Telegram first if
   you don't have it). Tap **Start**, send `/newbot`, give your bot any name, then a username that ends in `bot`.
3. BotFather replies with a **token** (numbers, a colon, then letters). Copy it to the box on the page and press
   **Next**. Tip: open [web.telegram.org](https://web.telegram.org) on the PC to copy it easily.
4. **Scan the second QR code** and tap **Start** in Telegram. That's it: the page says *Connected* and your phone
   gets a hello message. Only your account is connected; nobody else can talk to it.
   No Start button (you had already opened the bot)? Send the bot any message, like "hi". The page shows
   *Is this you?* with your Telegram name: press **Connect**. Or send the 6-digit code the page shows.

Then just write to your bot in plain words (the tray icon has to be running). Questions get an answer from OCC's
local model. Ask it to do something ("check Marketplace for a Prius with leather seats") and it starts right away.
Anything that would send a message, reply as you, delete, buy or submit something comes back first with **Run it**
and **Cancel**, and nothing happens until you press Run it. Tasks you taught it that have earned "automatic" on the
trust ladder run right away too. While it runs, its questions come with buttons (or just type the answer), with a
line every 5 minutes and the result at the end. `/stop` stops it; `/status` and `/away` (turn on away mode, which
also watches your messages) work too. It remembers what you tell it (who's coming, dates, passes, "at least one free
carry-on") and what it already found, so follow-ups like "so what's the total for two?" just work, and a correction
while it's working goes to the task in progress.

## Things worth knowing

- **Stop it any time:** press **Stop**, press **Esc**, or push the mouse into the top-left corner of the screen.
- **Correct it while it works:** type in the box under the log ("not that folder, use D:").
- **It's not instant.** Each step takes a few seconds while the model thinks. Small local models do short jobs
  well. On long jobs it may ask you along the way.
- **Save what worked:** when a request goes well, click **Save as a task**. It shows up under Saved tasks and runs
  the same way next time.
- **Citrix or a remote desktop:** copy and paste is often blocked there, so OCC doesn't use it. Pick a shared
  folder under **Settings > Citrix and remote desktops** (a drive both your PC and the session can see) and OCC
  moves text and files through it.
- **The tray icon** (bottom right, by the clock) is a menu on a left or right click: what OCC is doing now, a box
  to ask it something, Quick tasks (Tune up this PC, Assess this PC) and your portable apps. Its dot is magenta
  while it works, amber when it's waiting for you, red when a task stopped with a problem.
- **Tune up this PC** (Quick tasks, or type it): a restore point, cleanup, app and Windows updates, drivers and drive
  optimizing, with a report. Each step that changes something asks you first; it never restarts the PC.
- **Everything is logged** in `%LOCALAPPDATA%\OCC\openadapt\logs\agent\`, including the exact commands it ran.

## If something goes wrong

| What you see | What to do |
|---|---|
| "Windows protected your PC" | **More info**, then **Run anyway**. (A plain "Do you want to run this file?" box: **Run**.) |
| "Only N GB free" | Free up space on that drive (25 GB is comfortable), then run install-occ.bat again. |
| The install stopped halfway | Run install-occ.bat again. It picks up where it left off and keeps what's done. |
| Setup shows a red item | Click the button next to it. If it stays red, the message underneath says why. |
| It's very slow | Your PC is probably running the model without a graphics card. OCC then picks a smaller model and says so at the start of each request. Short requests still work. |
| It keeps asking questions | Normal for long jobs. Answer with the buttons or type what you want. |

Still stuck? Send the person who gave you OCC the install log at `%LOCALAPPDATA%\OCC\logs\install.log`, or the run
folder from `openadapt\logs\agent\` for a request that went wrong.

## Updating

It keeps itself up to date. When a new version is out, a bar at the top of the page says so and updates by itself
after 15 seconds (press **Not now** to wait; it never updates while a task is running). The page closes, a window
shows the update, and OCC opens again about a minute later. Your settings, saved tasks, logs and models are kept.

- To update by hand: **Setup > Updates > Update now**, or double-click `tools\update.bat`.
- To turn the automatic part off: untick **Update by itself** in Setup. You still see the bar.
- If an update ever causes trouble: `tools\update.bat rollback` puts back the files from before it.

Each update checks every downloaded file against the release's own list of SHA-256 fingerprints before using it.

## Removing it

1. Close the OCC page and its windows.
2. Delete the folder `%LOCALAPPDATA%\OCC` (paste that into the Explorer address bar to find it). The models are
   inside it too, so this frees all the space.
3. Delete the **Open Cruise Control** icons from your desktop and Start menu.
4. Only if you turned them on: delete the **OCC** folder in Task Scheduler (scheduled tasks), and run
   `tools\click-steady.bat uninstall` *before* step 2 if you used Click Steady.

## Learn more

- [START-HERE.txt](START-HERE.txt): the full user guide (recording tasks, Away mode, schedules, the page)
- [IT-ADMIN.txt](IT-ADMIN.txt): for an IT department: every file, connection and permission
- [README.md](README.md): the project overview
