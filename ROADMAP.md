# Roadmap

One feature at a time: build it, unit-test it, test it live on a real VM through the MCP,
commit, then move on. Order agreed with Ross on 2026-11-27.

✅ works with UTM's scripting and the guest agent today · 🟡 needs extra pieces we build or bundle
· 🔴 needs UTM itself to change

## Next up, in order

1. ✔︎ DONE 0.7.0 — ✅ **Protected VMs** — VMs named at launch (`--protect`) can be looked at but not changed:
   no stopping, restoring, deleting, typing or commands. Plus `--read-only` for everything.
2. ✔︎ DONE 0.7.1 — ✅ **Large command output** — 50 KB of stdout jammed the agent, so output now goes
   through files in the guest, read in pieces; tested up to 1 MB.
3. ✔︎ DONE 0.7.2 — ✅ **wait_for_vm** — started/stopped/paused/agent/signed_in. Also: stop_vm falls back
   to a guest-agent shutdown when Windows ignores the power button; start_vm says "already running".
4. ✔︎ DONE 0.8.0 — 🟡 **Find text on screen** — find_text, wait_for_text, click with text (lists
   matches when ambiguous). Also: launch_app reports quick exits and explorer.exe correctly.
5. ✅ 0.9.0 **Hands-off Windows install** — create_vm builds an ISO with `hdiutil`
   (UTM's guest tools + our Autounattend.xml + first-sign-in script), starts the VM and presses the
   boot key. Account, language/keyboard/time zone (the Mac's by default), no setup screens, guest
   tools; gpu_3d for the 3D driver.
6. ✅ 0.10.0 **Sandbox runs and install_app** — snapshot, install an .msi/.exe/.msix silently, run, collect
   results and logs, roll back.
7. ✅ 0.11.0 **Run as the signed-in user** with output captured (run_command as_user, elevated).
8. ✅ 0.12.0 **Shared folder** — share_folder: a VM folder shared over SMB and mounted on the Mac (UTM's own Mac-folder sharing for QEMU can't be scripted: it's a sandboxed bookmark only UTM can make from its folder picker).
9. ✅ 0.13.0 **Fast disposable copies** — clone_vm makes APFS clones by default (copy next to the original): instant, space only for changes, and independent of the original, so better than qcow2 linked clones. Cross-drive copies are full and checked against free space.
10. ✅ 0.14.0 **Linux from cloud images** — create_vm os ubuntu (24.04/22.04) or cloud_image: cached,
    checksum-checked image + cloud-init seed; 56 s from nothing, download included. Linux guest path
    tested live: run_command sh/none, input, exit codes, copies, sandbox.

## Hardening before 1.0 (from the independent review, 2026-11-27)

A. ✅ 0.15.0 **Safety** — copy_from_guest never truncates or deletes Mac files (temp + rename; collect
   keeps existing files, unique names); strict command line (unknown flags refused, --help,
   protect entries checked and pinned to UUIDs); read-only drops copy_from_guest; Mac folder
   limits (--host-dir, sensitive folders always refused); number ranges checked; PowerShell
   quoting covers curly quotes; protected VMs get no wake key or media tidy-up.
B. ✅ 0.16.0 **Guest robustness** — cut-off text decodes cleanly; share_folder refuses roots/system
   folders, grants only its account and unshare undoes it; downloads time out on stalls and
   don't share temp files; Linux input files private; no disk shrinking; sandbox restarts the VM
   if its snapshot fails; as_user tidies stale tasks and deletes only its own files; type_text
   takes whitespace; share mounts can't collide; spool registry pruned.
C. ✅ 0.17.0 **Long calls** — tool calls run off the async pool, can be cancelled, send progress, and
   --max-wait suits clients that time out after a minute.
D. ✅ 0.18.0 **Tool surface** — get_vm; clearer create_vm options; arguments as array or string
   everywhere; honest annotations; fewer overlapping tools; when-to-use guidance.
E. ✅ 0.19.0 **Folders** — copy_to_guest/copy_from_guest/end_sandbox collect take whole folders.
F. ✅ 0.20.0 **Pointer and typing** — scaled screenshots (click in screenshot pixels); scroll, drag
   and move in Windows; type via the guest clipboard (any keyboard layout).
G. ✅ 0.21.0 **Click by name** — Windows UI Automation: find and click controls by name.
H. ✅ 0.22.0 **More images and diagnostics** — Debian and Fedora cloud images; collect_diagnostics
   (crash dumps, event log, dxdiag / journal).
I. ✅ 0.23.0 **Launch housekeeping** — LICENSE, README (install, limits, ISO link), public-ready
   developer notes, CI, CHANGELOG, tests for all of the above.

## Before 1.0, second review (2026-11-28)

J. ✅ 0.24.0 **Security** — copies out re-check the final Mac path (guest names can't pick it); VM names
   that would make paths (`/`, `..`) refused; written Mac files only where they're expected
   (wider blocklist: Homebrew, git config, MCP client configs, Hammerspoon); share_folder keeps to
   --host-dir; protected and read-only VMs get no scripts or keys; guest text marked untrusted;
   README says these are guard rails.
K. ✅ 0.25.0 **Protocol** — replies can't interleave on stdout; find_elements' structured content is an
   object; server instructions; JPEG screenshots; leaner output (no duplicate text, isError only
   when it couldn't run, compact JSON); correct annotations; unknown tools are protocol errors;
   output schemas.
L. ✅ 0.26.0 **Bugs** — exact matches only in waits and clicks; tabs and new lines in names; --max-wait
   everywhere; cancelled sandboxes restart the VM; spool reads that fail keep the output; start_vm
   ejects only our ISOs; as_user tidy-up spares launch_app; keyboard variants; Linux appends 644;
   failed clones tidied; friendlier AppleScript errors; UTM version check.
M. ✅ 0.27.0 **Controls** — network mode, isolation and port forwards; clipboard and sharing switches; a
   lockdown sandbox; disposable starts; an activity log; tools switched on or off; a VM allow list.

## Later

- Performance numbers (frame rate, CPU and GPU load while an app runs).
- Click by name with Windows UI Automation; zoom/crop screenshots; screen recording; visual diff;
  paste via the guest clipboard.
- Simple guest tools: processes, services, registry, files; copy whole folders; winget/apt installs;
  one-tap Windows settings; inventory.
- Port forwarding, network modes, USB devices, display/sound, serial console, export/import, move_vm.
- Resource guard (RAM), disk tidy and compaction, auto-stop idle VMs, activity log.
- MCP progress notifications, prompts, resources; menu bar companion in the house style.
- macOS VMs on the Apple backend; ISO downloads; templates and recipes; remote debugging;
  testing across several VMs; optional OpenSSH route and persistent PowerShell sessions.
- 🔴 Scroll, drag, hover, clipboard read: need new UTM commands.

## 1.0 ✅ 2026-11-28

Signed and notarised universal binary, Homebrew cask in RossNicholson/tap, public repo, GitHub
release. Still to do: README demo (a short recording), MCP registry listing (needs an MCPB bundle).
