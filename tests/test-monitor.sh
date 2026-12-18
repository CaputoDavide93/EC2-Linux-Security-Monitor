#!/bin/bash
# Plain-bash tests for security-monitor.sh. They need no root, no ClamAV and no
# package manager: apt-get and dnf are replaced by stubs on PATH.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILED=0

pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; FAILED=$((FAILED + 1)); }

# Source the script in a subshell-safe way: it only runs main when executed.
load_monitor() {
    # shellcheck source=/dev/null
    . "$ROOT/security-monitor.sh"
    set +e +o pipefail
}

make_stubs() {
    # $1 = apt-get upgrade exit status, $2 = dnf upgrade exit status
    local bin="$WORK/bin"
    mkdir -p "$bin"
    cat > "$bin/apt-get" <<STUB
#!/bin/sh
case "\$*" in
    *"-s upgrade"*) echo "Inst libfoo [1.0] (1.1 stable)" ;;
    *upgrade*) echo "Setting up libfoo (1.1)"; exit $1 ;;
esac
exit 0
STUB
    cat > "$bin/dnf" <<STUB
#!/bin/sh
case "\$*" in
    *check-update*) echo "foo.x86_64 1.1 updates" ;;
    *upgrade*) echo "Upgrading foo"; exit $2 ;;
esac
exit 0
STUB
    chmod +x "$bin/apt-get" "$bin/dnf"
}

# --- exclude logic ------------------------------------------------------------
(
    load_monitor
    # shellcheck disable=SC2034  # read by build_scan_excludes
    QUARANTINE_DIR="/var/lib/security-monitor/quarantine"
    # shellcheck disable=SC2034
    SCAN_EXCLUDE_DIRS=""
    build_scan_excludes

    matches() { # path -> 0 when any exclude regex matches
        local arg
        for arg in "${SCAN_EXCLUDES[@]}"; do
            printf '%s\n' "$1" | grep -Eq -- "${arg#--exclude-dir=}" && return 0
        done
        return 1
    }

    status=0
    for path in /tmp/.cache /tmp/.cache/evil /home/u/node_modules /home/u/node_modules/x \
                /tmp/.git /tmp/.git/hooks /var/tmp/.cache /sysadmin /var/lib/security-monitor/quarantine-old; do
        if matches "$path"; then echo "  wrongly excluded: $path"; status=1; fi
    done
    for path in /sys /sys/kernel /proc/1 /dev/shm /var/lib/security-monitor/quarantine \
                /var/lib/security-monitor/quarantine/f; do
        if ! matches "$path"; then echo "  not excluded: $path"; status=1; fi
    done
    exit "$status"
) && pass "default excludes skip only pseudo filesystems and the quarantine" \
  || fail "default excludes skip only pseudo filesystems and the quarantine"

(
    load_monitor
    # shellcheck disable=SC2034  # read by build_scan_excludes
    QUARANTINE_DIR="/q"
    # shellcheck disable=SC2034  # read by build_scan_excludes
    SCAN_EXCLUDE_DIRS='^/home/[^/]+/\.cache(/|$) ^/opt/big$'
    build_scan_excludes
    printf '%s\n' "${SCAN_EXCLUDES[@]}" | grep -Fxq -- '--exclude-dir=^/opt/big$' \
        && printf '%s\n' "${SCAN_EXCLUDES[@]}" | grep -Fxq -- '--exclude-dir=^/home/[^/]+/\.cache(/|$)'
) && pass "SCAN_EXCLUDE_DIRS entries are passed through" \
  || fail "SCAN_EXCLUDE_DIRS entries are passed through"

# --- update status ------------------------------------------------------------
run_updates() { # os, apt rc, dnf rc -> prints output, then "FAILED=<n> APPLIED=<n>"
    make_stubs "$2" "$3"
    (
        load_monitor
        PATH="$WORK/bin:$PATH"
        # shellcheck disable=SC2034  # read by apply_system_updates
        OS="$1"
        # Run in this shell, not in $(...), so the globals survive.
        apply_system_updates > "$WORK/updates.out" 2>&1
        cat "$WORK/updates.out"
        echo "FAILED=$UPDATES_FAILED APPLIED=$UPDATES_APPLIED"
    )
}

for os_rc in "ubuntu 100 0" "amzn 0 1"; do
    # shellcheck disable=SC2086
    set -- $os_rc
    out=$(run_updates "$1" "$2" "$3")
    if echo "$out" | grep -q "Updates applied"; then fail "$1: failed upgrade must not print 'Updates applied'"
    elif echo "$out" | grep -q "Updates FAILED" && echo "$out" | grep -q "FAILED=1 APPLIED=0"; then
        pass "$1: failed upgrade is reported and not counted as applied"
    else fail "$1: failed upgrade is reported"; echo "$out"; fi
done

out=$(run_updates ubuntu 0 0)
if echo "$out" | grep -q "Updates applied" && echo "$out" | grep -q "FAILED=0 APPLIED=1"; then
    pass "ubuntu: successful upgrade is reported as applied"
else fail "ubuntu: successful upgrade is reported as applied"; echo "$out"; fi

out=$(run_updates amzn 0 0)
if echo "$out" | grep -q "Updates applied" && echo "$out" | grep -q "FAILED=0 APPLIED=1"; then
    pass "amzn: successful upgrade is reported as applied"
else fail "amzn: successful upgrade is reported as applied"; echo "$out"; fi

[ "$FAILED" -eq 0 ] && echo "ALL PASSED" || { echo "$FAILED test(s) failed"; exit 1; }
