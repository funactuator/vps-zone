#!/bin/bash

set -e

echo "=== Production VPS Hardening Script ==="
echo "Supported: Debian 12 / Ubuntu 22.04+"
echo ""
echo "IMPORTANT: Open a SECOND SSH session before continuing."
read -p "Type CONTINUE to proceed: " CONFIRM
[ "$CONFIRM" != "CONTINUE" ] && exit 1

if [ "$EUID" -ne 0 ]; then
  echo "Run as root."
  exit 1
fi

### ==============================
### OS CHECK
### ==============================

if [ -f /etc/os-release ]; then
  . /etc/os-release
else
  echo "Cannot detect OS."
  exit 1
fi

if [[ "$ID" != "debian" && "$ID" != "ubuntu" ]]; then
  echo "Unsupported OS."
  exit 1
fi

echo "Detected: $PRETTY_NAME"

### ==============================
### INSTALL BASE PACKAGES
### ==============================

apt update
apt install -y sudo ufw unattended-upgrades curl git

### ==============================
### SELECT MODE
### ==============================

echo ""
echo "Select security mode:"
echo "1) Tailscale-Only (Recommended)"
echo "2) Hybrid (Tailscale + Public SSH)"
echo "3) Public SSH Only"
read -p "Enter choice [1-3] (default 1): " MODE
MODE=${MODE:-1}

### ==============================
### TAILSCALE HANDLING
### ==============================

TS_INSTALLED=false
TS_CONNECTED=false

if command -v tailscale >/dev/null 2>&1; then
  TS_INSTALLED=true
  if tailscale status >/dev/null 2>&1; then
    TS_CONNECTED=true
  fi
fi

if [[ "$MODE" == "1" || "$MODE" == "2" ]]; then
  if [ "$TS_INSTALLED" = false ]; then
    read -p "Tailscale not found. Install? (Y/n): " INSTALL_TS
    INSTALL_TS=${INSTALL_TS:-Y}
    if [[ "$INSTALL_TS" =~ ^[Yy]$ ]]; then
      curl -fsSL https://tailscale.com/install.sh | sh
      tailscale up --ssh
    else
      echo "Tailscale required for selected mode."
      exit 1
    fi
  elif [ "$TS_CONNECTED" = false ]; then
    echo "Tailscale installed but not connected."
    tailscale up --ssh
  else
    echo "Tailscale already installed and connected."
  fi
fi

### ==============================
### CREATE ADMIN USER
### ==============================

read -p "Enter new admin username: " NEWUSER

if id "$NEWUSER" >/dev/null 2>&1; then
  echo "User already exists."
else
  adduser "$NEWUSER"
  usermod -aG sudo "$NEWUSER"
fi

### ==============================
### SSH HARDENING
### ==============================

SSHD_CONFIG="/etc/ssh/sshd_config"
cp $SSHD_CONFIG ${SSHD_CONFIG}.bak

sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' $SSHD_CONFIG
sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' $SSHD_CONFIG
sed -i 's/^#*PubkeyAuthentication.*/PubkeyAuthentication yes/' $SSHD_CONFIG

if [[ "$MODE" == "3" ]]; then
  echo "Paste PUBLIC SSH key:"
  read PUBKEY
  mkdir -p /home/$NEWUSER/.ssh
  echo "$PUBKEY" > /home/$NEWUSER/.ssh/authorized_keys
  chmod 700 /home/$NEWUSER/.ssh
  chmod 600 /home/$NEWUSER/.ssh/authorized_keys
  chown -R $NEWUSER:$NEWUSER /home/$NEWUSER/.ssh
fi

sshd -t || { echo "SSHD config error. Restoring backup."; cp ${SSHD_CONFIG}.bak $SSHD_CONFIG; exit 1; }

systemctl restart ssh

### ==============================
### FIREWALL CONFIG
### ==============================

ufw default deny incoming
ufw default allow outgoing

if [[ "$MODE" == "1" ]]; then
  echo "Configuring Tailscale-only firewall..."
  ufw allow in on tailscale0
  ufw deny 22
elif [[ "$MODE" == "2" ]]; then
  ufw allow 22
  ufw allow in on tailscale0
elif [[ "$MODE" == "3" ]]; then
  ufw allow 22
fi

ufw --force enable

### ==============================
### FAIL2BAN (ONLY IF PUBLIC SSH)
### ==============================

if [[ "$MODE" == "2" || "$MODE" == "3" ]]; then
  apt install -y fail2ban
  systemctl enable fail2ban
  systemctl start fail2ban
fi

### ==============================
### AUTO SECURITY UPDATES
### ==============================

dpkg-reconfigure -plow unattended-upgrades

### ==============================
### SYSCTL HARDENING
### ==============================

cat <<EOF >> /etc/sysctl.conf
net.ipv4.tcp_syncookies=1
net.ipv4.conf.all.rp_filter=1
net.ipv4.conf.all.accept_redirects=0
net.ipv4.conf.all.accept_source_route=0
EOF

### ==============================
### SMART SWAP SETUP
### ==============================

echo ""
echo "=== Swap Configuration ==="

if swapon --show | grep -q '^'; then
  echo "Swap already configured:"
  swapon --show
  echo "Skipping swap creation."
else
  RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
  RAM_GB=$((RAM_MB / 1024))

  if [ "$RAM_MB" -le 2048 ]; then
    RECOMMENDED_SWAP_MB=$RAM_MB
  elif [ "$RAM_MB" -le 8192 ]; then
    RECOMMENDED_SWAP_MB=2048
  else
    RECOMMENDED_SWAP_MB=4096
  fi

  RECOMMENDED_SWAP_GB=$((RECOMMENDED_SWAP_MB / 1024))

  echo "Detected RAM: ${RAM_GB}GB"
  echo "Recommended swap size: ${RECOMMENDED_SWAP_GB}GB"

  read -p "Create swap with recommended size? (Y/n): " CREATE_SWAP
  CREATE_SWAP=${CREATE_SWAP:-Y}

  if [[ "$CREATE_SWAP" =~ ^[Yy]$ ]]; then
    echo "Creating ${RECOMMENDED_SWAP_GB}GB swap..."
    fallocate -l ${RECOMMENDED_SWAP_MB}M /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
    echo "Swap created successfully."
  else
    echo "Skipping swap creation."
  fi
fi

# Swappiness tuning
if ! grep -q "vm.swappiness" /etc/sysctl.conf; then
  echo "vm.swappiness=10" >> /etc/sysctl.conf
else
  sed -i 's/^vm.swappiness=.*/vm.swappiness=10/' /etc/sysctl.conf
fi

sysctl -p

echo "Swappiness set to 10 (production optimized)."

### ==============================
### FINAL SUMMARY
### ==============================

echo ""
echo "===== SETUP COMPLETE ====="
echo "Mode: $MODE"
echo "Root Login: Disabled"
echo "Password SSH: Disabled"
echo "Firewall: Enabled"
echo "Admin User: $NEWUSER"
echo "Git: Installed"
echo "Swappiness: 10"
echo ""
echo "Open NEW SSH session and test before closing this one."
echo "=========================="