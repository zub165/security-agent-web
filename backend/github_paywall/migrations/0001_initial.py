import uuid

from django.db import migrations, models

import github_paywall.models


class Migration(migrations.Migration):

    initial = True

    dependencies = []

    operations = [
        migrations.CreateModel(
            name='WebAccessRequest',
            fields=[
                ('id', models.CharField(default=uuid.uuid4, editable=False, max_length=36, primary_key=True, serialize=False)),
                ('app_slug', models.CharField(db_index=True, max_length=64)),
                ('email', models.EmailField(db_index=True, max_length=254)),
                ('note', models.CharField(blank=True, default='', max_length=200)),
                ('ip_address', models.CharField(blank=True, default='', max_length=64)),
                ('status', models.CharField(db_index=True, default='pending', max_length=16)),
                ('created_at', models.DateTimeField(auto_now_add=True)),
            ],
            options={
                'db_table': 'github_paywall_request',
                'ordering': ['-created_at'],
            },
        ),
        migrations.CreateModel(
            name='WebUnlockCode',
            fields=[
                ('id', models.CharField(default=uuid.uuid4, editable=False, max_length=36, primary_key=True, serialize=False)),
                ('app_slug', models.CharField(db_index=True, max_length=64)),
                ('email', models.EmailField(db_index=True, max_length=254)),
                ('code', models.CharField(db_index=True, default=github_paywall.models.new_unlock_code, max_length=32, unique=True)),
                ('note', models.CharField(blank=True, default='', max_length=200)),
                ('created_at', models.DateTimeField(auto_now_add=True)),
                ('emailed_at', models.DateTimeField(blank=True, null=True)),
                ('redeemed_at', models.DateTimeField(blank=True, null=True)),
                ('redeem_count', models.PositiveIntegerField(default=0)),
            ],
            options={
                'db_table': 'github_paywall_unlock',
                'ordering': ['-created_at'],
            },
        ),
        migrations.CreateModel(
            name='WebSession',
            fields=[
                ('id', models.CharField(default=uuid.uuid4, editable=False, max_length=36, primary_key=True, serialize=False)),
                ('app_slug', models.CharField(db_index=True, max_length=64)),
                ('email', models.EmailField(max_length=254)),
                ('token_hash', models.CharField(db_index=True, max_length=64, unique=True)),
                ('is_admin', models.BooleanField(default=False)),
                ('created_at', models.DateTimeField(auto_now_add=True)),
                ('expires_at', models.DateTimeField()),
                ('revoked', models.BooleanField(default=False)),
            ],
            options={
                'db_table': 'github_paywall_session',
                'ordering': ['-created_at'],
            },
        ),
    ]
