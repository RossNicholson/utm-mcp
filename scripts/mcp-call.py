#!/usr/bin/env python3
"""Calls utm-mcp's tools from the command line, for trying changes on real VMs.

    scripts/mcp-call.py .build/debug/utm-mcp '[["list_vms", {}], ["screenshot", {"vm": "Test"}]]'
    scripts/mcp-call.py ".build/debug/utm-mcp --read-only" '["tools/list"]'

Starts the server, initialises an MCP session over stdio, makes each call in turn and prints
the results. Images (screenshots) are saved to ./shot.png, or $MCP_CALL_IMAGE.
"""
import base64, json, os, shlex, subprocess, sys

if len(sys.argv) != 3:
    sys.exit(__doc__)
binary = shlex.split(sys.argv[1])
calls = json.loads(sys.argv[2])
server = subprocess.Popen(binary, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)


def send(message):
    server.stdin.write(json.dumps(message) + "\n")
    server.stdin.flush()


def receive():
    while True:  # skips notifications (progress, logging)
        line = server.stdout.readline()
        if not line:
            sys.exit("The server stopped.")
        message = json.loads(line)
        if "id" in message:
            if "error" in message:
                sys.exit(f"Error: {message['error']}")
            return message["result"]


send({"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {
    "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "mcp-call", "version": "1"}}})
receive()
send({"jsonrpc": "2.0", "method": "notifications/initialized"})

if calls and calls[0] == "tools/list":
    send({"jsonrpc": "2.0", "id": "list", "method": "tools/list"})
    names = [tool["name"] for tool in receive()["tools"]]
    print(f"--- tools/list: {len(names)} tools: {', '.join(names)}")
    calls = calls[1:]

for number, (name, arguments) in enumerate(calls, 1):
    send({"jsonrpc": "2.0", "id": number, "method": "tools/call", "params": {"name": name, "arguments": arguments}})
    result = receive()
    for part in result["content"]:
        if part["type"] == "image":
            path = os.environ.get("MCP_CALL_IMAGE", "shot.png")
            with open(path, "wb") as image:
                image.write(base64.b64decode(part["data"]))
            print(f"--- {name}: image saved to {path}")
        else:
            print(f"--- {name} {'ERROR ' if result.get('isError') else ''}\n" + part.get("text", ""))

server.stdin.close()
server.wait()
