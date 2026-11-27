import Foundation
import MCP
import UTMKit

let version = "0.2.0"
let utm = UTM()

// MARK: Tool definitions

func vmArgument(_ description: String = "VM name or UUID, as shown by list_vms.") -> Value {
    .object(["type": "string", "description": .string(description)])
}

func snapshotArgument() -> Value {
    .object(["type": "string", "description": "Snapshot name or id, as shown by list_snapshots."])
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
        description: "Shut down a running VM and wait until it has stopped. method 'request' (default) asks the guest OS to shut down cleanly. 'force' stops it immediately and 'kill' ends the emulator; both can lose unsaved work in the guest.",
        inputSchema: schema([
            "vm": vmArgument(),
            "method": .object([
                "type": "string",
                "enum": .array(StopMethod.allCases.map { .string($0.rawValue) }),
                "description": "How to stop the VM. Defaults to request.",
            ]),
            "wait_seconds": .object([
                "type": "integer",
                "minimum": 0,
                "maximum": 600,
                "description": "How long to wait for the VM to reach 'stopped' before returning. Defaults to 90. 0 returns straight away.",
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
    Tool(
        name: "list_snapshots",
        title: "List snapshots",
        description: "List a VM's snapshots, oldest first: id, name, when it was created and last changed, size, whether it holds the running state (restoring resumes the machine) or only the disks (restoring boots it), whether its data is missing, and the snapshot it was based on.",
        inputSchema: schema(["vm": vmArgument()], required: ["vm"]),
        annotations: .init(readOnlyHint: true, openWorldHint: false)
    ),
    Tool(
        name: "create_snapshot",
        title: "Create snapshot",
        description: "Save a VM's current state as a new snapshot. A running QEMU VM is saved with its running state; a stopped one saves only its disks. VMs with GPU acceleration can only be snapshotted while stopped: stop_vm first. Can take a while for big VMs.",
        inputSchema: schema([
            "vm": vmArgument(),
            "name": .object(["type": "string", "description": "Name for the snapshot, e.g. 'Before installing Visual Studio'. UTM appends a number if it's taken. Omit to let UTM pick one."]),
        ], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
    ),
    Tool(
        name: "restore_snapshot",
        title: "Restore snapshot",
        description: "Return a VM to a snapshot. Everything that changed since, and isn't saved in another snapshot, is lost. A stopped VM picks it up at its next start. Take a snapshot first with create_snapshot if the current state might be wanted.",
        inputSchema: schema(["vm": vmArgument(), "snapshot": snapshotArgument()], required: ["vm", "snapshot"]),
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)
    ),
    Tool(
        name: "delete_snapshot",
        title: "Delete snapshot",
        description: "Delete a snapshot and its data. It can't be undone.",
        inputSchema: schema(["vm": vmArgument(), "snapshot": snapshotArgument()], required: ["vm", "snapshot"]),
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)
    ),
    Tool(
        name: "rename_snapshot",
        title: "Rename snapshot",
        description: "Give a snapshot a new name. UTM appends a number if the name is taken.",
        inputSchema: schema([
            "vm": vmArgument(),
            "snapshot": snapshotArgument(),
            "name": .object(["type": "string", "description": "The new name."]),
        ], required: ["vm", "snapshot", "name"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    ),
    Tool(
        name: "overwrite_snapshot",
        title: "Overwrite snapshot",
        description: "Replace what a snapshot holds with the VM's current state, keeping its name and place, e.g. to update a 'clean baseline'. What the snapshot held before is lost. Same GPU rule as create_snapshot.",
        inputSchema: schema(["vm": vmArgument(), "snapshot": snapshotArgument()], required: ["vm", "snapshot"]),
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false)
    ),
]

// MARK: Tool calls

func text(_ message: String, isError: Bool = false) -> CallTool.Result {
    .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: isError)
}

func json<T: Encodable>(_ value: T) throws -> CallTool.Result {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return text(String(decoding: try encoder.encode(value), as: UTF8.self))
}

func requireString(_ arguments: [String: Value]?, _ key: String) throws -> String {
    guard let value = arguments?[key]?.stringValue, !value.trimmingCharacters(in: .whitespaces).isEmpty else {
        throw ScriptError("Missing the \(key) argument.")
    }
    return value
}

func requireSnapshot(_ arguments: [String: Value]?, of vm: VirtualMachine) throws -> Snapshot {
    try utm.findSnapshot(try requireString(arguments, "snapshot"), of: vm)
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
        return try json(try utm.listVMs())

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
        if vm.status == "stopped" { return text("\(vm.name) is already stopped.") }
        try utm.stop(vm, method: method)
        let wait = Double(max(0, min(600, params.arguments?["wait_seconds"]?.intValue ?? 90)))
        if wait == 0 { return text("Asked \(vm.name) to stop (\(method.rawValue)). Check with list_vms.") }
        let now = try utm.wait(for: vm, status: "stopped", timeout: wait)
        return text(now.status == "stopped"
            ? "Stopped \(vm.name) (\(method.rawValue))."
            : "Asked \(vm.name) to stop (\(method.rawValue)), but after \(Int(wait))s it's \(now.status). The guest may still be shutting down or may be ignoring the request; check with list_vms or screenshot_vm, or use method force.")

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

    case "list_snapshots":
        let vm = try requireVM(params.arguments)
        return try json(try utm.snapshots(of: vm))

    case "create_snapshot":
        let vm = try requireVM(params.arguments)
        let name = params.arguments?["name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let snapshot = try utm.createSnapshot(of: vm, named: name)
        let kind = snapshot.includesRunningState ? "with its running state" : "disks only"
        return text("Saved snapshot \"\(snapshot.name)\" of \(vm.name) (\(kind), id \(snapshot.id)).")

    case "restore_snapshot":
        let vm = try requireVM(params.arguments)
        let snapshot = try requireSnapshot(params.arguments, of: vm)
        try utm.restore(snapshot, of: vm)
        let after = vm.status == "stopped"
            ? (snapshot.includesRunningState ? "It resumes from there at its next start." : "It boots from there at its next start.")
            : "Current status: \(try utm.find(vm.id).status)."
        return text("Restored \(vm.name) to \"\(snapshot.name)\". \(after)")

    case "delete_snapshot":
        let vm = try requireVM(params.arguments)
        let snapshot = try requireSnapshot(params.arguments, of: vm)
        try utm.delete(snapshot, of: vm)
        return text("Deleted snapshot \"\(snapshot.name)\" of \(vm.name).")

    case "rename_snapshot":
        let vm = try requireVM(params.arguments)
        let snapshot = try requireSnapshot(params.arguments, of: vm)
        let newName = try utm.rename(snapshot, of: vm, to: try requireString(params.arguments, "name"))
        return text("Renamed \"\(snapshot.name)\" to \"\(newName)\".")

    case "overwrite_snapshot":
        let vm = try requireVM(params.arguments)
        let snapshot = try requireSnapshot(params.arguments, of: vm)
        try utm.overwrite(snapshot, of: vm)
        return text("Overwrote snapshot \"\(snapshot.name)\" of \(vm.name) with its current state.")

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
