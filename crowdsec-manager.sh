#!/usr/bin/env bash
# CrowdSec Manager for Ubuntu/Debian
# Defaults: LAPI 18080, Prometheus metrics 16060.
# Run: sudo bash crowdsec-manager.sh

LAPI_PORT="${LAPI_PORT:-18080}"
METRICS_PORT="${METRICS_PORT:-16060}"
CROWDSEC_SERVICE="${CROWDSEC_SERVICE:-crowdsec}"
BOUNCER_SERVICE="${BOUNCER_SERVICE:-crowdsec-firewall-bouncer}"
CROWDSEC_CONFIG="/etc/crowdsec/config.yaml"
LOCAL_API_CREDS="/etc/crowdsec/local_api_credentials.yaml"
BOUNCER_CONFIG="/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo bash $0"
  exit 1
fi

pause(){ echo; read -r -p "Press Enter to continue..." _; }
header(){
  clear 2>/dev/null || true
  echo "=================================================="
  echo "              CROWDSEC MANAGER"
  echo "=================================================="
  printf " LAPI: 127.0.0.1:%s | Metrics: 127.0.0.1:%s\n" "$LAPI_PORT" "$METRICS_PORT"
  echo "--------------------------------------------------"
}
has_crowdsec(){ command -v cscli >/dev/null 2>&1; }

is_valid_port(){
  local p="$1"
  [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 ))
}

service_status(){
  local s="$1"
  if systemctl is-active --quiet "$s" 2>/dev/null; then
    printf "%-34s ACTIVE\n" "$s"
  else
    printf "%-34s INACTIVE / NOT INSTALLED\n" "$s"
  fi
}
status(){
  header
  echo "SERVICES"
  service_status "$CROWDSEC_SERVICE"
  service_status "$BOUNCER_SERVICE"
  echo
  echo "STARTUP"
  systemctl is-enabled "$CROWDSEC_SERVICE" 2>/dev/null || true
  systemctl is-enabled "$BOUNCER_SERVICE" 2>/dev/null || true
  echo
  echo "PORTS"
  ss -lntp 2>/dev/null | grep -E ":(${LAPI_PORT}|${METRICS_PORT})\\b" || echo "No listeners found."
  echo
  if has_crowdsec; then
    echo "BOUNCERS"
    cscli bouncers list 2>&1
  else
    echo "CrowdSec CLI not installed."
  fi
  pause
}
svc_action(){
  local service="$1" action="$2"
  systemctl "$action" "$service"
  echo
  systemctl --no-pager --full status "$service" 2>&1 | head -n 18
  pause
}
install_crowdsec(){
  header
  echo "This installs CrowdSec and the iptables firewall bouncer."
  echo "It does not configure SSH, open ports, or change firewall policy."
  read -r -p "Type INSTALL to continue: " confirm
  [[ "$confirm" == INSTALL ]] || { echo "Cancelled."; pause; return; }

  apt-get update || { echo "apt update failed."; pause; return; }
  apt-get install -y crowdsec crowdsec-firewall-bouncer-iptables || {
    echo "Installation failed. Review apt output."
    pause
    return
  }
  systemctl enable --now "$CROWDSEC_SERVICE"
  echo
  echo "Installed packages. Check bouncer configuration and LAPI URL before starting it."
  echo "Current bouncer config (if present):"
  grep -nE '^[[:space:]]*api_url:' "$BOUNCER_CONFIG" 2>/dev/null || true
  pause
}
remove_crowdsec(){
  header
  echo "UNINSTALL OPTIONS"
  echo "1) Remove packages, KEEP /etc/crowdsec configuration and data"
  echo "2) Purge packages AND delete /etc/crowdsec (irreversible)"
  echo "0) Cancel"
  read -r -p "Choose: " choice
  case "$choice" in
    1|2) ;;
    *) echo "Cancelled."; pause; return ;;
  esac
  echo
  echo "This will stop and disable CrowdSec and its firewall bouncer."
  if [[ "$choice" == 2 ]]; then
    echo "WARNING: /etc/crowdsec will also be deleted."
  fi
  read -r -p "Type REMOVE to confirm: " confirm
  [[ "$confirm" == REMOVE ]] || { echo "Cancelled."; pause; return; }

  systemctl disable --now "$BOUNCER_SERVICE" 2>/dev/null || true
  systemctl disable --now "$CROWDSEC_SERVICE" 2>/dev/null || true
  apt-get purge -y crowdsec-firewall-bouncer-iptables crowdsec
  if [[ "$choice" == 2 ]]; then
    rm -rf /etc/crowdsec
    echo "Removed /etc/crowdsec."
  else
    echo "Configuration preserved at /etc/crowdsec (if it existed)."
  fi
  apt-get autoremove -y
  echo "Uninstall operation finished."
  pause
}
decisions(){
  header
  cscli decisions list 2>&1
  pause
}
unblock_ip(){
  header
  read -r -p "IP address to unblock: " ip
  if [[ ! "$ip" =~ ^[0-9a-fA-F:.]+$ ]]; then
    echo "Invalid IP format."
    pause
    return
  fi
  echo "This removes CrowdSec decisions for $ip."
  read -r -p "Type YES to confirm: " confirm
  if [[ "$confirm" == YES ]]; then cscli decisions delete --ip "$ip"; else echo "Cancelled."; fi
  pause
}
alerts(){ header; cscli alerts list 2>&1; pause; }
metrics(){ header; cscli metrics 2>&1; pause; }
acquisition(){ header; cscli metrics show acquisition parsers 2>&1; pause; }
bouncers(){ header; cscli bouncers list 2>&1; pause; }
firewall(){
  header
  echo "=== iptables CrowdSec-related rules ==="
  if command -v iptables >/dev/null 2>&1; then
    iptables -S 2>/dev/null | grep -iE 'crowdsec|crowd' || echo "No CrowdSec-named iptables rules found."
  else echo "iptables not installed."; fi
  echo
  echo "=== nftables CrowdSec-related rules ==="
  if command -v nft >/dev/null 2>&1; then
    nft list ruleset 2>/dev/null | grep -i -C 2 crowdsec || echo "No CrowdSec-named nftables rules found."
  else echo "nft not installed."; fi
  echo
  echo "Read-only inspection; no firewall rules changed."
  pause
}
logs(){
  header
  echo "1) CrowdSec logs"
  echo "2) Firewall bouncer logs"
  echo "3) Both"
  read -r -p "Choose: " choice
  case "$choice" in
    1) journalctl -u "$CROWDSEC_SERVICE" -n 100 --no-pager ;;
    2) journalctl -u "$BOUNCER_SERVICE" -n 100 --no-pager ;;
    3) journalctl -u "$CROWDSEC_SERVICE" -u "$BOUNCER_SERVICE" -n 150 --no-pager ;;
    *) echo "Invalid choice." ;;
  esac
  pause
}
startup(){
  header
  echo "1) Enable both services at boot"
  echo "2) Disable both services at boot (does not stop them)"
  read -r -p "Choose: " choice
  case "$choice" in
    1) systemctl enable "$CROWDSEC_SERVICE" "$BOUNCER_SERVICE" ;;
    2)
      read -r -p "Type YES to confirm: " confirm
      [[ "$confirm" == YES ]] && systemctl disable "$CROWDSEC_SERVICE" "$BOUNCER_SERVICE" || echo "Cancelled."
      ;;
    *) echo "Invalid choice." ;;
  esac
  pause
}
backup_config(){
  header
  local dest="/root/crowdsec-backup-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$dest"
  if [[ -d /etc/crowdsec ]]; then
    cp -a /etc/crowdsec "$dest/" || { echo "Backup failed."; pause; return; }
    echo "Backup saved to $dest/crowdsec"
    echo "Contains credentials: keep it private."
  else
    echo "/etc/crowdsec does not exist."
  fi
  pause
}
test_lapi(){
  header
  echo "Listening ports:"
  ss -lntp | grep -E ":(${LAPI_PORT}|${METRICS_PORT})\\b" || true
  echo
  if command -v curl >/dev/null 2>&1; then
    if curl --connect-timeout 3 -sS -o /dev/null "http://127.0.0.1:${LAPI_PORT}/v1/heartbeat"; then
      echo "LAPI heartbeat endpoint reachable (HTTP request completed)."
    else
      echo "LAPI heartbeat endpoint not reachable; inspect CrowdSec logs."
    fi
  else echo "curl not installed; skipped HTTP check."; fi
  echo
  echo "Bouncer API URL:"
  grep -nE '^[[:space:]]*api_url:' "$BOUNCER_CONFIG" 2>/dev/null || echo "Bouncer config not found."
  pause
}
validate_config(){
  header
  if has_crowdsec; then
    crowdsec -c "$CROWDSEC_CONFIG" -t
  else
    echo "CrowdSec is not installed."
  fi
  pause
}
show_versions(){
  header
  if has_crowdsec; then
    crowdsec -version 2>&1 || true
    cscli version 2>&1 || true
  else echo "CrowdSec is not installed."; fi
  echo
  dpkg-query -W -f='${Package} ${Version}\n' 'crowdsec*' 2>/dev/null || true
  pause
}
change_ports(){
  header
  local old_lapi="$LAPI_PORT"
  local old_metrics="$METRICS_PORT"
  local new_lapi new_metrics

  for f in "$CROWDSEC_CONFIG" "$LOCAL_API_CREDS" "$BOUNCER_CONFIG"; do
    if [[ ! -f "$f" ]]; then
      echo "Missing config file: $f"
      pause
      return
    fi
  done

  read -r -p "New LAPI port [current: ${old_lapi}]: " new_lapi
  new_lapi="${new_lapi:-$old_lapi}"
  read -r -p "New Metrics port [current: ${old_metrics}]: " new_metrics
  new_metrics="${new_metrics:-$old_metrics}"

  if ! is_valid_port "$new_lapi" || ! is_valid_port "$new_metrics"; then
    echo "Invalid port number. Must be between 1 and 65535."
    pause
    return
  fi
  if [[ "$new_lapi" == "$new_metrics" ]]; then
    echo "LAPI port and Metrics port must be different."
    pause
    return
  fi

  echo "Changing LAPI: 127.0.0.1:${old_lapi} -> 127.0.0.1:${new_lapi}"
  echo "Changing Metrics: ${old_metrics} -> ${new_metrics}"
  read -r -p "Type APPLY to continue: " confirm
  [[ "$confirm" == APPLY ]] || { echo "Cancelled."; pause; return; }

  cp -a "$CROWDSEC_CONFIG" "${CROWDSEC_CONFIG}.backup"
  cp -a "$LOCAL_API_CREDS" "${LOCAL_API_CREDS}.backup"
  cp -a "$BOUNCER_CONFIG" "${BOUNCER_CONFIG}.backup"

  sed -i \
    -e "s|127\.0\.0\.1:${old_lapi}|127.0.0.1:${new_lapi}|g" \
    -e "s|127\.0\.0\.1:8080|127.0.0.1:${new_lapi}|g" \
    -e "s|listen_port:[[:space:]]*${old_metrics}|listen_port: ${new_metrics}|g" \
    -e "s|listen_port:[[:space:]]*6060|listen_port: ${new_metrics}|g" \
    "$CROWDSEC_CONFIG"

  sed -i \
    -e "s|http://127\.0\.0\.1:${old_lapi}|http://127.0.0.1:${new_lapi}|g" \
    -e "s|http://127\.0\.0\.1:8080|http://127.0.0.1:${new_lapi}|g" \
    "$LOCAL_API_CREDS"

  sed -i \
    -e "s|127\.0\.0\.1:${old_lapi}|127.0.0.1:${new_lapi}|g" \
    -e "s|127\.0\.0\.1:8080|127.0.0.1:${new_lapi}|g" \
    "$BOUNCER_CONFIG"

  echo
  echo "Validating CrowdSec config..."
  if ! crowdsec -c "$CROWDSEC_CONFIG" -t; then
    echo "Config validation failed! Restoring backups..."
    mv -f "${CROWDSEC_CONFIG}.backup" "$CROWDSEC_CONFIG"
    mv -f "${LOCAL_API_CREDS}.backup" "$LOCAL_API_CREDS"
    mv -f "${BOUNCER_CONFIG}.backup" "$BOUNCER_CONFIG"
    pause
    return
  fi

  LAPI_PORT="$new_lapi"
  METRICS_PORT="$new_metrics"

  systemctl restart "$CROWDSEC_SERVICE"
  sleep 3
  systemctl restart "$BOUNCER_SERVICE"

  echo
  echo "Listening ports:"
  ss -lntp 2>/dev/null | grep -E ":($LAPI_PORT|$METRICS_PORT)\b" || echo "No listeners found."
  echo
  echo "Services state:"
  systemctl is-active "$CROWDSEC_SERVICE" "$BOUNCER_SERVICE" || true
  pause
}

while true; do
  header
  echo " 1) Status and listening ports"
  echo " 2) Install CrowdSec + iptables bouncer"
  echo " 3) Remove / uninstall CrowdSec"
  echo " 4) Start CrowdSec"
  echo " 5) Stop CrowdSec"
  echo " 6) Restart CrowdSec"
  echo " 7) Start firewall bouncer"
  echo " 8) Stop firewall bouncer"
  echo " 9) Restart firewall bouncer"
  echo "10) View active blocked IPs"
  echo "11) Unblock an IP"
  echo "12) View alerts"
  echo "13) View attack / usage metrics"
  echo "14) View acquisition and parser metrics"
  echo "15) List registered bouncers"
  echo "16) Inspect firewall rules (read-only)"
  echo "17) View service logs"
  echo "18) Enable / disable startup"
  echo "19) Test LAPI and bouncer URL"
  echo "20) Validate CrowdSec configuration"
  echo "21) Backup configuration"
  echo "22) Show installed versions"
  echo "23) Change LAPI & Metrics ports"
  echo " 0) Exit"
  echo "--------------------------------------------------"
  read -r -p "Select an option: " choice
  case "$choice" in
    1) status ;;
    2) install_crowdsec ;;
    3) remove_crowdsec ;;
    4) svc_action "$CROWDSEC_SERVICE" start ;;
    5) svc_action "$CROWDSEC_SERVICE" stop ;;
    6) svc_action "$CROWDSEC_SERVICE" restart ;;
    7) svc_action "$BOUNCER_SERVICE" start ;;
    8) svc_action "$BOUNCER_SERVICE" stop ;;
    9) svc_action "$BOUNCER_SERVICE" restart ;;
    10) decisions ;;
    11) unblock_ip ;;
    12) alerts ;;
    13) metrics ;;
    14) acquisition ;;
    15) bouncers ;;
    16) firewall ;;
    17) logs ;;
    18) startup ;;
    19) test_lapi ;;
    20) validate_config ;;
    21) backup_config ;;
    22) show_versions ;;
    23) change_ports ;;
    0) echo "Goodbye."; exit 0 ;;
    *) echo "Invalid option."; sleep 1 ;;
  esac
done
