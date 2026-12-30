from django.urls import path

from . import views

urlpatterns = [
    path('health/', views.health, name='github_paywall_health'),
    path('health', views.health),
    path('v1/admin/login/', views.admin_login, name='github_paywall_admin_login'),
    path('v1/admin/login', views.admin_login),
    path('v1/admin/requests/', views.admin_requests, name='github_paywall_admin_requests'),
    path('v1/admin/requests', views.admin_requests),
    path('v1/admin/issue-code/', views.admin_issue_code, name='github_paywall_issue_code'),
    path('v1/admin/issue-code', views.admin_issue_code),
    path('v1/web/request-access/', views.request_access, name='github_paywall_request_access'),
    path('v1/web/request-access', views.request_access),
    path('v1/web/verify-code/', views.verify_code, name='github_paywall_verify_code'),
    path('v1/web/verify-code', views.verify_code),
    path('v1/web/session/', views.session_status, name='github_paywall_session'),
    path('v1/web/session', views.session_status),
]
