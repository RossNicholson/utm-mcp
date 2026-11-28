# Developer notes

How utm-mcp is put together, how to test a change, and what UTM, QEMU and the guests do that
isn't written down anywhere else. Most of the second half was found by running it against real
VMs, and each point explains a piece of code that would otherwise look odd.

## Layout

utm-mcp is a Swift package with two targets:

- **`UTMKit`**: everything that talks to UTM, the guests and the Mac. No MCP code. Unit-tested
  with a fake `ScriptRunner`, so the tests never touch a real VM.
- **`utm-mcp`** (`Sources/utm-mcp/main.swift`): the MCP server. It defines the tools, checks
  their arguments and turns `UTMKit` results into text and structured content.

| File | What's in it |
|---|---|
| `UTM.swift`, `ScriptRunner.swift` | Finding VMs, running AppleScript through `/usr/bin/osascript`. |
| `CallContext.swift` | Per-call state: cancelling a call stops its processes and waits. |
| `Policy.swift` | `--protect`, `--read-only`, `--host-dir`, `--max-wait`, and the private Mac paths. |
| `VMManagement.swift`, `CloneSpace.swift`, `VMDetails.swift` | Create, clone, configure, delete; APFS clones; `get_vm`. |
| `Unattend.swift` | The hands-off Windows install: answer file, setup ISO, boot key. |
| `CloudImage.swift` | Ubuntu, Debian and Fedora cloud images, cloud-init seed disk. |
| `Guest.swift`, `Spool.swift`, `UserRun.swift` | Running commands (output through guest files), as SYSTEM or as the signed-in user. |
| `Folders.swift` | Copying folders in and out as one tar archive. |
| `Keyboard.swift`, `Pointer.swift` | Typing with guest scan codes, clicks, the Windows mouse helper, screenshot scaling. |
| `ScreenText.swift` | Reading text on screen with Vision. |
| `UIAutomation.swift` | Windows UI Automation: find and click controls by name. |
| `Install.swift`, `Sandbox.swift`, `Snapshots.swift`, `Share.swift`, `Waiting.swift`, `Diagnostics.swift` | The tools of the same names. |

## Build and test

```bash
make build      # debug build
make test       # unit tests (Swift Testing)
make release    # .build/release/utm-mcp
```

The unit tests never touch a VM. The Vision and `hdiutil` tests do run for real, with the
fixture `Tests/UTMKitTests/Fixtures/winver.png`.

To try a change on real VMs, call the tools straight from the command line:

```bash
scripts/mcp-call.py .build/debug/utm-mcp '[["list_vms", {}], ["get_vm", {"vm": "Test"}]]'
```

Each run starts a new server, so its first `find_text` pays Vision's cold start (see below).
Set `UTM_MCP_CACHE` if the cloud image cache shouldn't go in `~/Library/Caches/utm-mcp`.

## MCP

- The SDK's `StdioTransport.send` awaits (sleeps) when the pipe is full, and the actor lets another
  send start meanwhile, so two big replies could be written into each other. `SerialTransport` in
  `main.swift` chains sends so each waits for the one before.
- Screenshots go out as JPEG (quality 0.8) when that's smaller than the PNG: a 1238×929 desktop is
  about 150 KB against 680 KB. Claude Desktop is reported to refuse results over 1 MB.
- Input schemas get a JSON Schema `default` from "Defaults to X." in a property's description
  (`schema()`), so keep that wording when the default is one fixed value.

## UTM's AppleScript

- `duplicate` makes the copy but returns nothing: find the copy by name.
- `update configuration` with a `drives` list removes any drive not listed by `id`.
- What's in a removable drive (an ISO) is kept in UTM's registry, not the bundle: after a move or
  clone, insert it again. There's no eject and `source: missing value` is refused; a removable
  drive record with no id (`{removable:true, interface:...}`) makes a new, empty drive.
- Removable drives can't be VirtIO ("Device ... is not removable").
- Reading drives: `set c to configuration of vm` first, then `repeat with d in drives of c`.
  `drives of configuration of vm` in one go fails.
- `make new virtual machine` removes displays and sound unless the record gives them.
- `import` copies into UTM's storage; `open -a UTM x.utm` registers a bundle where it is.
  Moving a VM is export, delete, open, which is what UTM's own Move does.
- **UTM deletes any file in a bundle's `Data/` that no drive uses whenever it saves the
  settings.** The Windows setup ISO lives in the bundle's top folder for that reason.
- `pull` needs the Mac file to exist already.
- `get result` frees a guest process once it has exited: asking again gives
  "PID … does not exist".
- `input keystroke` maps text with the **Mac's** keyboard layout. utm-mcp sends scan codes for
  the guest's layout instead (`input scan code`; extended keys are 0xE0xx, release is
  code | 0x80).
- Shared folders for QEMU VMs can't be scripted: AppleScript only sets the share mode, and the
  folder is a sandboxed bookmark only UTM's own picker makes. So `share_folder` goes the other way:
  an SMB share in the VM, mounted on the Mac (`NetFSMountURLSync`, no password on a command line).
  Mounts are found with `getmntinfo`; `volumeURLForRemounting` is nil for them.
- A running VM with GPU acceleration, or with an NVMe disk, can't be snapshotted ("Suspend is not
  supported…"). Sandboxes stop the VM, snapshot it and start it again.
- `make new virtual machine` takes `{interface:VirtIO, source:POSIX file img}` and copies the
  image into `Data/`. Imported drives report no size; set one with `update configuration` to grow.
- `nd` is a reserved word in UTM's dictionary.

## The guest agent

- **A guest-agent read much over 16 KB in one call hangs the Windows guest agent** until the VM
  restarts ("Timed out waiting for RPC"). Files move in 12 KB pieces (`UTM.chunkSize`, a multiple
  of 3 so base64 pieces join). UTM's own push and pull use 4 KB pieces and are fine.
- **Command output is limited the same way**: 20 KB came back, 50 KB jammed the agent. So
  `run_command` always sends output to files in the guest (`GuestSpool`) and reads them in pieces.
  Over 60 KB the files are kept and the result names them. Running commands are recorded in
  `~/Library/Caches/utm-mcp/running-commands.json`, so `check_command` works after a restart.
- Windows refuses command lines over 32,767 characters. Inline PowerShell is base64'd twice
  (about 7 characters per character), so scripts over 1,500 bytes run from a `.ps1` written to
  the guest (UTF-8 with a BOM, or PowerShell 5.1 reads it as ANSI).
- Guest commands on Windows run as SYSTEM in session 0: no visible windows, no user registry.
  `as_user` and `launch_app` use a one-off interactive scheduled task for the signed-in user,
  writing their files to that user's own Temp folder (`C:\Windows\Temp` isn't readable by users),
  run headless with `conhost.exe --headless`.
- The Linux guest agent creates files as root with mode 666; new files are handed to the folder's
  owner with 644.
- **Fedora**: SELinux confines the guest agent (`virt_qemu_ga_t`) and every command it runs:
  `getenforce`, `cloud-init` and `journalctl` all fail with "Permission denied". The
  `virt_qemu_ga_*` booleans don't cover guest-exec, and a systemd `SELinuxContext=` override makes
  the service fail with 203/EXEC. Relabelling `/usr/bin/qemu-ga` as `bin_t` makes systemd run it
  as `unconfined_service_t`, with SELinux still enforcing. The image has no `semanage`, so a
  drop-in relabels it each time the agent starts. Until cloud-init has done that, the agent can't
  run `cloud-init status`, so `waitForCloudInit` keeps asking, and the agent restarting makes one
  call fail.

## PowerShell and text encodings

- `$input` is empty with `-EncodedCommand`; stdin is read with `[Console]::In.ReadToEnd()`.
- Stdin is decoded in the OEM code page unless `[Console]::InputEncoding` is set to UTF-8, which
  all three PowerShell setups (inline, script file, as_user) now do.
- PowerShell without a console writes errors as CLIXML on stderr, sometimes mixed with plain
  lines; `plainCLIXML` keeps both.
- `cmd` reads its code page when it starts: `chcp 65001 & echo é` on one line still writes OEM
  bytes. The runners set `[Console]::OutputEncoding` to UTF-8 before starting the child instead.
- Swift string literals turn `\r\n` in an embedded PowerShell regex into real line breaks; write
  `\\r\\n` (a broken script then fails before its first line runs).

## Folder copies and tar

- macOS's `bsdtar` stores accented names decomposed (NFD), which other systems don't treat as the
  same names, except in `--format ustar`. But ustar silently skips paths over 255 characters
  (a warning, exit 0).
- Windows' `tar.exe` reads ustar names in the console's code page; only pax says they're UTF-8.
- So Linux gets ustar, falling back to the default format when tar warns, and Windows gets pax
  plus a PowerShell pass that recomposes names (NFC).
- Copies out are unpacked out of sight first, links are deleted (nothing from a guest may point
  elsewhere on the Mac), then moved or merged with `ditto`.

## Screen, keyboard and mouse

- Screenshots are scaled to what Claude sees without resizing again (at most 1280 pixels across
  and about 1.15 megapixels, so 1400×1050 becomes 1238×929). Clicks, `find_text`, the mouse
  tool and UI Automation all use those pixels and are converted back per VM (`ScreenSizes`).
- The VM's display can resize itself (1024×768 to 1400×1050): always use the latest size.
- An idle Windows guest (display off after 5 minutes) ignores the first ACPI shutdown request, and
  UTM's capture returns the last frame from before the display went dark. `stop_vm` asks twice
  and `screenshot` taps Ctrl first.
- Windows sometimes ignores the power button altogether, even awake: `stop_vm` then runs
  `shutdown.exe /s /t 0` through the guest agent.
- Windows won't let a `launch_app` window take focus: click it before typing.
- The guest's keyboard layout is read as SYSTEM from
  `HKEY_USERS\<explorer's owner SID>\Keyboard Layout\Preload` (`00000809` gb, `00000409` us).
  Other layouts type through the guest clipboard.
- Vision text recognition: the screenshot is enlarged 2× for small UI text, and the languages are
  set to Latin ones (automatic detection read "OK" as Cyrillic, which `latinised` still undoes).
  Light text on photos misreads; dialogs read well. The first recognition in a process takes about
  30 seconds (the model loads), then under a second, so the server warms Vision up at launch.
- UI Automation runs in an as_user PowerShell made DPI-aware (`SetProcessDPIAware`); clicks are
  done with UTM's own mouse at the element's centre.

## Windows install

- UTM's guest tools ISO has its own `Autounattend.xml`, but its first-logon step runs a fixed
  `E:\utm-guest-tools.exe`, so on VMs where the drive letter differs the tools never install.
  `create_vm` builds its own ISO: guest tools, our answer file and a first-logon script that finds
  its own drive. `/S` installs silently with the display-only driver; the installer has no switch
  for 3D, so `gpu_3d` adds `viogpu3d` with `pnputil`.
- Don't press the boot key blindly for a fixed time: Setup can load within the window and Enter
  then hits its Cancel button. The key is pressed only while "Press any key to boot from CD or
  DVD" is on screen, and Vision is warmed up first (a cold start is longer than the prompt). If
  the firmware falls back to the UEFI shell anyway, the VM is restarted and watched once more.
- Display `virtio-gpu-pci` (no ramfb) hangs Windows ARM at the firmware's "Start boot option";
  `create_vm` uses `virtio-ramfb-gl`.
- Setup's (OOBE) lists ignore typing; this build offers a local account straight away.
- Shutdown can take many minutes when Windows installs updates on the way down; never force it.
- `launch_app`: `explorer.exe` exits 1 after handing over (normal), and Windows 11's
  `notepad.exe` exits 0 at once while the Store app stays open, so the task is watched for 3
  seconds before it counts as started.

## Cloud images

- The cloud-init seed must be a fixed VirtIO disk: on a removable USB drive cloud-init never
  found it. It's removed the next time utm-mcp starts the VM; `cloud-init status` then says
  "disabled", which is expected.
- Fedora's current release is found by probing `download.fedoraproject.org` from the expected
  number downward; with no network the newest cached image is used.

## Clones

- `clone_vm` puts the copy on the same volume by default, so UTM's export is an APFS clone
  (`clonefile`): a 40 GB VM in under 2 seconds, taking no space until it changes. Same volume is
  checked with `statfs` (`f_fsid` and "apfs"); other drives get a full copy after a free-space
  check. A Windows clone keeps the original's computer name.

## Network and sharing

- `update configuration` with `network interfaces:{{index:0, …}}` changes the first card and keeps
  its MAC address. Port forwards only take effect on the emulated network (QEMU's user network:
  guest 10.0.2.x-style addresses, the Mac reaches it only through forwards).
- Host mode with `isolate from host` gives the guest 192.168.128.x with itself as the gateway: no
  internet and no route to the Mac (checked with an HTTP server on the Mac). The guest agent uses
  a serial channel, so commands, files and screenshots keep working.
- Clipboard sharing and UTM's directory share mode aren't in the AppleScript dictionary:
  utm-mcp edits `Sharing` in config.plist, then `reload configuration`.
- `start vm saving false` runs a VM without writing to its disks; changes are gone when it stops.
- A lockdown sandbox saves the VM's settings in `utm-mcp-sandbox-network.json` in its bundle, and
  end_sandbox (keep or roll back) restores them, restarting the VM if it has to.

## macOS guests (Apple Virtualization)

All seen live on UTM 5.0.9, macOS 27.2 host and guest.

- **No guest agent.** UTM's `execute`, `open file` and friends are QEMU-only. Apple's framework has virtio sockets, but only the process that owns the `VZVirtualMachine` (UTM) can open them. So utm-mcp uses SSH: its own ed25519 key in `~/Library/Application Support/utm-mcp/ssh` (`UTM_MCP_SSH_DIR`), passwordless sudo through `/etc/sudoers.d/utm-mcp` (checked with `visudo -cf`), and per-VM `utm-mcp-ssh.json` (mode 600) and `utm-mcp-known_hosts` in the bundle. The first connection, with the account's password, gets it from `SSH_ASKPASS` (a one-off script reading a private file) with `SSH_ASKPASS_REQUIRE=force`, so it's never on a command line.
- **Finding the guest:** its MAC address from config.plist, looked up in `/var/db/dhcpd_leases` (newest lease first), then `arp -an`. A failed ssh is told apart from a stopped VM by asking UTM for its status.
- **Commands** run detached in `/var/tmp/utm-mcp/<pid>/` (`cmd`, `in`, `out`, `err`, `code`), so long jobs survive the SSH connection and `check_command` works as in Windows. The script travels as base64 in `$4`: reading a length-prefixed script from stdin with `head -c` could eat the command's own input. Output comes back base64 with `tr -d '\n'`. `LANG=en_US.UTF-8` is exported, or text comes out as MacRoman. `as_user` is `launchctl asuser <uid> sudo -u <user> -H`.
- **Installing:** `create_vm` with `macRecoveryIpsw` only uses an IPSW when the VM is made in UTM's own storage; after a move UTM ignored it and downloaded 25 GB itself. So it's made there, `install vm` (poll `query install`), then moved. UTM also copies the IPSW into its container's Caches (24 GB on the internal drive) and leaves it there, so utm-mcp deletes that copy after the install.
- **Unattended setup:** `start vm provisioning {full name, username, password, automatic login, remote login}` only takes on the first start, so utm-mcp keeps the setup in `utm-mcp-macos-setup.json` in the bundle until that start has happened, and `start_vm` runs it if `create_vm` couldn't. About 2 minutes from start to SSH.
- **Two at once:** a third macOS VM won't start ("The number of virtual machines exceeds the limit"). Checked before the install, not after.
- **Window:** closing a macOS VM's UTM window pauses and stops it. Minimised, screenshots and keys still work.
- **Shutting down:** the power button only asks on screen ("Are you sure you want to shut down…"), so `stop_vm` request runs `shutdown -h now` over SSH first.
- **Snapshots** need the VM stopped ("must be stopped for this snapshot operation"); sandboxes stop, snapshot and restart. Disposable starts work.
- **Clones** keep the same `MachineIdentifier` (and so serial number) unless given a new `VZMacMachineIdentifier`; utm-mcp gives every clone its own.
- **Pasting** is `pbcopy` as the user, a 0.3 s pause (the first paste was sometimes still empty), then cmd+v. The keyboard layout is read from `com.apple.HIToolbox AppleSelectedInputSources`.
- **Mouse moves, drags, scrolls and reading controls** need the Accessibility permission (TCC) inside the guest, and nothing started over SSH can have it (its "responsible process" is sshd-keygen-wrapper). So utm-mcp Helper (Sources/utm-mcp-helper) does them: an LSUIElement app in `/Library/Application Support/utm-mcp`, started by a launch agent (`LimitLoadToSessionType Aqua`) in the signed-in user's session, listening on `/private/var/tmp/utm-mcp-helper-<uid>/helper.sock` (folder 0700, socket 0600). utm-mcp sends one JSON request per connection over SSH with the helper's own `request` mode, as root. It's reinstalled only when its binary's SHA-256 changes. Clicks still go through UTM.
- **Granting Accessibility by script:** SIP keeps the system TCC.db read-only even for root, and a PPPC profile has to come from MDM, so it's done on screen. `tccutil reset Accessibility <id>` first, since an entry left from a helper with another signature shows as on while not counting (clicking it switched it off); then restart the helper, because macOS only asks once per run of a program; `AXIsProcessTrustedWithOptions` with the prompt lists it, switched off; `open x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`; the switch is 404 points right of the name (System Settings' width is fixed); the password dialog opens with its password field focused, so the password is typed and Return pressed. Then `System Settings` and `universalAccessAuthWarn` (the "would like to control this Mac" prompt) are closed. About 15 seconds. Ad-hoc signed development builds lose the permission on every rebuild (it's tied to the code hash); Developer ID builds keep it across updates.
- **Accessibility frames:** a text view's frame is its whole document, mostly scrolled out of sight, so each element is clipped to its window and the scroll areas around it, and dropped when nothing is left. Closed menus list all their items: only open ones are walked.
- **Posting events:** `CGEvent` at `.cghidEventTap` in points (the screen is 1920×1200 points, 3840×2400 pixels in UTM's screenshots); scrolling is line units, positive wheel1 up.
- **Network:** Apple VMs have shared, host and bridged modes, no isolation or port forwards; clipboard sharing is `Virtualization.ClipboardSharing` in config.plist. Host mode has no internet (checked).
- **share_folder:** a hidden account (`IsHidden`, shell `/usr/bin/false`, UID 450–499) with an SMB password hash. macOS only keeps the SMB-NT hash when it's turned on with `pwpolicy -sethashtypes SMB-NT on`, which segfaults unless given an admin's name and password (`-a -p`) and the account already has a password; the password is then set again to make the hash. The dslocal plist can't be edited directly over SSH (no Full Disk Access). `sharing -a … -S name -s 001 -g 000`, smbd bootstrapped with launchctl, and ACLs for the share account on the folder plus `search` on the folders above. Folders inside Desktop, Documents, Downloads (and Library) mount as "No such file or directory": privacy protection keeps smbd out.
- **Vision** now and then fails to load its Neural Engine model in a long-running process (`e5rtError … 13`); text reading tries once more on the CPU.
