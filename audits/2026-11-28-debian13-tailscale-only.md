# Debian 13 VPS Hardening — Tailscale-Only

> **Public sanitized version.** IPs use documentation ranges (RFC 5737 / RFC 3849). Hostnames, tailnet IDs, and key fingerprints are placeholders/redacted. No private key material is included.


**Date:** 2026-11-28
**Host:** `vps-node-01` / `203.0.113.10` (IPv6 `2001:db8::10`)
**Provider:** Generic VPS (Mumbai)
**OS:** Debian GNU/Linux 13 (trixie), kernel `6.12.41+deb13-amd64`
**Specs:** 8 vCPU · 12 GB RAM (11 GiB usable) · 120 GB NVMe (118 GiB root, 2% used)
**Final access model:** Tailscale-only OpenSSH, key auth
**Console fallback:** Provider VNC console (`provider console`) — confirmed working

---

## 1. Executive summary

| Area | Before | After |
|---|---|---|
| Public SSH (22/tcp) | Open to internet | **Blocked** (IPv4 + IPv6) |
| SSH root login | `PermitRootLogin yes` | `no` |
| SSH password auth | `yes` | `no` |
| SSH keyboard-interactive | `no` | `no` (explicit) |
| SSH key auth | enabled, no valid key | enabled, 1 key |
| `MaxAuthTries` / `LoginGraceTime` | 6 / 120s | **3 / 20s** |
| X11 forwarding | `yes` | `no` |
| Firewall | none (`iptables` all ACCEPT) | **UFW active**, default deny incoming, IPv4 + IPv6 |
| Allowed ingress | everything | **22/tcp only on `tailscale0`** |
| Sudo user | none | `funactuator` (uid 1000, group `sudo`) |
| Tailscale | not installed | **1.104.7**, node `100.64.0.10` |
| Swap | 0 | **2 GiB** `/swapfile` |
| Timezone | `Etc/UTC` | **`Asia/Kolkata` (IST)** |
| Unattended upgrades | enabled | **enabled + configured** |
| sysctl hardening | distro defaults | **`/etc/sysctl.d/99-hardening.conf`** |
| Pending package updates | — | **0** |

**Resolved:** Tailscale key expiry was **disabled** on 2026-11-28 (verified `KeyExpiry: None`). No timed tailnet lockout remains. Without this, the node would have expired on **2027-05-27T15:30:32Z** and — with public SSH closed — recovery would have needed the VNC console.

---

## 2. Access model (final)

```bash
# from any machine on the tailnet
ssh -i ~/.ssh/vps_ed25519 funactuator@100.64.0.10
# or via MagicDNS
ssh -i ~/.ssh/vps_ed25519 funactuator@vps-node-01
```

- **User:** `funactuator` (sudo, password-protected sudo)
- **Key:** `~/.ssh/vps_ed25519` (ED25519, no passphrase)
- **Key fingerprint:** `SHA256:<redacted>`
- **Root SSH:** disabled. Root password remains valid **only on the VNC console**.
- **Public SSH:** `203.0.113.10:22` and `[2001:db8::10]:22` are blocked by UFW.
- **VNC console:** VPS provider panel → Console (`provider console`) — break-glass only.

> **Note:** The existing `vps-zone/production-vps-setup.sh` uses `tailscale up --ssh` (Tailscale SSH). This server instead runs **OpenSSH over the tailnet** (`ssh` on `tailscale0`), because key auth was already proven and it avoids a second auth model. Both are Tailscale-only; behaviour is equivalent for normal SSH.

---

## 3. What changed (chronological)

### Step 0 — Read-only recon
Collected OS, kernel, effective `sshd -T`, listeners, `ufw` (absent), users, disk, memory, `authorized_keys`.
Key findings: root+password login open, `X11Forwarding yes`, no firewall, no sudo user, no swap, no Tailscale.

### Step 1 — Backup (server)
```text
/root/backups/2026-11-28-sshd/          (700 root:root)
├── sshd_config
├── sshd_config.d/                      (empty at backup time)
├── root-ssh/authorized_keys
├── passwd, group
├── iptables-save.txt, ip6tables-save.txt
├── sshd-T-before.txt
├── packages.txt
├── README.txt
└── SHA256SUMS
```
Verified: `sha256sum` of `/etc/ssh/sshd_config` = copy (`0d8ad461…157c0`), `passwd`/`group`/`authorized_keys` match.

### Step 2 — SSH key + sudo user
- Local key generated: `~/.ssh/vps_ed25519` (mode `600`).
- Public key installed for `root` and `funactuator`.
- User created: `funactuator` (uid 1000, `/bin/bash`, home `/home/funactuator`), added to `sudo`.
- Random password generated and set; saved locally only:
  `~/backups/<date>-vps-credentials/credentials.txt` (`600`).

### Step 3 — Key login proven (before any lockout-capable change)
- `root@203.0.113.10` key-only → OK
- `funactuator@203.0.113.10` key-only → OK
- `sudo` with password → OK

### Step 4 — Tailscale (before closing public ports)
- Installed from official Debian trixie repo: `tailscale 1.104.7`
- `tailscaled` active + enabled at boot
- Node joined as `vps-node-01` → `100.64.0.10`
- Tailnet SSH (public key) tested for `funactuator` and `root`
- Host key verified: tailnet ED25519 fingerprint matches public-IP fingerprint `SHA256:<redacted>`
- Direct path confirmed: `pong … via 203.0.113.10:41641`

### Step 5 — SSH hardening
Drop-in: `/etc/ssh/sshd_config.d/99-hardening.conf` (`600`)

```sshconfig
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
MaxAuthTries 3
LoginGraceTime 20
X11Forwarding no
```

- `sshd -t` → OK
- `sshd -T` assertions for all 7 values → pass
- `systemctl reload ssh` (not restart)
- New-session tests: `funactuator` public key ✅, `funactuator` tailnet key ✅
- Expected failures confirmed: root key ❌, password auth ❌
- A ControlMaster break-glass session was kept open during the change and verified alive.

### Step 6 — UFW lockdown
- `ufw` installed, `IPV6=yes`
- Defaults: **deny incoming**, allow outgoing, routed disabled
- Only rule: `22/tcp on tailscale0` (v4 + v6)
- `ufw --force enable`; service enabled at boot
- IPv4 + IPv6 `INPUT` policy = `DROP`
- Break-glass public-IP rule was **removed** after VNC console was confirmed
- External verification from local machine: 22, 80, 443, 53, 5355, 3306, 5432, 6379 all **blocked**; IPv6 22 blocked

### Step 7 — System baseline
- Timezone: `Asia/Kolkata` (IST, +0530)
- Swap: 2 GiB `/swapfile`, `600`, in `/etc/fstab`, `vm.swappiness=10`
- `unattended-upgrades`: active + enabled; `20auto-upgrades` configured; security origins present
- sysctl: `/etc/sysctl.d/99-hardening.conf` (syncookies, redirects, source routing, martians, dmesg/kptr/ptrace restrictions, protected links/symlinks)
- Pending upgrades: **0**; failed systemd units: **none**
- No reboot performed (as instructed)

---

## 4. Ports and listeners

**Public internet (TCP): none.** UFW default-deny on IPv4 and IPv6.

**Tailnet (`tailscale0`):** `22/tcp` only.

**Local listeners (not publicly reachable):**

| Proto | Address | Process | Purpose |
|---|---|---|---|
| tcp | `0.0.0.0:22`, `[::]:22` | `sshd` | OpenSSH, firewalled to `tailscale0` only |
| udp | `0.0.0.0:41641`, `[::]:41641` | `tailscaled` | Tailscale direct path (see note) |
| udp/tcp | `127.0.0.53:53`, `127.0.0.54:53`, `0.0.0.0:5355` | `systemd-resolved` | local DNS / LLMNR |
| tcp | `100.64.0.10:<ephemeral>` | `tailscaled` | Tailscale peer API |

> **UDP 41641 note:** Tailscale inserts its own `ts-input` rule (`-p udp --dport 41641 -j ACCEPT`) to keep direct connections working. It is not a general-purpose open port, but it *is* reachable from the internet. If you want literally zero public ports, disable Tailscale direct connections (`tailscale set --netfilter-mode=off` + block 41641), at the cost of forcing DERP relay. Current setup is the recommended balance.

---

## 5. Users, keys, permissions

| Item | Value |
|---|---|
| Login-capable users | `root`, `funactuator` |
| Sudo group | `sudo:x:27:funactuator` |
| `funactuator` home | `/home/funactuator` (`700`) |
| `~/.ssh` | `700 funactuator:funactuator` |
| `authorized_keys` | `600`, 1 key |
| `/root/.ssh/authorized_keys` | `600`, 2 lines (provider's literal `None` + our key); root login disabled |
| SSH host key (ED25519) | `SHA256:<redacted>` |
| World-writable files in `/etc`, `/root`, `/home` | none |
| SUID binaries | Debian standard set only (13 binaries, no anomalies) |

---

## 6. Backups and rollback

### Server backups
```text
/root/backups/2026-11-28-sshd/     # sshd, keys, passwd/group, iptables, sshd -T
/root/backups/2026-11-28-system/   # apt configs, sysctl, fstab, timezone, sysctl -a
```

### Local backups (this machine)
```text
~/.ssh/vps_ed25519                 # private key (600)
~/.ssh/vps_ed25519.pub             # public key
~/backups/<date>-vps-credentials/credentials.txt  # 700 dir / 600 file
```

### Rollback snippets
```bash
# SSH hardening rollback
rm /etc/ssh/sshd_config.d/99-hardening.conf
sshd -t && systemctl reload ssh

# Firewall rollback (temporarily)
ufw disable

# Tailscale rollback
tailscale down
systemctl disable --now tailscaled

# Swap rollback
swapoff /swapfile && sed -i '\|^/swapfile|d' /etc/fstab && rm /swapfile

# sysctl rollback
rm /etc/sysctl.d/99-hardening.conf && sysctl --system

# timezone rollback
timedatectl set-timezone UTC

# full file restore (examples)
cp /root/backups/2026-11-28-sshd/sshd_config /etc/ssh/sshd_config
cp /root/backups/2026-11-28-system/fstab /etc/fstab
```

> **Warning:** `ufw disable` re-opens public 22 immediately. Only do it from the VNC console, or while Tailscale is healthy.

---

## 7. Verification evidence

```text
# sshd -T (selected)
port 22
permitrootlogin no
passwordauthentication no
kbdinteractiveauthentication no
pubkeyauthentication yes
maxauthtries 3
logingracetime 20
x11forwarding no
permitemptypasswords no

# ufw status verbose
Status: active
Default: deny (incoming), allow (outgoing), disabled (routed)
22/tcp on tailscale0       ALLOW IN    Anywhere
22/tcp (v6) on tailscale0  ALLOW IN    Anywhere (v6)

# tailscale
100.64.0.10   vps-node-01   <tailnet-account>   linux
pong from peer-node (100.64.0.20) via 198.51.100.10:41641 in 1ms

# swap
/swapfile  file  2G  0B  -2

# pending upgrades
0
```

External port scan from the local machine: `22, 80, 443, 53, 5355, 3306, 5432, 6379` → all blocked; IPv6 `22` → blocked.

---

## 8. Action items (user)

1. **✅ DONE — Tailscale key expiry disabled** for `vps-node-01` (verified `KeyExpiry: None` on 2026-11-28). No expiry-based lockout remains.
2. **Save the credentials** (password manager / encrypted backup):
   - `~/.ssh/vps_ed25519` (private key) — if lost, VNC console + root password is the only way in.
   - `~/backups/<date>-vps-credentials/credentials.txt` (new `funactuator` password).
   - VPS provider root password (console only) — keep it somewhere safe.
3. **Keep VNC console access** confirmed and note the panel URL; it is the break-glass path.
4. Enable **2FA on the VPS provider client area** and on Tailscale if not already.
5. Consider a **passphrase** on the SSH key (`ssh-keygen -p -f ~/.ssh/vps_ed25519`) and use `ssh-agent`.
6. Optional: `tailscale set --auto-update` for Tailscale updates; `fail2ban` is **not needed** with key-only + tailnet-only auth.
7. Reboot only when you explicitly choose to (kernel/updates are already current; no reboot done).
8. Off-server backups: this VPS has no backup configured. VPS provider panel backup or restic/borg to object storage is recommended before putting real data on it.

---

## 9. Remaining recommendations (not implemented)

- **Tailscale SSH** (`tailscale up --ssh`) as an additional path — needs ACL review; current OpenSSH-over-tailnet is already working and tested.
- **Monitoring/alerting** (uptime, disk, failed SSH, Tailscale offline).
- **Host-based IDS** (AIDE/auditd) if compliance requires it.
- **Provider-level firewall** — check VPS provider panel for an external firewall; UFW is the only layer today.
- **DNS/hostname** — `vps-node-01` has no public DNS; Tailscale MagicDNS works (`vps-node-01`).
- **Automatic Tailscale updates** and periodic `apt full-upgrade` review.

---

## 10. Appendix — raw facts

```text
OS:      Debian GNU/Linux 13 (trixie), 13.8
Kernel:  6.12.41+deb13-amd64
Disk:   /dev/sda1 ext4 118G, 1.2G used (2%)
Memory: 11Gi total, ~0.5Gi used
Swap:   2.0Gi /swapfile
Time:   Asia/Kolkata (IST, +0530), NTP active
SSH:    OpenSSH (Debian), drop-in 99-hardening.conf
UFW:    0.36.2-9
Tailscale: 1.104.7, node 100.64.0.10, tailnet <tailnet-account>
Users:  root, funactuator (sudo)
SUID:   chfn, chsh, fusermount3, gpasswd, mount, newgrp, passwd, su, sudo, umount,
        dbus-daemon-launch-helper, ssh-keysign, polkit-agent-helper-1
```

---

*Report generated during the hardening session on 2026-11-28. Full command outputs are in the session transcript; server backups are under `/root/backups/`.*
