"""Run the footprint analysis on an uploaded LED-off / LED-on photo pair."""

import base64

import cv2
import numpy as np

from . import footprint
from .errors import ApiError

MAX_IMAGE_BYTES = 12 * 1024 * 1024
MAX_IMAGE_PIXELS = 18_000_000
MIN_AGE, MAX_AGE = 0, 120
TOE_TRIM = 0.18


def decode_image(data, label):
    """Decode JPEG/PNG/BMP/WEBP bytes into a BGR image, or raise ApiError(400)."""
    if not data:
        raise ApiError(400, f"The {label} photo is missing.")
    if len(data) > MAX_IMAGE_BYTES:
        raise ApiError(400, f"The {label} photo exceeds the 12 MB size limit.")
    image = cv2.imdecode(np.frombuffer(data, dtype=np.uint8), cv2.IMREAD_UNCHANGED)
    if image is None:
        raise ApiError(400, f"Could not read the {label} photo. Use a JPG or PNG image.")
    if image.shape[0] * image.shape[1] > MAX_IMAGE_PIXELS:
        raise ApiError(400, f"The {label} photo is too large. Use an image under 18 megapixels.")
    if image.dtype != np.uint8:
        image = cv2.normalize(image, None, 0, 255, cv2.NORM_MINMAX).astype(np.uint8)
    if image.ndim == 2:
        image = cv2.cvtColor(image, cv2.COLOR_GRAY2BGR)
    elif image.shape[2] == 4:
        image = cv2.cvtColor(image, cv2.COLOR_BGRA2BGR)
    return image


def parse_age(value):
    try:
        age = int(str(value).strip())
    except (TypeError, ValueError):
        raise ApiError(400, "Age must be a whole number of years.") from None
    if not MIN_AGE <= age <= MAX_AGE:
        raise ApiError(400, f"Age must be between {MIN_AGE} and {MAX_AGE}.")
    return age


def parse_flag(value):
    return str(value).strip().lower() in {"1", "true", "yes", "on"}


def jpeg_data_uri(image, quality=88):
    ok, encoded = cv2.imencode(".jpg", image, [cv2.IMWRITE_JPEG_QUALITY, quality])
    if not ok:
        raise ApiError(500, "Could not encode the analysis image.")
    return "data:image/jpeg;base64," + base64.b64encode(encoded).decode("ascii")


class FootprintNotFound(ApiError):
    """The photo pair was readable but no footprint could be segmented."""

    def __init__(self, reason):
        super().__init__(
            422,
            "Could not detect a footprint: %s. Check that the LED was switched on "
            "for the second photo and that the foot did not move." % reason,
        )
        self.reason = reason


def analyze_pair(off_image, on_image, age, flip=False):
    """Analyse a decoded photo pair and return a JSON-ready result dict."""
    if on_image.shape != off_image.shape:
        on_image = cv2.resize(
            on_image, (off_image.shape[1], off_image.shape[0]), interpolation=cv2.INTER_AREA
        )

    info = {}
    mask = footprint.segment_foot_led(off_image, on_image, info)
    result = (
        footprint.analyze_foot(on_image, mask, toe_trim=TOE_TRIM, flip=flip, age=age, info=info)
        if mask is not None
        else None
    )
    if result is None:
        raise FootprintNotFound(info.get("reason", "the footprint is too small or unclear"))

    overlay, areas, ratio, verdict = result
    total = sum(areas)
    height, width = on_image.shape[:2]
    return {
        "ok": True,
        "age": age,
        "flip": bool(flip),
        "arch_index": round(float(ratio), 4),
        "verdict": None
        if verdict is None
        else {
            "code": verdict["code"],
            "label": verdict["label"],
            "normal_low": round(float(verdict["low"]), 4),
            "normal_high": round(float(verdict["high"]), 4),
        },
        "zones": [
            {
                "key": key,
                "name": name,
                "area": int(area),
                "percent": round(area / total * 100, 1),
                "color": footprint.bgr_to_hex(color),
            }
            for key, name, area, color in zip(
                footprint.ZONE_KEYS, footprint.ZONE_NAMES, areas, footprint.ZONE_COLORS
            )
        ],
        "footprint_pixels": int(cv2.countNonZero(mask)),
        "toes_excluded": bool(info.get("toes_excluded", False)),
        "touches_edge": footprint.touches_border(mask),
        "backlit": bool(info.get("backlit", False)),
        "image_size": {"width": int(width), "height": int(height)},
        "images": {
            "footprint": jpeg_data_uri(info["panel"]),
            "overlay": jpeg_data_uri(overlay),
        },
    }
