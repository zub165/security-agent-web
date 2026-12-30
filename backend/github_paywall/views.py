import json
import os
import re
import secrets
from datetime import timedelta

from django.contrib.auth import authenticate, get_user_model
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_http_methods

from .catalog import APPS, get_app
from .mailer import notify_admin_request, send_unlock_email
from .models import WebAccessRequest, WebSession, WebUnlockCode, hash_token

ADMIN_EMAIL = os.environ.get(
    'GITHUB_PAYWALL_ADMIN_EMAIL',
    os.environ.get('ADHAN_ADMIN_EMAIL', 'zub165@yahoo.com'),
).strip().lower()
_EMAIL_RE = re.compile(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
SESSION_DAYS = 180


def _cors(response):
    response['Access-Control-Allow-Origin'] = '*'
    response['Access-Control-Allow-Methods'] = 'GET, POST, OPTIONS'
    response['Access-Control-Allow-Headers'] = 'Content-Type, Authorization'
    return response


def _json_body(request):
    if not request.body:
        return {}
    try:
        data = json.loads(request.body.decode('utf-8'))
        return data if isinstance(data, dict) else {}
    except (json.JSONDecodeError, UnicodeDecodeError):
        return {}


def _client_ip(request):
    forwarded = (request.META.get('HTTP_X_FORWARDED_FOR') or '').split(',')[0].strip()
    return forwarded or (request.META.get('REMOTE_ADDR') or '')[:64]


def _require_app(body_or_get):
    slug, app = get_app(body_or_get.get('app') or body_or_get.get('app_slug'))
    if app is None:
        return None, None, _cors(JsonResponse({
            'error': 'unknown_app',
            'message': 'Unknown GitHub web app.',
        }, status=400))
    return slug, app, None


def _issue_session(app_slug, email, is_admin=False):
    raw = secrets.token_urlsafe(32)
    WebSession.objects.create(
        app_slug=app_slug,
        email=email,
        token_hash=hash_token(raw),
        is_admin=is_admin,
        expires_at=timezone.now() + timedelta(days=SESSION_DAYS),
    )
    return raw


def _bearer(request):
    header = request.META.get('HTTP_AUTHORIZATION') or ''
    if header.lower().startswith('bearer '):
        return header.split(' ', 1)[1].strip()
    if header.lower().startswith('token '):
        return header.split(' ', 1)[1].strip()
    return ''


def _session(request, app_slug=None, admin_only=False):
    raw = _bearer(request)
    if not raw:
        return None
    row = WebSession.objects.filter(token_hash=hash_token(raw), revoked=False).first()
    if row is None or not row.is_valid:
        return None
    if app_slug and row.app_slug != app_slug:
        return None
    if admin_only and not row.is_admin:
        return None
    return row


def _staff_user(identifier, password):
    User = get_user_model()
    username = identifier
    if '@' in identifier:
        match = User.objects.filter(email__iexact=identifier).first()
        if match is not None:
            username = match.username
    user = authenticate(username=username, password=password)
    if user is None or not user.is_active or not user.is_staff:
        return None
    email = (user.email or '').strip().lower()
    if email != ADMIN_EMAIL and user.username not in ('zub165', os.environ.get('ADHAN_ADMIN_USERNAME', 'zub165')):
        return None
    return user


@csrf_exempt
@require_http_methods(['GET', 'OPTIONS'])
def health(request):
    if request.method == 'OPTIONS':
        return _cors(JsonResponse({}))
    return _cors(JsonResponse({
        'status': 'ok',
        'service': 'github-paywall',
        'port': 8004,
        'apps': sorted(APPS.keys()),
        'endpoints': {
            'admin_login': '/github-paywall/v1/admin/login/',
            'request_access': '/github-paywall/v1/web/request-access/',
            'verify_code': '/github-paywall/v1/web/verify-code/',
            'session': '/github-paywall/v1/web/session/',
            'issue_code': '/github-paywall/v1/admin/issue-code/',
        },
    }))


@csrf_exempt
@require_http_methods(['POST', 'OPTIONS'])
def admin_login(request):
    if request.method == 'OPTIONS':
        return _cors(JsonResponse({}))
    body = _json_body(request)
    slug, app, err = _require_app(body)
    if err:
        return err
    identifier = (body.get('email') or body.get('username') or '').strip()
    password = body.get('password') or ''
    if not identifier or not password:
        return _cors(JsonResponse({
            'error': 'credentials_required',
            'message': 'Enter admin email and password.',
        }, status=400))
    user = _staff_user(identifier, password)
    if user is None:
        return _cors(JsonResponse({
            'error': 'invalid_credentials',
            'message': 'Admin sign-in failed. Check email and password.',
        }, status=403))
    email = (user.email or ADMIN_EMAIL).strip().lower()
    token = _issue_session(slug, email, is_admin=True)
    return _cors(JsonResponse({
        'ok': True,
        'token': token,
        'email': email,
        'admin': True,
        'app': slug,
        'name': app['name'],
    }))


@csrf_exempt
@require_http_methods(['POST', 'OPTIONS'])
def request_access(request):
    """Buyer paid; notify admin. Do not email a code until admin issues one."""
    if request.method == 'OPTIONS':
        return _cors(JsonResponse({}))
    body = _json_body(request)
    slug, app, err = _require_app(body)
    if err:
        return err
    email = (body.get('email') or '').strip().lower()
    note = (body.get('note') or body.get('paypal_note') or '')[:200]
    if not email or not _EMAIL_RE.match(email):
        return _cors(JsonResponse({
            'error': 'valid_email_required',
            'message': 'Enter the email where you want the unlock code sent.',
        }, status=400))
    if email == ADMIN_EMAIL:
        return _cors(JsonResponse({
            'error': 'buyer_email_required',
            'message': 'Enter your own email. Admin unlocks with Sign in as admin.',
        }, status=400))

    since = timezone.now() - timedelta(hours=24)
    if WebAccessRequest.objects.filter(app_slug=slug, email__iexact=email, created_at__gte=since).count() >= 5:
        return _cors(JsonResponse({
            'error': 'rate_limited',
            'message': 'Too many requests for this email today. Contact support.',
        }, status=429))
    ip = _client_ip(request)
    if ip and WebAccessRequest.objects.filter(ip_address=ip, created_at__gte=since).count() >= 20:
        return _cors(JsonResponse({
            'error': 'rate_limited',
            'message': 'Too many requests from this network. Try again later.',
        }, status=429))

    WebAccessRequest.objects.create(app_slug=slug, email=email, note=note, ip_address=ip)
    notify_admin_request(slug, email, note=note)
    return _cors(JsonResponse({
        'ok': True,
        'message': (
            f'Request received for {app["name"]}. After the PayPal payment is confirmed, '
            f'an unlock code will be emailed to {email}.'
        ),
    }))


@csrf_exempt
@require_http_methods(['POST', 'OPTIONS'])
def verify_code(request):
    if request.method == 'OPTIONS':
        return _cors(JsonResponse({}))
    body = _json_body(request)
    slug, _app, err = _require_app(body)
    if err:
        return err
    code = (body.get('code') or '').strip().upper()
    email = (body.get('email') or '').strip().lower()
    if not code:
        return _cors(JsonResponse({
            'error': 'code_required',
            'message': 'Enter the unlock code from your email.',
        }, status=400))
    if not email or not _EMAIL_RE.match(email):
        return _cors(JsonResponse({
            'error': 'valid_email_required',
            'message': 'Enter the same email the unlock code was sent to.',
        }, status=400))

    row = WebUnlockCode.objects.filter(app_slug=slug, code__iexact=code).first()
    if row is None:
        return _cors(JsonResponse({
            'error': 'invalid_code',
            'message': 'That code is not valid.',
        }, status=403))
    if row.email.lower() != email:
        return _cors(JsonResponse({
            'error': 'email_mismatch',
            'message': 'Use the same email the code was sent to.',
        }, status=403))

    row.redeem_count = (row.redeem_count or 0) + 1
    if row.redeemed_at is None:
        row.redeemed_at = timezone.now()
        row.save(update_fields=['redeem_count', 'redeemed_at'])
    else:
        row.save(update_fields=['redeem_count'])

    token = _issue_session(slug, email, is_admin=False)
    return _cors(JsonResponse({'ok': True, 'email': row.email, 'token': token, 'app': slug}))


@csrf_exempt
@require_http_methods(['GET', 'POST', 'OPTIONS'])
def session_status(request):
    if request.method == 'OPTIONS':
        return _cors(JsonResponse({}))
    body = _json_body(request) if request.method == 'POST' else {}
    slug = (body.get('app') or request.GET.get('app') or '').strip().lower()
    row = _session(request, app_slug=slug or None)
    if row is None:
        return _cors(JsonResponse({'ok': False, 'error': 'unauthorized'}, status=401))
    return _cors(JsonResponse({
        'ok': True,
        'email': row.email,
        'admin': row.is_admin,
        'app': row.app_slug,
    }))


@csrf_exempt
@require_http_methods(['GET', 'OPTIONS'])
def admin_requests(request):
    if request.method == 'OPTIONS':
        return _cors(JsonResponse({}))
    slug, _app, err = _require_app(request.GET)
    if err:
        return err
    if _session(request, app_slug=slug, admin_only=True) is None:
        return _cors(JsonResponse({'error': 'unauthorized'}, status=401))
    rows = WebAccessRequest.objects.filter(app_slug=slug)[:100]
    return _cors(JsonResponse({
        'items': [
            {
                'email': row.email,
                'note': row.note,
                'status': row.status,
                'createdAt': row.created_at.isoformat(),
            }
            for row in rows
        ],
    }))


@csrf_exempt
@require_http_methods(['POST', 'OPTIONS'])
def admin_issue_code(request):
    if request.method == 'OPTIONS':
        return _cors(JsonResponse({}))
    body = _json_body(request)
    slug, app, err = _require_app(body)
    if err:
        return err
    admin = _session(request, app_slug=slug, admin_only=True)
    if admin is None:
        return _cors(JsonResponse({
            'error': 'unauthorized',
            'message': 'Sign in as admin first.',
        }, status=401))
    email = (body.get('email') or '').strip().lower()
    if not email or not _EMAIL_RE.match(email):
        return _cors(JsonResponse({
            'error': 'valid_email_required',
            'message': 'Enter the buyer email.',
        }, status=400))
    if email == ADMIN_EMAIL:
        return _cors(JsonResponse({
            'error': 'buyer_email_required',
            'message': 'Issue codes to the buyer email, not the admin inbox.',
        }, status=400))

    row = WebUnlockCode.objects.create(
        app_slug=slug,
        email=email,
        note=(body.get('note') or '')[:200],
    )
    try:
        send_unlock_email(slug, email, row.code)
        row.emailed_at = timezone.now()
        row.save(update_fields=['emailed_at'])
    except Exception:
        row.delete()
        return _cors(JsonResponse({
            'error': 'email_failed',
            'message': 'Could not send the unlock email. Try again.',
        }, status=502))

    WebAccessRequest.objects.filter(app_slug=slug, email__iexact=email, status='pending').update(status='issued')
    return _cors(JsonResponse({
        'ok': True,
        'message': f'Unlock code emailed to {email} for {app["name"]}.',
        'email': email,
    }))
