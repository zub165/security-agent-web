import hashlib
import secrets
import uuid

from django.db import models
from django.utils import timezone


def new_unlock_code():
    alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    left = ''.join(secrets.choice(alphabet) for _ in range(4))
    right = ''.join(secrets.choice(alphabet) for _ in range(4))
    return f'SA-{left}-{right}'


def hash_token(raw):
    return hashlib.sha256(raw.encode('utf-8')).hexdigest()


class WebAccessRequest(models.Model):
    id = models.CharField(primary_key=True, max_length=36, default=uuid.uuid4, editable=False)
    app_slug = models.CharField(max_length=64, db_index=True)
    email = models.EmailField(db_index=True)
    note = models.CharField(max_length=200, blank=True, default='')
    ip_address = models.CharField(max_length=64, blank=True, default='')
    status = models.CharField(max_length=16, default='pending', db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = 'github_paywall_request'
        ordering = ['-created_at']


class WebUnlockCode(models.Model):
    id = models.CharField(primary_key=True, max_length=36, default=uuid.uuid4, editable=False)
    app_slug = models.CharField(max_length=64, db_index=True)
    email = models.EmailField(db_index=True)
    code = models.CharField(max_length=32, unique=True, default=new_unlock_code, db_index=True)
    note = models.CharField(max_length=200, blank=True, default='')
    created_at = models.DateTimeField(auto_now_add=True)
    emailed_at = models.DateTimeField(null=True, blank=True)
    redeemed_at = models.DateTimeField(null=True, blank=True)
    redeem_count = models.PositiveIntegerField(default=0)

    class Meta:
        db_table = 'github_paywall_unlock'
        ordering = ['-created_at']


class WebSession(models.Model):
    id = models.CharField(primary_key=True, max_length=36, default=uuid.uuid4, editable=False)
    app_slug = models.CharField(max_length=64, db_index=True)
    email = models.EmailField()
    token_hash = models.CharField(max_length=64, unique=True, db_index=True)
    is_admin = models.BooleanField(default=False)
    created_at = models.DateTimeField(auto_now_add=True)
    expires_at = models.DateTimeField()
    revoked = models.BooleanField(default=False)

    class Meta:
        db_table = 'github_paywall_session'
        ordering = ['-created_at']

    @property
    def is_valid(self):
        return (not self.revoked) and self.expires_at > timezone.now()
