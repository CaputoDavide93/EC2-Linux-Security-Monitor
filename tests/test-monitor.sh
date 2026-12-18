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

# --- dry run ------------------------------------------------------------------
# `scan --dry-run` must change nothing: no upgrade, no quarantine move, no status.json,
# no alert. Each check also runs the same code with the dry run off, so a stub that
# silently stopped recording could not make it pass.
make_stubs 0 0
for os in ubuntu amzn; do
    out=$(
        load_monitor
        PATH="$WORK/bin:$PATH"
        # shellcheck disable=SC2034  # read by apply_system_updates
        OS="$os"
        DRY_RUN=1
        apply_system_updates > "$WORK/dry.out" 2>&1
        cat "$WORK/dry.out"
        echo "FAILED=$UPDATES_FAILED APPLIED=$UPDATES_APPLIED AVAILABLE=$UPDATES_AVAILABLE"
    )
    if echo "$out" | grep -q "Updates applied\|Setting up\|Upgrading"; then fail "$os: dry run must not upgrade"; echo "$out"
    elif echo "$out" | grep -q "none applied" && echo "$out" | grep -q "FAILED=0 APPLIED=0 AVAILABLE=1"; then
        pass "$os: dry run counts pending updates and applies none"
    else fail "$os: dry run counts pending updates"; echo "$out"; fi
done

cat > "$WORK/bin/clamscan" <<STUB
#!/bin/sh
echo "\$*" > "$WORK/clamscan.args"
echo "Infected files: 0"
exit 0
STUB
chmod +x "$WORK/bin/clamscan"
for dry in 1 0; do
    rm -f "$WORK/clamscan.args"
    (
        load_monitor
        PATH="$WORK/bin:$PATH"
        # shellcheck disable=SC2034  # read by scan_for_malware
        DRY_RUN=$dry QUARANTINE_ENABLED=yes QUARANTINE_DIR="$WORK/q" LOG_DIR="$WORK" QUICK_SCAN_PATHS="$WORK"
        scan_for_malware quick > /dev/null 2>&1
    )
    if [ "$dry" -eq 1 ]; then
        if [ -f "$WORK/clamscan.args" ] && ! grep -q -- "--move" "$WORK/clamscan.args" && [ ! -d "$WORK/q" ]; then
            pass "dry run scans without --move and creates no quarantine directory"
        else fail "dry run scans without --move"; cat "$WORK/clamscan.args" 2>/dev/null; fi
    else
        if grep -q -- "--move=$WORK/q" "$WORK/clamscan.args" 2>/dev/null; then
            pass "a normal scan still quarantines with --move"
        else fail "a normal scan still quarantines with --move"; cat "$WORK/clamscan.args" 2>/dev/null; fi
    fi
done

if command -v jq > /dev/null 2>&1; then
    printf 'Scanned files: 3\nInfected files: 1\n' > "$WORK/scan.log"
    for dry in 1 0; do
        rm -f "$WORK/status.json" "$WORK/alerted"
        (
            load_monitor
            # shellcheck disable=SC2034  # read by save_scan_results
            DRY_RUN=$dry STATUS_FILE="$WORK/status.json" SCAN_LOG="$WORK/scan.log" LOG_DIR="$WORK/none" \
                ALERT_COMMAND="cat > $WORK/alerted"
            save_scan_results "2026-01-01T00:00:00+00:00" quick > /dev/null 2>&1
        )
        if [ "$dry" -eq 1 ]; then
            if [ ! -e "$WORK/status.json" ] && [ ! -e "$WORK/alerted" ]; then
                pass "dry run writes no status.json and sends no alert"
            else fail "dry run writes no status.json and sends no alert"; fi
        else
            if [ -s "$WORK/status.json" ] && [ -s "$WORK/alerted" ]; then
                pass "a normal scan writes status.json and sends the alert"
            else fail "a normal scan writes status.json and sends the alert"; fi
        fi
    done
else
    echo "skip - dry-run status.json test needs jq"
fi

# --- installer: supported systems and unattended-upgrades origins -------------
check_os() { # os ver -> exit status of assert_supported_os
    # shellcheck source=/dev/null disable=SC2034  # OS and VER are read by assert_supported_os
    ( . "$ROOT/security-manager.sh"; set +e; OS="$1"; VER="$2"; show_status() { :; }; assert_supported_os )
}
for case_ in "ubuntu 24.04 0" "ubuntu 26.04 0" "debian 13 0" "amzn 2023 0" "amzn 2 1" "fedora 44 1" "rhel 9 1"; do
    # shellcheck disable=SC2086
    set -- $case_
    check_os "$1" "$2" > /dev/null 2>&1; rc=$?
    if [ "$rc" -eq "$3" ]; then pass "installer: $1 $2 is $([ "$3" -eq 0 ] && echo accepted || echo refused)"
    else fail "installer: $1 $2 expected status $3, got $rc"; fi
done

# shellcheck source=/dev/null
deb=$( . "$ROOT/security-manager.sh"; set +e; OS=debian; unattended_origins )
# shellcheck source=/dev/null disable=SC2034  # OS is read by unattended_origins
ubu=$( . "$ROOT/security-manager.sh"; set +e; OS=ubuntu; unattended_origins )
if echo "$deb" | grep -q 'label=Debian-Security' && ! echo "$deb" | grep -q 'distro_id'; then
    pass "debian: unattended-upgrades uses the Debian-Security origin"
else fail "debian: unattended-upgrades uses the Debian-Security origin"; echo "$deb"; fi
if echo "$ubu" | grep -q '"${distro_id}:${distro_codename}-security"'; then
    pass "ubuntu: unattended-upgrades uses the Ubuntu security origin"
else fail "ubuntu: unattended-upgrades uses the Ubuntu security origin"; echo "$ubu"; fi

[ "$FAILED" -eq 0 ] && echo "ALL PASSED" || { echo "$FAILED test(s) failed"; exit 1; }
