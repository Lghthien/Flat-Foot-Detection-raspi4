import json
import logging

import cv2
from django.conf import settings
from django.http import HttpResponse, JsonResponse, StreamingHttpResponse
from django.shortcuts import render
from django.views.decorators.cache import never_cache
from django.views.decorators.csrf import ensure_csrf_cookie
from django.views.decorators.http import require_GET, require_POST

from . import analysis
from .errors import ApiError
from .runtime import get_camera
from .services import MAX_CAPTURE_FRAMES, MIN_CAPTURE_FRAMES

logger = logging.getLogger(__name__)

API_VERSION = 2


def _json_error(error):
    return JsonResponse({"error": error.msg}, status=error.code)


def _json_body(request):
    try:
        data = json.loads(request.body or b"{}")
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ApiError(400, "Invalid JSON data") from error
    if not isinstance(data, dict):
        raise ApiError(400, "Data must be a JSON object")
    return data


def _no_store(response):
    response["Cache-Control"] = "no-store, no-cache, must-revalidate, max-age=0"
    response["Pragma"] = "no-cache"
    return response


@ensure_csrf_cookie
@never_cache
@require_GET
def index(request):
    return _no_store(
        render(
            request,
            "camera/index.html",
            {
                "capture_frames": settings.FOOTSCAN_CAPTURE_FRAMES,
                "default_age": 25,
                "min_age": analysis.MIN_AGE,
                "max_age": analysis.MAX_AGE,
            },
        )
    )


@require_GET
def api_status(request):
    status = get_camera().status()
    status.update(
        {
            "service": "footscan",
            "api_version": API_VERSION,
            "capture": {
                "default_frames": settings.FOOTSCAN_CAPTURE_FRAMES,
                "min_frames": MIN_CAPTURE_FRAMES,
                "max_frames": MAX_CAPTURE_FRAMES,
            },
            "analysis": {
                "max_image_bytes": analysis.MAX_IMAGE_BYTES,
                "min_age": analysis.MIN_AGE,
                "max_age": analysis.MAX_AGE,
            },
        }
    )
    return _no_store(JsonResponse(status))


@require_POST
def api_settings(request):
    try:
        camera = get_camera()
        camera.update(_json_body(request))
        return JsonResponse(camera.status())
    except ApiError as error:
        return _json_error(error)


@require_POST
def api_capture(request):
    """Capture one still photo (median of several frames) and return it as JPEG."""
    try:
        data = _json_body(request)
        frames = data.get("frames", settings.FOOTSCAN_CAPTURE_FRAMES)
        if isinstance(frames, bool) or not isinstance(frames, int):
            raise ApiError(400, "frames must be a whole number")
        image = get_camera().capture_still(frames)
        ok, encoded = cv2.imencode(".jpg", image, [cv2.IMWRITE_JPEG_QUALITY, 95])
        if not ok:
            raise ApiError(500, "Could not encode the captured photo")
    except ApiError as error:
        return _json_error(error)
    response = HttpResponse(encoded.tobytes(), content_type="image/jpeg")
    response["X-Image-Width"] = str(image.shape[1])
    response["X-Image-Height"] = str(image.shape[0])
    return _no_store(response)


def _upload_bytes(request, field, label):
    upload = request.FILES.get(field)
    if upload is None:
        raise ApiError(400, f"Add the {label} photo ({field}).")
    if upload.size > analysis.MAX_IMAGE_BYTES:
        raise ApiError(400, f"The {label} photo exceeds the 12 MB size limit.")
    return upload.read()


@require_POST
def api_analyze(request):
    """Analyse an LED-on photo (optionally with an LED-off photo) sent as a multipart form."""
    try:
        off_image = None
        if "photo_off" in request.FILES:
            off_image = analysis.decode_image(_upload_bytes(request, "photo_off", "LED-off"), "LED-off")
        on_image = analysis.decode_image(_upload_bytes(request, "photo_on", "LED-on"), "LED-on")
        age = analysis.parse_age(request.POST.get("age", ""))
        flip = analysis.parse_flag(request.POST.get("flip", ""))
        return JsonResponse(analysis.analyze_pair(off_image, on_image, age, flip))
    except analysis.FootprintNotFound as error:
        return JsonResponse({"error": error.msg, "reason": error.reason}, status=error.code)
    except ApiError as error:
        return _json_error(error)
    except cv2.error:
        logger.exception("OpenCV failed while analysing a photo")
        return JsonResponse(
            {"error": "Could not process this photo. Try capturing it again."}, status=500
        )


def _stream_frames(camera):
    camera.add_client()
    last = -1
    try:
        while camera.running:
            with camera.cond:
                camera.cond.wait_for(
                    lambda: camera.seq != last and camera.jpeg is not None,
                    timeout=3,
                )
                data = camera.jpeg if camera.seq != last else None
                last = camera.seq
            if data is not None:
                yield (
                    b"--FRAME\r\nContent-Type: image/jpeg\r\nContent-Length: "
                    + str(len(data)).encode("ascii")
                    + b"\r\n\r\n"
                    + data
                    + b"\r\n"
                )
    finally:
        camera.remove_client()


@require_GET
def stream(request):
    response = StreamingHttpResponse(
        _stream_frames(get_camera()),
        content_type="multipart/x-mixed-replace; boundary=FRAME",
    )
    response["Cache-Control"] = "no-cache, private"
    response["Pragma"] = "no-cache"
    response["X-Accel-Buffering"] = "no"
    return response
