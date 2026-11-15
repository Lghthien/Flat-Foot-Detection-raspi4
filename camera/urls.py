from django.urls import path

from . import views

urlpatterns = [
    path("", views.index, name="index"),
    path("stream.mjpg", views.stream, name="stream"),
    path("api/status", views.api_status, name="api_status"),
    path("api/settings", views.api_settings, name="api_settings"),
    path("api/capture", views.api_capture, name="api_capture"),
    path("api/analyze", views.api_analyze, name="api_analyze"),
]
