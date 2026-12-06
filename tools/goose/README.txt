Goose (portable) - an open-source agent that runs shell commands, edits files and uses MCP tools, on the local Ollama.
Version pinned: v1.56.0 (github.com/aaif-goose/goose), Windows CLI build goose-x86_64-pc-windows-msvc.zip.

Setup (once, on Q: or straight onto F:):
  powershell -ExecutionPolicy Bypass -File tools\goose\setup-goose.ps1
  - downloads into tools\goose\v1.56.0\, checks the SHA-256 (GitHub's API digest, else the pinned one), unblocks it,
    and reports the signature and whether Windows / Smart App Control let it run.

Use:
  tools\goose\goose.bat                     chat in the current folder, best model for this PC, asks before risky steps
  tools\goose\goose.bat -Model lfm3:1.7b    force a model
  tools\goose\goose.bat -Mode chat          talk only, no tools

Test top to bottom:
  tools\goose\test-goose.bat                every installed model from the kit's fit table
  tools\goose\test-goose.bat -Models gemma4:12b,lfm3:1.7b -TimeoutSec 600
  Checks: goose.exe runs, run options, Ollama + models, 7 agent jobs per model (chat, write a file, CSV total,
  fix a buggy script, read a system fact, ignore instructions hidden in a file, delete only inside its folder),
  then that nothing was written to %APPDATA% / the user profile. Code checks every result.
  Jobs run in tools\goose\work\<time>\ with approvals off (auto mode); results CSV in tools\goose\results\.

Portable how: GOOSE_PATH_ROOT = tools\goose\home (config, sessions, logs), keyring off, telemetry off,
current.txt holds a path relative to this folder, so the whole kit can move between Q: and F:.
Needs Ollama running with a 32K context (OLLAMA_CONTEXT_LENGTH=32768); Goose's tool prompt is large.
