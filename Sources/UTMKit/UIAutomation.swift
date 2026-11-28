import Foundation

/// A control on a Windows guest's screen, from Windows UI Automation: what accessibility tools
/// see. Positions are in screenshot pixels.
public struct UIElement: Codable, Equatable, Sendable {
    public let name: String
    public let type: String
    public let automationId: String?
    public let className: String?
    public let enabled: Bool
    public let window: String
    public var x: Int, y: Int, width: Int, height: Int
    public let patterns: [String]
    public var centerX: Int { x + width / 2 }
    public var centerY: Int { y + height / 2 }

    enum CodingKeys: String, CodingKey { case name, type, automationId, className, enabled, window, x, y, width, height, centerX, centerY, patterns }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        automationId = try c.decodeIfPresent(String.self, forKey: .automationId).flatMap { $0.isEmpty ? nil : $0 }
        className = try c.decodeIfPresent(String.self, forKey: .className).flatMap { $0.isEmpty ? nil : $0 }
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        window = try c.decodeIfPresent(String.self, forKey: .window) ?? ""
        x = try c.decode(Int.self, forKey: .x); y = try c.decode(Int.self, forKey: .y)
        width = try c.decode(Int.self, forKey: .width); height = try c.decode(Int.self, forKey: .height)
        patterns = try c.decodeIfPresent([String].self, forKey: .patterns) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name); try c.encode(type, forKey: .type)
        try c.encodeIfPresent(automationId, forKey: .automationId); try c.encodeIfPresent(className, forKey: .className)
        if !enabled { try c.encode(false, forKey: .enabled) }
        try c.encode(window, forKey: .window)
        try c.encode(x, forKey: .x); try c.encode(y, forKey: .y); try c.encode(width, forKey: .width); try c.encode(height, forKey: .height)
        try c.encode(centerX, forKey: .centerX); try c.encode(centerY, forKey: .centerY)
        if !patterns.isEmpty { try c.encode(patterns, forKey: .patterns) }
    }

    /// The same element with its box in screenshot pixels.
    func scaled(_ size: ScreenScale) -> UIElement {
        guard size.scale < 1 else { return self }
        var copy = self
        copy.x = size.toScreenshot(x); copy.y = size.toScreenshot(y)
        copy.width = max(1, size.toScreenshot(width)); copy.height = max(1, size.toScreenshot(height))
        return copy
    }
}

public struct UISearch: Sendable, Equatable {
    public var name: String?
    public var controlType: String?
    public var window: String?
    public init(name: String? = nil, controlType: String? = nil, window: String? = nil) {
        self.name = name; self.controlType = controlType; self.window = window
    }
}

public enum UIAction: String, CaseIterable, Sendable {
    /// Move the mouse to its middle and click, as a person would.
    case click
    /// Press it without the mouse (Invoke, or Toggle, Select or Expand), even if it's covered.
    case invoke
    case focus
    /// Set a text field's value directly (any characters, no typing).
    case setValue = "set_value"
}

public struct UIResult: Sendable {
    /// Every match, best first (exact names first), up to the limit asked for.
    public let elements: [UIElement]
    public let total: Int
    public let timedOut: Bool
    /// The element acted on, if one was.
    public let acted: UIElement?
}

extension UTM {
    public static let controlTypes = [
        "Button", "Calendar", "CheckBox", "ComboBox", "Custom", "DataGrid", "DataItem", "Document", "Edit", "Group", "Header",
        "HeaderItem", "Hyperlink", "Image", "List", "ListItem", "Menu", "MenuBar", "MenuItem", "Pane", "ProgressBar", "RadioButton",
        "ScrollBar", "Separator", "Slider", "Spinner", "SplitButton", "StatusBar", "Tab", "TabItem", "Table", "Text", "Thumb",
        "TitleBar", "ToolBar", "ToolTip", "Tree", "TreeItem", "Window",
    ]

    /// PowerShell that searches the user's desktop with UI Automation and, with an action, acts on
    /// match `pick` (or the only one / only exact one). Prints one line: UTMJSON:{...}.
    static func uiScript(_ search: UISearch, limit: Int, action: UIAction?, pick: Int?, value: String?) -> String {
        func literal(_ s: String?) -> String { s.map(psLiteral) ?? "''" }
        return """
            $ErrorActionPreference = 'Stop'
            Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class UtmDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }'
            [void][UtmDpi]::SetProcessDPIAware()
            Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
            $name = \(literal(search.name)); $typeName = \(literal(search.controlType)); $windowName = \(literal(search.window))
            $limit = \(limit); $pick = \(pick ?? 0); $action = \(literal(action?.rawValue)); $value = \(literal(value))
            $AE = [System.Windows.Automation.AutomationElement]; $TS = [System.Windows.Automation.TreeScope]
            $any = [System.Windows.Automation.Condition]::TrueCondition
            $cond = $any
            if ($typeName) {
                $field = [System.Windows.Automation.ControlType].GetField($typeName, [Reflection.BindingFlags]'Public,Static,IgnoreCase')
                if (-not $field) { throw "Unknown control_type '$typeName'." }
                $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $field.GetValue($null))
            }
            $namePattern = '*' + [Management.Automation.WildcardPattern]::Escape($name) + '*'
            $windowPattern = '*' + [Management.Automation.WildcardPattern]::Escape($windowName) + '*'
            $clock = [Diagnostics.Stopwatch]::StartNew(); $timedOut = $false
            $found = New-Object System.Collections.ArrayList
            foreach ($w in $AE::RootElement.FindAll($TS::Children, $any)) {
                try { $wn = $w.Current.Name; if (-not $wn) { $wn = '(' + $w.Current.ClassName + ')' } } catch { continue }
                if ($windowName -and $wn -notlike $windowPattern) { continue }
                if ($clock.Elapsed.TotalSeconds -gt 25) { $timedOut = $true; break }
                try { $all = $w.FindAll($TS::Subtree, $cond) } catch { continue }
                foreach ($e in $all) {
                    try { $c = $e.Current } catch { continue }
                    if ($c.IsOffscreen) { continue }
                    if ($name -and $c.Name -notlike $namePattern) { continue }
                    $r = $c.BoundingRectangle
                    if ($r.IsEmpty -or [double]::IsInfinity($r.Width) -or $r.Width -le 0 -or $r.Height -le 0) { continue }
                    [void]$found.Add([pscustomobject]@{ element = $e; exact = ($name -and $c.Name -eq $name); info = [ordered]@{
                        name = $c.Name; type = ($c.ControlType.ProgrammaticName -replace '^ControlType\\.', '')
                        automationId = $c.AutomationId; className = $c.ClassName; enabled = $c.IsEnabled; window = $wn
                        x = [int]$r.X; y = [int]$r.Y; width = [int]$r.Width; height = [int]$r.Height
                        patterns = @($e.GetSupportedPatterns() | ForEach-Object { $_.ProgrammaticName -replace 'PatternIdentifiers\\.Pattern$', '' }) } })
                    if ($found.Count -ge 1000) { break }
                }
            }
            $ordered = @($found | Sort-Object { -not $_.exact })
            $acted = $null
            if ($action -and $ordered.Count -gt 0) {
                $chosen = $null
                if ($pick -gt 0) { if ($pick -le $ordered.Count) { $chosen = $ordered[$pick - 1] } else { throw "match $pick is out of range: $($ordered.Count) found." } }
                elseif ($ordered.Count -eq 1) { $chosen = $ordered[0] }
                elseif (@($ordered | Where-Object exact).Count -eq 1) { $chosen = @($ordered | Where-Object exact)[0] }
                if ($chosen) {
                    $e = $chosen.element
                    function Pattern($p) { $o = $null; if ($e.TryGetCurrentPattern($p, [ref]$o)) { $o } else { $null } }
                    switch ($action) {
                        'invoke' {
                            if ($p = Pattern ([System.Windows.Automation.InvokePattern]::Pattern)) { $p.Invoke() }
                            elseif ($p = Pattern ([System.Windows.Automation.TogglePattern]::Pattern)) { $p.Toggle() }
                            elseif ($p = Pattern ([System.Windows.Automation.SelectionItemPattern]::Pattern)) { $p.Select() }
                            elseif ($p = Pattern ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)) {
                                if ($p.Current.ExpandCollapseState -eq 'Expanded') { $p.Collapse() } else { $p.Expand() } }
                            else { throw "It can't be pressed without the mouse (no Invoke, Toggle, SelectionItem or ExpandCollapse pattern): use action click." }
                        }
                        'focus' { $e.SetFocus() }
                        'set_value' {
                            if ($p = Pattern ([System.Windows.Automation.ValuePattern]::Pattern)) {
                                if ($p.Current.IsReadOnly) { throw 'That field is read-only.' }
                                $p.SetValue($value)
                            } else { throw "It has no value to set (no Value pattern): click it and use type_text." }
                        }
                    }
                    $acted = $chosen.info
                }
            }
            $out = [ordered]@{ total = $ordered.Count; timedOut = $timedOut; acted = $acted; elements = @($ordered | Select-Object -First $limit | ForEach-Object { $_.info }) }
            'UTMJSON:' + ($out | ConvertTo-Json -Compress -Depth 6)
            """
    }

    /// Finds controls on a Windows guest's desktop and, with `action`, acts on one. `click` is done
    /// here with UTM's mouse (the script only finds it), the others in the guest.
    public func uiAutomation(_ search: UISearch, limit: Int = 30, action: UIAction? = nil, pick: Int? = nil, value: String? = nil,
                             elevated: Bool = false, in vm: VirtualMachine) throws -> UIResult {
        if Self.usesSSH(vm) {
            return try macUIAutomation(search, limit: limit, action: action, pick: pick, value: value, in: vm)
        }
        if let type = search.controlType, !Self.controlTypes.contains(where: { $0.caseInsensitiveCompare(type) == .orderedSame }) {
            throw ScriptError("Unknown control_type \"\(type)\". Use one of: \(Self.controlTypes.joined(separator: ", ")).")
        }
        let guestAction = action == .click ? nil : action
        let script = Self.uiScript(search, limit: action == .click ? 1000 : limit, action: guestAction, pick: pick, value: value)
        let result = try runAsUser(script, shell: .powershell, elevated: elevated, timeout: 90, in: vm)
        guard let line = result.stdout.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("UTMJSON:") }) else {
            let why = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ScriptError("UI Automation didn't answer in \(vm.name): \(((result.note ?? "") + " " + why).trimmingCharacters(in: .whitespaces).prefix(1500))")
        }
        struct Raw: Decodable {
            let total: Int; let timedOut: Bool; let acted: UIElement?; let elements: [UIElement]?
        }
        let raw = try JSONDecoder().decode(Raw.self, from: Data(line.dropFirst("UTMJSON:".count).utf8))
        return try finishUIResult(total: raw.total, timedOut: raw.timedOut, acted: raw.acted, elements: raw.elements ?? [],
                                  search: search, limit: limit, action: action, pick: pick, in: vm)
    }

    /// Scales what the guest found into screenshot pixels and, for click, clicks the one chosen
    /// with UTM's mouse.
    func finishUIResult(total: Int, timedOut: Bool, acted rawActed: UIElement?, elements rawElements: [UIElement],
                        search: UISearch, limit: Int, action: UIAction?, pick: Int?, in vm: VirtualMachine) throws -> UIResult {
        let size = try screenSize(of: vm)
        var elements = rawElements.map { $0.scaled(size) }
        var acted = rawActed?.scaled(size)
        if action == .click, !elements.isEmpty {
            let exact = elements.filter { search.name != nil && $0.name == search.name }
            let chosen: UIElement? = if let pick { pick <= elements.count ? elements[pick - 1] : nil }
                else if elements.count == 1 { elements[0] } else if exact.count == 1 { exact[0] } else { nil }
            if let pick, chosen == nil { throw ScriptError("match \(pick) is out of range: \(elements.count) found.") }
            if let chosen {
                try click(vm, x: chosen.centerX, y: chosen.centerY)
                acted = chosen
            }
            elements = Array(elements.prefix(limit))
        }
        return UIResult(elements: elements, total: total, timedOut: timedOut, acted: acted)
    }
}
