from django.urls import include, path

urlpatterns = [
    path("", include("camera.urls")),
]
