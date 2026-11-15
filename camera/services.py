"""Camera service for the SoftKinetic DS325 (or any V4L2 camera) on the Raspberry Pi."""

import glob
import os
import re
import threading
import time

import cv2
import numpy as np

from .errors import ApiError

DEFAULTS = {
    "index": 0,
    "width": 1280,
    "height": 720,
    "fps": 15,
    "format": "auto",
    "jpeg_quality": 85,
    "rotate": 0,
    "flip_h": False,
    "flip_v": False,
}

# Settings a client may change through POST /api/settings.
SPEC = {
    "width": ("int", 160, 1920),
    "height": ("int", 120, 1080),
    "fps": ("int", 1, 60),
    "jpeg_quality": ("int", 30, 100),
    "rotate": ("enum", [0, 90, 180, 270]),
    "flip_h": ("bool",),
    "flip_v": ("bool",),
}
RESTART_KEYS = {"index", "width", "height", "fps", "format"}
INTERNAL_DEVICE_RE = re.compile(r"(bcm2835|rpi-|unicam|pispbe|rp1)", re.I)

MIN_CAPTURE_FRAMES, MAX_CAPTURE_FRAMES = 1, 15


def clean_value(key, val):
    spec = SPEC[key]
    kind = spec[0]
    if kind == "int":
        if isinstance(val, bool):
            raise ValueError("Invalid value for %s" % key)
        return max(spec[1], min(spec[2], int(float(val))))
    if kind == "bool":
        if not isinstance(val, bool):
            raise ValueError("Invalid value for %s" % key)
        return val
    if kind == "enum":
        for option in spec[1]:
            if str(option) == str(val):
                return option
    raise ValueError("Invalid value for %s" % key)


# ----------------------------------------------------------------- V4L2 devices
def list_devices():
    """External V4L2 capture devices (the Pi's internal ISP/codec nodes are skipped)."""
    devs = []
    paths = glob.glob("/sys/class/video4linux/video*")
    paths.sort(key=lambda x: int(re.sub(r"\D", "", os.path.basename(x)) or 0))
    for path in paths:
        number = int(re.sub(r"\D", "", os.path.basename(path)) or 0)
        try:
            with open(os.path.join(path, "name")) as handle:
                name = handle.read().strip()
        except OSError:
            name = "video%d" % number
        try:
            with open(os.path.join(path, "index")) as handle:
                sub = handle.read().strip()
        except OSError:
            sub = "0"
        internal = INTERNAL_DEVICE_RE.match(name) is not None
        devs.append({"index": number, "name": name, "sub": sub, "internal": internal})
    keep = [d for d in devs if not d["internal"] and d["sub"] == "0"]
    if not keep:
        keep = [d for d in devs if not d["internal"]] or devs
    return [{"index": d["index"], "name": d["name"]} for d in keep]


def resolve_camera_index(index):
    """Use the configured index if it is an external camera, else the first external camera."""
    camera_indexes = [d["index"] for d in list_devices() if not INTERNAL_DEVICE_RE.match(d["name"])]
    if index in camera_indexes or not camera_indexes:
        return index
    return camera_indexes[0]


# ----------------------------------------------------------------- frames
def to_bgr(frame):
    """Convert any frame format to a BGR uint8 image."""
    if frame is None:
        return None
    if frame.dtype == np.uint8 and frame.ndim == 3 and frame.shape[2] == 3:
        return frame
    if frame.ndim == 3 and frame.shape[2] == 2 and frame.dtype == np.uint8:
        try:
            return cv2.cvtColor(frame, cv2.COLOR_YUV2BGR_YUYV)
        except cv2.error:
            frame = frame[:, :, 0]
    if frame.ndim == 3 and frame.shape[2] == 1:
        frame = frame[:, :, 0]
    if frame.ndim == 2:
        if frame.dtype == np.uint8:
            return cv2.cvtColor(frame, cv2.COLOR_GRAY2BGR)
        norm = cv2.normalize(frame, None, 0, 255, cv2.NORM_MINMAX).astype(np.uint8)
        return cv2.cvtColor(norm, cv2.COLOR_GRAY2BGR)
    return cv2.normalize(frame, None, 0, 255, cv2.NORM_MINMAX).astype(np.uint8)


def orient(img, rotate=0, flip_h=False, flip_v=False):
    if rotate == 90:
        img = cv2.rotate(img, cv2.ROTATE_90_CLOCKWISE)
    elif rotate == 180:
        img = cv2.rotate(img, cv2.ROTATE_180)
    elif rotate == 270:
        img = cv2.rotate(img, cv2.ROTATE_90_COUNTERCLOCKWISE)
    if flip_h and flip_v:
        img = cv2.flip(img, -1)
    elif flip_h:
        img = cv2.flip(img, 1)
    elif flip_v:
        img = cv2.flip(img, 0)
    return img


def median_frame(frames):
    """Per-pixel median of several frames (reduces sensor noise in the still photo)."""
    shape = frames[-1].shape
    same = [f for f in frames if f.shape == shape]
    if len(same) == 1:
        return same[0].copy()
    return np.median(np.stack(same), axis=0).astype(np.uint8)


class CameraService:
    """Reads frames continuously in a background thread.

    Colour/brightness processing is deliberately not applied: the footprint
    analysis compares raw LED-off and LED-on photos, so only the orientation
    (rotate / mirror / flip) is changed.
    """

    def __init__(self, options):
        self.s = dict(DEFAULTS)
        self.s.update(options)
        self.lock = threading.Lock()
        self.cond = threading.Condition()
        self.jpeg = None
        self.seq = 0
        self.latest = None
        self.clients = 0
        self.restart = threading.Event()
        self.running = True
        self.error = ""
        self.info = {"ok": False, "fourcc": "", "width": 0, "height": 0}
        self.fps = 0.0
        self._thread = threading.Thread(target=self._loop, daemon=True)

    # --- settings
    def get(self, key):
        with self.lock:
            return self.s[key]

    def settings(self):
        with self.lock:
            return dict(self.s)

    def update(self, patch):
        new = {}
        for key, val in patch.items():
            if key not in SPEC:
                raise ApiError(400, "Unknown setting: %s" % key)
            try:
                new[key] = clean_value(key, val)
            except (ValueError, TypeError):
                raise ApiError(400, "Invalid value for %s" % key) from None
        with self.lock:
            restart = any(k in RESTART_KEYS and new[k] != self.s.get(k) for k in new)
            self.s.update(new)
        if restart:
            self.restart.set()

    # --- camera loop
    def start(self):
        self._thread.start()

    def stop(self):
        self.running = False
        self._thread.join(timeout=3)

    def add_client(self):
        with self.cond:
            self.clients += 1

    def remove_client(self):
        with self.cond:
            self.clients = max(0, self.clients - 1)

    def _open(self):
        s = self.settings()
        camera_index = resolve_camera_index(s["index"])
        if camera_index != s["index"]:
            s["index"] = camera_index
            with self.lock:
                self.s["index"] = camera_index
        prefs = {"auto": ["MJPG", None], "MJPG": ["MJPG"], "YUYV": ["YUYV"]}.get(
            s["format"], ["MJPG", None]
        )
        for fmt in prefs:
            cap = cv2.VideoCapture(camera_index, cv2.CAP_V4L2)
            if not cap.isOpened():
                cap.release()
                continue
            if fmt:
                cap.set(cv2.CAP_PROP_FOURCC, cv2.VideoWriter_fourcc(*fmt))
            cap.set(cv2.CAP_PROP_FRAME_WIDTH, s["width"])
            cap.set(cv2.CAP_PROP_FRAME_HEIGHT, s["height"])
            cap.set(cv2.CAP_PROP_FPS, s["fps"])
            cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)
            got = False
            for _ in range(20):
                ok, frame = cap.read()
                if ok and frame is not None:
                    got = True
                    break
                time.sleep(0.05)
            if got:
                code = int(cap.get(cv2.CAP_PROP_FOURCC))
                self.info = {
                    "ok": True,
                    "fourcc": "".join(chr((code >> (8 * i)) & 0xFF) for i in range(4)).strip(),
                    "width": int(cap.get(cv2.CAP_PROP_FRAME_WIDTH)),
                    "height": int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT)),
                }
                return cap
            cap.release()
        return None

    def _loop(self):
        cap = None
        last = time.time()
        fail = 0
        while self.running:
            if cap is None or self.restart.is_set():
                self.restart.clear()
                if cap is not None:
                    cap.release()
                    cap = None
                self.info["ok"] = False
                cap = self._open()
                if cap is None:
                    self.error = "Could not open /dev/video%d or read a frame" % self.get("index")
                    time.sleep(1.0)
                    continue
                self.error = ""
                fail = 0
                last = time.time()
            ok, frame = cap.read()
            if not ok or frame is None:
                fail += 1
                if fail > 40:
                    cap.release()
                    cap = None
                    self.info["ok"] = False
                    self.error = "Camera signal lost; attempting to reconnect..."
                time.sleep(0.02)
                continue
            fail = 0
            now = time.time()
            dt = now - last
            last = now
            if dt > 0:
                inst = 1.0 / dt
                self.fps = inst if self.fps == 0 else self.fps * 0.9 + inst * 0.1
            try:
                self.publish(self.process(frame))
            except Exception as error:  # Keep a bad frame from stopping the camera loop.
                self.error = "Image processing error: %s" % error
        if cap is not None:
            cap.release()

    def process(self, frame):
        s = self.settings()
        img = to_bgr(frame)
        if img is None:
            raise ValueError("Empty frame")
        return orient(img, s["rotate"], s["flip_h"], s["flip_v"])

    def publish(self, img):
        """Store a processed frame and wake up stream clients and still captures."""
        jpg = None
        if self.clients > 0:
            ok, buf = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, self.get("jpeg_quality")])
            if ok:
                jpg = buf.tobytes()
        with self.cond:
            self.latest = img
            if jpg is not None:
                self.jpeg = jpg
            self.seq += 1
            self.cond.notify_all()

    # --- actions
    def capture_still(self, frames=5, timeout=5.0):
        """Wait for ``frames`` NEW frames and return their per-pixel median (BGR).

        The frame that is current when the request arrives is skipped, so the
        photo always shows the scene after the user pressed capture (for
        example after switching the LED on).
        """
        frames = max(MIN_CAPTURE_FRAMES, min(MAX_CAPTURE_FRAMES, int(frames)))
        collected = []
        deadline = time.monotonic() + timeout
        with self.cond:
            last = self.seq
            while len(collected) < frames:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not self.cond.wait_for(
                    lambda: self.seq != last, timeout=remaining
                ):
                    break
                last = self.seq
                collected.append(self.latest)
        if not collected:
            raise ApiError(503, self.error or "No image is available from the camera yet")
        return median_frame(collected)

    def status(self):
        img = self.latest
        h, w = img.shape[:2] if img is not None else (0, 0)
        return {
            "ok": bool(self.info["ok"]),
            "error": self.error,
            "width": w,
            "height": h,
            "fourcc": self.info["fourcc"],
            "fps": round(self.fps, 1) if self.info["ok"] else 0,
            "clients": self.clients,
            "settings": self.settings(),
        }
