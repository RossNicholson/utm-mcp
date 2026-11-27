import Testing
@testable import UTMKit

@Test func windowsDiagnosticsScriptQuotesAndSwitches() {
    let full = UTM.windowsDiagnosticsScript(folder: "C:\\Windows\\Temp\\it's", hours: 6, dumps: true, dxdiag: true)
    #expect(full.contains("$out = 'C:\\Windows\\Temp\\it''s'"))
    #expect(full.contains("$hours = 6"))
    #expect(full.contains("if ($true) {"))
    #expect(full.contains("dxdiag.exe"))
    // Regex escapes reach PowerShell as written, not as real line breaks.
    #expect(full.contains("([^,\\r\\n]+)"))
    #expect(!full.contains("([^,\r"))
    let lean = UTM.windowsDiagnosticsScript(folder: "C:\\x", hours: 1, dumps: false, dxdiag: false)
    #expect(!lean.contains("if ($true)"))
}

@Test func linuxDiagnosticsScriptQuotesAndSwitches() {
    let full = UTM.linuxDiagnosticsScript(folder: "/tmp/a b'c", hours: 3, dumps: true)
    #expect(full.contains("o='/tmp/a b'\\''c'; h=3"))
    #expect(full.contains("if true; then"))
    #expect(full.contains("journalctl --since \"-${h}h\""))
    #expect(UTM.linuxDiagnosticsScript(folder: "/x", hours: 1, dumps: false).contains("if false; then"))
}
