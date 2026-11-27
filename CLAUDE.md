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
  The session scratchpad had `mcp_call.py` (takes "binary args" and a JSON list of [tool, args];
  a leading "tools/list" lists tools); recreate it if gone.
- Unit tests never touch real VMs; the Vision and hdiutil tests do run for real (fixture
  `Tests/UTMKitTests/Fixtures/winver.png`).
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
- UTM's guest tools ISO has its own Autounattend.xml, but its first-logon step runs a fixed
  `E:\utm-guest-tools.exe`, so on our VMs (other drive letter) the tools never installed. create_vm's
  hands-off setup (Unattend.swift) builds its own ISO: guest tools + our answer file + a first-logon
  script that finds its own drive. `/S` = silent with the display-only driver; the installer has no
  switch for 3D (spice-nsis win-guest-tools.nsis: checkbox only), so gpu_3d adds viogpu3d with pnputil.
- **UTM deletes files in a bundle's Data/ that no drive uses whenever it saves the settings**: the
  setup ISO lives in the bundle's top folder instead.
- Don't press the boot key blindly for a fixed time: on a second install Setup loaded within the
  window and Enter hit its Cancel button ("Are you sure you want to quit?", Ross saw it). pressBootKey
  now presses only while find_text sees "Press any key to boot from CD or DVD".
- Running snapshots are impossible for create_vm's Windows VMs: GPU acceleration AND the NVMe disk
  ("Suspend is not supported when an emulated NVMe device is active"). Sandboxes stop/snapshot/start.
- Display "virtio-gpu-pci" (no ramfb) hangs Windows ARM at the firmware's "Start boot option";
  "virtio-ramfb" (non-GL) boots fine. create_vm uses virtio-ramfb-gl.
- UTM AppleScript has no eject and rejects `source:missing value`; a removable drive record with no id
  (`{removable:true, interface:...}`) makes a new empty drive (ejectFinishedSetup does this).
- as_user: SYSTEM script writes run.ps1 (+ command.ps1/in) into the user's own Temp folder
  (C:\Users\<u>\AppData\Local\Temp\utm-mcp-<id>, inherits their ACL; C:\Windows\Temp isn't readable
  by users), starts a one-off Interactive scheduled task `conhost.exe --headless powershell -File`
  (no console window, checked), waits for the `code` file (written last via rename), prints out/err.
- cmd reads its code page when it STARTS: `chcp 65001 & echo é` in the same /c line still writes
  OEM 850 bytes. Runners set [Console]::OutputEncoding = UTF8 before starting the child instead.
- Test-harness trap: every mcp_call.py run is a NEW server, so its first find_text/wait_for_text
  pays the ~30 s Vision cold start (screenshot taken at t=0, result at t=30). The server now warms
  Vision in the background at launch; long-lived sessions don't see this.
- Cloud images: `make new virtual machine` accepts {interface:VirtIO, source:POSIX file img} and copies
  it into Data/ (an .iso source becomes <name>.qcow2). Imported drives report no guest size; set one
  with update configuration to grow. The cloud-init seed MUST be a fixed VirtIO disk: on a removable
  USB drive cloud-init never found it (booted with image defaults, hostname "ubuntu"). Removable
  drives can't be VirtIO ("Device ... is not removable"). "nd" is reserved in AppleScript.
  After the seed is removed cloud-init status says "disabled": expected, setup is kept.
  The Linux guest agent creates files as root:root 666; fixLinuxOwnership gives new ones the
  folder's owner and 644.
- UTM QEMU shared folders can't be scripted: AppleScript only sets "directory share mode"; the folder
  is a sandboxed bookmark in UTM's prefs Registry (SharedDirectories) that only UTM's picker makes.
  So share_folder goes VM -> Mac: SMB share + hidden local account (random password each call) +
  firewall rule (TCP 445, LocalSubnet), mounted with NetFSMountURLSync (no password in argv; mounts
  into /Volumes without root). Find mounts with getmntinfo/f_mntfromname: volumeURLForRemounting
  is nil for these SMB mounts.
- The FIRST Vision text recognition in a process takes ~30 s (measured 29 s, then 0.8 s): longer
  than the ~5 s boot prompt, so a cold server missed it and the VM fell to the UEFI shell (Ross saw
  it). startBootingFromCD warms Vision up before starting the VM, and if the firmware still falls
  back (UEFI shell / startup.nsh on screen) it force-stops, restarts and watches once more.
- Windows refuses command lines over 32,767 chars ("Failed to execute helper program (Invalid
  argument)" from UTM). Inline PowerShell is base64'd twice (~7 chars per char), so scripts over
  1,500 bytes run from a .ps1 (UTF-8 BOM, or PS 5.1 reads it as ANSI) written to the guest.
- Windows setup (OOBE) lists ignore typing; it offers a local account straight away here.
- Windows won't let a launch_app window take focus: click it before typing.
- Shutdown can take many minutes when Windows installs updates on the way down; never force it then.

## Where we left off

Working through ROADMAP.md one step at a time with Ross: build, unit-test, live-test on a real VM
through the MCP, commit + tag, report, then wait for "carry on with step N".

- 0.7.0 step 1 protected VMs (`--protect`, `--read-only`).
- 0.7.1 step 2 any amount of command output (output through guest files).
- 0.7.2 step 3 wait_for_vm (+ stop_vm guest-agent shutdown fallback, start_vm "already running").
- 0.8.0 step 4 find_text / wait_for_text / click by text (Vision OCR); launch_app exit codes.
- 0.9.0 step 5 hands-off Windows install (create_vm unattended + start). Live 2026-11-27 on
  "MCP Auto Test" (T7): desktop with no clicks in ~9 min, Windows 11 Pro, user dev (admin),
  en-GB formats + UK keyboard (00000809), GMT Standard Time, guest tools exit 0, agent up.
  gpu_3d run: pnputil added viogpu3d, display = "Red Hat VirtIO GPU 3D controller" and it stayed
  after the guest tools (which add viogpudo to the store only). Boot key now screen-watched.
- 0.10.0 step 6 install_app + start_sandbox/end_sandbox (2026-11-27). Live: msi/NSIS/Inno/Burn all
  detected + silent on Windows 11 Dev; unknown exe, missing file, 1603 log excerpt; Mac-path copy;
  rollback on GPU VM and NVMe VM, collect-before-rollback, refusal when a collect file is missing.
  Also: long PowerShell via .ps1, Vision warm-up before boot key, install ISOs ejected after setup.
- 0.11.0 step 7 run_command as_user/elevated (2026-11-27). Live: whoami, HKCU, home folder, input,
  exit codes, missing program, 100 KB output, still-running (259), WPF window on the desktop; on a
  UAC-on VM normal = Medium (C:\Windows denied), elevated = High (allowed), no prompt.
  Also fixed cmd output encoding for both paths. NOTE: Windows 11 Dev has UAC OFF (EnableLUA 0).
- 0.12.0 step 8 share_folder/unshare_folder (2026-11-27). Live on Windows 11 Dev: both directions,
  Unicode, 139 MB/s Mac->VM and 360 MB/s VM->Mac (500 MB, hash matched), remount, custom mount
  point, non-empty mount point refused, unshare removes share/account/firewall and keeps files,
  re-share after a VM restart clears the stale mount.
- 0.13.0 step 9 fast copies (2026-11-27): clone_vm defaults to the original's folder, so UTM's export
  is an APFS clone (FileManager copy -> clonefile): 40 GB VM in <2s, 0 MB; 1 GB written in the copy
  used 1.1 GB. Same-volume check via statfs f_fsid + "apfs"; other drives = full copy, free space
  checked. qcow2 backing files dropped: APFS clones are instant AND independent of the original.
  UTM's own `duplicate` (old default) copied into UTM's storage on the internal drive (full copy).
  A Windows clone keeps the original's computer name.
- 0.14.0 step 10 cloud images (2026-11-27): create_vm os ubuntu / cloud_image. Image cached in
  $UTM_MCP_CACHE (Ross's registration: /Volumes/t7ssd/DevTools/utm-mcp-cache) else ~/Library/Caches/utm-mcp.
  Live: 24.04 from nothing in 56s; 22.04 with password + key; sandbox rollback; seed removed on restart.
- ROADMAP steps 1-10 all done. Next: 1.0 (signing, tap, public repo, demo, release, MCP registry) — ask Ross.

31 tools. Ross doesn't mind what happens to any VM, and anything may be installed in them
(2026-11-27). 1.0 (signing, Homebrew tap, public repo) is approved but comes after the roadmap.
Earlier: 0.6.1 end-to-end by-hand Windows install through MCP tools only, and a fresh `claude -p`
session using the registered server, both passed.
