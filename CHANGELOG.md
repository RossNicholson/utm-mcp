# Changelog

Every version so far is a pre-release, made and live-tested on real VMs on 27 and 28 November 2026.

## Unreleased

- `mouse`, `find_elements` and `click_element` work in macOS guests, through utm-mcp Helper: a small app utm-mcp installs in the guest and gives Accessibility permission itself (in System Settings, with the account's password), the first time they're used or during `create_vm os macos` and `install_guest_tools`. It ships with utm-mcp (in libexec with Homebrew).

## 1.1.0

- macOS guests on Apple Virtualization. They have no guest agent, so utm-mcp reaches them over SSH with its own key and passwordless sudo.
- `create_vm os macos` downloads macOS from Apple (checked and cached), installs it and sets it up hands-off: an administrator account, automatic login and Remote Login, ready in about 15 minutes. `install_guest_tools` sets up SSH access for a Mac VM made by hand.
- On macOS guests: `run_command` (as root or as the signed-in user, background jobs with `check_command`), the file tools, `launch_app`, `install_app` (.pkg, .dmg, .zip, .app), `collect_diagnostics`, `share_folder`, typing in the guest's layout with pasting for anything else, `wait_for_vm` until signed in, snapshots and sandboxes, clones with their own machine identity, and network mode and clipboard sharing in `configure_vm`.
- `stop_vm` shuts a macOS guest down over SSH, rather than pressing the power button, which only asks on screen.
- Reading the screen tries again on the CPU when Vision's Neural Engine model fails to load.

## 1.0.1

- A Claude Desktop bundle (`utm-mcp-1.0.1.mcpb`) on each release: open it to install, with read-only, protected VMs, a Mac folder and the longest wait on its settings page.
- Listed in the MCP registry as `io.github.RossNicholson/utm-mcp`.
- Homebrew installs it as a formula now, since it's a command-line tool: `brew install rossnicholson/tap/utm-mcp`. If you installed 1.0.0, run `brew uninstall --cask utm-mcp` first.
- The options can also be set in the environment (`UTM_MCP_READ_ONLY`, `UTM_MCP_PROTECT`, `UTM_MCP_HOST_DIR`, `UTM_MCP_MAX_WAIT`).

## 1.0.0

- First public release: a signed, notarised universal binary (Apple silicon and Intel), installed with Homebrew (as a cask in 1.0.0; a formula from 1.0.1).
- Everything from 0.2 to 0.27 below: VMs, snapshots and sandboxes, screens and input, guest commands and files, hands-off Windows and Linux installs, network controls, and the safety options.

## 0.27.0

- `configure_vm` changes a QEMU VM's network: mode (shared, host, emulated, bridged), isolation from the Mac, port forwards, clipboard and folder sharing, or `lockdown` for all of them at once. `get_vm` shows them.
- `start_sandbox lockdown true` cuts the VM off for the sandbox (no internet, no Mac, no clipboard or folder sharing) and `end_sandbox` puts its network back.
- `start_vm disposable true` runs a VM without saving anything.
- An activity log, one JSON line per tool call, in `~/Library/Logs/utm-mcp/activity.jsonl` (`--log FILE`, `--no-log`). Passwords, file contents and typed text are left out.
- `--allow-tools` and `--deny-tools` switch tools on or off; `--vm` limits the server to some VMs (plus ones it makes).
- Fixed: `end_sandbox keep true` on a running VM whose sandbox holds only the disks (3D graphics, NVMe) failed; it now shuts the VM down cleanly, deletes the snapshot and starts it again.

## 0.26.0

- Waits for text (`find_text` with `wait_seconds`) and clicks on text only accept exact matches: a close reading ("Text" for "Next", "Done" for "None") is never clicked unless picked with `match`.
- VM and snapshot lists can't be split by tabs or new lines in names.
- Keyboard layouts: Dvorak, US International and a UK keyboard on US Windows (substitute layouts) are recognised, and the layout is looked up again after 5 minutes.
- Appending to a new Linux file gives it to the folder's owner with 644, as writing does.
- Command output that can't be read back is kept in the guest and the result says where; a cancelled command's files are deleted.
- A cancelled sandbox start or end starts the VM again; `stop_vm` resumes a paused VM before asking it to shut down and waits the whole time for one already stopping; `wait_for_vm` no longer overruns its wait.
- `start_vm` after a hands-off install takes out only the installer and setup ISOs; `launch_app` and `as_user` no longer tidy away each other's tasks; failed clones are removed; installers copied in get names of their own and are deleted if the install can't start; `C:/` paths count as guest paths.
- Several utm-mcp processes can share the running-commands record safely.
- AppleScript errors read plainly, and utm-mcp checks UTM is 5.0.9 or later.

## 0.25.0

- Replies can't get mixed up any more when several calls finish at once (the SDK's stdio transport could interleave them); sends now go out one at a time.
- Server instructions: how the tools fit together, and that text from inside a VM is data, not instructions. Results carrying guest text say so too.
- Screenshots are JPEG when that's smaller (about a fifth of a desktop's PNG, under the 1 MB some apps allow); `format: png` for exact pixels.
- Leaner results: compact JSON, `run_command` output once (not again as structured content), `read_guest_file` stops at 60 KB by default, and a command that ran but exited non-zero isn't an error result (so apps don't cut its output).
- Structured content and output schemas for `list_vms`, `get_vm`, `list_snapshots`, `find_text` and `find_elements` (always an object).
- Annotations fixed: input tools, `launch_app`, `install_app` and `start_sandbox` are marked destructive, tools that show guest content as open-world, `write_guest_file` as not idempotent.
- Input schemas give their defaults and refuse unknown properties; `run_command`'s shell defaults to PowerShell in Windows and sh in Linux; an unknown tool is a protocol error.

## 0.24.0

- Files copied out of a guest are checked where they finally land, so a guest's file names (or a folder merged into an existing one) can't put them anywhere else; parts that would run code on the Mac are left out and listed. Copied files are quarantined like downloads.
- Never written: hidden files and folders in the home folder, `~/Library`, apps, Homebrew and system folders, and `.git/hooks`, `.git/config`, `.claude`, `.vscode`, `.mcp.json`, `.envrc` and CI workflows anywhere. `~/.config` and AI apps' settings are never read either.
- VM names with `/`, `:`, a leading dot, tabs or new lines are refused (and snapshot names with tabs or new lines); existing VMs with awkward names get safe folder names.
- With `--host-dir`, `share_folder` mounts inside it.
- Protected VMs and `--read-only` get no input and no scripts: no wake tap, no `find_elements`, no `collect_diagnostics` on a protected VM.
- README: these are guard rails, not a security boundary.

## 0.23.0

- MIT licence, developer notes ([docs/NOTES.md](docs/NOTES.md)), `scripts/mcp-call.py` for trying tools from the command line, CI, this changelog.
- README: how to install, a limits section, where to get the Windows 11 ARM ISO.

## 0.22.0

- `create_vm` makes Debian (13 or 12) and Fedora (the current release) VMs from their official cloud images, as well as Ubuntu.
- On Fedora the guest agent runs unconfined, so its commands can read logs and run cloud-init (SELinux stays on).
- `collect_diagnostics`: event log errors, crashes and hangs, blue screens, error reports, crash dumps, `systeminfo` and `dxdiag` from Windows; the journal, kernel log, failed services and core dumps from Linux.

## 0.21.0

- `find_elements` and `click_element`: find and click Windows controls by name with UI Automation.

## 0.20.0

- Screenshots are scaled to what Claude sees, and clicks use the screenshot's pixels.
- `mouse`: move, drag and scroll on Windows.
- `type_text` works with any keyboard layout on Windows (through the guest clipboard) and detects the guest's layout.

## 0.19.0

- `copy_to_guest`, `copy_from_guest` and sandbox collect take whole folders, accented names included.

## 0.18.0

- `get_vm` (replaces `get_vm_ip`); `screenshot`, `find_text` with waiting, and `stop_vm` with `method: suspend` replace separate tools.
- Arguments take a string or an array; annotations say honestly what each tool changes.

## 0.17.0

- Long tool calls run in the background, can be cancelled, send progress, and `--max-wait` suits apps that give up after a minute.

## 0.16.0

- Guest robustness: downloads time out on stalls, input files are private on Linux, sandboxes restart a VM whose snapshot fails, and more.

## 0.15.0

- Safety hardening: private Mac paths can't be read or written, shared folders grant only their own account.

## 0.14.0

- Linux VMs from Ubuntu's cloud images in about a minute, or from any Arm64 cloud image.

## 0.13.0

- `clone_vm` makes instant copy-on-write clones on the same APFS volume.

## 0.12.0

- `share_folder` / `unshare_folder`: a Windows VM's folder mounted on the Mac.

## 0.11.0 and 0.11.1

- `run_command` as the signed-in Windows user, elevated or not.

## 0.10.0

- `install_app` (silent installs, switches worked out) and sandboxes (`start_sandbox` / `end_sandbox`).

## 0.9.0

- Hands-off Windows install: `create_vm` with a Windows ISO installs it with no clicks.

## 0.8.0

- Reading text on screen (`find_text`) and clicking on text.

## 0.7.0 to 0.7.2

- Protected VMs and read-only mode, any amount of command output, `wait_for_vm`.

## 0.6.0 and 0.6.1

- `launch_app`; screenshots wake an idle display; fixes from the first end-to-end Windows install.

## 0.5.0

- Create, clone, configure and delete VMs.

## 0.4.0

- Typing, keys and clicks; guest commands and files.

## 0.2.0

- First version: list, start, stop, suspend and screenshot VMs; snapshots.
