.PHONY: build release test icon clean dist

build:
	swift build

release:
	swift build -c release
	@echo "Binary: .build/release/utm-mcp"

test:
	swift test

# A signed, notarised universal zip in build/, without publishing (needs NOTARY_PROFILE or
# NOTARY_KEY_P8/NOTARY_KEY_ID/NOTARY_ISSUER_ID). Releases are cut by pushing a v1.x tag.
dist:
	scripts/release.sh

# Redraws docs/icon.png from scripts/render-icon.swift
icon:
	swift scripts/render-icon.swift docs/icon.png 512

clean:
	rm -rf .build
