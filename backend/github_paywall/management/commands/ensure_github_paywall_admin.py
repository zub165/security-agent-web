"""Ensure the GitHub paywall admin exists. Does not reset a password that already works.

  GITHUB_PAYWALL_ADMIN_EMAIL=zub165@yahoo.com
  python manage.py ensure_github_paywall_admin
"""
import os

from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand


class Command(BaseCommand):
    help = 'Create the GitHub paywall admin if missing; never overwrite an existing password'

    def handle(self, *args, **options):
        email = os.environ.get(
            'GITHUB_PAYWALL_ADMIN_EMAIL',
            os.environ.get('ADHAN_ADMIN_EMAIL', 'zub165@yahoo.com'),
        ).strip().lower()
        username = os.environ.get(
            'GITHUB_PAYWALL_ADMIN_USERNAME',
            os.environ.get('ADHAN_ADMIN_USERNAME', 'zub165'),
        ).strip() or 'zub165'
        password = os.environ.get('GITHUB_PAYWALL_ADMIN_PASSWORD') or os.environ.get(
            'ADHAN_ADMIN_PASSWORD'
        )
        User = get_user_model()
        user = User.objects.filter(email__iexact=email).first()
        if user is None:
            user = User.objects.filter(username=username).first()
        if user is None:
            if not password:
                self.stderr.write('No admin user and no password in env; aborting.')
                return
            user = User.objects.create_superuser(username, email, password)
            self.stdout.write(self.style.SUCCESS(f'Created admin {username} <{email}>'))
            return
        user.email = email
        user.is_staff = True
        user.is_superuser = True
        user.is_active = True
        user.save()
        self.stdout.write(self.style.SUCCESS(f'Admin ready {user.username} <{user.email}>'))
