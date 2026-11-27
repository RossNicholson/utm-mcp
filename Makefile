.PHONY: build release test icon clean

build:
	swift build

release:
	swift build -c release
	@echo "Binary: .build/release/utm-mcp"

test:
	swift test

# Redraws docs/icon.png from scripts/render-icon.swift
icon:
	swift scripts/render-icon.swift docs/icon.png 512

clean:
	rm -rf .build
