import Foundation
import Testing
@testable import UTMKit

@Test func uiScriptQuotesWhatItSearchesFor() {
    let script = UTM.uiScript(UISearch(name: "Don't save", controlType: "Button", window: "Notepad"), limit: 5, action: .setValue, pick: 2, value: "it’s")
    #expect(script.contains("$name = 'Don''t save'"))
    #expect(script.contains("$value = 'it’’s'"))
    #expect(script.contains("$limit = 5; $pick = 2; $action = 'set_value'"))
    #expect(script.contains("WildcardPattern]::Escape($name)"))
}

@Test func unknownControlTypesAreRefusedOnTheMac() {
    let error = #expect(throws: ScriptError.self) {
        try UTM(runner: FakeRunner()).uiAutomation(UISearch(controlType: "Banana"), in: windowsVM)
    }
    #expect(error?.message.contains("Button") == true)
}

@Test func uiElementsDecodeAndScale() throws {
    let json = #"{"name":"OK","type":"Button","automationId":"","className":"Button","enabled":true,"window":"Setup","x":1000,"y":600,"width":80,"height":30,"patterns":["Invoke"]}"#
    let element = try JSONDecoder().decode(UIElement.self, from: Data(json.utf8))
    #expect(element.automationId == nil && element.centerX == 1040)
    let small = element.scaled(ScreenScale(width: 2560, height: 1440))
    #expect(small.x == 500 && small.width == 40 && small.centerY == 307)
}
