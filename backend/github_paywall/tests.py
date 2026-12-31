import hashlib
import hmac
import json
import time
from unittest import mock

from django.core import mail
from django.test import SimpleTestCase, TestCase

from . import mailer, stripe_billing
from .models import StripeCheckout, WebUnlockCode

APP = 'security-agent'
SECRET = 'whsec_unit_test'


@mock.patch.dict('os.environ', {
    'GITHUB_PAYWALL_STRIPE_SECRET_KEY': 'sk_unit_test',
    'GITHUB_PAYWALL_STRIPE_WEBHOOK_SECRET': SECRET,
})
class StripeTests(TestCase):
    def setUp(self):
        self.session = {}
        patches = [
            mock.patch.object(stripe_billing, '_call', side_effect=self._stripe),
            mock.patch.object(stripe_billing, 'send_unlock_email', return_value=True),
        ]
        self.call, self.mail = [p.start() for p in patches]
        for p in patches:
            self.addCleanup(p.stop)

    def _stripe(self, method, path, **kwargs):
        if method == 'POST':
            form = kwargs['data']
            self.form = form
            self.session = {
                'id': 'cs_test_1',
                'url': 'https://checkout.stripe.com/c/pay/cs_test_1',
                'mode': 'payment',
                'payment_status': 'unpaid',
                'amount_total': form['line_items[0][price_data][unit_amount]'],
                'currency': 'usd',
                'metadata': {k[9:-1]: v for k, v in form.items() if k.startswith('metadata[')},
                'customer_details': {'email': 'Buyer@Example.com'},
                'payment_intent': {'id': 'pi_1', 'latest_charge': {'refunded': False}},
            }
        return self.session

    def post(self, path, **body):
        return self.client.post(f'/v1/{path}/', json.dumps({'app': APP, **body}), content_type='application/json')

    def start(self):
        res = self.post('stripe/checkout', amount=1)
        self.assertEqual(res.status_code, 200)
        return res.json()

    def confirm(self, started, **extra):
        body = {'session_id': started['session_id'], 'claim': started['claim'], **extra}
        return self.post('stripe/confirm', **body)

    def hook(self, kind, obj, secret=SECRET, age=0):
        payload = json.dumps({'type': kind, 'data': {'object': obj}}).encode()
        ts = str(int(time.time()) - age)
        sig = hmac.new(secret.encode(), ts.encode() + b'.' + payload, hashlib.sha256).hexdigest()
        return self.client.post(
            '/v1/stripe/webhook/', payload, content_type='application/json',
            HTTP_STRIPE_SIGNATURE=f't={ts},v1={sig}',
        )

    def session_ok(self, token):
        res = self.client.get(f'/v1/web/session/?app={APP}', HTTP_AUTHORIZATION=f'Bearer {token}')
        return res.status_code == 200

    def test_config(self):
        data = self.client.get(f'/v1/stripe/config/?app={APP}').json()
        self.assertTrue(data['enabled'])
        self.assertEqual(data['amount_cents'], 499)

    def test_paid_checkout_unlocks_once_and_refund_revokes(self):
        started = self.start()
        self.assertEqual(self.form['line_items[0][price_data][unit_amount]'], 499)
        self.assertEqual(self.confirm(started).status_code, 402)

        self.session['payment_status'] = 'paid'
        self.assertEqual(self.hook('checkout.session.completed', self.session).status_code, 200)
        res = self.confirm(started)
        self.assertEqual(res.status_code, 200)
        token = res.json()['token']
        self.assertTrue(self.session_ok(token))
        self.assertEqual(WebUnlockCode.objects.count(), 1)
        self.mail.assert_called_once()

        code = WebUnlockCode.objects.get().code
        other = self.post('web/verify-code', email='buyer@example.com', code=code).json()['token']
        self.hook('charge.refunded', {'payment_intent': 'pi_1', 'refunded': True})
        self.assertFalse(self.session_ok(token))
        self.assertFalse(self.session_ok(other))
        self.assertEqual(self.confirm(started).status_code, 403)
        self.assertEqual(self.post('web/verify-code', email='buyer@example.com', code=code).status_code, 403)

    def test_claim_required_and_limited(self):
        started = self.start()
        self.session['payment_status'] = 'paid'
        self.assertEqual(self.confirm(started, claim='wrong').status_code, 403)
        for _ in range(5):
            self.assertEqual(self.confirm(started).status_code, 200)
        self.assertEqual(self.confirm(started).status_code, 403)

    def test_amount_mismatch_rejected(self):
        started = self.start()
        self.session.update(payment_status='paid', amount_total=50)
        self.assertEqual(self.confirm(started).status_code, 502)
        self.assertEqual(WebUnlockCode.objects.count(), 0)

    def test_email_failure_still_unlocks(self):
        self.mail.side_effect = OSError('smtp down')
        started = self.start()
        self.session['payment_status'] = 'paid'
        self.assertEqual(self.confirm(started).status_code, 200)
        self.assertIsNone(WebUnlockCode.objects.get().emailed_at)

    def test_webhook_signature_and_foreign_events(self):
        self.assertEqual(self.hook('checkout.session.completed', {}, secret='other').status_code, 400)
        self.assertEqual(self.hook('checkout.session.completed', {}, age=1000).status_code, 400)
        self.assertEqual(self.hook('checkout.session.completed', {'metadata': {'type': 'doctor_billing'}}).status_code, 200)
        self.call.assert_not_called()

    def test_refund_before_fulfillment(self):
        started = self.start()
        self.hook('charge.refunded', {'payment_intent': 'pi_1', 'refunded': True, 'metadata': self.session['metadata']})
        self.session['payment_status'] = 'paid'
        self.hook('checkout.session.completed', self.session)
        self.assertEqual(StripeCheckout.objects.get().status, 'refunded')
        self.assertEqual(self.confirm(started).status_code, 403)


class MailerTests(SimpleTestCase):
    def test_buyer_receives_code_and_owner_gets_hidden_copy(self):
        mailer.send_unlock_email(APP, 'Buyer@Example.com', 'TEST-CODE')
        message = mail.outbox[-1]
        self.assertEqual(message.to, ['buyer@example.com'])
        self.assertEqual(message.bcc, ['zub165@yahoo.com'])
        self.assertNotIn('Bcc', message.message())
        self.assertIn('TEST-CODE', message.body)
