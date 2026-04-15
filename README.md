# VPS Alert System

Telegram-based monitoring for Alpine Linux VPS.

---

## Setup

### 1. Create a Telegram Bot

1. Open Telegram and start a chat with [@BotFather](https://t.me/BotFather)
2. Send `/newbot` and follow the prompts to name your bot
3. Copy the **bot token** BotFather gives you (looks like `123456789:ABCdefGHIjklMNOpqrsTUVwxyz`)
4. **Start a chat with your new bot** — send it any message (the bot won't respond, that's fine)

### 2. Get Your Chat ID

Run this on your VPS (replace `YOUR_BOT_TOKEN` with the token from step 1):

```sh
curl -s "https://api.telegram.org/botYOUR_BOT_TOKEN/getUpdates" | grep -o '"id":[0-9]*' | head -1
```

This prints your chat ID (looks like `"id":123456789`). If nothing shows, make sure you sent a message to the bot first.

### 3. Configure the Script

Edit `setup-vps-alerts.sh` and set the two variables at the top:

```sh
# --- CONFIGURE THESE ---
BOT_TOKEN="YOUR_BOT_TOKEN"
CHAT_ID="YOUR_CHAT_ID"
# -----------------------
```

### 4. Run

```sh
chmod +x setup-vps-alerts.sh
sh setup-vps-alerts.sh
```

The script tests the Telegram connection first. If it fails, it stops before creating anything. If it succeeds, it installs all alerts and sends a confirmation message to your bot.

---

## What It Monitors

| Alert | Frequency | Triggers when |
|---|---|---|
| OS auto-update | Daily | Always runs, updates packages silently |
| Disk usage | Daily | Root partition exceeds 85% |
| Fail2ban report | Daily at 14:00 CET | More than 20 SSH bans accumulated |
| Container health | Every 15 min | Any Docker container is restarting or unhealthy |
| Outbound traffic | Every 15 min | More than 5 SYN_SENT or 100 established connections |
| High load | Every 15 min | System load exceeds 3 |
| ACME backup | Weekly | Backup fails (Traefik container may be down) |
| Docker image updates | Weekly | Pinned images have newer versions available |
| SSH login | On login | Any successful SSH login |

---

## Files Installed

```
/etc/vps-alerts.conf                    # Shared config (token + chat ID)
/usr/local/bin/tg-alert                 # Helper script to send Telegram messages
/usr/local/bin/ban-report               # Fail2ban daily report
/etc/periodic/daily/apk-upgrade         # OS auto-update
/etc/periodic/daily/disk-check          # Disk usage alert
/etc/periodic/15min/container-check     # Container health check
/etc/periodic/15min/outbound-check      # Outbound traffic monitor
/etc/periodic/15min/process-check       # High load monitor
/etc/periodic/weekly/acme-backup        # ACME certificate backup
/etc/periodic/weekly/docker-update-check # Docker image update check
/etc/profile.d/login-alert.sh          # SSH login alert
```

---

## Changing Token or Chat ID

Edit one file — all scripts read from it:

```sh
vi /etc/vps-alerts.conf
```

---

## Testing Alerts

Send a test message:

```sh
tg-alert "Test message from $(hostname)"
```

Force-trigger specific alerts:

```sh
# Disk alert (temporarily lower threshold)
sed -i 's/THRESHOLD=85/THRESHOLD=1/' /etc/periodic/daily/disk-check
sh /etc/periodic/daily/disk-check
sed -i 's/THRESHOLD=1/THRESHOLD=85/' /etc/periodic/daily/disk-check

# Ban report (temporarily lower threshold)
sed -i 's/TOTAL" -gt 20/TOTAL" -gt 0/' /usr/local/bin/ban-report
sh /usr/local/bin/ban-report
sed -i 's/TOTAL" -gt 0/TOTAL" -gt 20/' /usr/local/bin/ban-report

# Load alert (temporarily lower threshold)
sed -i 's/THRESHOLD=3/THRESHOLD=0/' /etc/periodic/15min/process-check
sh /etc/periodic/15min/process-check
sed -i 's/THRESHOLD=0/THRESHOLD=3/' /etc/periodic/15min/process-check
```

---

## Verify Installation

```sh
run-parts --test /etc/periodic/daily
run-parts --test /etc/periodic/15min
run-parts --test /etc/periodic/weekly
crontab -l
cat /etc/vps-alerts.conf
```

---

## Requirements

- Alpine Linux
- `curl` (`apk add curl`)
- `fail2ban` (`apk add fail2ban`)
- Docker installed and running
- Telegram bot token and chat ID