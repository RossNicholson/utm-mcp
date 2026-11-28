import Foundation

/// What went wrong in a guest, gathered in one go: logs, crash reports and dumps, copied to a
/// folder on the Mac, with a short summary of what's in it.
public struct Diagnostics: Sendable {
    /// The folder on the Mac.
    public let folder: String
    /// Short lines: error counts, crashes found, dumps copied or skipped.
    public let summary: [String]
    public let files: Int
    public let bytes: Int64
}

extension UTM {
    /// Biggest crash dump copied; bigger ones are listed but left in the guest.
    static let maxDumpBytes = 1_073_741_824

    static func windowsDiagnosticsScript(folder: String, hours: Int, dumps: Bool, dxdiag: Bool) -> String {
        """
        $ErrorActionPreference = 'Continue'
        $out = \(psLiteral(folder)); $hours = \(hours); $since = (Get-Date).AddHours(-$hours); $maxDump = \(maxDumpBytes)
        New-Item -ItemType Directory -Force -Path $out | Out-Null
        $summary = New-Object System.Collections.Generic.List[string]
        systeminfo.exe 2>&1 | Out-File -Encoding utf8 "$out\\systeminfo.txt"
        foreach ($log in 'Application', 'System') {
            $events = @(Get-WinEvent -FilterHashtable @{ LogName = $log; Level = 1, 2, 3; StartTime = $since } -ErrorAction SilentlyContinue)
            $events | Format-List TimeCreated, Id, LevelDisplayName, ProviderName, Message | Out-File -Width 500 -Encoding utf8 "$out\\events-$log.txt"
            $summary.Add("$log event log, last $hours h: $(@($events | Where-Object { $_.Level -le 2 }).Count) errors, $(@($events | Where-Object { $_.Level -eq 3 }).Count) warnings.")
        }
        foreach ($e in @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000, 1002; StartTime = $since } -ErrorAction SilentlyContinue)) {
            $p = $e.Properties
            # The message is the reliable source: the numbered properties differ between versions.
            if ($e.Id -eq 1000) {
                $module = if ($e.Message -match 'Faulting module name: ([^,\\r\\n]+)') { $Matches[1] } else { 'unknown module' }
                $code = if ($e.Message -match 'Exception code: (0x[0-9a-fA-F]+)') { $Matches[1] } else { 'unknown' }
                $summary.Add("Crash $($e.TimeCreated.ToString('s')): $($p[0].Value) $($p[1].Value) in $module, exception $code.")
            }
            else { $summary.Add("Hang $($e.TimeCreated.ToString('s')): $($p[0].Value) $($p[1].Value) stopped responding and was closed.") }
        }
        foreach ($e in @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; StartTime = $since } -ErrorAction SilentlyContinue)) {
            $summary.Add("Blue screen $($e.TimeCreated.ToString('s')): $($e.Message -replace '\\s+', ' ')")
        }
        $wer = Join-Path $out 'WER'; $reports = 0
        $werFolders = @('C:\\ProgramData\\Microsoft\\Windows\\WER\\ReportArchive', 'C:\\ProgramData\\Microsoft\\Windows\\WER\\ReportQueue') +
            @(Get-ChildItem 'C:\\Users\\*\\AppData\\Local\\Microsoft\\Windows\\WER\\ReportArchive', 'C:\\Users\\*\\AppData\\Local\\Microsoft\\Windows\\WER\\ReportQueue' -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName)
        foreach ($r in @(Get-ChildItem $werFolders -Directory -ErrorAction SilentlyContinue | Where-Object LastWriteTime -ge $since)) {
            New-Item -ItemType Directory -Force -Path $wer | Out-Null
            Get-ChildItem $r.FullName -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -ne '.dmp' -and $_.Length -lt 50MB } |
                ForEach-Object { New-Item -ItemType Directory -Force -Path (Join-Path $wer $r.Name) | Out-Null; Copy-Item $_.FullName (Join-Path $wer $r.Name) -Force }
            $reports++
        }
        if ($reports) { $summary.Add("$reports Windows Error Reporting report(s) copied (WER).") }
        if ($\(dumps ? "true" : "false")) {
            $dumpFolders = @('C:\\Windows\\Minidump', 'C:\\Windows\\System32\\config\\systemprofile\\AppData\\Local\\CrashDumps') +
                @(Get-ChildItem 'C:\\Users\\*\\AppData\\Local\\CrashDumps' -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName) +
                @(Get-ChildItem $werFolders -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName)
            $dumpOut = Join-Path $out 'dumps'
            foreach ($d in @(Get-ChildItem $dumpFolders -Filter *.dmp -File -ErrorAction SilentlyContinue) + @(Get-Item 'C:\\Windows\\MEMORY.DMP' -ErrorAction SilentlyContinue) | Where-Object LastWriteTime -ge $since) {
                if ($d.Length -le $maxDump) {
                    New-Item -ItemType Directory -Force -Path $dumpOut | Out-Null
                    Copy-Item $d.FullName (Join-Path $dumpOut ($d.Directory.Name + '-' + $d.Name)) -Force
                    $summary.Add("Dump copied: $($d.FullName) ($([math]::Round($d.Length / 1MB, 1)) MB).")
                } else { $summary.Add("Dump left in the guest (over 1 GB): $($d.FullName) ($([math]::Round($d.Length / 1GB, 1)) GB).") }
            }
        }
        if ($\(dxdiag ? "true" : "false")) {
            $p = Start-Process dxdiag.exe -ArgumentList "/t `"$out\\dxdiag.txt`"" -PassThru -WindowStyle Hidden
            if (-not $p.WaitForExit(120000)) { $p.Kill(); $summary.Add('dxdiag took over 2 minutes and was stopped.') }
            elseif (Test-Path "$out\\dxdiag.txt") {
                $dx = Get-Content "$out\\dxdiag.txt"
                $gpu = ($dx | Select-String -Pattern '^\\s*Card name:' | Select-Object -First 1) -replace '^\\s*Card name:\\s*', ''
                $ddi = ($dx | Select-String -Pattern '^\\s*DDI Version:' | Select-Object -First 1) -replace '^\\s*DDI Version:\\s*', ''
                $summary.Add("Graphics (dxdiag): $gpu, DirectX DDI $ddi.")
            }
        }
        $summary | Out-File -Encoding utf8 "$out\\summary.txt"
        $summary
        """
    }

    /// macOS: system and hardware overview, the unified log's errors and faults, crash and hang
    /// reports (.ips) from the system and every user, panic reports, and launchd jobs that exited
    /// with an error.
    static func macDiagnosticsScript(folder: String, hours: Int, dumps: Bool) -> String {
        """
        o=\(shQuote(folder)); h=\(hours); umask 077; mkdir -p "$o"; s="$o/summary.txt"
        { sw_vers; uname -a; uptime; df -h /; vm_stat; system_profiler SPHardwareDataType SPSoftwareDataType SPDisplaysDataType 2>/dev/null; } > "$o/system.txt" 2>&1
        log show --last "${h}h" --predicate 'messageType == error OR messageType == fault' --style compact > "$o/log-errors.txt" 2>&1
        log show --last 30m --style compact > "$o/log-last-30-minutes.txt" 2>&1
        launchctl list 2>/dev/null | awk 'NR > 1 && $2 != "0" && $2 != "-"' > "$o/failed-jobs.txt"
        e=$(grep -c ' E ' "$o/log-errors.txt" 2>/dev/null); f=$(grep -c ' F ' "$o/log-errors.txt" 2>/dev/null)
        echo "Unified log, last $h h: ${e:-0} errors, ${f:-0} faults (log-errors.txt)." > "$s"
        j=$(wc -l < "$o/failed-jobs.txt" | tr -d ' ')
        [ "$j" -gt 0 ] && echo "launchd jobs that last exited with an error: $j (failed-jobs.txt): $(awk '{print $3}' "$o/failed-jobs.txt" | head -8 | tr '\\n' ' ')" >> "$s"
        mkdir -p "$o/reports"
        for d in /Library/Logs/DiagnosticReports /Users/*/Library/Logs/DiagnosticReports; do
            [ -d "$d" ] || continue
            find "$d" -maxdepth 2 -type f \\( -name '*.ips' -o -name '*.crash' -o -name '*.hang' -o -name '*.panic' -o -name '*.diag' \\) -mmin -$((h * 60)) -size -100M 2>/dev/null | while IFS= read -r r; do cp "$r" "$o/reports/"; done
        done
        n=$(ls "$o/reports" | wc -l | tr -d ' ')
        if [ "$n" -gt 0 ]; then
            echo "Crash, hang and panic reports: $n (reports): $(ls "$o/reports" | sed -E 's/[-_][0-9]{4}-[0-9]{2}-[0-9]{2}.*//' | sort | uniq -c | awk '{printf "%s%s x%s", (NR > 1 ? ", " : ""), $2, $1}')." >> "$s"
            p=$(ls "$o/reports" | grep -ciE 'panic')
            [ "${p:-0}" -gt 0 ] && echo "Kernel panics: $p." >> "$s"
        else rmdir "$o/reports"; fi
        if \(dumps ? "true" : "false") && [ -d /cores ]; then
            mkdir -p "$o/cores"
            find /cores -maxdepth 1 -type f -mmin -$((h * 60)) -size -1024M 2>/dev/null | while IFS= read -r c; do cp "$c" "$o/cores/"; done
            c=$(ls "$o/cores" | wc -l | tr -d ' '); [ "$c" -gt 0 ] && echo "Core dumps copied: $c (cores)." >> "$s" || rmdir "$o/cores"
        fi
        cat "$s"
        """
    }

    static func linuxDiagnosticsScript(folder: String, hours: Int, dumps: Bool) -> String {
        """
        o=\(shQuote(folder)); h=\(hours); umask 077; mkdir -p "$o"; s="$o/summary.txt"
        { uname -a; cat /etc/os-release; uptime; df -h; free -m; } > "$o/system.txt" 2>&1
        journalctl --since "-${h}h" -p warning --no-pager > "$o/journal-warnings.txt" 2>&1
        journalctl -b --no-pager -n 5000 > "$o/journal-this-boot.txt" 2>&1
        dmesg > "$o/dmesg.txt" 2>&1 || journalctl -k -b --no-pager > "$o/dmesg.txt" 2>&1
        systemctl --failed --no-pager > "$o/failed-units.txt" 2>&1
        [ -f /var/log/cloud-init-output.log ] && cp /var/log/cloud-init-output.log "$o/"
        e=$(journalctl --since "-${h}h" -p err --no-pager -q 2>/dev/null | wc -l)
        w=$(journalctl --since "-${h}h" -p warning --no-pager -q 2>/dev/null | wc -l)
        echo "Journal, last $h h: $e error lines, $((w - e)) warnings." > "$s"
        f=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\\n' ' ')
        [ -n "$f" ] && echo "Failed services: $f" >> "$s"
        k=$(dmesg 2>/dev/null | grep -ciE 'oops|panic|segfault|call trace|out of memory')
        [ "${k:-0}" -gt 0 ] && echo "Kernel log: $k line(s) about oopses, panics, segfaults or running out of memory (dmesg.txt)." >> "$s"
        if command -v coredumpctl >/dev/null; then
            coredumpctl list --since "-${h}h" --no-pager > "$o/coredumps.txt" 2>&1
            n=$(coredumpctl list --since "-${h}h" --no-legend --no-pager 2>/dev/null | wc -l)
            [ "$n" -gt 0 ] && echo "Core dumps (systemd-coredump): $n, listed in coredumps.txt: $(coredumpctl list --since "-${h}h" --no-legend --no-pager 2>/dev/null | awk '{print $(NF-1)}' | sort | uniq -c | awk '{printf "%s%s x%s", (NR > 1 ? ", " : ""), $2, $1}')." >> "$s"
        fi
        if \(dumps ? "true" : "false"); then
            mkdir -p "$o/crashes"
            find /var/crash /var/lib/systemd/coredump -maxdepth 1 -type f -mmin -$((h * 60)) -size -1024M 2>/dev/null | while IFS= read -r c; do cp "$c" "$o/crashes/"; done
            c=$(ls "$o/crashes" | wc -l); [ "$c" -gt 0 ] && echo "Crash files copied: $c (crashes)." >> "$s" || rmdir "$o/crashes"
        fi
        cat "$s"
        """
    }

    /// Gathers logs, crash reports and dumps from the last `hours` in the guest into `hostFolder`.
    public func collectDiagnostics(_ vm: VirtualMachine, hours: Int, dumps: Bool, dxdiag: Bool, to hostFolder: String, policy: Policy = Policy()) throws -> Diagnostics {
        let windows = try guestIsWindows(shell: .none, command: "probe", in: vm)
        let id = UUID().uuidString.prefix(8)
        let guestFolder = windows ? "C:\\Windows\\Temp\\utm-mcp-diagnostics-\(id)" : "/tmp/utm-mcp-diagnostics-\(id)"
        let result = windows
            ? try run(Self.windowsDiagnosticsScript(folder: guestFolder, hours: hours, dumps: dumps, dxdiag: dxdiag), shell: .powershell, timeout: 900, in: vm)
            : Self.usesSSH(vm)
            ? try run(Self.macDiagnosticsScript(folder: guestFolder, hours: hours, dumps: dumps), shell: .sh, timeout: 900, in: vm)
            : try run(Self.linuxDiagnosticsScript(folder: guestFolder, hours: hours, dumps: dumps), shell: .sh, timeout: 600, in: vm)
        defer {
            _ = windows
                ? try? run("Remove-Item -LiteralPath \(psLiteral(guestFolder)) -Recurse -Force -ErrorAction SilentlyContinue", shell: .powershell, timeout: 120, in: vm)
                : try? run("rm -rf \(Self.shQuote(guestFolder))", shell: .sh, timeout: 60, in: vm)
        }
        guard result.exited else {
            throw ScriptError("Gathering diagnostics in \(vm.name) took too long (pid \(result.pid) is still going).")
        }
        guard (try? guestIsFolder(guestFolder, in: vm)) == true else {
            throw ScriptError("Gathering diagnostics in \(vm.name) failed: \((result.stderr + result.stdout).trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))")
        }
        let copy = try copyFolderFromGuest(guestPath: guestFolder, hostPath: hostFolder, policy: policy, in: vm)
        let summary = result.stdout.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return Diagnostics(folder: copy.path, summary: summary, files: copy.files, bytes: copy.bytes)
    }
}
