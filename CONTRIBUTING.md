# 🤝 Contributing

Thanks for your interest in improving EC2 - Linux Security Monitor.

---

## 🚀 Getting started

```bash
git clone https://github.com/YOUR_USERNAME/EC2-Linux-Security-Monitor.git
cd EC2-Linux-Security-Monitor
git checkout -b feature/your-feature
```

---

## 🧪 Before you open a PR

CI ([lint.yml](.github/workflows/lint.yml)) runs these on every push to `main` and every PR. Run them
locally first. They're the whole gate:

```bash
make check    # runs everything below, the tests and the diagram check
bash tests/test-monitor.sh   # excludes, update status, --dry-run, installer checks; no root, no ClamAV
shellcheck --severity=warning security-monitor.sh security-manager.sh
bash -n security-monitor.sh && bash -n security-manager.sh
bash -n security-monitor.conf && ( set -eu; . ./security-monitor.conf )
```

If you changed a schedule default, validate it:

```bash
systemd-analyze calendar "*-*-* 02:00:00"
```

The tests stub the package managers and ClamAV and do not start systemd, so exercising your change on a real host still matters.
Ubuntu and Amazon Linux 2023 are the two supported targets; say in the PR which you tested
on. A cheap way to test a scan end to end without real malware is the EICAR test file:

```bash
printf 'X5O!P%%@AP[4\\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*' > /root/eicar.txt
sudo security-monitor scan
```

---

## 📋 Code style

Both scripts are `set -euo pipefail` Bash. Beyond shellcheck:

- **Quote every expansion**: `"$var"`, `"${arr[@]}"`. Use arrays for argument lists, never
  a string you rely on word-splitting.
- **Never call a function inside `$(( ))`.** Bash treats the name as an unset variable, so
  the call silently evaluates to `0`. Use `func || rc=$?`.
- **Don't capture a function's stdout with `$(...)` if it also prints progress**, the
  progress disappears. Return values through a global instead.
- **`systemctl is-active` with multiple units is an AND**, and unit names differ per distro.
  Resolve the name through `clamd_unit()`.
- **Capture exit codes with `cmd || rc=$?`**, not `if ! cmd; then rc=$?`, which yields the
  status of the negation (always `0`).
- **New tunables go in [security-monitor.conf](security-monitor.conf)** with a default in
  both scripts' header block. Never hardcode a value the dashboard also displays.

### The documentation rule

**The dashboard and the README must never state something the code doesn't check.** No
hardcoded dates, no placeholder status text, no fabricated "Type: all packages current"
lines. If a value can't be determined, say `unknown`, don't invent a plausible one.

---

## 📝 Commits

```text
type(scope): description
```

Types: `feat`, `fix`, `docs`, `style`, `refactor`, `chore`.

---

## 🐛 Reporting an environment or a bug

This is the most useful contribution: tell us what works and what does not. Say which distribution, release and instance type you ran it on, and whether you ran the installer or only a scan. Include the distribution and version, `bash --version`, `security-monitor version`, the
exact command, and what you expected versus what happened. For scheduling problems add
`systemctl list-timers 'security-monitor-*'` and
`journalctl -u security-monitor-scan.service`.

---

## 💡 Feature requests

Open an issue with the use case, the security benefit, and which distros it would affect.

---

## 🔒 Security issues

Do not open a public issue. See [SECURITY.md](SECURITY.md).
