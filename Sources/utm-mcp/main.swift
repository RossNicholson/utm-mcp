import Foundation
import MCP
import UTMKit

let version = "0.1.0"
let utm = UTM()

// MARK: Tool definitions

func vmArgument(_ description: String = "VM name or UUID, as shown by list_vms.") -> Value {
    .object(["type": "string", "description": .string(description)])
}

func schema(_ properties: [String: Value], required: [String] = []) -> Value {
    .object([
        "type": "object",
        "properties": .object(properties),
        "required": .array(required.map { .string($0) }),
    ])
}

let tools: [Tool] = [
    Tool(
        name: "list_vms",
        title: "List VMs",
        description: "List every virtual machine registered in UTM with its name, UUID, status (stopped, started, paused…) and backend (qemu or apple).",
        inputSchema: schema([:]),
        annotations: .init(readOnlyHint: true, openWorldHint: false)
    ),
    Tool(
        name: "start_vm",
        title: "Start VM",
        description: "Start a stopped VM, or resume a suspended one.",
        inputSchema: schema(["vm": vmArgument()], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    ),
    Tool(
        name: "stop_vm",
        title: "Stop VM",
        description: "Shut down a running VM. method 'request' (default) asks the guest OS to shut down cleanly. 'force' stops it immediately and 'kill' ends the emulator; both can lose unsaved work in the guest.",
        inputSchema: schema([
            "vm": vmArgument(),
            "method": .object([
                "type": "string",
                "enum": .array(StopMethod.allCases.map { .string($0.rawValue) }),
                "description": "How to stop the VM. Defaults to request.",
            ]),
        ], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)
    ),
    Tool(
        name: "suspend_vm",
        title: "Suspend VM",
        description: "Pause a running VM in memory. Resume it with start_vm.",
        inputSchema: schema(["vm": vmArgument()], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    ),
    Tool(
        name: "screenshot_vm",
        title: "Screenshot VM",
        description: "Return a PNG of a running VM's main display, so you can see what is on its screen. QEMU VMs don't need their window open; Apple-backend VMs do.",
        inputSchema: schema(["vm": vmArgument()], required: ["vm"]),
        annotations: .init(readOnlyHint: true, openWorldHint: false)
    ),
]

// MARK: Tool calls

func text(_ message: String, isError: Bool = false) -> CallTool.Result {
    .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: isError)
}

func requireVM(_ arguments: [String: Value]?) throws -> VirtualMachine {
    guard let nameOrID = arguments?["vm"]?.stringValue, !nameOrID.isEmpty else {
        throw ScriptError("Missing the vm argument (a VM name or UUID).")
    }
    return try utm.find(nameOrID)
}

func handle(_ params: CallTool.Parameters) throws -> CallTool.Result {
    switch params.name {
    case "list_vms":
        let vms = try utm.listVMs()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return text(String(decoding: try encoder.encode(vms), as: UTF8.self))

    case "start_vm":
        let vm = try requireVM(params.arguments)
        try utm.start(vm)
        return text("Started \(vm.name).")

    case "stop_vm":
        let vm = try requireVM(params.arguments)
        let raw = params.arguments?["method"]?.stringValue ?? StopMethod.request.rawValue
        guard let method = StopMethod(rawValue: raw) else {
            throw ScriptError("Unknown stop method \"\(raw)\". Use request, force or kill.")
        }
        try utm.stop(vm, method: method)
        return text(method == .request
            ? "Asked \(vm.name) to shut down. The guest may take a while, or ignore it; check with list_vms."
            : "Stopped \(vm.name) (\(method.rawValue)).")

    case "suspend_vm":
        let vm = try requireVM(params.arguments)
        try utm.suspend(vm)
        return text("Suspended \(vm.name).")

    case "screenshot_vm":
        let vm = try requireVM(params.arguments)
        let png = try utm.screenshot(vm)
        return .init(content: [
            .image(data: png.base64EncodedString(), mimeType: "image/png", annotations: nil, _meta: nil),
        ], isError: false)

    default:
        return text("Unknown tool \(params.name).", isError: true)
    }
}

// MARK: Server

let server = Server(
    name: "utm-mcp",
    version: version,
    capabilities: .init(tools: .init(listChanged: false))
)

await server.withMethodHandler(ListTools.self) { _ in
    .init(tools: tools)
}

await server.withMethodHandler(CallTool.self) { params in
    do {
        return try handle(params)
    } catch {
        return text("\(error)", isError: true)
    }
}

if CommandLine.arguments.contains("--version") {
    print("utm-mcp \(version)")
    exit(0)
}

try await server.start(transport: StdioTransport())
await server.waitUntilCompleted()
