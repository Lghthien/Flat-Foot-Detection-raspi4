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
            "and that the foot is pressed on the glass." % reason,
        )
        self.reason = reason


def led_gain_balance(off_image, on_image):
    """> 0 when on_image is the photo with the LED lit: the parts that change get brighter in
    it (global exposure offset removed), < 0 when the two photos are the wrong way round."""
    def gray(image):
        return cv2.GaussianBlur(cv2.cvtColor(image, cv2.COLOR_BGR2GRAY), (7, 7), 0).astype(np.float32)
    diff = gray(on_image) - gray(off_image)
    diff -= np.median(diff)
    changed = np.abs(diff) > footprint.MIN_LED_GAIN
    return float(diff[changed].sum())


def _attempt(segment, on_image, age, flip):
    """Segment and analyse; returns (result or None, info)."""
    info = {}
    mask = segment(info)
    if mask is None:
        return None, info
    result = footprint.analyze_foot(on_image, mask, toe_trim=TOE_TRIM, flip=flip, age=age, info=info)
    if result is None:
        info.setdefault("reason", "the footprint is too small or unclear")
    info["mask"] = mask
    return result, info


def analyze_pair(off_image, on_image, age, flip=False):
    """Analyse a decoded LED-on photo (and optional LED-off photo); return a JSON-ready dict.

    1. "color": the footprint is the LED-coloured area of the LED-on photo (any LED colour
       except white; the LED colour is found automatically).
    2. "pair" (fallback, only with an LED-off photo): when step 1 finds no footprint, the
       pixels that get brighter when the LED is switched on (LED on - LED off) are used.
    When both photos are given they may have been put in the wrong slots: each step also
    tries them the other way round, and "swapped" in the result says so.
    """
    if off_image is not None and on_image.shape != off_image.shape:
        on_image = cv2.resize(
            on_image, (off_image.shape[1], off_image.shape[0]), interpolation=cv2.INTER_AREA
        )
    orders = [(off_image, on_image, False)]
    if off_image is not None:
        orders.append((on_image, off_image, True))
        if led_gain_balance(off_image, on_image) < 0:  # the "LED off" photo is the lit one
            orders.reverse()

    # Colour filter on the photo that is lit by the LED, then LED on - LED off (both orders).
    unlit, lit, swapped = orders[0]
    attempts = [("color", lit, unlit, swapped)]
    attempts += [("pair", lit, unlit, swapped) for unlit, lit, swapped in orders if unlit is not None]
    reasons = []
    for mode, lit, unlit, swapped in attempts:
        if mode == "color":
            result, info = _attempt(lambda i: footprint.segment_foot_color(lit, i), lit, age, flip)
        else:
            result, info = _attempt(
                lambda i: footprint.segment_foot_led(unlit, lit, i), lit, age, flip
            )
        if result is not None:
            break
        reasons.append(info.get("reason", "the footprint is too small or unclear"))
    if result is None:
        reason = reasons[0] if len(set(reasons)) == 1 else "; ".join(dict.fromkeys(reasons))
        raise FootprintNotFound(reason)
    on_image = lit
    mask = info["mask"]

    overlay, areas, ratio, verdict = result
    total = sum(areas)
    height, width = on_image.shape[:2]
    return {
        "ok": True,
        "age": age,
        "flip": bool(flip),
        "mode": mode,
        "swapped": bool(swapped),
        "led_color": info.get("led_color"),
        "arch_index": round(float(ratio), 4),
        "verdict": None
        if verdict is None
        else {
            "code": verdict["code"],
            "label": verdict["label"],
            "normal_low": round(float(verdict["low"]), 4),
            "normal_high": round(float(verdict["high"]), 4),
            "comment": verdict["comment"],
        },
        "landmarks": {
            name: {"x": round(info["landmarks"][name][0], 1), "y": round(info["landmarks"][name][1], 1)}
            for name in ("K", "J")
        },
        "length_px": round(info["landmarks"]["length"], 1),
        "third_px": round(info["landmarks"]["length"] / 3, 1),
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
