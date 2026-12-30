import hmac
import json
import logging
import os
import re
import secrets
from datetime import timedelta

from django.contrib.auth import authenticate, get_user_model
from django.db.models import F
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_http_methods

from . import stripe_billing
from .catalog import APPS, get_app
from .mailer import notify_admin_request, send_unlock_email
from .models import StripeCheckout, WebAccessRequest, WebSession, WebUnlockCode, hash_token

ADMIN_EMAIL = os.environ.get(
    'GITHUB_PAYWALL_ADMIN_EMAIL',
    os.environ.get('ADHAN_ADMIN_EMAIL', 'zub165@yahoo.com'),
).strip().lower()
_EMAIL_RE = re.compile(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
SESSION_DAYS = 180
STRIPE_MAX_CLAIMS = 5
STRIPE_CLAIM_WINDOW = timedelta(hours=24)
logger = logging.getLogger(__name__)


def _cors(response):
    response['Access-Control-Allow-Origin'] = '*'
    response['Access-Control-Allow-Methods'] = 'GET, POST, OPTIONS'
    response['Access-Control-Allow-Headers'] = 'Content-Type, Authorization'
    return response


def _reply(data, status=200):
    return _cors(JsonResponse(data, status=status))


def _text(body, key):
    value = body.get(key)
    return value.strip() if isinstance(value, str) else ''


def _json_body(request):
    if not request.body:
        return {}
    try:
        data = json.loads(request.body.decode('utf-8'))
        return data if isinstance(data, dict) else {}
    except (json.JSONDecodeError, UnicodeDecodeError):
        return {}


def _client_ip(request):
    # nginx sets X-Real-IP; the first X-Forwarded-For entry is client-controlled.
    ip = request.META.get('HTTP_X_REAL_IP') or request.META.get('REMOTE_ADDR') or ''
    return ip.strip()[:64]


def _require_app(body_or_get):
    slug, app = get_app(_text(body_or_get, 'app') or _text(body_or_get, 'app_slug'))
    if app is None:
        return None, None, _cors(JsonResponse({
            'error': 'unknown_app',
            'message': 'Unknown GitHub web app.',
        }, status=400))
    return slug, app, None


def _issue_session(app_slug, email, is_admin=False, unlock_code=None):
    raw = secrets.token_urlsafe(32)
    WebSession.objects.create(
        app_slug=app_slug,
        email=email,
        token_hash=hash_token(raw),
        is_admin=is_admin,
        unlock_code=unlock_code,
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
        'stripe': bool(stripe_billing.secret_key()),
        'endpoints': {
            'admin_login': '/github-paywall/v1/admin/login/',
            'request_access': '/github-paywall/v1/web/request-access/',
            'verify_code': '/github-paywall/v1/web/verify-code/',
            'session': '/github-paywall/v1/web/session/',
            'issue_code': '/github-paywall/v1/admin/issue-code/',
            'stripe_config': '/github-paywall/v1/stripe/config/',
            'stripe_checkout': '/github-paywall/v1/stripe/checkout/',
            'stripe_confirm': '/github-paywall/v1/stripe/confirm/',
            'stripe_webhook': '/github-paywall/v1/stripe/webhook/',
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

    row = WebUnlockCode.objects.filter(app_slug=slug, code__iexact=code, revoked=False).first()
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

    token = _issue_session(slug, email, is_admin=False, unlock_code=row)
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


# -- Stripe -------------------------------------------------------------------
@csrf_exempt
@require_http_methods(['GET', 'OPTIONS'])
def stripe_config(request):
    if request.method == 'OPTIONS':
        return _reply({})
    slug, app, err = _require_app(request.GET)
    if err:
        return err
    return _reply({
        'ok': True,
        'app': slug,
        'enabled': bool(stripe_billing.secret_key()),
        'amount': app['price'],
        'amount_cents': stripe_billing.price_cents(app),
        'currency': 'usd',
    })


@csrf_exempt
@require_http_methods(['POST', 'OPTIONS'])
def stripe_checkout(request):
    """Start a Stripe Checkout. Price and return URLs come from the server."""
    if request.method == 'OPTIONS':
        return _reply({})
    body = _json_body(request)
    slug, app, err = _require_app(body)
    if err:
        return err
    if not stripe_billing.secret_key():
        return _reply({'error': 'stripe_unavailable', 'message': 'Card payment is not available right now.'}, 503)
    email = _text(body, 'email').lower()
    if email and (len(email) > 254 or not _EMAIL_RE.match(email)):
        return _reply({'error': 'valid_email_required', 'message': 'Enter a valid email address.'}, 400)

    ip = _client_ip(request)
    since = timezone.now() - timedelta(hours=1)
    if ip and StripeCheckout.objects.filter(ip_address=ip, created_at__gte=since).count() >= 15:
        return _reply({'error': 'rate_limited', 'message': 'Too many checkout attempts. Try again later.'}, 429)

    claim = secrets.token_urlsafe(32)
    row = StripeCheckout.objects.create(
        app_slug=slug,
        email=email,
        claim_hash=hash_token(claim),
        amount_cents=stripe_billing.price_cents(app),
        ip_address=ip,
    )
    try:
        session = stripe_billing.create_session(row, app)
    except stripe_billing.StripeError as exc:
        logger.warning('github_paywall stripe checkout failed: %s', exc)
        row.delete()
        return _reply({'error': 'stripe_error', 'message': 'Could not start card payment. Try again.'}, 502)
    row.session_id = session['id']
    row.save(update_fields=['session_id'])
    return _reply({
        'ok': True,
        'checkout_url': session['url'],
        'session_id': row.session_id,
        'claim': claim,
    })


@csrf_exempt
@require_http_methods(['POST', 'OPTIONS'])
def stripe_confirm(request):
    """Verify payment with Stripe and unlock the browser that started checkout."""
    if request.method == 'OPTIONS':
        return _reply({})
    body = _json_body(request)
    slug, _app, err = _require_app(body)
    if err:
        return err
    session_id = _text(body, 'session_id')
    claim = _text(body, 'claim')
    use_code = 'If you paid, use the unlock code emailed to you.'
    row = StripeCheckout.objects.filter(app_slug=slug, session_id=session_id).first() if session_id else None
    if row is None or not claim or not hmac.compare_digest(row.claim_hash, hash_token(claim)):
        return _reply({
            'error': 'checkout_not_found',
            'message': f'This payment was started in another browser. {use_code}',
        }, 403)

    if row.status == 'pending' or (row.status == 'paid' and row.unlock_code and not row.unlock_code.emailed_at):
        try:
            row = stripe_billing.fulfill(row, stripe_billing.retrieve_session(session_id))
        except stripe_billing.StripeError as exc:
            logger.warning('github_paywall stripe confirm failed: %s', exc)
            if row.status != 'paid':
                return _reply({'error': 'stripe_error', 'message': 'Could not verify the payment. Try again.'}, 502)

    if row.status == 'refunded':
        return _reply({'error': 'refunded', 'message': 'This payment was refunded.'}, 403)
    if row.status != 'paid':
        return _reply({
            'error': 'not_paid',
            'message': 'Stripe has not confirmed this payment yet. You will get an unlock code by email once it clears.',
        }, 402)

    claimed = StripeCheckout.objects.filter(
        id=row.id,
        status='paid',
        claim_count__lt=STRIPE_MAX_CLAIMS,
        paid_at__gte=timezone.now() - STRIPE_CLAIM_WINDOW,
    ).update(claim_count=F('claim_count') + 1)
    if not claimed:
        return _reply({'error': 'claim_expired', 'message': f'This checkout link has expired. {use_code}'}, 403)

    token = _issue_session(slug, row.email, unlock_code=row.unlock_code)
    return _reply({'ok': True, 'email': row.email, 'token': token, 'app': slug})


@csrf_exempt
@require_http_methods(['POST'])
def stripe_webhook(request):
    try:
        event = stripe_billing.parse_event(request.body, request.META.get('HTTP_STRIPE_SIGNATURE', ''))
    except stripe_billing.StripeError as exc:
        return JsonResponse({'error': str(exc)}, status=400)

    kind = event.get('type', '')
    obj = (event.get('data') or {}).get('object') or {}
    if kind in ('checkout.session.completed', 'checkout.session.async_payment_succeeded'):
        row = stripe_billing.find_checkout(obj)
        if row is not None:
            if not row.session_id:
                return JsonResponse({'error': 'checkout_not_ready'}, status=503)
            try:
                stripe_billing.fulfill(row, stripe_billing.retrieve_session(row.session_id))
            except stripe_billing.StripeError as exc:
                logger.warning('github_paywall stripe webhook failed: %s', exc)
                if str(exc) != 'session_mismatch':
                    return JsonResponse({'error': 'stripe_error'}, status=503)
    elif kind == 'charge.refunded' and obj.get('refunded'):
        meta = obj.get('metadata') or {}
        checkout_id = meta.get('gpw_checkout', '') if meta.get('source') == stripe_billing.SOURCE else ''
        stripe_billing.revoke(obj.get('payment_intent') or '', checkout_id)
    return JsonResponse({'received': True})
