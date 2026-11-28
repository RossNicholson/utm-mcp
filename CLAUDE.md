# utm-mcp: notes for Claude

Headless MCP server (Swift, stdio) that drives UTM 5.0.9+ through its AppleScript dictionary
(`/Applications/UTM.app/Contents/Resources/UTM.sdef`). **Read [docs/NOTES.md](docs/NOTES.md)
first**: layout, how to test, and everything UTM and the guests do that isn't documented.

Repo is PUBLIC (MIT) since 2026-11-28; releases go out through the Homebrew tap (formula utm-mcp, Formula/utm-mcp.rb; it was a cask in 1.0.0). Ross said (2026-11-27): keep building until everything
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
  Local notarising: the App Store Connect API key in the app-store-connect memory (NOTARY_KEY_P8,
  NOTARY_KEY_ID, NOTARY_ISSUER_ID); sign unsandboxed.
- **1.0.0 RELEASED 2026-11-28**: repo public, the six release secrets set (P12_PASSWORD and
  TAP_PUSH_TOKEN came from KeyBar via send_secret), tag v1.0.0 → CI signed, notarised, published
  the GitHub release and added `Casks/utm-mcp.rb` to the tap. CI tests run on public pushes (Vision
  tests run off the Swift pool: the 3-core runners deadlocked otherwise).
- To release: bump `version` in main.swift + CHANGELOG entry, commit, push tag vX.Y.Z.
- Next ideas: MCP registry (needs an MCPB bundle). Steam testing is Ross's own, not this project.
