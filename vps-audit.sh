#!/usr/bin/env bash
# vps-audit.sh — read-only VPS security audit (Debian/Ubuntu)
# Usage: sudo ./vps-audit.sh            # full output
#        sudo ./vps-audit.sh > audit.txt
# Makes NO changes. Safe to run on a production box.

set -uo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo "WARNING: not running as root; some checks (sshd -T, ufw, keys) may be incomplete." >&2
  echo
fi

sec() { printf '\n===== %s =====\n' "$1"; }

sec "SYSTEM"
date -Is
hostname
[ -r /etc/os-release ] && . /etc/os-release && echo "OS: $PRETTY_NAME"
uname -a
uptime
echo "Boot: $(uptime -s 2>/dev/null || echo unknown)"
[ -f /var/run/reboot-required ] && echo "REBOOT REQUIRED: yes" || echo "REBOOT REQUIRED: no"

sec "RESOURCES"
free -h
echo
df -hT / /boot 2>/dev/null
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

sec "LISTENERS"
ss -tulpn 2>/dev/null || netstat -tulpn 2>/dev/null || echo "ss/netstat unavailable"

sec "FIREWALL"
if command -v ufw >/dev/null 2>&1; then
  ufw status verbose 2>&1
else
  echo "ufw: not installed"
fi
echo "--- IPv4 policy ---"
iptables -S 2>/dev/null | head -5 || true
echo "--- IPv6 policy ---"
ip6tables -S 2>/dev/null | head -5 || true

sec "USERS"
echo "--- login-capable ---"
getent passwd | awk -F: '$7 ~ /(bash|sh|zsh)$/ {print $1" uid="$3" home="$6" shell="$7}'
echo "--- sudo group ---"
getent group sudo 2>/dev/null || true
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
  echo "ip6: $(tailscale ip -6 2>/dev/null | head -1)"
  echo "tailscaled enabled: $(systemctl is-enabled tailscaled 2>/dev/null || echo unknown)"
  tailscale status --json 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); s=d["Self"]; print("KeyExpiry:", s.get("KeyExpiry")); print("Tags:", s.get("Tags"))' 2>/dev/null || true
else
  echo "tailscale: not installed"
fi

sec "UPDATES"
if command -v apt-get >/dev/null 2>&1; then
  echo "unattended-upgrades: $(systemctl is-active unattended-upgrades 2>/dev/null || echo unknown) / $(systemctl is-enabled unattended-upgrades 2>/dev/null || echo unknown)"
  apt-get -s upgrade 2>/dev/null | grep -c '^Inst' | xargs -I{} echo "packages to upgrade: {}"
  [ -r /etc/apt/apt.conf.d/20auto-upgrades ] && cat /etc/apt/apt.conf.d/20auto-upgrades
fi

sec "SERVICES"
for s in ssh ufw tailscaled unattended-upgrades fail2ban; do
  act=$(systemctl is-active "$s" 2>/dev/null | head -n1)
  en=$(systemctl is-enabled "$s" 2>/dev/null | head -n1)
  printf '%-24s active=%-10s enabled=%s\n' "$s" "${act:-unknown}" "${en:-unknown}"
done
echo "note: ufw is a oneshot unit; trust 'ufw status' above, not systemd active state."
echo "--- failed units ---"
systemctl --failed --no-legend 2>/dev/null || true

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
