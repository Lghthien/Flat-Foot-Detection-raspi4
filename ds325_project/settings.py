import os
from pathlib import Path

from django.core.management.utils import get_random_secret_key

BASE_DIR = Path(__file__).resolve().parent.parent

SECRET_KEY = os.environ.get("DJANGO_SECRET_KEY") or get_random_secret_key()
DEBUG = os.environ.get("DJANGO_DEBUG", "1") == "1"
ALLOWED_HOSTS = [
    host.strip()
    for host in os.environ.get("DJANGO_ALLOWED_HOSTS", "*").split(",")
    if host.strip()
]

INSTALLED_APPS = [
    "django.contrib.contenttypes",
    "django.contrib.staticfiles",
    "camera.apps.CameraConfig",
]

MIDDLEWARE = [
    "django.middleware.security.SecurityMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
]

ROOT_URLCONF = "ds325_project.urls"

TEMPLATES = [
    {
        "BACKEND": "django.template.backends.django.DjangoTemplates",
        "DIRS": [],
        "APP_DIRS": True,
        "OPTIONS": {
            "context_processors": [
                "django.template.context_processors.request",
            ]
        },
    }
]

WSGI_APPLICATION = "ds325_project.wsgi.application"
ASGI_APPLICATION = "ds325_project.asgi.application"

# No models are used: photos are analysed in memory and never stored.
DATABASES = {
    "default": {
        "ENGINE": "django.db.backends.sqlite3",
        "NAME": BASE_DIR / "db.sqlite3",
    }
}

LANGUAGE_CODE = "en-us"
TIME_ZONE = "Asia/Ho_Chi_Minh"
USE_I18N = True
USE_TZ = True

STATIC_URL = "/static/"
STATIC_ROOT = BASE_DIR / "staticfiles"
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

# Two photos of up to 12 MB each per analysis request.
FILE_UPLOAD_MAX_MEMORY_SIZE = 12 * 1024 * 1024
DATA_UPLOAD_MAX_MEMORY_SIZE = 25 * 1024 * 1024


def _env_int(name, default):
    return int(os.environ.get(name, default))


DS325_CAMERA_OPTIONS = {
    "index": _env_int("DS325_CAMERA_INDEX", 0),
    "width": _env_int("DS325_CAMERA_WIDTH", 1280),
    "height": _env_int("DS325_CAMERA_HEIGHT", 720),
    "fps": _env_int("DS325_CAMERA_FPS", 15),
}
# Frames averaged (per-pixel median) into each still photo.
FOOTSCAN_CAPTURE_FRAMES = max(1, min(15, _env_int("FOOTSCAN_CAPTURE_FRAMES", 5)))
