import Foundation

/// install_app for macOS guests: .pkg (installer), .dmg (an app or a package inside), .zip (the
/// same) and .app bundles, installed as root for all users. Reports which apps appeared or changed
/// in /Applications, and which package receipts are new.
extension UTM {
    static func macInstallScript(path: String, timeout: Int, deleteAfter: Bool) -> String {
        """
        f=\(shQuote(path)); limit=\(timeout); del=\(deleteAfter ? "yes" : "no")
        w=$(mktemp -d /var/tmp/utm-mcp-install.XXXXXX); log="$w/install.log"; start=$(date +%s)
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        json() { printf '%s' "$1" | sed 's/\\\\/\\\\\\\\/g; s/"/\\\\"/g' | tr -d '\\000-\\037'; }
        snap() {
            for a in /Applications/*.app /Applications/*/*.app /Applications/Utilities/*.app; do
                [ -d "$a" ] || continue
                p="$a/Contents/Info.plist"
                printf '%s\\t%s\\t%s\\t%s\\n' "$a" "$(defaults read "$p" CFBundleShortVersionString 2>/dev/null)" "$(defaults read "$p" CFBundleIdentifier 2>/dev/null)" "$(defaults read "$p" CFBundleName 2>/dev/null)"
            done | sort -u
        }
        snap > "$w/before"; pkgutil --pkgs | sort > "$w/pkgs-before"
        code=; timedout=false; err=; cmd=
        # Runs "$@" with its output in the log, stopping it after the time limit.
        timed() {
            "$@" >> "$log" 2>&1 &
            p=$!; left=$(( limit - ($(date +%s) - start) ))
            while kill -0 $p 2>/dev/null; do
                if [ $left -le 0 ]; then kill $p 2>/dev/null; sleep 2; kill -9 $p 2>/dev/null; timedout=true; break; fi
                sleep 1; left=$((left - 1))
            done
            wait $p; return $?
        }
        # Installs whatever $1 is: a package or an app bundle.
        put() {
            case "$1" in
            *.pkg|*.mpkg) kind=${kind:-pkg}; cmd="installer -pkg $1 -target /"; timed installer -pkg "$1" -target / -verboseR; code=$? ;;
            *.app) kind=${kind:-app}; n=$(basename "$1"); cmd="ditto $1 /Applications/$n"
                rm -rf "/Applications/$n.utm-mcp-old"; [ -e "/Applications/$n" ] && mv "/Applications/$n" "/Applications/$n.utm-mcp-old"
                if timed ditto "$1" "/Applications/$n"; then code=0; rm -rf "/Applications/$n.utm-mcp-old"
                else code=1; rm -rf "/Applications/$n"; [ -e "/Applications/$n.utm-mcp-old" ] && mv "/Applications/$n.utm-mcp-old" "/Applications/$n"; fi ;;
            *) code=1; err="Don't know how to install $1." ;;
            esac
        }
        # The first package or app in folder $1 (top level, then one down).
        pick() {
            for pat in '*.pkg' '*.mpkg' '*.app'; do
                r=$(find "$1" -maxdepth 2 -name "$pat" -not -path '*/.*' -not -path '*.app/*' 2>/dev/null | head -1)
                [ -n "$r" ] && { echo "$r"; return; }
            done
        }
        if [ ! -e "$f" ]; then code=1; err="No installer at $f in the guest."
        else
            case "$(echo "$f" | tr 'A-Z' 'a-z')" in
            *.pkg|*.mpkg|*.app|*.app/) put "${f%/}" ;;
            *.dmg) kind=dmg; m="$w/mount"; mkdir "$m"
                # yes answers a licence agreement, if the image has one.
                if yes | hdiutil attach -nobrowse -noverify -noautoopen -readonly -mountpoint "$m" "$f" >> "$log" 2>&1; then
                    t=$(pick "$m"); if [ -n "$t" ]; then put "$t"; cmd="hdiutil attach, $cmd"; else code=1; err="The disk image has no .app or .pkg in it."; fi
                    hdiutil detach "$m" -force >> "$log" 2>&1
                else code=1; err="hdiutil couldn't open the disk image (see the log)."; fi ;;
            *.zip) kind=zip; x="$w/unzipped"; mkdir "$x"
                if ditto -x -k "$f" "$x" >> "$log" 2>&1; then
                    t=$(pick "$x"); if [ -n "$t" ]; then put "$t"; cmd="ditto -x -k, $cmd"; else code=1; err="The zip has no .app or .pkg in it."; fi
                else code=1; err="ditto couldn't unpack the zip (see the log)."; fi ;;
            *) code=1; err="install_app in macOS takes a .pkg, .dmg, .zip or .app." ;;
            esac
        fi
        snap > "$w/after"; pkgutil --pkgs | sort > "$w/pkgs-after"
        apps() {
            first=yes; printf '['
            while IFS="$(printf '\\t')" read -r a v id n; do
                [ -n "$a" ] || continue
                [ $first = yes ] || printf ','; first=no
                printf '{"key":"%s","name":"%s","version":"%s","location":"%s"}' "$(json "$id")" "$(json "${n:-$(basename "$a" .app)}")" "$(json "$v")" "$(json "$a")"
            done
            printf ']'
        }
        added=$(cut -f1 "$w/before" | sort > "$w/b1"; cut -f1 "$w/after" | sort > "$w/a1"; comm -13 "$w/b1" "$w/a1" | while read -r a; do grep -F "$a$(printf '\\t')" "$w/after"; done | apps)
        updated=$(comm -13 "$w/before" "$w/after" | while IFS="$(printf '\\t')" read -r a rest; do grep -qF "$a$(printf '\\t')" "$w/before" && printf '%s\\t%s\\n' "$a" "$rest"; done | apps)
        removed=$(comm -23 "$w/b1" "$w/a1" | while read -r a; do grep -F "$a$(printf '\\t')" "$w/before"; done | apps)
        receipts=$(comm -13 "$w/pkgs-before" "$w/pkgs-after" | tr '\\n' ' ' | sed 's/ $//')
        excerpt=; [ "${code:-1}" != 0 ] && excerpt=$(tail -c 3000 "$log")
        cp "$log" /var/tmp/utm-mcp-install-last.log 2>/dev/null
        [ $del = yes ] && { rm -rf "$f"; rmdir "$(dirname "$f")" 2>/dev/null; }
        rm -rf "$w"
        printf '{"kind":"%s","command":"%s","exitCode":%s,"seconds":%s,"timedOut":%s,"log":"/var/tmp/utm-mcp-install-last.log","logExcerpt":%s,"added":%s,"updated":%s,"removed":%s,"package":%s,"error":%s}\\n' \\
            "${kind:-unknown}" "$(json "$cmd")" "$( [ $timedout = true ] && echo null || echo "${code:-1}")" "$(( $(date +%s) - start ))" "$timedout" \\
            "$( [ -n "$excerpt" ] && printf '"%s"' "$(json "$excerpt")" || echo null)" "$added" "$updated" "$removed" \\
            "$( [ -n "$receipts" ] && printf '"%s"' "$(json "$receipts")" || echo null)" "$( [ -n "$err" ] && printf '"%s"' "$(json "$err")" || echo null)"
        """
    }
}
