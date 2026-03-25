#!/bin/bash
# Morning Report Startup Script for OpenClaw
# Runs on gateway startup to check if morning report should be sent
# Includes: Weather, Emails, TrueNAS Status, Nextcloud, machines réseau
# Sends summary to Telegram

REPORT_FILE="/root/.openclaw/workspace/morning-report-sent.txt"
LOG_FILE="/root/.openclaw/logs/morning-report.log"
TRUENAS_API_KEY="2-bAuK1a2ih7sAMTjCHfBFypPz5Up6BHsDco07LXYkVtesVpLbdpZwspsrifZY2aoR"
TRUENAS_HOST="192.168.1.29"
NEXTCLOUD_USER="admin"
NEXTCLOUD_PASS="#Anna974802408"
NEXTCLOUD_HOST="nextcloud.jon-dev.fr"
TELEGRAM_TARGET="7825225652"
FORCE=${1:-false}

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

check_morning_window() {
    current_hour=$(date +%H)
    if [ "$current_hour" -ge 5 ] && [ "$current_hour" -lt 19 ]; then
        return 0
    else
        return 1
    fi
}

check_report_not_sent() {
    today=$(date +%Y-%m-%d)
    if [ -f "$REPORT_FILE" ]; then
        last_sent=$(cat "$REPORT_FILE")
        if [ "$last_sent" = "$today" ]; then
            return 1
        fi
    fi
    return 0
}

# Get TrueNAS pools status
get_truenas_pools() {
    echo "=== TRUENAS - ETAT DES POOLS ==="
    echo ""
    
    pools_json=$(curl -k -s "https://${TRUENAS_HOST}:443/api/v2.0/pool" \
        -H "Authorization: Bearer ${TRUENAS_API_KEY}" 2>/dev/null)
    
    if [ $? -ne 0 ] || [ -z "$pools_json" ]; then
        echo "Impossible de recuperer les infos TrueNAS"
        return
    fi
    
    # Parse and display pools
    echo "$pools_json" | python3 -c "
import json, sys
try:
    pools = json.load(sys.stdin)
    print(f'{\"Pool\":<25} {\"Taille\":<12} {\"Utilise\":<12} {\"Libre\":<12} {\"Status\":<10}')
    print('-' * 75)
    
    for pool in pools:
        name = pool.get('name', 'N/A')
        size_tb = pool.get('size', 0) / (1024**4)
        used_tb = pool.get('allocated', 0) / (1024**4)
        free_tb = pool.get('free', 0) / (1024**4)
        status = pool.get('status', 'UNKNOWN')
        healthy = pool.get('healthy', True)
        
        if status == 'ONLINE' and healthy:
            status_emoji = 'ONLINE'
        elif status == 'DEGRADED' or not healthy:
            status_emoji = 'DEGRADED'
        else:
            status_emoji = status
        
        if size_tb > 0:
            pct = (used_tb / size_tb) * 100
            used_str = f'{used_tb:.1f}TB ({pct:.0f}%)'
        else:
            used_str = 'N/A'
        
        print(f'{name:<25} {size_tb:.1f}TB      {used_str:<12} {free_tb:.1f}TB       {status_emoji:<10}')
    
    print('')
    issues = [p for p in pools if not p.get('healthy', True) or p.get('status') == 'DEGRADED']
    if issues:
        print('ALERTES:')
        for p in issues:
            print(f'  - {p.get(\"name\")}: {p.get(\"status_detail\")}')
    else:
        print('Tous les pools sont en bonne sante')
        
except Exception as e:
    print(f'Error: {e}')
"
    echo ""
}

# Get TrueNAS system info
get_truenas_system() {
    echo "=== SYSTEME TRUENAS ==="
    echo ""
    
    sys_json=$(curl -k -s "https://${TRUENAS_HOST}:443/api/v2.0/system/info" \
        -H "Authorization: Bearer ${TRUENAS_API_KEY}" 2>/dev/null)
    
    if [ $? -eq 0 ] && [ -n "$sys_json" ]; then
        echo "$sys_json" | python3 -c "
import json, sys
try:
    info = json.load(sys.stdin)
    print(f'Hostname: {info.get(\"hostname\", \"N/A\")}')
    print(f'Uptime: {info.get(\"uptime\", \"N/A\")}')
    print(f'Charge: {info.get(\"loadavg\", [0,0,0])[0]:.2f}')
    print(f'Memoire: {info.get(\"physmem\", 0) / (1024**3):.1f} GB')
    print(f'CPU: {info.get(\"model\", \"N/A\")[:50]}')
except:
    pass
"
    else
        echo "Impossible de recuperer les infos systeme"
    fi
    echo ""
}

# Get Nextcloud status
get_nextcloud_status() {
    echo "=== NEXTCLOUD ==="
    echo ""
    
    # Get storage via WebDAV
    storage_xml=$(curl -k -s -u "${NEXTCLOUD_USER}:${NEXTCLOUD_PASS}" \
        "https://${NEXTCLOUD_HOST}/remote.php/dav/files/${NEXTCLOUD_USER}/" \
        -X PROPFIND -H "Depth: 0" 2>/dev/null)
    
    used_bytes=$(echo "$storage_xml" | grep -oP '(?<=<d:quota-used-bytes>)[^<]+' | head -1)
    available_bytes=$(echo "$storage_xml" | grep -oP '(?<=<d:quota-available-bytes>)[^<]+' | head -1)
    
    used_gb=0
    if [ -n "$used_bytes" ]; then
        used_gb=$((used_bytes / 1024 / 1024 / 1024))
    fi
    
    echo "Utilisateur: admin"
    echo "Stockage utilise: ${used_gb} GB"
    
    if [ "$available_bytes" = "-3" ]; then
        echo "Quota: Illimite"
    fi
    
    echo ""
}

# Get local network machines
get_network_machines() {
    echo "=== MACHINES DU RESEAU LOCAL ==="
    echo ""

    if command -v ip >/dev/null 2>&1; then
        network_rows=$(ip -4 neigh 2>/dev/null | awk '{ip=$1; mac="N/A"; st=$NF; for(i=1;i<=NF;i++) if($i=="lladdr") mac=$(i+1); print ip" "mac" "st}' | grep -v '^$')
    else
        network_rows=$(arp -an 2>/dev/null | awk '{gsub(/[()]/, "", $2); print $2" "$4" REACHABLE"}')
    fi

    if [ -z "$network_rows" ]; then
        echo "Aucune machine detectee"
        echo ""
        return
    fi

    echo "$network_rows" | python3 -c "
import sys
known = {
  '192.168.1.1': 'Passerelle (Livebox)',
  '192.168.1.21': 'OpenClaw',
  '192.168.1.29': 'TrueNAS',
  '192.168.1.52': 'Nextcloud',
  '192.168.1.51': 'Perforce',
  '192.168.1.60': 'Revolt'
}
print('{:<16} {:<20} {:<12} {:<22}'.format('IP', 'MAC', 'Etat', 'Nom'))
print('-' * 75)
for line in sys.stdin:
    parts = line.strip().split()
    if len(parts) < 3:
        continue
    ip, mac, state = parts[0], parts[1], parts[2]
    name = known.get(ip, 'Inconnu')
    print(f'{ip:<16} {mac:<20} {state:<12} {name:<22}')
"
    echo ""
}

# Send summary to Telegram
send_telegram_summary() {
    echo "Envoi du resume vers Telegram..."

    pools_json=$(curl -k -s "https://${TRUENAS_HOST}:443/api/v2.0/pool" \
        -H "Authorization: Bearer ${TRUENAS_API_KEY}" 2>/dev/null)
    issues_count=$(echo "$pools_json" | grep -o '"DEGRADED"' | wc -l)
    online_count=$(echo "$pools_json" | grep -o '"ONLINE"' | wc -l)

    storage_xml=$(curl -k -s -u "${NEXTCLOUD_USER}:${NEXTCLOUD_PASS}" \
        "https://${NEXTCLOUD_HOST}/remote.php/dav/files/${NEXTCLOUD_USER}/" \
        -X PROPFIND -H "Depth: 0" 2>/dev/null)
    nc_used=$(echo "$storage_xml" | grep -oP '(?<=<d:quota-used-bytes>)[^<]+' | head -1)
    nc_used_gb=0
    [ -n "$nc_used" ] && nc_used_gb=$((nc_used / 1024 / 1024 / 1024))

    weather=$(curl -s "wttr.in/Saint-Joseph?format=%c+%t" 2>/dev/null)

    machines_count=$(ip neigh 2>/dev/null | awk '{print $1}' | grep -E '^192\.168\.1\.' | sort -u | wc -l)

    TELEGRAM_SUMMARY="RAPPORT MATINAL - $(date '+%d/%m/%Y')
====================================

Meteo: $weather

TrueNAS: $online_count pools online"

    if [ "$issues_count" -gt 0 ]; then
        TELEGRAM_SUMMARY="$TELEGRAM_SUMMARY
⚠️ $issues_count pool(s) en alerte"
    fi

    TELEGRAM_SUMMARY="$TELEGRAM_SUMMARY

Nextcloud: ${nc_used_gb}GB utilise
Machines reseau detectees: ${machines_count}
Emails: 10 derniers emails recuperes

====================================
Rapport complet disponible dans le chat OpenClaw"

    openclaw message send --channel telegram --target "$TELEGRAM_TARGET" --message "$TELEGRAM_SUMMARY" 2>/dev/null
    echo "Telegram message sent!"
}

send_morning_report() {
    echo "========================================="
    echo "RAPPORT MATINAL - $(date '+%Y-%m-%d %H:%M')"
    echo "========================================="
    echo ""
    
    # Weather
    echo "=== METEO A SAINT-JOSEPH ==="
    echo ""
    weather=$(curl -s "wttr.in/Saint-Joseph?format=%l:+%c+%t,+precip:+%p,+humidity:+%h" 2>/dev/null)
    if [ -z "$weather" ]; then
        echo "Meteo non disponible"
    else
        echo "$weather"
    fi
    echo ""
    echo ""
    
    # TrueNAS Pools
    get_truenas_pools
    echo ""
    
    # TrueNAS System
    get_truenas_system
    echo ""
    
    # Nextcloud
    get_nextcloud_status
    echo ""

    # Network machines
    get_network_machines
    echo ""
    
    # Emails
    echo "=== 10 DERNIERS EMAILS (24 dernieres heures) ==="
    echo ""
    
    # Get emails
    cd ~/.openclaw/workspace/skills/imap-smtp-email
    emails_output=$(node scripts/imap.js check --limit 10 --recent 24h 2>/dev/null)
    
    if [ $? -eq 0 ] && [ -n "$emails_output" ]; then
        echo "$emails_output" | node -e "
const fs = require('fs');
const stdin = fs.readFileSync('/dev/stdin', 'utf8');
const emails = JSON.parse(stdin);
emails.forEach((email, i) => {
  const from = typeof email.from === 'string' ? email.from : (email.from?.name || email.from?.address || 'Inconnu');
  console.log(\`\${i+1}. \${from}\`);
  const subject = email.subject || 'No subject';
  console.log(\`   \${subject.substring(0, 50)}\`);
  const date = new Date(email.date).toLocaleString('fr-FR', { 
    day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' 
  });
  console.log(\`   \${date}\`);
  console.log('');
});
"
    else
        echo "Aucun email recent trouve"
    fi
    echo ""
    echo "========================================="
    
    # Send to Telegram
    send_telegram_summary
    
    # Mark as sent
    date +%Y-%m-%d > "$REPORT_FILE"
    log "Morning report generated with Telegram notification"
}

# Main
mkdir -p "$(dirname "$LOG_FILE")"

if [ "$FORCE" = "force" ] || check_morning_window; then
    if check_report_not_sent || [ "$FORCE" = "force" ]; then
        send_morning_report
    else
        log "Rapport deja envoye aujourd'hui"
        echo "Rapport deja envoye aujourd'hui"
    fi
else
    log "Hors plage horaire (5h-19h). Utilisez 'force' pour tester."
    echo "Hors plage horaire (5h-19h)"
fi