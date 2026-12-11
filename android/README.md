# Open Cruise Control for Android

OCC on the phone: you type a task, it reads the screen through Android's accessibility service, asks a model that runs
on the phone what to do next, and taps, types, scrolls, finds things by name or opens apps until the task is done. No root, no Termux, no
server, nothing sent off the phone. Same rules as on Windows: it asks before a tap that can't be undone (send, pay,
delete, post, submit ...) with Approve / Don't buttons in a notification, never types into password fields, and stops on
Stop (in the app or the notification) or when it repeats itself.

- Model: Gemma 4 E2B (Apache-2.0) in Google's LiteRT-LM format, about 2.6 GB, downloaded once by the app's Model button
  into Android/data/dev.occ.android/files/ (or copy it there from a PC: `adb push gemma-4-E2B-it.litertlm
  /sdcard/Android/data/dev.occ.android/files/`). GPU when the phone allows it, else CPU.
- Screen: OccAccessibility.kt turns the screen into a numbered list ("[3] button 'Send'"), so the model reads labels,
  not pixels.

Build on Windows, no admin: `tools\android\setup-android-build.ps1 -AcceptLicenses` (Java 17, Gradle, Android SDK; the
switch means you accept the Android SDK License), then `tools\android\build-apk.ps1` -> android\OCC.apk.

Install: copy OCC.apk to the phone and open it (allow "Install unknown apps" for the app you open it with). Then
Settings > Accessibility > Installed apps > Open Cruise Control > On. On Android 13 and newer a sideloaded app's
accessibility switch is greyed out until you allow it: Settings > Apps > OCC > three-dot menu > Allow restricted settings.

Hand it a task (for testing, or a shortcut): `adb shell am start -n dev.occ.android/.MainActivity --es task "Open
Settings and tell me the Android version"`. That only fills the task box; nothing runs until someone presses Run, so no
other app can make OCC act. Tested in MuMu Player (Android 15, x86_64): installs, opens, screen access connects, runs tasks with the model on CPU.

Files: Occ.kt (log, Stop, approvals), OccAccessibility.kt (screen and actions), Brain.kt (the model), Agent.kt (the
loop and its rules), MainActivity.kt (the one screen).
