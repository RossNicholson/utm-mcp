<p align="center">
  <img src="docs/icon.png" alt="utm-mcp icon: a smiling computer waving, with a second VM window behind it" width="128" height="128">
</p>

<h1 align="center">utm-mcp</h1>

<p align="center">
  <strong>Let Claude Code drive your UTM virtual machines.</strong><br>
  A small MCP server for the Mac. Ask Claude to make a Windows VM from an ISO with no clicking, start it, read and click what's on its screen, type into it, run commands and copy files inside it, snapshot it before a risky change and roll it back after, and it does it through <a href="https://mac.getutm.app">UTM</a>'s own commands. A single native binary with no window of its own: UTM is still the app you see.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/status-early%20development-C3C7F6?labelColor=232428" alt="Early development">
  <img src="https://img.shields.io/badge/macOS-14%2B-F6E2A4?labelColor=232428" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-6-F6C3B4?labelColor=232428" alt="Swift 6">
  <img src="https://img.shields.io/badge/UTM-5.0.9%2B-C2E6D6?labelColor=232428" alt="UTM 5.0.9 or later">
  <img src="https://img.shields.io/badge/MCP-stdio-DCD2F0?labelColor=232428" alt="MCP over stdio">
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#connect-claude-code">Connect Claude Code</a> ·
  <a href="#a-windows-vm-from-nothing">A Windows VM from nothing</a> ·
  <a href="#the-tools">The tools</a> ·
  <a href="#limits">Limits</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#build-from-source">Build</a>
</p>

---

## Install

**Requirements:** macOS 14 Sonoma or later, [UTM](https://mac.getutm.app) 5.0.9 or later (`brew install --cask utm`), and Swift 6.1 or later (Xcode 16.3+, or its Command Line Tools) to build it.

```bash
git clone https://github.com/RossNicholson/utm-mcp.git
cd utm-mcp
make release   # the binary is .build/release/utm-mcp
```

A Homebrew install comes with 1.0. What's changed in each version is in [CHANGELOG.md](CHANGELOG.md).

## Connect Claude Code

In the `utm-mcp` folder:

```bash
claude mcp add --scope user utm -- "$PWD/.build/release/utm-mcp"
```

New Claude Code sessions pick it up. Then just ask: *"start my Windows VM and show me its screen"*.

**Protecting a VM.** Add `--protect "VM name"` (or its UUID, repeatable) after the binary and Claude can look at that VM — screenshots, text on its screen, its snapshots, reading and copying files out — and start, snapshot or clone it, but can't stop, restore, delete, reconfigure, type into, click in or run anything in it (not even utm-mcp's own scripts, and no key tap to wake its screen). `--read-only` limits every VM to looking, and copies nothing onto your Mac. A name given to `--protect` is pinned to that VM's UUID when utm-mcp first sees it, so renaming the VM in UTM doesn't drop the protection; a name that matches no VM is reported. Claude can't change these: they're set where the server is started, and a mistyped option stops the server from starting rather than running unprotected (`utm-mcp --help` lists them).

**Mac files.** Tools that read or write files on your Mac never touch private places: `~/.ssh`, keychains, cloud and GitHub credentials, `~/.config`, browser data, mail and messages, and AI apps' settings. Nothing is ever written to a hidden file or folder in your home folder (`.zshrc`, `.gitconfig`, `.hammerspoon`…), anywhere in `~/Library`, apps, Homebrew or system folders, or to the parts of a project that run code (`.git/hooks`, `.git/config`, `.claude`, `.vscode`, `.mcp.json`, `.envrc`, CI workflows). Each file copied out of a guest is checked where it finally lands, so a guest's file names can't steer it anywhere else, and it's quarantined like a download, so macOS checks it before it can run. `--host-dir FOLDER` (repeatable) narrows it further: Mac paths must then be inside one of those folders, and `share_folder` mounts there too.

**Guard rails, not a security boundary.** Text on a VM's screen, in its files or in command output can try to talk an AI into things. These limits make the obvious mistakes impossible, but a guest can still show Claude anything, and Claude acts on your Mac with your permissions. Keep untrusted software in VMs you'd be happy to delete, and use `--protect`, `--read-only` and `--host-dir` for the rest.

```bash
claude mcp add --scope user utm -- "$PWD/.build/release/utm-mcp" --protect "Windows 11 Dev"
```

The first time, macOS asks whether your terminal (or Claude app) may control UTM. Say yes. If you said no, turn it back on in **System Settings → Privacy & Security → Automation**.

Any app that speaks MCP over stdio can use it the same way: Claude Desktop, Cursor, VS Code and others. Point it at the `utm-mcp` binary.

**Long calls.** Some tools can take minutes (installing Windows, waiting for a VM, running an installer). Claude Code waits for them. Claude Desktop and Cursor give up on a tool after about a minute, so for those add `--max-wait 50`: every call then returns within about 50 seconds, and a job that's still going says how to carry on (`wait_for_vm` again, or `check_command` with a pid, which for `install_app` gives the full install report). utm-mcp also sends progress notes every 10 seconds to apps that ask for them, and stops what a call is doing when the app cancels it.

## A Windows VM from nothing

With a Windows 11 ARM ISO on your Mac ([free from Microsoft](https://www.microsoft.com/software-download/windows11arm64): choose *Windows 11 (multi-edition ISO for Arm64)*), one request is enough:

> *"Make a Windows 11 VM called Test Box on my external drive from ~/Downloads/Win11_arm64.iso and tell me when it's ready."*

Claude calls `create_vm` with `start: true`, then `wait_for_vm` until `agent`. In between, nobody clicks anything:

1. utm-mcp builds a small setup disk next to the VM: UTM's guest tools plus an answer file and a first-sign-in script.
2. It starts the VM and presses the "boot from CD" key for you.
3. Windows installs by itself (about 15–30 minutes): edition, disk, licence, language, keyboard, time zone, account (`dev`, no password, unless you ask for others) and every setup screen are answered.
4. At first sign-in the script installs UTM's guest tools, turns display sleep off and logs to `C:\Windows\Temp\utm-mcp-setup.log`.
5. When the guest agent answers, `wait_for_vm` returns, and `run_command`, the file tools and `launch_app` all work.
6. The next time utm-mcp starts the VM, it takes the installer ISOs out first, so the VM boots straight into Windows.

Language, keyboard and time zone follow your Mac unless you say otherwise (`locale`, `keyboard`, `time_zone`). `unattended: false` gives the by-hand install instead.

## A Linux VM in a minute

> *"Make me an Ubuntu VM called Build Box with git and build-essential."*

`create_vm` with `os: ubuntu`, `debian` or `fedora` downloads that distribution's official Arm64 cloud image once (Ubuntu 24.04 or 22.04, Debian 13 or 12, the current Fedora; checked against the published SHA256SUMS, SHA512SUMS or CHECKSUM file and cached in `~/Library/Caches/utm-mcp`, or `$UTM_MCP_CACHE`), makes the VM from it and boots it. On first boot cloud-init sets up a user (`dev`, sudo without a password, signed in on the VM's screen unless you give a password), your Mac's SSH public keys, the hostname, any `packages` you list, and the QEMU guest agent. `create_vm` returns when all that's done: 56 seconds from nothing on our test, download included (Debian 31 seconds and Fedora 37 seconds once the image was cached). On Fedora, SELinux stays on, but the guest agent runs unconfined, like a root shell, so its commands can read logs and run cloud-init. Then `run_command` with `shell: sh` and the file tools work, and so do sandboxes and clones.

`cloud_image` takes any other Arm64 cloud image from your Mac instead. The small setup disk is taken out the next time utm-mcp starts the VM.

## The tools

38 tools. Every one is marked read-only or destructive, so your AI app knows which to ask you about first.

| Tool | What it does |
|---|---|
| `list_vms` | Every VM in UTM with its name, UUID, status (stopped, started, paused…) and backend (QEMU or Apple), and which are protected. |
| `get_vm` | Everything about one VM: status, guest OS and the shell to use, CPU, memory, disks and their sizes, what's in its CD/USB drives, network, bundle path, whether its guest agent answers and its IP addresses, snapshots, an open sandbox, a shared folder, and whether it's protected. |
| `start_vm` | Starts a VM, or resumes a suspended one. Says so if it's already running. |
| `stop_vm` | Shuts a VM down: a power-button request by default (sent twice, since an idle Windows often ignores the first, then through the guest agent if the guest ignores the button altogether), or `force` / `kill`, which stop it straight away and can lose unsaved work. Waits until it has stopped (up to 90 seconds by default). Marked destructive, so your AI app asks you first. `method: suspend` pauses it in memory instead, and `start_vm` resumes it. |
| `wait_for_vm` | Waits until a VM is `started`, `stopped` or `paused`, its guest agent answers (`agent`, with its IP addresses), or someone is signed in to Windows (`signed_in`). |
| `screenshot` | Returns a PNG of the VM's screen, so Claude can see what's on it. QEMU VMs don't need their window open. Big screens are scaled down to what Claude sees without resizing it again (at most 1280 pixels across and about 1.15 megapixels), so the point Claude picks is the point that gets clicked: `click`, `mouse` and `find_text` all use the screenshot's pixels. It taps Ctrl first, because when a guest turns its display off for being idle, UTM keeps returning the last picture from before. |
| `find_text` | Reads the text on the VM's screen with the Mac's own text recognition (Vision, offline) and says where it is, in the pixels `click` uses. Finds one phrase, or lists everything. With `wait_seconds` it waits until the words appear (an installer's "Finish"), or with `gone` until they disappear. If small text is misread by a letter or two, close matches come back marked `approximate`. |
| `list_snapshots` | A VM's snapshots, oldest first, with when each was taken, its size, and whether it holds the running machine or just the disks. |
| `create_snapshot` | Saves the VM's current state under a name, e.g. *"Before installing Visual Studio"*. |
| `restore_snapshot` | Rolls the VM back to a snapshot. Anything since that isn't in another snapshot is lost, so it's marked destructive. |
| `rename_snapshot` | Gives a snapshot a new name. |
| `overwrite_snapshot` | Replaces a snapshot with the VM's current state, keeping its name: handy for updating a "clean baseline". Destructive. |
| `delete_snapshot` | Deletes a snapshot and its data. Destructive. |
| `type_text` | Types text into whatever has focus in the VM. It presses the keys for the guest's own keyboard layout (read from Windows, or set `layout` to `us` or `gb`), so every symbol comes out right whatever your Mac's layout is. In Windows, text those keys can't type (accents, emoji, other scripts) or an unknown layout is pasted instead, through the guest's clipboard and Ctrl+V. |
| `press_keys` | Presses keys and combinations in order: `win+r`, `ctrl+shift+esc`, `alt+f4`, `f5`, `down`, `enter`… |
| `click` | Clicks (or double-clicks, or right-clicks) at a point, in the pixels of `screenshot`'s image, or on text: `"text": "Install"` finds the words on screen and clicks them. If they appear more than once it lists them so Claude can pick one. |
| `mouse` | Windows: moves the pointer (to hover), drags (windows, sliders, selecting text, drag and drop) or scrolls the wheel, at a point or on words on screen, using Windows' own input in the signed-in user's session. |
| `find_elements` / `click_element` | Windows: finds controls by name with Windows UI Automation (what screen readers see), so buttons, fields, menu items and icons with no visible text can be found reliably, with their positions. `click_element` clicks one like a person would, or presses it without the mouse (`invoke`), focuses it, or fills a text field directly (`set_value`, any characters). |
| `run_command` | Runs a command inside the VM with PowerShell, cmd, `sh` or directly, and returns the exit code and output. On Windows it runs as SYSTEM by default, or with `as_user` as the person signed in to the desktop (their settings and profile, and any windows appear on their screen), with `elevated` for admin rights without a UAC prompt. Any amount of output is fine; past 60 KB it says where the full output is in the VM. Long jobs hand back a pid for `check_command`. |
| `check_command` | Gets the result of a command that was still running, even after utm-mcp has restarted. |
| `read_guest_file` / `write_guest_file` | Reads or writes a text file inside the VM (UTF-8). |
| `copy_to_guest` / `copy_from_guest` | Copies any file or whole folder between your Mac and the VM: an installer in, a log or a build folder out. Folders travel as one archive (Windows 10 and 11 have `tar.exe`), so thousands of small files are fine, and accented names stay as they were. Private Mac folders such as `~/.ssh` are never copied in, and links in a guest folder are never recreated on the Mac. |
| `collect_diagnostics` | Gathers what went wrong in a guest into a folder on your Mac, with a short summary: after a crash, a failed install or a misbehaving game. Windows: the event logs' errors and warnings, which programs crashed or hung (module and exception code), blue screens, Windows Error Reporting reports, crash dumps up to 1 GB, `systeminfo` and `dxdiag` (graphics driver and DirectX). Linux: the journal, kernel log, failed services, core dumps and cloud-init's log. From the last 24 hours, or as many as you say. |
| `install_app` | Windows: installs an app silently from a file on your Mac or in the VM, with no windows to click through. It works out the silent switches for `.msi`, `.msix` and Inno Setup, NSIS and WiX Burn installers, and reports what Windows now lists as installed (name, version, publisher, folder, uninstall command), what the exit code means and, if it failed, the relevant part of the installer's log. |
| `start_sandbox` / `end_sandbox` | Try anything and throw it away: `start_sandbox` snapshots the VM, `end_sandbox` rolls it back to exactly that point (or keeps the changes) and deletes the snapshot. `end_sandbox` can copy files and folders out to your Mac first, so logs survive the rollback. Windows VMs (NVMe disk, GPU acceleration) can't be snapshotted while running, so they're restarted for it, which takes under a minute. |
| `share_folder` / `unshare_folder` | Windows: shares a folder in the VM (`C:\Shared` by default) and mounts it on your Mac, in `/Volumes` under the VM's name, so big files move both ways at disk speed and show in Finder. |
| `launch_app` | Windows: opens a program on the signed-in user's desktop, where you can see it and Claude can drive it. Use it to start the app you're testing. Says whether it started, exited straight away (with its exit code) or couldn't be found. |
| `create_vm` | `os: ubuntu`, `debian` or `fedora` makes a ready-to-use Linux VM from the distribution's official Arm cloud image in about a minute, no installer: see below. Otherwise it makes a new VM ready to install from an ISO, in UTM's storage or a folder you choose (an external drive, say). `windows11` sets it up like UTM's own Windows wizard: TPM 2.0, UEFI, NVMe disk, 3D-capable display. **With a Windows ISO it installs hands-off:** a small setup disk holds an answer file that creates the account (`dev`, no password, unless you say otherwise), sets the language, keyboard and time zone (your Mac's unless you say otherwise) and skips every setup screen, then installs UTM's guest tools at first sign-in. With `start: true` it also starts the VM and presses the boot key, so `create_vm` then `wait_for_vm` until `agent` gives a ready Windows VM with no clicks. `gpu_3d` installs UTM's experimental 3D (DirectX) driver as well; `unattended: false` gives the by-hand install. |
| `clone_vm` | Copies a stopped VM, disks and snapshots included, with its own UUID and MAC address. By default the copy goes next to the original, which on APFS is an instant clone: a 40 GB Windows VM copies in under 2 seconds and only uses space for what changes in the copy, so throwaway copies are cheap. A folder on another drive means a full copy, checked against free space first. |
| `configure_vm` | Changes a stopped VM's name, memory, CPU cores or notes, or grows its disk. |
| `set_iso` | Puts an ISO in a stopped VM's CD/USB drive. |
| `install_guest_tools` | Mounts UTM's Windows guest tools in the VM, downloading the latest first if needed. |
| `delete_vm` | Deletes a stopped VM and all its files. Destructive. |

Snapshots, VM settings and the file tools are all within reach of one chat: *"make a Windows 11 VM on my external drive, install it, then install my app's MSI and tell me if it starts"*, or *"in a sandbox on my Windows VM, install this build of my app, check it starts, bring me its log, then roll back"*.

VMs and snapshots can be named by name (any capitalisation) or UUID. If a name doesn't match, the error lists the ones that do exist.

**Snapshots and 3D graphics:** UTM can't snapshot a running VM that uses GPU acceleration (for example Windows with the experimental DirectX driver). Stop it first; `create_snapshot` says so if you forget. Snapshots of a stopped VM hold only its disks, so restoring one boots the VM rather than resuming it.

The guest tools (`run_command` to `launch_app`, and `get_vm`'s IP addresses) need the VM running with a guest agent: UTM's guest tools on Windows, `qemu-guest-agent` on Linux. On Windows, commands run as SYSTEM in the background unless you ask for `as_user`, which runs them as the signed-in user through a one-off scheduled task in their session, with no console window, and still returns the output.

## Limits

- **Tested on Apple silicon** with Windows 11 ARM, Ubuntu 24.04 and 22.04, Debian 13 and Fedora 45 guests on UTM's QEMU backend. Cloud images are Arm64 ones.
- **VMs on UTM's Apple Virtualization backend** (macOS guests, for example) have no guest agent, so commands, files and the other tools that work inside a guest don't work in them. Listing, starting, stopping and screenshots haven't been tested on them.
- **Windows only:** `mouse`, `find_elements` / `click_element`, `install_app`, `share_folder`, `launch_app`, `run_command`'s `as_user` and `elevated`, `type_text`'s `paste`, and the hands-off install. `collect_diagnostics` works on Windows and Linux.
- **Keyboard layouts:** `type_text` types key by key for US and UK layouts. On Windows other layouts go through the guest's clipboard, which works for any characters; on Linux only US and UK layouts type correctly.
- **Snapshots:** UTM can't snapshot a running VM with 3D graphics or an NVMe disk (all of `create_vm`'s Windows VMs), so those are stopped first.
- **Shared folders** go from the VM to the Mac (an SMB share in Windows), because UTM's own shared folders can only be set up in its window.
- utm-mcp runs on the Mac you use UTM on, over stdio. It has no network server of its own.

Why each of these is so, and much more about UTM's behaviour, is in [docs/NOTES.md](docs/NOTES.md).

## How it works

utm-mcp talks to UTM through UTM's AppleScript dictionary, the same one `utmctl` uses, run by `/usr/bin/osascript`. VMs are addressed by UUID, so two VMs with similar names never get mixed up. It doesn't touch VM files directly, run QEMU itself or need admin rights.

Typing and clicking go through UTM's own input commands, never simulated key presses on your Mac (those can arrive in a VM as held-down keys and repeat). Text is turned into PC key codes for the guest's keyboard layout by utm-mcp itself, because UTM's own typing command uses your Mac's layout, and on a British Mac typing into a British Windows VM that swaps `"` and `@`.

Files go in and out in small pieces. One guest-agent read much bigger than 16 KB, or a command printing more than about 20 KB, stops the Windows guest agent answering until the VM restarts. So utm-mcp never asks for one: a command's output goes to a file in the VM, which is read back in 12 KB pieces and then deleted.

Text on screen is read with Apple's Vision framework on your Mac. The screenshot is enlarged first, because Windows' small interface text reads better that way.

The hands-off Windows install uses an `Autounattend.xml` answer file, the standard Windows way of answering Setup. utm-mcp writes it, puts it on a small ISO made with `hdiutil` together with UTM's guest tools, and inserts that in the VM's second drive. The ISO stays in the VM's folder and goes when the VM is deleted.

## Privacy

utm-mcp makes no network requests, except to cloud-images.ubuntu.com, cloud.debian.org or download.fedoraproject.org when you ask for an Ubuntu, Debian or Fedora VM (for the image and its checksums). It has no analytics or account. (UTM downloads its own guest tools the first time a Windows VM needs them.) Screenshots are written to a temporary file, read and deleted straight away, and text on screen is read on your Mac, not by an online service. Files only move between your Mac and a VM when you ask for it.

`share_folder` uses Windows' own file sharing: a hidden local account in the VM with a new random password each time and access to that folder only (whole drives, system folders and user profiles are refused), a firewall rule that only lets in your Mac's side of the VM network, and macOS's own network-drive mounting, so the password is never on a command line or stored. `unshare_folder` removes all of it again.

If you give a hands-off Windows install a password, it's stored in plain text in the answer file on the setup ISO in the VM's folder, which is how Windows Setup needs it. The same goes for an Ubuntu VM's password on its cloud-init setup disk, which is removed after first boot. The default is no password.

What it returns goes to your AI app, and from there to that app's model provider: VM names, statuses and, when asked, screenshots, command output and file contents from inside the VM. Don't ask for any of those from a VM holding something you wouldn't paste into the chat.

## Build from source

You need Swift 6.1 or later (Xcode 16.3+).

```bash
git clone https://github.com/RossNicholson/utm-mcp.git
cd utm-mcp
swift build -c release   # the binary is .build/release/utm-mcp
swift test               # unit tests, with a fake UTM; never touches your VMs
```

`UTMKit` holds everything that talks to UTM and has no MCP code, so it can be tested on its own. `utm-mcp` defines the tools and runs the server. [docs/NOTES.md](docs/NOTES.md) has the layout, how to try a change on real VMs (`scripts/mcp-call.py`) and what UTM does that isn't documented. utm-mcp is MIT-licensed ([LICENSE](LICENSE)).

## Support

utm-mcp is made by [Ross Nicholson](https://rossnicholson.dev). For help, see the [support page](https://rossnicholson.dev/support) or email support@rossnicholson.dev.

If utm-mcp saves you time, you can [buy me a coffee](https://buymeacoffee.com/rossnicholson) ☕

[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Support%20Ross-F6E2A4?logo=buy-me-a-coffee&labelColor=232428)](https://buymeacoffee.com/rossnicholson)

---

## Credits

Built on the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk). Made by the developer of [BrewDock](https://github.com/RossNicholson/brewdock), [ClawdBar](https://github.com/RossNicholson/clawdbar), [Mop Up](https://github.com/RossNicholson/mop-up), [KeyBar](https://github.com/RossNicholson/keybar), [Repo Radar](https://github.com/RossNicholson/reporadar) and [MacPing](https://github.com/RossNicholson/macping).

utm-mcp isn't affiliated with or endorsed by UTM or Anthropic. Claude and Claude Code are Anthropic's trademarks.
