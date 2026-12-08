#!/bin/bash
# Live-patch one deployed OpenAlgo instance: replace the <broker>
# placeholder in REDIRECT_URL and restart the service.
set -euo pipefail
EIP="$1"
ENV=/var/python/openalgo/.env

sudo sed -i "s|<broker>|flattrade|g" "$ENV"
sudo sed -i "s|REDIRECT_URL = '.*'|REDIRECT_URL = 'http://${EIP}:5000/flattrade/callback'|" "$ENV"
echo "--- current REDIRECT_URL ---"
sudo grep '^REDIRECT_URL' "$ENV"
sudo systemctl restart openalgo
echo "PATCHED-$EIP"
