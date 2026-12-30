"""GitHub Pages apps that share this paywall API.

Add a slug here when another public GitHub web app needs the same gate.
Unlock codes are never published in client JavaScript.
"""

APPS = {
    'security-agent': {
        'name': 'Security Agent',
        'pages_slug': 'security-agent-web',
        'pay_url': 'https://zub165.github.io/security-agent-web/pay.html',
        'app_url': 'https://zub165.github.io/security-agent-web/app/',
        'logo_url': 'https://zub165.github.io/security-agent-web/email-logo.png',
        'price': '4.99',
        'brand': '#0ea5e9',
        'accent': '#22d3ee',
    },
}


def get_app(slug):
    key = (slug or '').strip().lower()
    return key, APPS.get(key)
