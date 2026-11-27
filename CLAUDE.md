# utm-mcp: notes for Claude

Headless MCP server (Swift, stdio) that drives UTM 5.0.9+ through its AppleScript dictionary
(`/Applications/UTM.app/Contents/Resources/UTM.sdef`). `UTMKit` holds everything that talks to UTM
(no MCP code, unit-tested with a fake `ScriptRunner`); `utm-mcp` defines the tools.

Repo is PRIVATE. Ask Ross before making it public or releasing it (Homebrew tap, signing).
Ross said (2026-11-27): keep building until everything works, do anything with the VMs,
accept licence terms (Windows, guest tools) without asking.

## Build, test, run

- `make build` / `make test` / `make release` (binary `.build/release/utm-mcp`), `make icon`.
- Registered in Ross's Claude Code at user scope as `utm` → `.build/release/utm-mcp`
  (rebuild release after changes; new sessions pick it up).
- Live test client: send JSON-RPC over stdio (initialize, notifications/initialized, tools/call).
- Test VMs live in `/Volumes/t7ssd/DevTools/VMs` ("Windows 11 Dev" is Ross's; Windows 11 ARM,
  guest tools + experimental 3D driver, UK keyboard, user `dev` with no password).

## UTM behaviour found the hard way

- **Guest agent reads over ~16 KB in one call hang the Windows guest agent** until the VM restarts
  ("Timed out waiting for RPC"). Read and write in 12 KB pieces (`UTM.chunkSize`, multiple of 3 so
  base64 pieces join). UTM's own push/pull use 4 KB pieces and are fine.
- **Command output is limited the same way**: 20 KB of stdout came back, 50 KB jammed the agent
  (2026-11-27). So run_command always sends output to files in the guest (`GuestSpool`: a
  PowerShell runner using Start-Process with redirects on Windows, `exec >file` in sh on Linux) and
  reads them in pieces. Over 60 KB the files are kept and the result names them.
  Running commands' spool paths are saved in ~/Library/Caches/utm-mcp/running-commands.json.
- PowerShell's `$input` is empty with -EncodedCommand; stdin is read with [Console]::In.ReadToEnd().
- PowerShell stderr can mix plain lines ([Console]::Error) with CLIXML blocks; keep both.
- Vision text recognition (find_text): enlarge 2× for 1024×768 UI text; set Latin languages
  (automatic detection read "OK" as Cyrillic "оK", and it still does sometimes, so `latinised`
  swaps lookalike letters). Light text on photos (desktop icons) misreads; dialogs read well.
  The first Vision call after a new build can take ~50 s (model cache); then ~0.2 s.
- launch_app: explorer.exe exits 1 after handing over (normal); notepad.exe on Windows 11 exits 0
  at once and the Store app stays open. Watch the task 3 s before calling it started.
- The VM's display can resize itself (1024×768 → 1400×1050); always use the latest image size.
- `pull` needs the host file to exist already.
- `duplicate` makes the copy but returns nothing: find the copy by name.
- `update configuration` with a `drives` list removes any drive not listed by `id`.
- Removable media (ISOs) live in UTM's registry, not the bundle: after a move/clone, insert again.
- `import` copies into UTM's storage; `open -a UTM x.utm` registers in place (shortcut). Moving =
  export, delete, open (what UTM's own Move does, minus registry).
- Running VM with GPU acceleration can't be snapshotted ("Suspend is not supported…"): stop first.
- Windows sometimes ignores UTM's power-button request altogether (twice in a row, 2026-11-27, desktop
  awake): stop_vm then shuts it down with `shutdown.exe /s /t 0` through the guest agent.
  Tested by setting PBUTTONACTION to 0 (`powercfg /qh` shows it; it's hidden from /q), restored to 3.
- An idle Windows guest (display off after 5 min) ignores the first ACPI shutdown request and UTM's
  capture returns the last frame from before the display went dark. stop_vm asks twice;
  screenshot_vm taps Ctrl (scan codes 29, 157) first.
- `input keystroke` maps text with the **Mac's** layout. We send our own scan codes per guest layout
  (us/gb) via `input scan code` (extended keys 0xE0xx, release = code | 0x80).
- Guest exec on Windows runs as SYSTEM in session 0: no visible windows, no HKCU of the user.
  `launch_app` uses an interactive scheduled task for the signed-in user.
- PowerShell run without a console writes errors as CLIXML on stderr: `plainCLIXML` converts it.
- `get result` frees the guest process once it has exited: asking again gives "PID lld does not exist".
- `make new virtual machine` removes displays and sound by default; give them in the record.
- Guest tools do NOT install themselves on a fresh Windows from create_vm: run utm-guest-tools.exe
  at the desktop (`/S` = silent, standard "DOD" display driver; the installer window offers 3D).
- Windows setup (OOBE) lists ignore typing; it offers a local account straight away here.
- Windows won't let a launch_app window take focus: click it before typing.
- Shutdown can take many minutes when Windows installs updates on the way down; never force it then.

## Where we left off

0.8.0 (2026-11-27): roadmap steps 1-4 done (protected VMs; any amount of command output; wait_for_vm;
find_text/wait_for_text/click by text). Working through ROADMAP.md one step at a time, live-testing
each; next is step 5 (hands-off Windows install).
Ross doesn't mind what happens to any VM (2026-11-27).
Before that, 0.6.1: 27 tools (power, screenshots, snapshots, typing/keys/clicks, guest commands
and files, launch_app, create/clone/configure/delete VMs, ISOs, guest tools). 40 unit tests.
End-to-end test PASSED 2026-11-27: "MCP Win Test" created by create_vm on the T7 and Windows 11
installed to the desktop only through MCP tools (then guest tools, run_command, copy, launch_app),
then deleted. Also proven from a fresh `claude -p` session using the registered server. Then 1.0: signing, Homebrew tap, release
notes (all need Ross's go-ahead).
