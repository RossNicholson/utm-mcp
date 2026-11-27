<p align="center">
  <img src="docs/icon.png" alt="utm-mcp icon: a smiling computer waving, with a second VM window behind it" width="128" height="128">
</p>

<h1 align="center">utm-mcp</h1>

<p align="center">
  <strong>Let Claude Code drive your UTM virtual machines.</strong><br>
  A small MCP server for the Mac. Ask Claude to start a VM, look at its screen, snapshot it before a risky change and roll it back after, and it does it through <a href="https://mac.getutm.app">UTM</a>'s own commands. A single native binary with no window of its own: UTM is still the app you see.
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
  <a href="#the-tools">The tools</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#build-from-source">Build</a>
</p>

---

## Install

utm-mcp isn't released yet. For now, [build it from source](#build-from-source). A Homebrew install comes with 1.0.

**Requirements:** macOS 14 Sonoma or later, and [UTM](https://mac.getutm.app) 5.0.9 or later (`brew install --cask utm`).

## Connect Claude Code

```bash
claude mcp add --scope user utm -- /path/to/utm-mcp
```

New Claude Code sessions pick it up. Then just ask: *"start my Windows VM and show me its screen"*.

The first time, macOS asks whether your terminal (or Claude app) may control UTM. Say yes. If you said no, turn it back on in **System Settings → Privacy & Security → Automation**.

Any app that speaks MCP over stdio can use it the same way: Claude Desktop, Cursor, VS Code and others. Point it at the `utm-mcp` binary.

## The tools

| Tool | What it does |
|---|---|
| `list_vms` | Every VM in UTM with its name, UUID, status (stopped, started, paused…) and backend (QEMU or Apple). |
| `start_vm` | Starts a VM, or resumes a suspended one. |
| `stop_vm` | Shuts a VM down and waits until it has stopped (up to 90 seconds by default). `request` (the default) asks the guest to shut down cleanly; `force` and `kill` stop it straight away and can lose unsaved work. Marked destructive, so your AI app asks you first. |
| `suspend_vm` | Pauses a VM in memory. `start_vm` resumes it. |
| `screenshot_vm` | Returns a PNG of the VM's screen, so Claude can see what's on it. QEMU VMs don't need their window open. |
| `list_snapshots` | A VM's snapshots, oldest first, with when each was taken, its size, and whether it holds the running machine or just the disks. |
| `create_snapshot` | Saves the VM's current state under a name, e.g. *"Before installing Visual Studio"*. |
| `restore_snapshot` | Rolls the VM back to a snapshot. Anything since that isn't in another snapshot is lost, so it's marked destructive. |
| `rename_snapshot` | Gives a snapshot a new name. |
| `overwrite_snapshot` | Replaces a snapshot with the VM's current state, keeping its name: handy for updating a "clean baseline". Destructive. |
| `delete_snapshot` | Deletes a snapshot and its data. Destructive. |

VMs and snapshots can be named by name (any capitalisation) or UUID. If a name doesn't match, the error lists the ones that do exist.

**Snapshots and 3D graphics:** UTM can't snapshot a running VM that uses GPU acceleration (for example Windows with the experimental DirectX driver). Stop it first; `create_snapshot` says so if you forget. Snapshots of a stopped VM hold only its disks, so restoring one boots the VM rather than resuming it.

**Coming next:** typing and clicking inside a VM, running commands and copying files in the guest, and creating new VMs, including Windows 11 with UTM's guest tools.

## How it works

utm-mcp talks to UTM through UTM's AppleScript dictionary, the same one `utmctl` uses, run by `/usr/bin/osascript`. VMs are addressed by UUID, so two VMs with similar names never get mixed up. It doesn't touch VM files directly, run QEMU itself or need admin rights.

When typing and clicking arrive, they'll go through UTM's own input commands rather than simulated key presses on your Mac. Key presses sent to a VM window from the Mac can arrive as held-down keys and repeat.

## Privacy

utm-mcp makes no network requests. It has no analytics or account. Screenshots are written to a temporary file, read and deleted straight away.

What it returns goes to your AI app, and from there to that app's model provider: VM names, statuses and, when asked, screenshots of the VM's screen. Don't ask for a screenshot of a VM showing something you wouldn't paste into the chat.

## Build from source

You need Swift 6.1 or later (Xcode 16.3+).

```bash
git clone https://github.com/RossNicholson/utm-mcp.git
cd utm-mcp
swift build -c release   # the binary is .build/release/utm-mcp
swift test               # unit tests, with a fake UTM; never touches your VMs
```

`UTMKit` holds everything that talks to UTM and has no MCP code, so it can be tested on its own. `utm-mcp` defines the tools and runs the server.

## Support

utm-mcp is made by [Ross Nicholson](https://rossnicholson.dev). For help, see the [support page](https://rossnicholson.dev/support) or email support@rossnicholson.dev.

If utm-mcp saves you time, you can [buy me a coffee](https://buymeacoffee.com/rossnicholson) ☕

[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Support%20Ross-F6E2A4?logo=buy-me-a-coffee&labelColor=232428)](https://buymeacoffee.com/rossnicholson)

---

## Credits

Built on the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk). Made by the developer of [BrewDock](https://github.com/RossNicholson/brewdock), [ClawdBar](https://github.com/RossNicholson/clawdbar), [Mop Up](https://github.com/RossNicholson/mop-up), [KeyBar](https://github.com/RossNicholson/keybar), [Repo Radar](https://github.com/RossNicholson/reporadar) and [MacPing](https://github.com/RossNicholson/macping).

utm-mcp isn't affiliated with or endorsed by UTM or Anthropic. Claude and Claude Code are Anthropic's trademarks.
