import Foundation

/// Running a command as the user signed in to Windows, instead of as SYSTEM.
///
/// The guest agent only runs things as SYSTEM, in the background. So a small script, run as
/// SYSTEM, puts a runner in the user's own Temp folder (which only they and the system can read)
/// and starts it with a one-off scheduled task in their desktop session, under
/// `conhost --headless` so no console window appears. The runner starts the command with its
/// output going to files there and writes its exit code last; the SYSTEM script waits for that,
/// prints the output, and tidies up.
extension UTM {
    /// Exit code of the SYSTEM script when the command is still running after the wait.
    static let stillRunningCode = 259

    /// The runner, run as the user from their Temp folder ($PSScriptRoot).
    static func userRunner(command: String, shell: GuestShell, arguments: [String], hasInput: Bool) -> String {
        func ps(_ s: String) -> String { psLiteral(s) }
        let file: String
        let argumentList: String?  // a PowerShell expression
        switch shell {
        case .powershell:
            file = "powershell.exe"
            argumentList = "'-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"' + (Join-Path $here 'command.ps1') + '\"'"
        case .cmd:
            file = "cmd.exe"
            argumentList = ps("/d /s /c \"\(command)\"")
        case .none, .sh:
            file = command
            argumentList = arguments.isEmpty ? nil : ps(arguments.map(windowsQuote).joined(separator: " "))
        }
        var lines = [
            "$ProgressPreference = 'SilentlyContinue'",
            consoleUTF8,
            "$here = $PSScriptRoot",
            "$a = @{ FilePath = \(ps(file)); RedirectStandardOutput = (Join-Path $here 'out'); RedirectStandardError = (Join-Path $here 'err'); NoNewWindow = $true; PassThru = $true }",
        ]
        if let argumentList { lines.append("$a.ArgumentList = \(argumentList)") }
        if hasInput { lines.append("$a.RedirectStandardInput = (Join-Path $here 'in')") }
        lines += [
            "try { $p = Start-Process @a } catch {",
            "    [IO.File]::WriteAllText((Join-Path $here 'err'), 'Couldn''t start ' + \(ps(file)) + ': ' + ($_.Exception.Message -replace '^This command cannot be run due to the error: ', ''))",
            "    [IO.File]::WriteAllText((Join-Path $here 'code'), '1'); exit 1",
            "}",
            "$null = $p.Handle; $p.WaitForExit()",
            // Written last, and in one go, so the SYSTEM side never reads a half-written code.
            "[IO.File]::WriteAllText((Join-Path $here 'code.tmp'), [string]$p.ExitCode); Move-Item -LiteralPath (Join-Path $here 'code.tmp') -Destination (Join-Path $here 'code')",
        ]
        return lines.joined(separator: "\r\n")
    }

    /// The SYSTEM script that runs `command` as the signed-in user and waits up to `wait` seconds.
    static func userRunScript(command: String, shell: GuestShell, arguments: [String], input: String?,
                              elevated: Bool, wait: Int, id: String = UUID().uuidString.prefix(12).lowercased()) -> String {
        func b64(_ data: Data) -> String { data.base64EncodedString() }
        let bom = Data([0xEF, 0xBB, 0xBF])
        var files = [("run.ps1", bom + Data(userRunner(command: command, shell: shell, arguments: arguments, hasInput: input != nil).utf8))]
        if shell == .powershell { files.append(("command.ps1", scriptFile(command))) }
        if let input { files.append(("in", Data(input.utf8))) }
        let puts = files.map { "Put '\($0.0)' '\(b64($0.1))'" }.joined(separator: "\n")
        return """
            $ErrorActionPreference = 'Stop'
            # Deletes only the files utm-mcp put in a run folder, then the folder if it's empty. The
            # folder belongs to the user, so this (running as SYSTEM) never follows anything else
            # they might have put there, such as a link to a system folder.
            function Tidy($folder) {
                foreach ($name in 'run.ps1', 'command.ps1', 'in', 'out', 'err', 'code', 'code.tmp') {
                    $f = Join-Path $folder $name
                    if ([IO.File]::Exists($f)) { try { [IO.File]::Delete($f) } catch { } }
                }
                try { [IO.Directory]::Delete($folder, $false) } catch { }
            }
            $user = (Get-CimInstance Win32_ComputerSystem).UserName
            if (-not $user) { [Console]::Error.WriteLine('Nobody is signed in to the desktop, so there is no user to run it as. Sign in first (wait_for_vm until signed_in), or leave as_user out to run it as SYSTEM.'); exit 2 }
            $sid = (New-Object Security.Principal.NTAccount($user)).Translate([Security.Principal.SecurityIdentifier]).Value
            $home_ = (Get-CimInstance Win32_UserProfile | Where-Object SID -eq $sid).LocalPath
            # The user's own Temp: what's made here inherits their permissions.
            $dir = Join-Path $home_ 'AppData\\Local\\Temp\\utm-mcp-\(id)'
            # Tidy up after earlier runs that were still going when their call returned: their task
            # once the command has finished (its code file is there), and finished folders after a day.
            $temp = Split-Path $dir
            # (launch_app's tasks are its own, named utm-mcp-launch-, and tidy themselves.)
            foreach ($old in @(Get-ScheduledTask -TaskName 'utm-mcp-*' -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -notlike 'utm-mcp-launch-*' })) {
                $oldDir = Join-Path $temp $old.TaskName
                if ((Test-Path -LiteralPath (Join-Path $oldDir 'code')) -or -not (Test-Path -LiteralPath $oldDir)) {
                    Unregister-ScheduledTask -TaskName $old.TaskName -Confirm:$false -ErrorAction SilentlyContinue
                }
            }
            foreach ($oldDir in @(Get-ChildItem -LiteralPath $temp -Directory -Filter 'utm-mcp-*' -ErrorAction SilentlyContinue)) {
                if ((Test-Path -LiteralPath (Join-Path $oldDir.FullName 'code')) -and $oldDir.LastWriteTime -lt (Get-Date).AddDays(-1)) { Tidy $oldDir.FullName }
            }
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            function Put($name, $data) { [IO.File]::WriteAllBytes((Join-Path $dir $name), [Convert]::FromBase64String($data)) }
            \(puts)
            $name = 'utm-mcp-\(id)'
            $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument ('--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Path $dir 'run.ps1') + '"') -WorkingDirectory $home_
            $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel \(elevated ? "Highest" : "Limited")
            $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings | Out-Null
            Start-ScheduledTask -TaskName $name
            $code = Join-Path $dir 'code'
            $deadline = (Get-Date).AddSeconds(\(wait))
            do {
                Start-Sleep -Milliseconds 300
                if (Test-Path -LiteralPath $code) { break }
                $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
                # The command removed its own task: it keeps running, so keep waiting for its code.
                if (-not $task) { $gone = $true; $ended = $false; continue }
                $info = Get-ScheduledTaskInfo -TaskName $name
                # 267011: hasn't run yet; 267009: running.
                $ended = $task.State -ne 'Running' -and $info.LastTaskResult -ne 267011 -and $info.LastTaskResult -ne 267009
            } while (-not $ended -and (Get-Date) -lt $deadline)
            if (-not (Test-Path -LiteralPath $code)) {
                if (-not $ended) {
                    [Console]::Error.WriteLine("Still running as $user after \(wait)s. Its output is going to $dir\\out and $dir\\err, and its exit code goes to $dir\\code when it finishes: read them with read_guest_file. To stop it: run_command Stop-ScheduledTask $name.")
                    exit \(stillRunningCode)
                }
                Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
                $why = switch ($info.LastTaskResult) { 2147942402 { ': file not found' } 2147942405 { ': access denied' } default { '' } }
                [Console]::Error.WriteLine(("It didn't run as ${user}: task result 0x{0:X}" -f $info.LastTaskResult) + $why + '.')
                Tidy $dir
                exit 1
            }
            Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
            foreach ($stream in 'out', 'err') {
                $f = Join-Path $dir $stream
                if (Test-Path -LiteralPath $f) {
                    $text = [IO.File]::ReadAllText($f)
                    if ($stream -eq 'out') { [Console]::Out.Write($text) } else { [Console]::Error.Write($text) }
                }
            }
            $exit = [int](Get-Content -LiteralPath $code -Raw)
            Tidy $dir
            exit $exit
            """
    }

    /// Runs `command` in a Windows guest as the user signed in to the desktop, so it has their
    /// profile, settings (HKCU) and network drives, and anything it opens appears on their desktop.
    /// `elevated` runs it as administrator without a UAC prompt (the user must be an admin).
    public func runAsUser(_ command: String, shell: GuestShell, arguments: [String] = [], input: String? = nil,
                          elevated: Bool, timeout: TimeInterval, in vm: VirtualMachine) throws -> GuestCommandResult {
        if Self.usesSSH(vm) {
            return try macRun(command, shell: shell, arguments: arguments, input: input, timeout: timeout, asUser: true, elevated: elevated, in: vm)
        }
        guard shell != .sh else {
            throw ScriptError("as_user is for Windows guests (it uses the desktop session). In Linux, run it with sh and su/sudo -u instead.")
        }
        let script = Self.userRunScript(command: command, shell: shell, arguments: arguments, input: input,
                                        elevated: elevated, wait: Int(timeout))
        var result = try run(script, shell: .powershell, timeout: timeout + 90, in: vm)
        if result.exited && result.exitCode == Self.stillRunningCode && result.stderr.hasPrefix("Still running as") {
            result.note = "Exit code 259 here means it hasn't finished yet: it keeps running in the user's session (see stderr for where its output goes)."
        }
        return result
    }
}
