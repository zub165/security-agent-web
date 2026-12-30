from django.contrib import admin

from .models import StripeCheckout, WebAccessRequest, WebSession, WebUnlockCode

admin.site.register(WebAccessRequest)
admin.site.register(WebUnlockCode)
admin.site.register(WebSession)
admin.site.register(StripeCheckout)
