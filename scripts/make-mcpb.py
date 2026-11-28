#!/usr/bin/env python3
"""Stages an MCPB bundle folder from packaging/mcpb/manifest.json, filling in the version and the
tool list (read from the binary itself, so it can't drift).

    make-mcpb.py BINARY VERSION ICON OUT_DIR
"""
import json, pathlib, shutil, subprocess, sys

binary, version, icon, out = sys.argv[1], sys.argv[2], sys.argv[3], pathlib.Path(sys.argv[4])
repo = pathlib.Path(__file__).resolve().parent.parent

# tools/list isn't a tool call, so it writes nothing to the activity log.
server = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def send(message):
    server.stdin.write(json.dumps(message) + "\n")
    server.stdin.flush()
send({"jsonrpc": "2.0", "id": 1, "method": "initialize",
      "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "make-mcpb", "version": "1"}}})
server.stdout.readline()
send({"jsonrpc": "2.0", "method": "notifications/initialized"})
send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
tools = json.loads(server.stdout.readline())["result"]["tools"]
server.stdin.close()
server.wait(timeout=10)

def first_sentence(text):
    cut = text.find(". ")
    return text if cut < 0 else text[:cut + 1]

manifest = json.loads((repo / "packaging/mcpb/manifest.json").read_text())
manifest["version"] = version
manifest["tools"] = [{"name": t["name"], "description": first_sentence(t["description"])} for t in tools]

if out.exists():
    shutil.rmtree(out)
(out / "server").mkdir(parents=True)
shutil.copy2(binary, out / "server/utm-mcp")
helper = pathlib.Path(binary).parent / "utm-mcp Helper.app"
if helper.exists():
    # Next to the binary, where it looks for it.
    shutil.copytree(helper, out / "server/utm-mcp Helper.app", symlinks=True)
shutil.copy2(icon, out / "icon.png")
shutil.copy2(repo / "LICENSE", out / "LICENSE")
(out / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
print(f"{len(tools)} tools, version {version}")
