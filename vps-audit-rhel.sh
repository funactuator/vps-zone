#!/usr/bin/env bash
# vps-audit-rhel.sh — read-only VPS security audit for RHEL / AlmaLinux / Rocky
# Usage: sudo ./vps-audit-rhel.sh            # full output
#        sudo ./vps-audit-rhel.sh > audit.txt
# Makes NO changes. Safe to run on production.

set -uo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo "WARNING: not running as root; some checks may be incomplete." >&2
  echo
fi

sec() { printf '\n===== %s =====\n' "$1"; }

sec "SYSTEM"
date -Is
hostnamectl 2>/dev/null | head -8
[ -r /etc/os-release ] && . /etc/os-release && echo "OS: $PRETTY_NAME"
uname -a
uptime
[ -f /var/run/reboot-required ] && echo "REBOOT REQUIRED: yes" || echo "REBOOT REQUIRED: check manually"

sec "RESOURCES"
free -h
echo
df -hT /
echo
swapon --show 2>/dev/null || true
echo
nproc

sec "TIME"
timedatectl 2>/dev/null | head -8 || date

sec "SSH EFFECTIVE CONFIG"
if command -v sshd >/dev/null 2>&1; then
  sshd -T 2>/dev/null | grep -Ei '^(port|listenaddress|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|permitemptypasswords|maxauthtries|logingracetime|x11forwarding|allowusers|allowgroups)' \
    || echo "sshd -T failed (need root?)"
else
  echo "sshd not installed"
fi

sec "SSH FILES"
ls -la /etc/ssh/sshd_config /etc/ssh/sshd_config.d/ 2>/dev/null || true
grep -RhsE '^\s*(PermitRootLogin|PasswordAuthentication|KbdInteractiveAuthentication|MaxAuthTries|LoginGraceTime|X11Forwarding)' \
  /etc/ssh/sshd_config /etc/ssh/sshd_config.d/ 2>/dev/null || true

sec "FIREWALLD"
if command -v firewall-cmd >/dev/null 2>&1; then
  firewall-cmd --state 2>&1
  firewall-cmd --get-active-zones 2>&1
  firewall-cmd --list-all-zones 2>&1
else
  echo "firewalld: not installed"
fi

sec "LISTENERS"
ss -tulpn 2>/dev/null || echo "ss unavailable"

sec "USERS"
echo "--- login-capable ---"
getent passwd | awk -F: '$7 ~ /(bash|sh|zsh)$/ {print $1" uid="$3" home="$6" shell="$7}'
echo "--- wheel group ---"
getent group wheel 2>/dev/null || true
echo "--- recent logins ---"
last -n 8 2>/dev/null | head -10 || true

sec "AUTHORIZED KEYS"
for f in /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys; do
  [ -f "$f" ] || continue
  echo "-- $f"
  ls -l "$f"
  echo "keys: $(grep -cE '^(ssh-|ecdsa-|sk-)' "$f" 2>/dev/null || echo 0)"
  ssh-keygen -lf "$f" 2>/dev/null || true
done

sec "TAILSCALE"
if command -v tailscale >/dev/null 2>&1; then
  tailscale status 2>&1 | head -20
  echo "ip4: $(tailscale ip -4 2>/dev/null | head -1)"
  echo "tailscaled enabled: $(systemctl is-enabled tailscaled 2>/dev/null || echo unknown)"
  tailscale status --json 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); s=d["Self"]; print("KeyExpiry:", s.get("KeyExpiry")); print("Tags:", s.get("Tags"))' 2>/dev/null || true
else
  echo "tailscale: not installed"
fi

sec "UPDATES"
if command -v dnf >/dev/null 2>&1; then
  echo "dnf-automatic.timer: $(systemctl is-active dnf-automatic.timer 2>/dev/null) / $(systemctl is-enabled dnf-automatic.timer 2>/dev/null)"
  echo "packages to update: $(dnf -q check-update 2>/dev/null | grep -c '^[a-zA-Z0-9]' || true)"
  echo "security advisories: $(dnf -q updateinfo list --security 2>/dev/null | wc -l)"
fi

sec "SERVICES"
for s in sshd firewalld tailscaled chronyd dnf-automatic.timer cockpit.socket kdump; do
  act=$(systemctl is-active "$s" 2>/dev/null | head -n1)
  en=$(systemctl is-enabled "$s" 2>/dev/null | head -n1)
  printf '%-24s active=%-10s enabled=%s\n' "$s" "${act:-unknown}" "${en:-unknown}"
done
echo "--- failed units ---"
systemctl --failed --no-legend 2>/dev/null || true

sec "SELINUX"
sestatus 2>/dev/null | head -6 || echo "sestatus unavailable"

sec "FILESYSTEM HYGIENE"
echo "world-writable files in /etc /root /home:"
find /etc /root /home -xdev -perm -0002 -type f 2>/dev/null | head -20 || true
echo "SUID binaries: $(find / -xdev -perm -4000 -type f 2>/dev/null | wc -l)"

sec "SYSCTL (selected)"
sysctl -n net.ipv4.tcp_syncookies net.ipv4.conf.all.accept_redirects \
  kernel.dmesg_restrict kernel.kptr_restrict kernel.yama.ptrace_scope \
  vm.swappiness fs.protected_symlinks 2>/dev/null || true

echo
echo "===== AUDIT COMPLETE ====="
