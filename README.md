# utm-mcp

An MCP server that lets AI assistants such as Claude Code drive [UTM](https://mac.getutm.app) virtual machines on your Mac.

It's a single native Swift binary with no GUI. It controls UTM through UTM's own AppleScript commands, including the screenshot, keyboard and snapshot commands added in UTM 5.0.9.

> Status: early development (0.1.0). Not released yet.

## Tools

| Tool | What it does |
|---|---|
| `list_vms` | Lists every VM with its name, UUID, status and backend |
| `start_vm` | Starts a VM, or resumes a suspended one |
| `stop_vm` | Shuts a VM down: `request` (clean, the default), `force` or `kill` |
| `suspend_vm` | Pauses a VM in memory |
| `screenshot_vm` | Returns a PNG of the VM's screen |

## Requirements

- macOS 14 or later
- UTM 5.0.9 or later
- The first time it runs, macOS asks you to let your AI app control UTM (System Settings › Privacy & Security › Automation).

## Build and try it

```sh
swift build -c release
claude mcp add utm -- "$(pwd)/.build/release/utm-mcp"
```

## Development

```sh
swift build
swift test
```

`UTMKit` holds the UTM logic and has no MCP code, so it can be tested with a fake script runner. `utm-mcp` defines the tools and runs the stdio server.
