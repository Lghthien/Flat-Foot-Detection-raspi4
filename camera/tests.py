import json
import threading
import time
from pathlib import Path
from unittest import mock

import cv2
import numpy as np
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import Client, SimpleTestCase

from . import analysis, footprint
from .errors import ApiError
from .services import CameraService, median_frame, orient

FIXTURES = Path(__file__).resolve().parent / "test_fixtures"


def png_bytes(image):
    ok, encoded = cv2.imencode(".png", image)
    assert ok
    return encoded.tobytes()


def fixture_pair(name):
    off = (FIXTURES / f"{name}_off.png").read_bytes()
    on = (FIXTURES / f"{name}_on.png").read_bytes()
    expected = json.loads((FIXTURES / f"{name}_expected.json").read_text())
    return off, on, expected


class FakeCamera:
    """Stands in for CameraService so the views can be tested without hardware."""

    def __init__(self, frame=None):
        self.frame = frame
        self.updates = []
        self.running = True

    def status(self):
        return {"ok": self.frame is not None, "error": "", "width": 640, "height": 480,
                "fourcc": "MJPG", "fps": 15.0, "clients": 0,
                "settings": {"rotate": 0, "flip_h": False, "flip_v": False}}

    def capture_still(self, frames=5, timeout=5.0):
        if self.frame is None:
            raise ApiError(503, "No image is available from the camera yet")
        return self.frame

    def update(self, patch):
        CameraService({}).update(patch)  # real validation, no camera thread started
        self.updates.append(patch)


class FootprintParityTests(SimpleTestCase):
    """The Pi port must give the same numbers as thien.py on the FootSense reference pairs."""

    def test_reference_pairs_match_thien(self):
        for name in ("ref_red", "ref_white", "ref_blue"):
            with self.subTest(name=name):
                off_bytes, on_bytes, expected = fixture_pair(name)
                off = analysis.decode_image(off_bytes, "LED-off")
                on = analysis.decode_image(on_bytes, "LED-on")
                info = {}
                mask = footprint.segment_foot_led(off, on, info)
                self.assertIsNotNone(mask, info.get("reason"))
                self.assertEqual(cv2.countNonZero(mask), expected["mask_pixels"])
                _, areas, ratio, verdict = footprint.analyze_foot(on, mask, age=25, info=info)
                self.assertEqual(areas, expected["areas"])
                self.assertAlmostEqual(ratio, expected["arch_index"], places=9)
                self.assertEqual(verdict["code"], expected["verdict"])
                self.assertEqual(info["toes_excluded"], expected["toes_excluded"])

    def test_classify_arch_by_age(self):
        self.assertEqual(footprint.classify_arch(0.20, 30)["code"], "high")
        self.assertEqual(footprint.classify_arch(0.23, 30)["code"], "normal")
        self.assertEqual(footprint.classify_arch(0.27, 30)["code"], "flat")
        child = footprint.classify_arch(0.184, 10)
        self.assertEqual(child["code"], "normal")
        self.assertAlmostEqual(child["low"], 0.184 * 0.95)
        self.assertIsNone(footprint.classify_arch(0.25, 3))

    def test_identical_photos_find_no_footprint(self):
        off_bytes, _, _ = fixture_pair("ref_red")
        off = analysis.decode_image(off_bytes, "LED-off")
        with self.assertRaises(analysis.FootprintNotFound) as caught:
            analysis.analyze_pair(off, off.copy(), 25)
        self.assertEqual(caught.exception.code, 422)
        self.assertIn("no LED-lit area", caught.exception.reason)


class CameraServiceTests(SimpleTestCase):
    def test_median_frame_removes_noise(self):
        base = np.full((4, 4, 3), 100, np.uint8)
        noisy = base.copy()
        noisy[0, 0] = 255
        result = median_frame([base, noisy, base])
        self.assertTrue(np.array_equal(result, base))

    def test_orient(self):
        img = np.arange(6, dtype=np.uint8).reshape(2, 3)
        self.assertEqual(orient(img, rotate=90).shape, (3, 2))
        self.assertTrue(np.array_equal(orient(img, flip_h=True), img[:, ::-1]))
        self.assertTrue(np.array_equal(orient(img, flip_v=True), img[::-1]))

    def test_capture_still_waits_for_new_frames(self):
        camera = CameraService({})
        camera.publish(np.zeros((2, 2, 3), np.uint8))  # stale frame, must be skipped

        def feed():
            for _ in range(3):
                time.sleep(0.02)
                camera.publish(np.full((2, 2, 3), 200, np.uint8))

        thread = threading.Thread(target=feed)
        thread.start()
        still = camera.capture_still(frames=3, timeout=2)
        thread.join()
        self.assertTrue(np.all(still == 200))

    def test_capture_still_without_frames_is_503(self):
        camera = CameraService({})
        with self.assertRaises(ApiError) as caught:
            camera.capture_still(frames=2, timeout=0.05)
        self.assertEqual(caught.exception.code, 503)

    def test_update_validates_settings(self):
        camera = CameraService({})
        camera.update({"rotate": 90, "flip_h": True})
        self.assertEqual(camera.get("rotate"), 90)
        self.assertTrue(camera.get("flip_h"))
        for patch in ({"rotate": 45}, {"flip_v": "yes"}, {"gamma": 2}):
            with self.subTest(patch=patch), self.assertRaises(ApiError):
                camera.update(patch)


class ApiTests(SimpleTestCase):
    def setUp(self):
        self.camera = FakeCamera(np.full((48, 64, 3), 120, np.uint8))
        patcher = mock.patch("camera.views.get_camera", return_value=self.camera)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.client = Client(enforce_csrf_checks=True)
        response = self.client.get("/")
        self.assertEqual(response.status_code, 200)
        self.csrf = response.cookies["csrftoken"].value

    def post_json(self, path, body=None):
        return self.client.post(path, data=json.dumps(body or {}),
                                content_type="application/json", HTTP_X_CSRFTOKEN=self.csrf)

    def post_analyze(self, **fields):
        return self.client.post("/api/analyze", data=fields, HTTP_X_CSRFTOKEN=self.csrf)

    def test_index_page(self):
        response = self.client.get("/")
        self.assertContains(response, "Pi FootScan")
        self.assertContains(response, "/api/analyze")

    def test_status(self):
        data = self.client.get("/api/status").json()
        self.assertTrue(data["ok"])
        self.assertEqual(data["service"], "footscan")
        self.assertEqual(data["api_version"], 2)
        self.assertEqual(data["analysis"]["max_age"], 120)

    def test_post_requires_csrf(self):
        response = self.client.post("/api/capture", data="{}", content_type="application/json")
        self.assertEqual(response.status_code, 403)

    def test_capture_returns_jpeg(self):
        response = self.post_json("/api/capture", {"frames": 3})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "image/jpeg")
        self.assertEqual(response["X-Image-Width"], "64")
        self.assertTrue(response.content.startswith(b"\xff\xd8"))

    def test_capture_errors(self):
        self.assertEqual(self.post_json("/api/capture", {"frames": "many"}).status_code, 400)
        self.camera.frame = None
        response = self.post_json("/api/capture")
        self.assertEqual(response.status_code, 503)
        self.assertIn("error", response.json())

    def test_settings(self):
        response = self.post_json("/api/settings", {"rotate": 180})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(self.camera.updates, [{"rotate": 180}])
        self.assertEqual(self.post_json("/api/settings", {"rotate": 33}).status_code, 400)

    def test_analyze_reference_pair(self):
        off, on, expected = fixture_pair("ref_red")
        response = self.post_analyze(
            photo_off=SimpleUploadedFile("off.png", off, "image/png"),
            photo_on=SimpleUploadedFile("on.png", on, "image/png"),
            age="25",
        )
        self.assertEqual(response.status_code, 200, response.content[:300])
        data = response.json()
        self.assertEqual(data["mode"], "color")  # the red LED colour is found automatically
        self.assertFalse(data["swapped"])
        self.assertTrue(data["led_color"].startswith("#"))
        # Colour filter on one photo vs. thien.py on the pair: same verdict, AI within 0.01.
        self.assertAlmostEqual(data["arch_index"], expected["arch_index"], delta=0.01)
        self.assertEqual(data["verdict"]["code"], expected["verdict"])
        self.assertAlmostEqual(sum(z["percent"] for z in data["zones"]), 100, delta=0.2)
        self.assertTrue(data["toes_excluded"])
        self.assertIn("normal height", data["verdict"]["comment"])
        heel, sole_end = data["landmarks"]["K"], data["landmarks"]["J"]
        self.assertGreater(heel["y"], sole_end["y"])  # heel at the bottom of the photo
        distance = ((heel["x"] - sole_end["x"]) ** 2 + (heel["y"] - sole_end["y"]) ** 2) ** 0.5
        self.assertAlmostEqual(distance, data["length_px"], delta=1.0)
        self.assertAlmostEqual(data["third_px"] * 3, data["length_px"], delta=0.2)
        self.assertTrue(data["images"]["footprint"].startswith("data:image/jpeg;base64,"))
        self.assertTrue(data["images"]["overlay"].startswith("data:image/jpeg;base64,"))

    def test_analyze_child_and_flip(self):
        off, on, _ = fixture_pair("ref_red")
        response = self.post_analyze(
            photo_off=SimpleUploadedFile("off.png", off),
            photo_on=SimpleUploadedFile("on.png", on),
            age="2",
            flip="1",
        )
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertIsNone(data["verdict"])
        self.assertTrue(data["flip"])

    def test_single_photo_any_led_colour(self):
        for name in ("ref_red", "ref_white", "ref_blue"):  # red, mint-green and blue LEDs
            with self.subTest(name=name):
                _, on, expected = fixture_pair(name)
                response = self.post_analyze(photo_on=SimpleUploadedFile("on.png", on), age="25")
                self.assertEqual(response.status_code, 200, response.content[:300])
                data = response.json()
                self.assertEqual(data["mode"], "color")
                self.assertEqual(data["verdict"]["code"], expected["verdict"])

    def test_photos_in_the_wrong_slots_are_swapped(self):
        off, on, expected = fixture_pair("ref_blue")
        response = self.post_analyze(
            photo_off=SimpleUploadedFile("off.png", on), photo_on=SimpleUploadedFile("on.png", off),
            age="25",
        )
        self.assertEqual(response.status_code, 200, response.content[:300])
        data = response.json()
        self.assertTrue(data["swapped"])
        self.assertEqual(data["verdict"]["code"], expected["verdict"])

    def test_led_off_photo_alone_is_422(self):
        for name in ("ref_red", "ref_white", "ref_blue"):
            with self.subTest(name=name):
                off, _, _ = fixture_pair(name)
                response = self.post_analyze(photo_on=SimpleUploadedFile("on.png", off), age="25")
                self.assertEqual(response.status_code, 422)

    def test_analyze_single_green_photo(self):
        with open(FIXTURES / "green_on.png", "rb") as handle:
            on = handle.read()
        response = self.post_analyze(photo_on=SimpleUploadedFile("on.png", on, "image/png"), age="25")
        self.assertEqual(response.status_code, 200, response.content[:300])
        data = response.json()
        self.assertEqual(data["mode"], "color")
        # Heel and forefoot are separate prints (the arch does not touch the glass): both kept.
        heel, forefoot = data["zones"][0]["area"], data["zones"][2]["area"]
        self.assertGreater(heel, 0.25 * (heel + forefoot))
        self.assertEqual(data["verdict"]["code"], "high")
        self.assertTrue(data["toes_excluded"])

    def test_colour_photo_with_backup_uses_colour_first(self):
        with open(FIXTURES / "green_on.png", "rb") as handle:
            on = handle.read()
        response = self.post_analyze(
            photo_on=SimpleUploadedFile("on.png", on, "image/png"),
            photo_off=SimpleUploadedFile("off.png", on, "image/png"),  # unused backup
            age="25",
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["mode"], "color")

    def test_colour_area_is_used_before_the_led_off_photo(self):
        with open(FIXTURES / "green_on.png", "rb") as handle:
            on = handle.read()
        off, _, _ = fixture_pair("ref_red")  # unrelated photo: would fail if it were used
        response = self.post_analyze(
            photo_on=SimpleUploadedFile("on.png", on, "image/png"),
            photo_off=SimpleUploadedFile("off.png", off, "image/png"),
            age="25",
        )
        self.assertEqual(response.status_code, 200, response.content[:300])
        self.assertEqual(response.json()["mode"], "color")

    def test_analyze_validation(self):
        off, on, _ = fixture_pair("ref_red")
        missing = self.post_analyze(photo_off=SimpleUploadedFile("off.png", off), age="25")  # no LED-on
        self.assertEqual(missing.status_code, 400)
        self.assertIn("LED-on", missing.json()["error"])

        bad_age = self.post_analyze(
            photo_off=SimpleUploadedFile("off.png", off),
            photo_on=SimpleUploadedFile("on.png", on),
            age="200",
        )
        self.assertEqual(bad_age.status_code, 400)

        not_image = self.post_analyze(
            photo_off=SimpleUploadedFile("off.png", b"not an image"),
            photo_on=SimpleUploadedFile("on.png", on),
            age="25",
        )
        self.assertEqual(not_image.status_code, 400)

    def test_analyze_no_footprint_is_422(self):
        off, _, _ = fixture_pair("ref_red")
        response = self.post_analyze(
            photo_off=SimpleUploadedFile("off.png", off),
            photo_on=SimpleUploadedFile("on.png", off),
            age="25",
        )
        self.assertEqual(response.status_code, 422)
        self.assertIn("reason", response.json())

    def test_removed_endpoints_are_gone(self):
        for path in ("/api/media", "/api/record/start", "/api/snapshot", "/admin/"):
            with self.subTest(path=path):
                self.assertEqual(self.client.get(path).status_code, 404)
