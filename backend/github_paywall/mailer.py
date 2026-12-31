"""Branded unlock and admin-notice emails for GitHub web apps."""

from email.mime.image import MIMEImage
from pathlib import Path

from django.conf import settings
from django.core.mail import EmailMultiAlternatives, send_mail

from .catalog import get_app

SUPPORT = 'zub165@yahoo.com'
_LOGO_PATH = Path(__file__).resolve().parent / 'static_email' / 'email-logo.png'


def _from_email():
    return getattr(settings, 'DEFAULT_FROM_EMAIL', None) or 'noreply@mywaitime.com'


def render_unlock_message(app, buyer_email, code):
    name = app['name']
    pay_url = app['pay_url']
    brand = app['brand']
    accent = app['accent']
    subject = f'{name} — Your web unlock code'
    plain = (
        f'Hello,\n\n'
        f'Thank you for purchasing {name} web access.\n\n'
        f'This message was sent to {buyer_email}.\n\n'
        f'Your unlock code:\n{code}\n\n'
        f'1. Open {pay_url}\n'
        f'2. Enter the same email ({buyer_email})\n'
        f'3. Paste the code and tap Unlock\n\n'
        f'Support: {SUPPORT}\n\n'
        f'— Innovators Generation\n'
    )
    html = f"""<!DOCTYPE html>
<html><body style="margin:0;padding:0;background:#0a0e14;font-family:Segoe UI,Arial,sans-serif;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#0a0e14;padding:24px 12px;">
    <tr><td align="center">
      <table role="presentation" width="560" cellspacing="0" cellpadding="0" style="background:#111925;border-radius:16px;overflow:hidden;border:1px solid #1e2a38;">
        <tr>
          <td style="background:{brand};padding:20px 24px;">
            <table role="presentation" cellspacing="0" cellpadding="0"><tr>
              <td style="padding-right:12px;"><img src="cid:app-logo" width="48" height="48" alt="{name}" style="border-radius:10px;display:block;" /></td>
              <td style="color:#06121a;font-size:22px;font-weight:700;">{name}</td>
            </tr></table>
          </td>
        </tr>
        <tr>
          <td style="padding:28px 24px;color:#e2e8f0;">
            <p style="margin:0 0 12px;font-size:16px;">Hello,</p>
            <p style="margin:0 0 16px;line-height:1.5;color:#8b98a9;">
              Thank you for purchasing <strong>{name}</strong> web access.
              This unlock code was emailed to <strong>{buyer_email}</strong>.
            </p>
            <p style="margin:0 0 8px;font-size:14px;color:#8b98a9;">Your unlock code</p>
            <p style="margin:0 0 20px;font-size:26px;font-weight:800;letter-spacing:1px;color:{accent};">{code}</p>
            <p style="margin:0 0 20px;">
              <a href="{pay_url}" style="display:inline-block;background:{accent};color:#06121a;text-decoration:none;padding:14px 22px;border-radius:10px;font-weight:700;">
                Open paywall and unlock
              </a>
            </p>
            <p style="margin:0;font-size:13px;color:#8b98a9;line-height:1.5;">
              Use the same email on the paywall, paste this code, then the web app opens in that browser.
              Support: <a href="mailto:{SUPPORT}" style="color:{accent};">{SUPPORT}</a>
            </p>
          </td>
        </tr>
        <tr>
          <td style="padding:14px 24px;background:#0c141f;font-size:12px;color:#8b98a9;">
            {name} · Innovators Generation
          </td>
        </tr>
      </table>
    </td></tr>
  </table>
</body></html>"""
    if not _LOGO_PATH.is_file():
        html = html.replace('src="cid:app-logo"', f'src="{app["logo_url"]}"')
    return subject, plain, html


def send_unlock_email(app_slug, buyer_email, code):
    _, app = get_app(app_slug)
    dest = (buyer_email or '').strip().lower()
    if not app or not dest or dest == SUPPORT.lower():
        raise ValueError('buyer_email_required')
    subject, plain, html = render_unlock_message(app, dest, code)
    msg = EmailMultiAlternatives(
        subject=subject,
        body=plain,
        from_email=_from_email(),
        to=[dest],
        # The owner gets a hidden copy of every unlock email sent to a buyer.
        bcc=[SUPPORT],
        reply_to=[SUPPORT],
    )
    msg.attach_alternative(html, 'text/html')
    if _LOGO_PATH.is_file():
        with _LOGO_PATH.open('rb') as handle:
            image = MIMEImage(handle.read())
        image.add_header('Content-ID', '<app-logo>')
        image.add_header('Content-Disposition', 'inline', filename='email-logo.png')
        msg.attach(image)
    msg.send(fail_silently=False)
    return True


def notify_admin_request(app_slug, buyer_email, note=''):
    _, app = get_app(app_slug)
    name = app['name'] if app else app_slug
    send_mail(
        subject=f'{name} — Web access request from {buyer_email}',
        message=(
            f'A buyer asked for {name} web access.\n\n'
            f'Buyer email: {buyer_email}\n'
            f'Note: {note or "(none)"}\n\n'
            f'Confirm the PayPal payment, then sign in as admin on\n'
            f'{app["pay_url"] if app else ""}\n'
            f'and issue an unlock code to that email.\n'
        ),
        from_email=_from_email(),
        recipient_list=[SUPPORT],
        fail_silently=True,
    )
