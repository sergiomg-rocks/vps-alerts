#!/bin/sh
# ============================================
# VPS Alert System — Full Setup
# Run as root on Alpine Linux
# ============================================

# --- CONFIGURE THESE ---
BOT_TOKEN="YOUR_BOT_TOKEN"
CHAT_ID="YOUR_CHAT_ID"
# -----------------------

if [ "$BOT_TOKEN" = "YOUR_BOT_TOKEN" ] || [ "$CHAT_ID" = "YOUR_CHAT_ID" ]; then
  echo "ERROR: Edit this script first and set BOT_TOKEN and CHAT_ID"
  exit 1
fi

# ============================================
# Shared config — all scripts read from here
# ============================================
echo "==> Creating shared Telegram config..."
cat > /etc/vps-alerts.conf << EOF
BOT_TOKEN="$BOT_TOKEN"
CHAT_ID="$CHAT_ID"
EOF
chmod 600 /etc/vps-alerts.conf

# Helper script for sending messages
cat > /usr/local/bin/tg-alert << 'EOF'
#!/bin/sh
. /etc/vps-alerts.conf
curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage?chat_id=${CHAT_ID}" \
  --data-urlencode "text=$1" > /dev/null 2>&1
EOF
chmod +x /usr/local/bin/tg-alert

# ============================================
# Test Telegram connection
# ============================================
echo "==> Testing Telegram connection..."
. /etc/vps-alerts.conf
RESULT=$(curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage?chat_id=${CHAT_ID}" \
  --data-urlencode "text=[VPS] Alert system installed on $(hostname) at $(date '+%Y-%m-%d %H:%M:%S')")
if echo "$RESULT" | grep -q '"ok":true'; then
  echo "    Telegram OK"
else
  echo "    Telegram FAILED. Check your token and chat ID."
  echo "    Response: $RESULT"
  exit 1
fi

# ============================================
# Create directories
# ============================================
mkdir -p /etc/periodic/15min

# ============================================
# DAILY: OS updates
# ============================================
echo "==> [daily] OS auto-update..."
cat > /etc/periodic/daily/apk-upgrade << 'EOF'
#!/bin/sh
apk update && apk upgrade --no-interactive 2>&1 | logger -t apk-upgrade
EOF
chmod +x /etc/periodic/daily/apk-upgrade

# ============================================
# DAILY: Disk usage alert (>85%)
# ============================================
echo "==> [daily] Disk usage alert..."
cat > /etc/periodic/daily/disk-check << 'EOF'
#!/bin/sh
. /etc/vps-alerts.conf
THRESHOLD=85
USAGE=$(df / | awk 'NR==2 {print $5}' | tr -d '%')
if [ "$USAGE" -gt "$THRESHOLD" ]; then
  tg-alert "[VPS] Disk Alert — ${USAGE}% on $(hostname)"
fi
EOF
chmod +x /etc/periodic/daily/disk-check

# ============================================
# 15MIN: Container health check
# ============================================
echo "==> [15min] Container health check..."
cat > /etc/periodic/15min/container-check << 'EOF'
#!/bin/sh
. /etc/vps-alerts.conf
UNHEALTHY=$(docker ps --format '{{.Names}} {{.Status}}' | grep -E 'Restarting|unhealthy')
if [ -n "$UNHEALTHY" ]; then
  tg-alert "[VPS] Container Alert on $(hostname)
$UNHEALTHY"
fi
EOF
chmod +x /etc/periodic/15min/container-check

# ============================================
# 15MIN: Outbound traffic monitor
# ============================================
echo "==> [15min] Outbound traffic monitor..."
cat > /etc/periodic/15min/outbound-check << 'EOF'
#!/bin/sh
. /etc/vps-alerts.conf
SYNS=$(netstat -tn | grep SYN_SENT | wc -l)
ESTABLISHED=$(netstat -tn | grep ESTABLISHED | wc -l)

if [ "$SYNS" -gt 5 ] || [ "$ESTABLISHED" -gt 100 ]; then
  tg-alert "[VPS] Suspicious outbound traffic!
SYN_SENT: $SYNS | Established: $ESTABLISHED
$(netstat -tn | head -20)"
fi
EOF
chmod +x /etc/periodic/15min/outbound-check

# ============================================
# 15MIN: High load monitor
# ============================================
echo "==> [15min] High load monitor..."
cat > /etc/periodic/15min/process-check << 'EOF'
#!/bin/sh
. /etc/vps-alerts.conf
LOAD=$(awk '{print int($1)}' /proc/loadavg)
NCPU=$(nproc)
THRESHOLD=3

if [ "$LOAD" -gt "$THRESHOLD" ]; then
  MSG="[VPS] HIGH LOAD on $(hostname)

Load: $(cat /proc/loadavg) | CPUs: $NCPU
Uptime:$(uptime)

Top processes by CPU:
$(ps aux | sort -k3 -rn | head -10)

Outbound connections:
$(netstat -tn | grep ESTABLISHED | awk '{print $5}' | cut -d: -f1 | sort | uniq -c | sort -rn | head -10)

Listening ports:
$(netstat -tlnp 2>/dev/null | grep LISTEN)

Logged in users:
$(who 2>/dev/null || echo 'none')"

  tg-alert "$MSG"
fi
EOF
chmod +x /etc/periodic/15min/process-check

# ============================================
# WEEKLY: ACME certificate backup
# ============================================
echo "==> [weekly] ACME certificate backup..."
cat > /etc/periodic/weekly/acme-backup << 'EOF'
#!/bin/sh
. /etc/vps-alerts.conf
BACKUP_DIR=/home/vps/backups/acme
mkdir -p "$BACKUP_DIR"
docker cp traefik:/acme-storage/acme.json "$BACKUP_DIR/acme-$(date +%Y%m%d).json" 2>/dev/null

if [ $? -ne 0 ]; then
  tg-alert "[VPS] ACME Backup Failed — traefik container may be down"
  exit 1
fi

ls -t "$BACKUP_DIR"/acme-*.json | tail -n +5 | xargs rm -f 2>/dev/null
EOF
chmod +x /etc/periodic/weekly/acme-backup

# ============================================
# WEEKLY: Docker image update check
# ============================================
echo "==> [weekly] Docker image update check..."
cat > /etc/periodic/weekly/docker-update-check << 'EOF'
#!/bin/sh
. /etc/vps-alerts.conf
IMAGES="traefik:v3.6.12 nginx:1.28.3-alpine"
UPDATES=""

for IMG in $IMAGES; do
  RESULT=$(docker pull "$IMG" 2>&1)
  if ! echo "$RESULT" | grep -q "Image is up to date"; then
    UPDATES="${UPDATES}Update available: ${IMG}\n"
  fi
done

if [ -n "$UPDATES" ]; then
  tg-alert "[VPS] Docker Image Updates Available
$(printf "$UPDATES")"
fi
EOF
chmod +x /etc/periodic/weekly/docker-update-check

# ============================================
# CRONTAB: Fail2ban report at 2pm CET+1 (13:00 UTC)
# ============================================
echo "==> [crontab] Fail2ban daily report at 14:00 CET..."
cat > /usr/local/bin/ban-report << 'EOF'
#!/bin/sh
. /etc/vps-alerts.conf
TOTAL=$(fail2ban-client status sshd 2>/dev/null | grep "Total banned" | awk '{print $NF}')
if [ "$TOTAL" -gt 20 ]; then
  USERS=$(grep "Invalid user" /var/log/messages | awk '{for(i=1;i<=NF;i++) if($i=="user") print $(i+1)}' | sort -u | tr '\n' ',' | sed 's/,$//')
  STATUS=$(fail2ban-client status sshd)
  tg-alert "[VPS] Fail2ban report: $TOTAL total bans on SSH

$STATUS

Usernames tried: $USERS"
fi
EOF
chmod +x /usr/local/bin/ban-report

# Add to crontab if not already there
if ! grep -q "ban-report" /etc/crontabs/root 2>/dev/null; then
  echo "0 13 * * * /usr/local/bin/ban-report" >> /etc/crontabs/root
fi

# ============================================
# LOGIN: SSH login alert
# ============================================
echo "==> [login] SSH login alert..."
cat > /etc/profile.d/login-alert.sh << 'EOF'
#!/bin/sh
IP=$(echo "$SSH_CONNECTION" | awk '{print $1}')
if [ -n "$IP" ]; then
  . /etc/vps-alerts.conf
  curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage?chat_id=${CHAT_ID}" \
    --data-urlencode "text=[VPS] SSH Login: $(whoami) from $IP at $(date '+%Y-%m-%d %H:%M:%S')" > /dev/null 2>&1
fi
EOF
chmod +x /etc/profile.d/login-alert.sh

# ============================================
# Ensure cron is running
# ============================================
echo "==> Configuring cron..."
rc-update add crond default 2>/dev/null
rc-service crond start 2>/dev/null

# Add 15min interval if not already present
if ! grep -q "periodic/15min" /etc/crontabs/root 2>/dev/null; then
  echo "*/15 * * * * run-parts /etc/periodic/15min" >> /etc/crontabs/root
fi

# ============================================
# Summary
# ============================================
echo ""
echo "============================================"
echo " VPS Alert System — Installed"
echo "============================================"
echo ""
echo " Config:  /etc/vps-alerts.conf"
echo " Helper:  /usr/local/bin/tg-alert"
echo ""
echo " EVERY 15 MIN:"
echo "   - Container health check"
echo "   - Outbound traffic monitor (>5 SYN or >100 connections)"
echo "   - High load monitor (>3)"
echo ""
echo " DAILY:"
echo "   - OS auto-update"
echo "   - Disk usage alert (>85%)"
echo ""
echo " DAILY at 14:00 CET:"
echo "   - Fail2ban ban report (>20 bans)"
echo ""
echo " WEEKLY:"
echo "   - ACME certificate backup"
echo "   - Docker image update check"
echo ""
echo " ON LOGIN:"
echo "   - SSH login alert via Telegram"
echo ""
echo " To change token/chat ID later, edit:"
echo "   /etc/vps-alerts.conf"
echo ""
echo "============================================"
echo ""
echo " Verify with:"
echo "   run-parts --test /etc/periodic/daily"
echo "   run-parts --test /etc/periodic/15min"
echo "   run-parts --test /etc/periodic/weekly"
echo "   crontab -l"
echo ""