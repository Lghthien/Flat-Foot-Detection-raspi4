# Pi FootScan API (v2)

HTTP API of the Raspberry Pi 4 foot camera station. The Pi drives the DS325
(V4L2) camera under the glass plate, captures still photos and analyses an
LED-on photo (any LED colour) — optionally with an LED-off photo — into a footprint report (heel / midfoot / forefoot
areas, Arch Index and an age-based assessment).

The web page at `/` and the Flutter app use the same endpoints. Nothing is
stored on the Pi: captured photos are returned to the client, and the
analysis runs in memory.

## Connection

```text
http://<PI_ADDRESS>:8000
```

All paths below are relative to this base URL. JSON errors have this shape:

```json
{"error": "Human-readable description"}
```

### CSRF for POST requests

Django CSRF protection is enabled:

1. `GET /` and keep the `csrftoken` cookie.
2. Send that cookie with every POST.
3. Send the same value in the `X-CSRFToken` header.

A missing or wrong token returns HTTP `403`.

## Endpoints

| Method and path | Purpose |
|---|---|
| `GET /` | Web page; also sets the CSRF cookie |
| `GET /api/status` | Camera readiness, resolution, orientation and API limits |
| `GET /stream.mjpg` | Live MJPEG preview for positioning the foot |
| `POST /api/capture` | Capture one still photo (JPEG) |
| `POST /api/analyze` | Analyse an LED-on photo (optionally with an LED-off photo) |
| `POST /api/settings` | Change orientation, resolution or preview quality |

### `GET /api/status`

```json
{
  "ok": true,
  "error": "",
  "width": 1280,
  "height": 720,
  "fourcc": "MJPG",
  "fps": 15.0,
  "clients": 0,
  "settings": {
    "index": 0, "width": 1280, "height": 720, "fps": 15, "format": "auto",
    "jpeg_quality": 85, "rotate": 0, "flip_h": false, "flip_v": false
  },
  "service": "footscan",
  "api_version": 2,
  "capture": {"default_frames": 5, "min_frames": 1, "max_frames": 15},
  "analysis": {"max_image_bytes": 12582912, "min_age": 0, "max_age": 120}
}
```

- `ok` is true when the camera delivers frames; otherwise `error` explains why.
- `service` / `api_version` identify this API. Clients can refuse to work
  with an older Pi server (`api_version` missing or below 2).

### `GET /stream.mjpg`

`multipart/x-mixed-replace; boundary=FRAME` stream of JPEG frames. Use it only
for positioning; capture the photos for analysis with `POST /api/capture`.

### `POST /api/capture`

Request body (JSON, optional):

```json
{"frames": 5}
```

`frames` (1–15, default from `FOOTSCAN_CAPTURE_FRAMES`, normally 5) is the
number of NEW frames combined into the photo by a per-pixel median, which
reduces sensor noise. The frame that is current when the request arrives is
skipped, so the photo always shows the scene after the button press (e.g.
after the LED was switched on).

Success: HTTP `200`, `Content-Type: image/jpeg`, headers `X-Image-Width` and
`X-Image-Height`. The photo is not saved on the Pi, so retrying is safe.

Errors: `400` invalid `frames`; `503` the camera has no frames (see the
`error` text).

### `POST /api/analyze`

`multipart/form-data` fields:

| Field | Required | Description |
|---|---|---|
| `photo_on` | yes | Photo with the LED **on** (JPEG/PNG/BMP/WEBP, ≤ 12 MB, ≤ 18 MP) |
| `photo_off` | no | Same scene with the LED **off**, foot and camera not moved |
| `age` | yes | Whole years, 0–120; selects the reference range |
| `flip` | no | `1` swaps heel and toes when the direction was detected wrongly |

The footprint is first taken as the LED-coloured area of `photo_on`
(`"mode": "color"`): the LED colour is the hue of the most strongly coloured
pixels, and the footprint is every pixel of that hue with a strong enough colour.
This works with any coloured LED; `led_color` is the mean colour found. Only when
that finds no footprint **and** `photo_off` was sent, the pixels that get brighter
when the LED is switched on (LED on − LED off) are used instead
(`"mode": "pair"`; also works with a white LED). If the two photos differ in
size, the LED-on photo is resized to the LED-off photo.

When both photos are sent, the Pi checks which one is lit by the LED; if they
were sent the wrong way round, it swaps them and returns `"swapped": true`.

Success (`200`):

```json
{
  "ok": true,
  "age": 25,
  "flip": false,
  "mode": "color",
  "swapped": false,
  "led_color": "#9e1712",
  "arch_index": 0.2526,
  "verdict": {"code": "normal", "label": "Normal arch", "normal_low": 0.21, "normal_high": 0.26,
              "comment": "AI = 0.253, normal range 0.210 - 0.260. The midfoot (B) contact is in the normal range, so the arch has a normal height."},
  "landmarks": {"K": {"x": 131.2, "y": 322.9}, "J": {"x": 127.4, "y": 70.1}},
  "length_px": 252.8,
  "third_px": 84.3,
  "zones": [
    {"key": "heel", "name": "Heel", "area": 5737, "percent": 31.3, "color": "#0078ff"},
    {"key": "midfoot", "name": "Midfoot", "area": 4630, "percent": 25.3, "color": "#ffdc00"},
    {"key": "forefoot", "name": "Forefoot", "area": 7962, "percent": 43.4, "color": "#50c800"}
  ],
  "footprint_pixels": 20272,
  "toes_excluded": true,
  "touches_edge": false,
  "backlit": true,
  "image_size": {"width": 269, "height": 363},
  "images": {
    "footprint": "data:image/jpeg;base64,...",
    "overlay": "data:image/jpeg;base64,..."
  }
}
```

- `landmarks.K` is the back of the heel and `landmarks.J` the front of the sole (the gap between
  the ball of the foot and the toes), in pixels of the uploaded photo. The foot length
  `length_px` = L = |KJ| is split into three equal parts of `third_px` = L/3: A (heel), B (midfoot), C (forefoot).
- `arch_index` = B ÷ (A + B + C), using the footprint area in each third; toes are not counted.
- `verdict.comment` is a one-sentence assessment of the sole.
- `verdict.code` is `high`, `normal` or `flat`. `verdict` is `null` under 4
  years (no reference). Adults (> 18): `< 0.21` high arch, `0.21–0.26`
  normal, `> 0.26` flat foot. Ages 4–18: age-specific reference ±5%.
- `toes_excluded`: the toes were found and cut off at the toe gap.
- `touches_edge`: the footprint touches the photo border — part of the foot
  may be missing; ask the user to retake.
- `images.footprint`: zone-coloured footprint on white (heel blue, midfoot
  yellow, forefoot green, toes grey). `images.overlay`: the zones drawn on the
  LED-on photo, with HEEL / TOES markers.

Errors:

| Status | Meaning |
|---|---|
| `400` | A photo is missing, unreadable or too large, or the age is invalid |
| `403` | CSRF check failed |
| `422` | Photos were readable but no footprint was found. The body also has `reason`, e.g. `"no LED-lit area found (LED on? foot still?)"` |
| `500` | Unexpected image-processing failure |

### `POST /api/settings`

Send only the fields to change (JSON):

| Field | Values |
|---|---|
| `rotate` | `0`, `90`, `180`, `270` |
| `flip_h` | boolean — mirror left/right |
| `flip_v` | boolean — flip upside down |
| `width` | 160–1920 |
| `height` | 120–1080 |
| `fps` | 1–60 |
| `jpeg_quality` | 30–100 (live preview only) |

Response: the status object (same as `GET /api/status` without the
`service`/`capture`/`analysis` fields). Unknown fields or invalid values
return `400`. Changing the resolution or FPS reopens the camera; keep the
settings unchanged between the two photos of a pair (two-photo mode).

## Typical client flow

1. `GET /` → CSRF cookie. `GET /api/status` until `ok` is true.
2. Show `/stream.mjpg` while the user positions the foot.
3. LED on → `POST /api/capture` → keep the JPEG as `photo_on`.
   Optionally LED off (foot still) → `POST /api/capture` → `photo_off`.
4. Optional backup: LED off, foot still → `POST /api/capture` → keep it as `photo_off`.
5. `POST /api/analyze` with `photo_on` (+ `photo_off`) and the age; show the report.
6. If HEEL/TOES are reversed, repeat step 5 with `flip=1`.

## Security and clinical notes

There is no login and the server uses plain HTTP. Keep the Pi on a private,
trusted network. The Arch Index is a screening aid and does not replace a
diagnosis by a healthcare professional.
