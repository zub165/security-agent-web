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

# Reuse the Stripe account already configured on this server. Secrets stay here.
cat > /tmp/gpw_stripe_setup.py <<'PY'
import sys
from pathlib import Path
import requests
from dotenv import dotenv_values

ENV = Path('/home/newgen/combined-backend/.env')
SOURCE = '/home/newgen/hospitalfinder/django-backend/.env'
HOOK = 'https://api.mywaitime.com/github-paywall/v1/stripe/webhook/'

def put(name, value):
    lines = [l for l in ENV.read_text().splitlines() if not l.startswith(name + '=')]
    ENV.write_text('\n'.join(lines + [f'{name}={value}']) + '\n')

env = dotenv_values(ENV)
key = env.get('GITHUB_PAYWALL_STRIPE_SECRET_KEY')
if sys.argv[1] == 'key':
    if not key:
        key = dotenv_values(SOURCE).get('STRIPE_SECRET_KEY')
        if not key:
            raise SystemExit('No Stripe key found on the server')
        put('GITHUB_PAYWALL_STRIPE_SECRET_KEY', key)
        print('stripe key configured')
elif not env.get('GITHUB_PAYWALL_STRIPE_WEBHOOK_SECRET'):
    api = 'https://api.stripe.com/v1/webhook_endpoints'
    res = requests.get(api, auth=(key, ''), params={'limit': 100}, timeout=20)
    res.raise_for_status()
    if any(h['url'] == HOOK for h in res.json()['data']):
        raise SystemExit('Webhook exists in Stripe but its secret is missing from .env')
    events = ['checkout.session.completed', 'checkout.session.async_payment_succeeded', 'charge.refunded']
    res = requests.post(api, auth=(key, ''), timeout=20, data={
        'url': HOOK, 'enabled_events[]': events, 'description': 'GitHub web paywall'})
    res.raise_for_status()
    put('GITHUB_PAYWALL_STRIPE_WEBHOOK_SECRET', res.json()['secret'])
    print('stripe webhook registered')
PY
python /tmp/gpw_stripe_setup.py key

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

python /tmp/gpw_stripe_setup.py webhook
rm -f /tmp/gpw_stripe_setup.py

sudo systemctl restart combined_backend
sleep 3
curl -sf http://127.0.0.1:8004/github-paywall/health/
echo
EOF
