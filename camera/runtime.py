import atexit
import threading

from django.conf import settings

from .services import CameraService

_camera = None
_camera_lock = threading.Lock()


def get_camera():
    """Start the shared camera service on first use (one camera per process)."""
    global _camera
    with _camera_lock:
        if _camera is None:
            camera = CameraService(settings.DS325_CAMERA_OPTIONS)
            camera.start()
            _camera = camera
            atexit.register(camera.stop)
        return _camera
