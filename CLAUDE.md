# utm-mcp: notes for Claude

Headless MCP server (Swift, stdio) that drives UTM 5.0.9+ through its AppleScript dictionary
(`/Applications/UTM.app/Contents/Resources/UTM.sdef`). **Read [docs/NOTES.md](docs/NOTES.md)
first**: layout, how to test, and everything UTM and the guests do that isn't documented.

Repo is PRIVATE. Ross OK'd 1.0 as public (MIT), with a Homebrew tap and signing, but ask him
before making it public or releasing. Ross said (2026-11-27): keep building until everything
works, do anything with the VMs, install anything in them, accept licence terms (Windows, guest
tools) without asking.

## Ross's setup

- Registered in his Claude Code at user scope as `utm` → `.build/release/utm-mcp`, with
  `UTM_MCP_CACHE=/Volumes/t7ssd/DevTools/utm-mcp-cache`. Rebuild release after changes; new
  sessions pick it up.
- When testing with `scripts/mcp-call.py`, `export UTM_MCP_CACHE=/Volumes/t7ssd/DevTools/utm-mcp-cache`
  first, or cloud images land on the internal drive.
- Test VMs live in `/Volumes/t7ssd/DevTools/VMs`. "Windows 11 Dev" is the long-lived one:
  Windows 11 ARM, guest tools + experimental 3D driver, UK keyboard, user `dev` with no password,
  UAC off (EnableLUA 0). Make and delete other test VMs as needed.
- Never type into the VMs with computer use (keys repeat); use the server's own tools.

## Where we left off

- 0.2–0.14: ROADMAP steps 1–10 (2026-11-27), each live-tested on real VMs.
- 0.15–0.22: the independent review's "Hardening before 1.0" chunks A–H (2026-11-27).
- 0.23.0: chunk I, launch housekeeping (LICENSE, README install and limits, these notes, CI that
  only runs once the repo is public, CHANGELOG).
- Next: 1.0 (Developer ID signing + notarisation, Homebrew tap, public repo, MCP registry), when
  Ross says. For fun later: Steam and a game on Windows 11 Dev (`collect_diagnostics` with dxdiag
  is ready for it).
