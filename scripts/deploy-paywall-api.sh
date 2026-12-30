#!/usr/bin/env bash
# Deploys the shared GitHub paywall Django app onto combined-backend :8004.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REMOTE=godaddy-server
DEST=/home/newgen/combined-backend

rsync -az --delete \
  --exclude '__pycache__' \
  --exclude '*.pyc' \
  "$ROOT/backend/github_paywall/" \
  "$REMOTE:$DEST/github_paywall/"

ssh "$REMOTE" bash -s <<'EOF'
set -euo pipefail
cd /home/newgen/combined-backend

python3 - <<'PY'
from pathlib import Path

settings = Path('combined_backend/settings.py')
text = settings.read_text()
if "'github_paywall'" not in text:
    text = text.replace("    'adhan',\n", "    'adhan',\n    'github_paywall',\n", 1)
    settings.write_text(text)

urls = Path('combined_backend/urls.py')
text = urls.read_text()
if "github-paywall/" not in text:
    text = text.replace(
        "path('adhan-api/', include('adhan.urls')),\n",
        "path('adhan-api/', include('adhan.urls')),\n    path('github-paywall/', include('github_paywall.urls')),\n",
        1,
    )
    urls.write_text(text)
print('patched settings/urls')
PY

source venv/bin/activate
python manage.py migrate github_paywall --noinput
python manage.py ensure_github_paywall_admin
python manage.py check

NGINX=/etc/nginx/sites-enabled/hospitalfinder-443
if ! grep -q 'location \^~ /github-paywall/' "$NGINX"; then
  sudo python3 - <<'PY'
from pathlib import Path
p = Path('/etc/nginx/sites-enabled/hospitalfinder-443')
text = p.read_text()
block = '''
    location ^~ /github-paywall/ {
        proxy_pass http://127.0.0.1:8004/github-paywall/;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Forwarded-Host $host;
        proxy_connect_timeout 30s;
        proxy_send_timeout 60s;
        proxy_read_timeout 60s;
    }

'''
needle = '    location ^~ /adhan-api/ {'
if needle not in text:
    raise SystemExit('adhan nginx location not found')
p.write_text(text.replace(needle, block + needle, 1))
print('nginx patched')
PY
  sudo nginx -t
  sudo systemctl reload nginx
fi

sudo systemctl restart combined_backend
sleep 2
curl -sf http://127.0.0.1:8004/github-paywall/health/
echo
EOF
