#!/bin/bash
#
# release.sh: build a universal utm-mcp, sign it with the hardened runtime, notarise it in a zip,
# check it, and (with --publish) put it on GitHub and bump the Homebrew tap's formula.
#
# Without --publish it only makes build/utm-mcp-<version>.zip, for testing.
# CI runs it with --publish when a v1.x tag is pushed (see .github/workflows/release.yml).
#
# Notary credentials: NOTARY_KEY_P8 + NOTARY_KEY_ID + NOTARY_ISSUER_ID (CI), or a notarytool
# keychain profile named in NOTARY_PROFILE.
set -euo pipefail

CASK="utm-mcp"
GH_REPO="RossNicholson/utm-mcp"
BUNDLE_ID="com.rossnicholson.utm-mcp"

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAP="$(cd "$REPO/.." && pwd)/homebrew-tap"
cd "$REPO"

PUBLISH=0
[[ "${1:-}" == "--publish" ]] && PUBLISH=1

step() { printf '\n\033[1;34m==>\033[0m %s\n' "$1"; }
fail() { printf '\n\033[1;31mERROR:\033[0m %s\n' "$1" >&2; exit 1; }

VERSION="$(sed -n 's/^let version = "\(.*\)"/\1/p' Sources/utm-mcp/main.swift)"
[[ -n "$VERSION" ]] || fail "couldn't read the version from Sources/utm-mcp/main.swift"
if [[ "${GITHUB_REF_TYPE:-}" == "tag" ]]; then
  [[ "${GITHUB_REF_NAME:-}" == "v$VERSION" ]] || fail "tag ${GITHUB_REF_NAME:-?} != version v$VERSION"
fi
grep -q "^## $VERSION" CHANGELOG.md || fail "CHANGELOG.md has no ## $VERSION entry"

step "Testing"
swift test --quiet || fail "tests failed"

step "Building utm-mcp $VERSION (arm64 + x86_64)"
swift build -c release --arch arm64 --arch x86_64 || fail "build failed"
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/utm-mcp"
[[ "$(lipo -archs "$BIN")" == *arm64* && "$(lipo -archs "$BIN")" == *x86_64* ]] || fail "not a universal binary"

rm -rf build/dist && mkdir -p build/dist
cp "$BIN" build/dist/utm-mcp
cp LICENSE build/dist/
# utm-mcp Helper: copied into macOS guests for the mouse and controls (see Sources/utm-mcp-helper).
HELPER_APP="build/dist/utm-mcp Helper.app"
mkdir -p "$HELPER_APP/Contents/MacOS"
cp "$(dirname "$BIN")/utm-mcp-helper" "$HELPER_APP/Contents/MacOS/utm-mcp-helper"
cp packaging/helper/Info.plist "$HELPER_APP/Contents/Info.plist"

step "Signing"
IDENTITY="$(security find-identity -v -p codesigning | grep "Developer ID Application" | tail -1 | awk '{print $2}')"
[[ -n "$IDENTITY" ]] || fail "no Developer ID Application certificate in the keychain"
codesign --force --options runtime --timestamp \
  --entitlements packaging/utm-mcp.entitlements --identifier "$BUNDLE_ID" \
  --sign "$IDENTITY" build/dist/utm-mcp || fail "signing failed"
codesign --verify --strict --verbose=2 build/dist/utm-mcp || fail "signature doesn't verify"
SIGN_INFO="$(codesign -dvv --entitlements - build/dist/utm-mcp 2>&1)"
[[ "$SIGN_INFO" == *"Authority=Developer ID Application"* ]] || fail "not Developer ID signed"
[[ "$SIGN_INFO" == *"runtime"* ]] || fail "hardened runtime is off"
[[ "$SIGN_INFO" == *"automation.apple-events"* ]] || fail "missing the Apple Events entitlement"
[[ "$(build/dist/utm-mcp --version)" == *"$VERSION"* ]] || fail "signed binary doesn't report $VERSION"
codesign --force --options runtime --timestamp --identifier "$BUNDLE_ID.helper" \
  --sign "$IDENTITY" "$HELPER_APP" || fail "signing the helper failed"
codesign --verify --strict --deep --verbose=2 "$HELPER_APP" || fail "the helper's signature doesn't verify"
[[ "$(codesign -dvv "$HELPER_APP" 2>&1)" == *"Authority=Developer ID Application"* ]] || fail "the helper isn't Developer ID signed"

ZIP="build/utm-mcp-$VERSION.zip"
rm -f "$ZIP"
(cd build/dist && /usr/bin/zip -q -X -r -y "../utm-mcp-$VERSION.zip" utm-mcp "utm-mcp Helper.app" LICENSE)

step "Notarising (a few minutes)"
if [[ -n "${NOTARY_KEY_P8:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER_ID:-}" ]]; then
  SUBMIT="$(xcrun notarytool submit "$ZIP" --key "$NOTARY_KEY_P8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --wait 2>&1)"
elif [[ -n "${NOTARY_PROFILE:-}" ]]; then
  SUBMIT="$(xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)"
else
  fail "no notary credentials (NOTARY_KEY_P8/NOTARY_KEY_ID/NOTARY_ISSUER_ID or NOTARY_PROFILE)"
fi
echo "$SUBMIT"
[[ "$SUBMIT" == *"status: Accepted"* ]] || fail "notarisation wasn't Accepted"

step "Checking Gatekeeper accepts it"
# A bare binary can't be stapled: Gatekeeper looks the ticket up online, as it will for users.
# Apple's ticket service can take several minutes to show a new ticket. The quarantined copy is
# never run (that would put up a "Not Opened" dialog while the ticket is still on its way).
for attempt in $(seq 1 30); do
  ASSESS="$(spctl -a -vvv -t install build/dist/utm-mcp 2>&1 || true)"
  [[ "$ASSESS" == *"source=Notarized Developer ID"* ]] && break
  [[ "$attempt" -eq 30 ]] && { echo "$ASSESS"; fail "Gatekeeper still doesn't see the notarisation after 15 minutes"; }
  echo "ticket not visible to Gatekeeper yet, retrying in 30s ($attempt/30)"
  sleep 30
done
/usr/bin/unzip -tq "$ZIP" >/dev/null || fail "the zip is damaged"

SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
step "Ready: $ZIP (sha256 $SHA)"

step "Building the MCPB bundle (Claude Desktop and the MCP registry)"
# The same signed, notarised binary, with a manifest whose tool list comes from the binary.
MCPB_CLI="@anthropic-ai/mcpb@2.1.2"
MCPB="build/utm-mcp-$VERSION.mcpb"
python3 scripts/make-mcpb.py build/dist/utm-mcp "$VERSION" docs/icon.png build/mcpb || fail "couldn't stage the bundle"
npx -y "$MCPB_CLI" validate build/mcpb/manifest.json || fail "bundle manifest isn't valid"
rm -f "$MCPB"
npx -y "$MCPB_CLI" pack build/mcpb "$MCPB" >/dev/null || fail "couldn't pack the bundle"
MCPB_SHA="$(shasum -a 256 "$MCPB" | awk '{print $1}')"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__SHA256__/$MCPB_SHA/" packaging/server.json > build/server.json
step "Ready: $MCPB (sha256 $MCPB_SHA) and build/server.json"

if [[ "$PUBLISH" -eq 0 ]]; then
  echo "Not published (no --publish)."
  exit 0
fi

step "Publishing v$VERSION to GitHub"
NOTES="$(awk -v v="## $VERSION" '$0 == v {on=1; next} /^## / {on=0} on' CHANGELOG.md)"
if gh release view "v$VERSION" --repo "$GH_REPO" >/dev/null 2>&1; then
  gh release upload "v$VERSION" "$ZIP" "$MCPB" --repo "$GH_REPO" --clobber
else
  gh release create "v$VERSION" "$ZIP" "$MCPB" --repo "$GH_REPO" --title "utm-mcp $VERSION" --notes "$NOTES"
fi

step "Updating the Homebrew tap"
if [[ ! -d "$TAP" ]]; then
  [[ -n "${TAP_PUSH_TOKEN:-}" ]] || fail "tap not found at $TAP and no TAP_PUSH_TOKEN to clone it"
  git clone "https://x-access-token:${TAP_PUSH_TOKEN}@github.com/RossNicholson/homebrew-tap.git" "$TAP"
fi
# utm-mcp is a command-line tool, so it's a formula (it was a cask in 1.0.0).
FORMULA="$TAP/Formula/$CASK.rb"
mkdir -p "$TAP/Formula"
# The template is the source of truth for everything but the url and sha256 filled in below.
cp packaging/utm-mcp-formula.rb "$FORMULA"
/usr/bin/sed -i '' -E \
  -e "s#/download/v[^/]+/utm-mcp-[^\"]+\\.zip#/download/v$VERSION/utm-mcp-$VERSION.zip#" \
  -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$FORMULA"
grep -q "utm-mcp-$VERSION.zip" "$FORMULA" && grep -q "$SHA" "$FORMULA" || fail "couldn't update $FORMULA"
[[ -f "$TAP/Casks/$CASK.rb" ]] && git -C "$TAP" rm -q "Casks/$CASK.rb"
git -C "$TAP" add "Formula/$CASK.rb"
if ! git -C "$TAP" diff --cached --quiet; then
  git -C "$TAP" commit -m "utm-mcp $VERSION"
  git -C "$TAP" push origin HEAD:main
fi

step "Checking the published download"
TMP="$(mktemp -d)"
curl -sSL -o "$TMP/dl.zip" "https://github.com/$GH_REPO/releases/download/v$VERSION/utm-mcp-$VERSION.zip" || fail "couldn't download the release"
[[ "$(shasum -a 256 "$TMP/dl.zip" | awk '{print $1}')" == "$SHA" ]] || fail "published zip doesn't match the formula's sha256"
curl -sSL -o "$TMP/dl.mcpb" "https://github.com/$GH_REPO/releases/download/v$VERSION/utm-mcp-$VERSION.mcpb" || fail "couldn't download the bundle"
[[ "$(shasum -a 256 "$TMP/dl.mcpb" | awk '{print $1}')" == "$MCPB_SHA" ]] || fail "published bundle doesn't match server.json's sha256"
rm -rf "$TMP"

step "Published utm-mcp $VERSION"
