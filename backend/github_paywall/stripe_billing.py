"""Stripe Checkout for the GitHub paywall, over Stripe's REST API.

Env (server only):
  GITHUB_PAYWALL_STRIPE_SECRET_KEY
  GITHUB_PAYWALL_STRIPE_WEBHOOK_SECRET
"""
import hashlib
import hmac
import json
import logging
import os
import time
from decimal import Decimal

import requests
from django.db import transaction
from django.utils import timezone

from .mailer import send_unlock_email
from .models import StripeCheckout, WebUnlockCode

logger = logging.getLogger(__name__)

API = 'https://api.stripe.com/v1'
# Distinct from the metadata other apps on this Stripe account look for.
SOURCE = 'github_paywall'
SIGNATURE_TOLERANCE = 300


class StripeError(Exception):
    pass


def secret_key():
    return (os.environ.get('GITHUB_PAYWALL_STRIPE_SECRET_KEY') or '').strip()


def webhook_secret():
    return (os.environ.get('GITHUB_PAYWALL_STRIPE_WEBHOOK_SECRET') or '').strip()


def price_cents(app):
    return int(Decimal(app['price']) * 100)


def _call(method, path, **kwargs):
    key = secret_key()
    if not key:
        raise StripeError('not_configured')
    try:
        res = requests.request(method, API + path, auth=(key, ''), timeout=15, **kwargs)
        data = res.json()
    except (requests.RequestException, ValueError) as exc:
        raise StripeError(type(exc).__name__) from exc
    if res.status_code >= 400:
        error = data.get('error') or {}
        raise StripeError(f'{res.status_code} {error.get("type")} {error.get("code")} {error.get("param")}')
    return data


def create_session(row, app):
    meta = {'source': SOURCE, 'gpw_app': row.app_slug, 'gpw_checkout': str(row.id)}
    label = f'{app["name"]} web access'
    form = {
        'mode': 'payment',
        'line_items[0][quantity]': 1,
        'line_items[0][price_data][currency]': row.currency,
        'line_items[0][price_data][unit_amount]': row.amount_cents,
        'line_items[0][price_data][product_data][name]': label,
        'adaptive_pricing[enabled]': 'false',
        'success_url': f'{app["pay_url"]}?checkout=success&session_id={{CHECKOUT_SESSION_ID}}',
        'cancel_url': f'{app["pay_url"]}?checkout=cancel',
        'client_reference_id': str(row.id),
        'payment_intent_data[description]': label,
    }
    if row.email:
        form['customer_email'] = row.email
    for key, value in meta.items():
        form[f'metadata[{key}]'] = value
        form[f'payment_intent_data[metadata][{key}]'] = value
    return _call('POST', '/checkout/sessions', data=form)


def retrieve_session(session_id):
    return _call(
        'GET', f'/checkout/sessions/{session_id}',
        params={'expand[]': 'payment_intent.latest_charge'},
    )


def parse_event(payload, header):
    """Return the event dict when the Stripe-Signature header is valid."""
    secret = webhook_secret()
    if not secret or not header:
        raise StripeError('missing_signature')
    timestamp, signatures = '', []
    for part in header.split(','):
        key, _, value = part.strip().partition('=')
        if key == 't':
            timestamp = value
        elif key == 'v1':
            signatures.append(value)
    if not timestamp.isdigit() or abs(time.time() - int(timestamp)) > SIGNATURE_TOLERANCE:
        raise StripeError('stale_signature')
    expected = hmac.new(secret.encode(), timestamp.encode() + b'.' + payload, hashlib.sha256).hexdigest()
    if not any(hmac.compare_digest(expected.encode(), sig.encode()) for sig in signatures):
        raise StripeError('bad_signature')
    try:
        return json.loads(payload)
    except ValueError as exc:
        raise StripeError('bad_payload') from exc


def find_checkout(session):
    meta = session.get('metadata') or {}
    if meta.get('source') != SOURCE:
        return None
    return StripeCheckout.objects.filter(id=meta.get('gpw_checkout') or '', app_slug=meta.get('gpw_app') or '').first()


def fulfill(row, session):
    """Grant access once for a paid session. Returns the refreshed row."""
    meta = session.get('metadata') or {}
    matches = (
        meta.get('source') == SOURCE
        and meta.get('gpw_checkout') == str(row.id)
        and meta.get('gpw_app') == row.app_slug
        and session.get('id') == row.session_id
        and session.get('mode') == 'payment'
        and session.get('amount_total') == row.amount_cents
        and (session.get('currency') or '').lower() == row.currency
    )
    if not matches:
        raise StripeError('session_mismatch')
    if session.get('payment_status') != 'paid':
        return row

    intent = session.get('payment_intent') or ''
    charge = {}
    if isinstance(intent, dict):
        charge = intent.get('latest_charge') if isinstance(intent.get('latest_charge'), dict) else {}
        intent = intent.get('id') or ''
    email = ((session.get('customer_details') or {}).get('email') or session.get('customer_email') or row.email)
    email = (email or '').strip().lower()

    with transaction.atomic():
        row = StripeCheckout.objects.select_for_update().get(id=row.id)
        if row.status == 'pending':
            row.unlock_code = WebUnlockCode.objects.create(
                app_slug=row.app_slug, email=email, note=f'Stripe {intent}'[:200],
            )
            row.email = email
            row.payment_intent = intent
            row.status = 'paid'
            row.paid_at = timezone.now()
            row.save()
    if charge.get('refunded'):
        revoke(intent)
        row.refresh_from_db()
    if row.status == 'paid':
        _email_once(row)
    return row


def _email_once(row):
    code = row.unlock_code
    if code is None or code.emailed_at or not code.email:
        return
    claimed = WebUnlockCode.objects.filter(id=code.id, emailed_at__isnull=True).update(emailed_at=timezone.now())
    if not claimed:
        return
    try:
        send_unlock_email(row.app_slug, code.email, code.code)
    except Exception as exc:
        # Access is already granted; a later webhook or confirm retries the email.
        logger.warning('github_paywall unlock email failed: %s', type(exc).__name__)
        WebUnlockCode.objects.filter(id=code.id).update(emailed_at=None)


def revoke(payment_intent, checkout_id=''):
    if not payment_intent:
        return
    with transaction.atomic():
        rows = StripeCheckout.objects.select_for_update()
        row = rows.filter(payment_intent=payment_intent).first()
        if row is None and checkout_id:
            # Refund delivered before the checkout was fulfilled.
            row = rows.filter(id=checkout_id, status='pending').first()
        if row is None:
            return
        row.payment_intent = payment_intent
        row.status = 'refunded'
        row.save(update_fields=['status', 'payment_intent'])
        if row.unlock_code_id:
            WebUnlockCode.objects.filter(id=row.unlock_code_id).update(revoked=True)
