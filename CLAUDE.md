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
- 0.24–0.27: the second review's chunks J (security), K (protocol), L (bugs), M (controls:
  network/lockdown/disposable/tool and VM limits/activity log), 2026-11-28, all live-tested.
- Release tooling ready (2026-11-28): `scripts/release.sh` (universal build, hardened runtime +
  Apple Events entitlement, notarised zip, waits for Gatekeeper, `--publish` makes the GitHub
  release and bumps the tap), `.github/workflows/release.yml` (v1.x tags only),
  `packaging/utm-mcp.rb` (cask draft, copied into the tap on first publish). A local run of
  0.27.0 notarised fine; Gatekeeper saw the ticket about 5 minutes after Apple accepted it (before
  that a quarantined copy gets the "Not Opened" dialog, so never run one straight away).
  Local notarising: NOTARY_KEY_P8=~/.appstoreconnect/private_keys/AuthKey_52UJM4ZX2W.p8,
  NOTARY_KEY_ID=52UJM4ZX2W, NOTARY_ISSUER_ID from the app-store-connect memory; sign unsandboxed.
- Waiting on Ross for 1.0: make the repo public, set the six release secrets on it (same as the
  Mac apps), then bump to 1.0.0 + CHANGELOG and push tag v1.0.0. MCP registry needs an MCPB
  bundle (it has no Homebrew package type): after 1.0. For fun later: Steam and a game on
  Windows 11 Dev (needs Ross to sign in to Steam).
