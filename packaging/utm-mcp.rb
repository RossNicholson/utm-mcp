cask "utm-mcp" do
  version "1.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/RossNicholson/utm-mcp/releases/download/v#{version}/utm-mcp-#{version}.zip"
  name "utm-mcp"
  desc "MCP server that lets AI assistants drive UTM virtual machines"
  homepage "https://github.com/RossNicholson/utm-mcp"

  depends_on macos: ">= :sonoma"
  depends_on cask: "utm"

  binary "utm-mcp"

  caveats <<~EOS
    Add it to Claude Code with:
      claude mcp add --scope user utm -- #{HOMEBREW_PREFIX}/bin/utm-mcp
    utm-mcp needs UTM 5.0.9 or later.
  EOS

  zap trash: [
    "~/Library/Caches/utm-mcp",
    "~/Library/Logs/utm-mcp",
  ]
end
