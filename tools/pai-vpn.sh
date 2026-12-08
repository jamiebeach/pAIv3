#!/bin/sh
# Manage the Gluetun VPN sidecar (pai-vpn) for pai-egress (a Gluetun VPN provider).
#
# Credentials live ONLY in private/vpn.env (git-ignored, never tracked):
#   VPN_SERVICE_PROVIDER=<gluetun provider name>
#   VPN_TYPE=openvpn
#   OPENVPN_USER=<your VPN service username>
#   OPENVPN_PASSWORD=<your VPN service password>
#   SERVER_COUNTRIES=<country>
#   # Optional: SERVER_CITIES=<city>
#
# Usage:
#   tools/pai-vpn.sh start     create/start pai-vpn on pai-vpn-net + attach pai-egress
#   tools/pai-vpn.sh stop      stop/remove pai-vpn
#   tools/pai-vpn.sh status    show pai-vpn health and public IP through its HTTP proxy
#   tools/pai-vpn.sh logs      tail pai-vpn logs
set -eu
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."

env_file=${PAI_VPN_ENV:-private/vpn.env}
net=pai-vpn-net
name=pai-vpn

case "${1:-}" in
  start)
    [ -f "$env_file" ] || {
      echo "Missing $env_file. Create it with VPN_SERVICE_PROVIDER=<gluetun provider name>, VPN_TYPE=openvpn, OPENVPN_USER, OPENVPN_PASSWORD, SERVER_COUNTRIES."
      exit 2
    }
    docker network inspect "$net" >/dev/null 2>&1 || docker network create "$net" >/dev/null
    docker rm -f "$name" >/dev/null 2>&1 || true
    docker run -d --name "$name" --restart unless-stopped \
      --network "$net" \
      --cap-add=NET_ADMIN \
      --device=/dev/net/tun:/dev/net/tun \
      --env-file "$env_file" \
      -e HTTPPROXY=on \
      -e HTTPPROXY_LISTENING_ADDRESS=:8888 \
      -e HTTPPROXY_LOG=off \
      -e TZ="${PAI_VPN_TZ:-UTC}" \
      qmcgaw/gluetun:latest >/dev/null
    docker network connect "$net" pai-egress >/dev/null 2>&1 || true
    echo "Started $name on $net (HTTP proxy at http://$name:8888)."
    echo "To enable routing in pai-egress, set EGRESS_UPSTREAM_PROXY=http://$name:8888 (or upstream_proxy in services/egress/config.json) and restart pai-egress."
    ;;
  stop)
    docker rm -f "$name" >/dev/null 2>&1 || true
    echo "Stopped $name."
    ;;
  status)
    docker ps --filter "name=^/$name$" --format "table {{.Names}}\t{{.Status}}"
    echo "Public IP via $name HTTP proxy:"
    docker exec pai-egress python -c '
import urllib.request, json
p = urllib.request.ProxyHandler({"https": "http://pai-vpn:8888", "http": "http://pai-vpn:8888"})
o = urllib.request.build_opener(p)
print(o.open("https://ipinfo.io/json", timeout=15).read().decode())
'
    ;;
  logs)
    docker logs --tail 40 "$name"
    ;;
  *)
    sed -n '2,18p' "$0"; exit 2
    ;;
esac
