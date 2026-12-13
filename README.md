# Pi FootScan — Flat-Foot Detection on a Raspberry Pi 4

Pi FootScan is a footprint capture and analysis station. A Raspberry Pi 4
drives a SoftKinetic DS325 camera (any V4L2 / UVC camera works) that looks up
through a glass plate. When an LED is switched on, only the parts of the sole
that press on the glass light up. The Pi cuts out that footprint, splits it
into **heel / midfoot / forefoot**, computes the **Arch Index** and compares it
with a reference range for the person's age (high arch, normal arch or flat
foot).

The Pi runs a Django server. Two clients use its HTTP API:

- a **web page** served by the Pi itself (`http://<Pi-IP>:8000`);
- a **Flutter app** in [`App-Foot-Raspi4/`](App-Foot-Raspi4/) (Android, iOS
  and desktop).

Photos are analysed in memory and never stored on the Pi.

> **Clinical note:** the Arch Index is a screening aid. It does not replace a
> diagnosis by a healthcare professional.

---

## Contents

1. [Measurement principle](#1-measurement-principle)
2. [System architecture](#2-system-architecture)
3. [Repository layout](#3-repository-layout)
4. [Hardware and capture setup](#4-hardware-and-capture-setup)
5. [Backend: Django server on the Pi](#5-backend-django-server-on-the-pi)
6. [Footprint algorithm](#6-footprint-algorithm-camerafootprintpy)
7. [HTTP API](#7-http-api)
8. [Web client](#8-web-client)
9. [Flutter app](#9-flutter-app-app-foot-raspi4)
10. [Install and run](#10-install-and-run)
11. [Configuration](#11-configuration)
12. [Testing](#12-testing)
13. [Troubleshooting](#13-troubleshooting)
14. [Security, privacy and limitations](#14-security-privacy-and-limitations)

---

## 1. Measurement principle

The person stands on a glass plate and the camera underneath photographs the
sole. With the LED on, the skin that **touches** the glass glows in the LED
colour. The arch of a normal foot does not touch the glass, so it stays dark.
The glowing area is the footprint (contact area).

The **Arch Index** (AI, Cavanagh & Rodgers, 1987) is computed on that
footprint:

1. The toes are removed (cut at the gap between the ball of the foot and the
   toes).
2. The remaining sole, from the back of the heel **K** to the front of the
   sole **J**, has length `L = |KJ|`. It is cut into three equal parts of
   `L / 3` along the foot axis: **A** heel, **B** midfoot, **C** forefoot.
3. `AI = area(B) / (area(A) + area(B) + area(C))`

A high arch leaves little midfoot contact (low AI). A flat foot leaves a lot
(high AI). Because AI is a ratio of areas, it needs no camera calibration and
pixel units are fine.

The footprint can be found in two ways:

| Mode | Input | Principle | Used when |
|---|---|---|---|
| `color` (primary) | LED-on photo only | Find the LED's hue, keep every pixel of that hue with a strong enough colour | Any coloured LED (green, mint, red, blue, …) |
| `pair` (fallback) | LED-on **and** LED-off photo | Pixels that get brighter, in the LED colour, when the LED is switched on (`on − off`) | White LED, or when `color` finds nothing |

The LED-off photo is optional. If the two photos are uploaded in the wrong
slots, the Pi detects it and swaps them.

---

## 2. System architecture

```mermaid
flowchart LR
  subgraph HW["Capture hardware"]
    LED["LED + glass plate"]
    CAM["DS325 / UVC camera<br/>/dev/videoN"]
  end

  subgraph PI["Raspberry Pi 4 · one Django process"]
    CS["CameraService<br/>background capture thread<br/>camera/services.py"]
    V["HTTP views<br/>camera/views.py"]
    AN["Analysis orchestration<br/>camera/analysis.py"]
    FP["Segmentation + Arch Index<br/>camera/footprint.py"]
    WEB["Web page<br/>templates/ + static/"]
  end

  subgraph CL["Clients on the same LAN"]
    BR["Browser"]
    APP["Flutter app<br/>App-Foot-Raspi4"]
  end

  LED -. lights the contact area .-> CAM
  CAM -- "V4L2 frames (MJPG/YUYV)" --> CS
  CS -- "latest frame, preview JPEG" --> V
  V --> AN --> FP
  V -- "GET /" --> WEB
  BR <-->|"JSON · JPEG · MJPEG"| V
  APP <-->|"JSON · JPEG · MJPEG"| V
```

### Design decisions

| Decision | Why | Consequence |
|---|---|---|
| **Nothing is stored on the Pi.** No database models; photos are never written to disk. `POST /api/capture` returns the JPEG to the client, and the client uploads it again to `POST /api/analyze`. | Privacy, and the SD card never fills up | Captures can be retried safely. The client owns the photos. |
| **One camera per process.** `camera/runtime.py` starts one `CameraService` lazily, behind a lock. | A V4L2 device can only be opened once | The server must run as a **single worker process** (threads are fine). |
| **The analysis runs on the Pi.** Clients are thin and never re-implement the algorithm. | One source of truth for the numbers | The web page and the app always give identical results. |
| **Raw photos.** The capture pipeline only rotates / mirrors / flips frames. There is no colour, brightness or white-balance processing. | The analysis compares the real LED colour and the real brightness change | Camera auto-exposure changes are compensated in the algorithm, not in the pipeline. |
| **Versioned API.** `GET /api/status` returns `service: "footscan"` and `api_version: 2`. | Clients can reject an outdated Pi server | The app refuses servers with `api_version < 2`. |

### Technology stack

| Layer | Technology |
|---|---|
| Hardware | Raspberry Pi 4, SoftKinetic DS325 (or any UVC camera), glass plate, LED |
| Capture | Linux V4L2 through OpenCV `cv2.VideoCapture(index, cv2.CAP_V4L2)` |
| Image processing | OpenCV (`cv2`) and NumPy, from apt on the Pi (`python3-opencv`, `python3-numpy`) |
| Server | Python 3, Django 5.2 (`Django>=5.2,<5.3`), WSGI/ASGI entry points |
| Web client | Server-rendered HTML + vanilla JavaScript (`fetch`, `FormData`) + CSS, no build step |
| Mobile / desktop client | Flutter (Dart SDK `^3.13.1`), `dio`, `cookie_jar`, `dio_cookie_manager`, `shared_preferences` |
| Transport | Plain HTTP on the LAN: JSON, `multipart/form-data`, `image/jpeg`, `multipart/x-mixed-replace` (MJPEG) |

---

## 3. Repository layout

```text
.
├── manage.py                     # Django CLI (runserver, test, check, ...)
├── ds325_cam.py                  # Launcher: `python ds325_cam.py` = runserver 0.0.0.0:8000
├── requirements.txt              # Django 5.2 (numpy/OpenCV come from apt on the Pi)
├── API.md                        # Full HTTP API reference (v2)
├── ds325_project/                # Django project
│   ├── settings.py               # Env-driven settings, camera options, upload limits
│   ├── urls.py                   # Mounts camera.urls at /
│   ├── wsgi.py, asgi.py          # Server entry points
├── camera/                       # The only Django app
│   ├── services.py               # CameraService: V4L2 discovery, capture thread, stills, orientation
│   ├── runtime.py                # get_camera(): lazy, thread-safe, per-process singleton
│   ├── views.py                  # Web page, JSON API, MJPEG stream
│   ├── urls.py                   # URL routes
│   ├── analysis.py               # Upload decoding, mode/order selection, JSON report
│   ├── footprint.py              # Segmentation + Arch Index (port of FootSense thien.py)
│   ├── errors.py                 # ApiError(code, msg) -> {"error": msg}
│   ├── templates/camera/index.html
│   ├── static/camera/css/footscan.css
│   ├── static/camera/js/footscan.js
│   ├── test_fixtures/            # Reference LED-off/on pairs (red, mint, blue LEDs) + expected numbers
│   └── tests.py                  # 25 backend tests
├── App-Foot-Raspi4/              # Flutter client (package `foot_app`)
│   ├── lib/
│   │   ├── main.dart             # FootScanApp, AppShell (auto-connect)
│   │   ├── models/               # CameraStatus, CameraOrientation, FootAnalysis, FootPhoto, ...
│   │   ├── services/             # PiCameraApi (HTTP), MjpegStreamClient, AppPreferences
│   │   ├── screens/              # Connect, Scan, Result, Settings
│   │   ├── widgets/              # MjpegView, StatusPill
│   │   └── theme/app_theme.dart  # Colours and Material theme
│   ├── test/                     # 24 unit and widget tests
│   ├── android/ ios/ linux/ macos/ windows/ web/   # Flutter platform runners
│   └── API.md                    # Copy of the API reference for app developers
└── .github/agents/               # Instructions for the AI coding agent that maintains the app
```

---

## 4. Hardware and capture setup

| Part | Notes |
|---|---|
| Raspberry Pi 4 | Raspberry Pi OS (or any Linux with V4L2). Server, capture and analysis all run on it. |
| Camera | SoftKinetic DS325. Its colour sensor is used through V4L2 at 1280×720, MJPG, 15 fps by default (the largest mode it supports). Any UVC webcam also works. |
| Glass plate | The person stands on it; the camera is underneath, looking up at the sole. |
| LED | Lights the contact area. **Any colour works** with one photo. A white LED needs the second (LED-off) photo. |

### Camera discovery

`services.list_devices()` reads `/sys/class/video4linux/video*` and keeps only
**external** capture nodes:

- it skips the Pi's internal ISP / codec nodes (names matching
  `bcm2835`, `rpi-`, `unicam`, `pispbe` or `rp1`);
- it skips secondary nodes (`index` ≠ 0, usually metadata nodes).

`resolve_camera_index()` uses `DS325_CAMERA_INDEX` if that is an external
camera, otherwise the first external camera it finds.

### Photo tips

- Keep the camera exposure stable between the two photos. If the camera
  changes exposure when the LED turns on, lock it with `v4l2-ctl`. The
  algorithm removes a global brightness offset, but a stable exposure is
  better.
- Keep the whole foot inside the frame. The report sets `touches_edge` when
  the footprint touches the photo border.
- Do not move between the LED-on and LED-off photos.
- Use **Rotate / Mirror / Flip** once so the foot appears upright. The setting
  is kept in memory until the server restarts.

---

## 5. Backend: Django server on the Pi

### 5.1 Process model

- **Django project** `ds325_project` with one app, `camera`. Installed apps:
  `contenttypes`, `staticfiles`, `camera`. Middleware: `SecurityMiddleware`,
  `CommonMiddleware`, `CsrfViewMiddleware`, `XFrameOptionsMiddleware`. There
  are no sessions, auth or admin, and no models. A SQLite database is
  configured but never used, so no migrations are needed.
- **Camera singleton.** `camera.runtime.get_camera()` creates and starts the
  `CameraService` on the first request that needs it (status, capture,
  settings or stream). A `threading.Lock` makes it safe across request
  threads, and `atexit` stops the capture thread at shutdown.
- **Threads.** One daemon thread reads the camera continuously. Each
  request runs on a server thread. Each open MJPEG live view keeps one thread
  busy for as long as it is open.

### 5.2 `CameraService` (`camera/services.py`)

```mermaid
flowchart TD
  O["_open()<br/>resolve index · try MJPG, then driver default<br/>set width/height/fps · buffer size 1<br/>read up to 20 test frames"] -->|ok| R["cap.read()"]
  O -->|failed| W["error = 'Could not open /dev/videoN…'<br/>retry after 1 s"] --> O
  R -->|frame| P["process(): to_bgr() → orient()"]
  P --> PUB["publish(): latest = frame, seq += 1<br/>encode preview JPEG only if stream clients > 0<br/>cond.notify_all()"]
  PUB --> R
  R -->|"> 40 failed reads in a row"| L["'Camera signal lost; attempting to reconnect…'"] --> O
  S["POST /api/settings changes<br/>width / height / fps"] -->|restart event| O
```

**Opening the camera**: in `format="auto"` it first asks for MJPG (lighter
on USB bandwidth), then falls back to the driver's default format. It sets
`CAP_PROP_BUFFERSIZE = 1` so frames are always fresh. It then reads back the
real FOURCC and resolution for `GET /api/status`.

**Frame conversion**: `to_bgr()` accepts BGR, YUYV (2-channel), grey 8-bit and
grey 16-bit (depth-like) frames and returns 8-bit BGR. `orient()` applies
`rotate` (0/90/180/270) and then `flip_h` / `flip_v`.

**Publishing**: every frame is stored as `latest` and increments a sequence
number `seq` under a `threading.Condition`. The preview JPEG (quality
`jpeg_quality`, default 85) is only encoded while at least one live-view client
is connected, which saves CPU on the Pi.

**FPS**: an exponential moving average (`0.9 × old + 0.1 × instant`),
reported in the status.

**Still capture** (`capture_still(frames, timeout=5 s)`):

1. Remember the current `seq` and **skip the current frame**, so the photo
   always shows the scene after the button press (for example after the LED
   was switched on).
2. Wait on the condition for `frames` **new** frames (1–15, default 5 from
   `FOOTSCAN_CAPTURE_FRAMES`).
3. Return the **per-pixel median** of the frames (`median_frame`). This removes
   sensor noise and single-frame glitches. At 15 fps, 5 frames take about
   0.33 s.
4. If no frame arrives before the timeout → `ApiError(503)`. If only some
   arrive, the median of those frames is returned.

**Runtime settings** (`update()`, validated against `SPEC`):

| Setting | Values | Default | Camera restarts? |
|---|---|---|---|
| `width` | 160–1920 (clamped) | 1280 | yes |
| `height` | 120–1080 (clamped) | 720 | yes |
| `fps` | 1–60 (clamped) | 15 | yes |
| `jpeg_quality` | 30–100 (clamped), live preview only | 85 | no |
| `rotate` | 0, 90, 180, 270 | 0 | no |
| `flip_h` | boolean (mirror left/right) | false | no |
| `flip_v` | boolean (upside down) | false | no |

`index` and `format` come from the environment and cannot be changed through
the API. An unknown key or a wrong type (for example `"flip_v": "yes"`) returns
HTTP 400.

### 5.3 HTTP layer (`camera/views.py`, `camera/urls.py`)

| Route | View | Notes |
|---|---|---|
| `GET /` | `index` | Renders the web page. `@ensure_csrf_cookie` sets the `csrftoken` cookie that every POST needs. `never_cache` + `no-store`. |
| `GET /api/status` | `api_status` | Camera status + `service`, `api_version`, capture limits and analysis limits. `no-store`. |
| `GET /stream.mjpg` | `stream` | `StreamingHttpResponse`, `multipart/x-mixed-replace; boundary=FRAME`. Each part has `Content-Type: image/jpeg` and `Content-Length`. Waits on the frame condition (3 s timeout), sends only new frames, and sets `X-Accel-Buffering: no` so a reverse proxy does not buffer the stream. |
| `POST /api/capture` | `api_capture` | JSON body `{"frames": n}` (optional). Returns `image/jpeg` (quality 95) with `X-Image-Width` / `X-Image-Height`. |
| `POST /api/analyze` | `api_analyze` | `multipart/form-data`: `photo_on` (required), `photo_off` (optional), `age`, `flip`. Returns the JSON report. |
| `POST /api/settings` | `api_settings` | JSON patch of the settings above. Returns the camera status. |

- **Errors**: any `ApiError(code, msg)` becomes `{"error": msg}` with HTTP
  `code`. A missing footprint is HTTP **422** with an extra `reason`. An
  unexpected OpenCV error is logged and returned as HTTP 500.
- **CSRF**: Django's CSRF protection is on. A client must `GET /`, keep the
  `csrftoken` cookie and send the same value in the `X-CSRFToken` header.
- **Upload limits**: `FILE_UPLOAD_MAX_MEMORY_SIZE = 12 MB` (each upload stays
  in memory), `DATA_UPLOAD_MAX_MEMORY_SIZE = 25 MB` (two photos per request).

### 5.4 Analysis orchestration (`camera/analysis.py`)

**Input validation**

| Check | Limit | Error |
|---|---|---|
| Photo present | `photo_on` is required | 400 |
| File size | ≤ 12 MB (`MAX_IMAGE_BYTES`) | 400 |
| Decodable | JPEG / PNG / BMP / WEBP via `cv2.imdecode` | 400 |
| Resolution | ≤ 18 megapixels (`MAX_IMAGE_PIXELS`) | 400 |
| Age | whole number 0–120 | 400 |
| `flip` | `1`, `true`, `yes` or `on` → true | — |

Decoded images are normalised to 8-bit BGR: 16-bit images are rescaled, grey
images are expanded to 3 channels, and the alpha channel is dropped.

**Choosing the mode and the photo order** (`analyze_pair`):

```mermaid
flowchart TD
  IN["photo_on (+ optional photo_off), age, flip"] --> SZ{"Different sizes?"}
  SZ -- yes --> RS["Resize photo_on to photo_off (INTER_AREA)"] --> OFF
  SZ -- no --> OFF{"photo_off given?"}
  OFF -- yes --> BAL["led_gain_balance(off, on):<br/>do the changed pixels get brighter in photo_on?<br/>negative → the slots are swapped, try that order first"]
  OFF -- no --> C1
  BAL --> C1["Attempt 1 · color mode on the lit photo"]
  C1 -- footprint --> OK["analyze_foot() → JSON report (200)"]
  C1 -- none --> HAS{"photo_off given?"}
  HAS -- no --> E["422 + reason"]
  HAS -- yes --> P1["Attempt 2 · pair mode, most likely order"]
  P1 -- footprint --> OK
  P1 -- none --> P2["Attempt 3 · pair mode, other order"]
  P2 -- footprint --> OK
  P2 -- none --> E
```

`led_gain_balance` converts both photos to blurred greyscale, subtracts the
median difference (global exposure offset) and adds up the signed differences
of the pixels that changed by more than 15 levels. A positive sum means
`photo_on` really is the lit photo. `swapped: true` in the report means the
result came from the reversed order.

If every attempt fails, the reasons are combined (without duplicates) into one
`FootprintNotFound` (HTTP 422) error.

**Report** (HTTP 200, details in [API.md](API.md)):

| Field | Meaning |
|---|---|
| `mode` | `color` or `pair` |
| `swapped` | The photos were in the wrong slots and were swapped |
| `led_color` | Mean colour of the footprint in colour mode (`#rrggbb`), else `null` |
| `arch_index` | AI rounded to 4 decimals |
| `verdict` | `{code: high/normal/flat, label, normal_low, normal_high, comment}`, or `null` under 4 years |
| `landmarks.K`, `landmarks.J` | Back of the heel and front of the sole, in pixels of the analysed photo |
| `length_px`, `third_px` | L = \|KJ\| and L / 3 |
| `zones[]` | `key`, `name`, `area` (px), `percent` of A+B+C, display `color` |
| `footprint_pixels` | Pixels in the final footprint mask (toes included) |
| `toes_excluded` | Toes were found and cut off |
| `touches_edge` | Footprint touches the photo border → part of the foot may be missing |
| `backlit` | Pair mode found a backlit scene and used the foot shadow (see 6.2) |
| `image_size` | Size of the analysed photo |
| `images.footprint`, `images.overlay` | JPEG data URIs (quality 88) of the two result images |

---

## 6. Footprint algorithm (`camera/footprint.py`)

The algorithm is a port of `thien.py` from the FootSense project (which also
has a Dart port). Only the camera and desktop-window code was left out. The
test suite checks that the port gives **identical numbers** to `thien.py` on
three reference photo pairs (see [6.8](#68-parity-with-footsense-thienpy)).

Kernel sizes scale with the shorter image side, so the algorithm works at
any resolution. `odd(x)` rounds a size to an odd integer ≥ 3, and all kernels
are elliptical.

### 6.1 Colour mode — one LED-on photo (`segment_foot_color`)

1. **Blur** the photo (Gaussian 7×7). Compute the hue (`HSV_FULL`, 0–255) and
   the **chroma** of each pixel, `max(B,G,R) − min(B,G,R)`.
2. **Find the LED hue** (`led_hue`): take the most strongly coloured pixels
   (chroma ≥ max(25, 95th percentile)). Build a 256-bin hue histogram
   weighted by chroma². Smooth it circularly over 15 bins (hue wraps around),
   and take the peak. If no pixel qualifies → *"no coloured LED light found"*.
3. **Score** each pixel: its chroma if its hue is within ±24 (about ±34°) of
   the LED hue, otherwise 0.
4. **Threshold** the score with **Otsu**, but never below 25 →
   candidate mask.
5. **Morphological opening** with a kernel of 2% of the short side. This cuts
   thin lines such as the glass frame or the edge of the shin.
6. `drop_stray_components` and `finalize_mask` (see 6.3).
7. **Reject a faint tint**: if the median chroma of the contact area is below
   40, the colour came from room light or the glass, not the LED → no
   footprint.
8. `led_color` = mean BGR colour of the footprint, as `#rrggbb`.

### 6.2 Pair mode — LED-on minus LED-off (`segment_foot_led`)

1. Blur both photos (7×7) and compute `diff = on − off` per channel.
2. **Remove the exposure offset**: subtract the per-channel median of `diff`
   (sampled on every 4th pixel). Cameras often change exposure when the LED
   turns on.
3. `mean_gain` = mean of the positive channel gains. `lit` = `mean_gain > 15`.
   If less than 0.5% of the frame is lit → *"no LED-lit area found"*.
4. **LED colour direction**: the mean `diff` of the strongest 25% of lit
   pixels, normalised. The gain of each pixel is measured **along that
   colour** (`diff · colour`). A coloured LED is then not "diluted" by
   channels it does not light.
5. **Backlit scene** (`foot_silhouette`): in the LED-off photo the foot can be
   a dark shadow against the room light coming through the glass. If the
   contact area is darker than 60% of the background, the foot silhouette
   (`lum < core + 0.4 × (background − core)`, dilated 1%) is used to remove
   the shin, the background and the glass frame. The report then has
   `backlit: true`.
6. **Relative threshold**: `contact` = 75th percentile of the gain inside the
   lit area (within the silhouette when backlit). Footprint = `gain > max(15,
   0.35 × contact)`. The arch only gets weak scattered light, so it is
   rejected even with a very bright LED.
7. Opening (2%), `drop_stray_components`, `finalize_mask`, as in colour mode.

### 6.3 Shared mask clean-up

**`drop_stray_components`**: the largest blob is always kept. Every other
blob is dropped if:

- it touches the image border **and** is smaller than 10% of the largest blob
  (glare, glass frame), or
- it is long and thin: `sqrt(λmax / λmin) > 3` from the covariance of its
  pixel coordinates (shin edge, light streaks).

Toes (round blobs) and a detached heel (high arch) are kept.

**`finalize_mask`**:

1. Opening with a 1.2% kernel (removes grain) and closing with a 2.5% kernel
   (closes small gaps).
2. `clean_footprint`: keep every blob of at least 1% of the largest blob. The
   heel, forefoot and toes are separate blobs when the arch or the toe gaps do
   not touch the glass. Fill **only small holes** (≤ 1% of the footprint
   area), found with `RETR_CCOMP` contour hierarchy. The arch hollow is not
   filled.
3. Closing again, then a median blur (1.5%) to smooth the outline.
4. **Area check**: the footprint must cover 1.5%–65% of the frame.
   Otherwise → *"detected area too small / too large"*.

### 6.4 Foot geometry and Arch Index (`analyze_foot`)

```mermaid
flowchart LR
  M["Footprint mask"] --> PCA["PCA of pixel coordinates<br/>long axis = largest eigenvector"]
  PCA --> DIR["Heel or toes?<br/>the end whose 10–30% band is wider = forefoot<br/>(flip=1 reverses it)"]
  DIR --> TOE["Find the toe gap<br/>width profile along the axis"]
  TOE --> CUT["K = heel (1st percentile)<br/>J = toe gap<br/>L = |KJ| split into thirds"]
  CUT --> AI["A, B, C areas<br/>AI = B / (A + B + C)"]
  AI --> CLS["classify_arch(AI, age)"]
```

1. **Axis**: at least 100 footprint pixels are needed. PCA of the pixel
   coordinates gives the long axis (`longitudinal`) and the cross axis. Each
   pixel is projected on both axes. The foot extent runs from the 1st to the
   99th percentile of the projection (minimum 20 px).
2. **Direction**: the width (5–95 percentile on the cross axis) of the band at
   10–30% from each end is compared. The wider end is the forefoot. `flip=1`
   reverses the result when it is wrong. From here on, the heel is at low
   projection values.
3. **Toe gap** (`find_toe_line`): a width profile is built along the axis
   (pixel count per 1 px slice, smoothed over about 2% of the length).
   - The **ball** of the foot = widest slice between 45% and 85% of the length.
   - The **toe gap** = deepest dip after the ball, measured against the widest
     slice still ahead of it (the toes widen the print again).
   - The dip is accepted only if it is at least 8% of the ball width and lies
     beyond 60% of the length.
   Integer sums are used (no averaging), so the result is identical to the
   Dart port.
4. **Fallback: toe blobs** (`small_front_blobs`): if no dip is found (for
   example toes off to one side), separate blobs smaller than 10% of the
   largest blob, lying in the front 40% of the foot, are toes.
5. **Toe removal**: everything beyond the toe gap is a toe. With a slanted toe
   line, any separate blob ahead of the ball is a toe too. A detached heel lies
   behind and is kept.
6. **Thirds**: from K (heel, 1st percentile) to J (the toe gap, or the front of
   the print when no toes are found), cut at 1/3 and 2/3 → zones A, B, C.
   `AI = B / (A + B + C)`; toe pixels are not counted.

### 6.5 Classification (`classify_arch`)

| Age | High arch | Normal | Flat foot |
|---|---|---|---|
| > 18 years | AI < 0.21 | 0.21 ≤ AI ≤ 0.26 | AI > 0.26 |
| 4–18 years | AI < ref × 0.95 | ref ± 5% | AI > ref × 1.05 |
| 0–3 years | no reference → `verdict: null` | | |

Child references (`CHILD_NORMAL_AI`) and their normal ranges (±5%, relative):

| Age | Reference AI | Normal range |
|---|---|---|
| 4 | 0.223 | 0.212 – 0.234 |
| 5 | 0.227 | 0.216 – 0.238 |
| 6 | 0.216 | 0.205 – 0.227 |
| 7 | 0.203 | 0.193 – 0.213 |
| 8 | 0.201 | 0.191 – 0.211 |
| 9 | 0.192 | 0.182 – 0.202 |
| 10 | 0.184 | 0.175 – 0.193 |
| 11 | 0.185 | 0.176 – 0.194 |
| 12 | 0.189 | 0.180 – 0.198 |
| 13 | 0.192 | 0.182 – 0.202 |
| 14 | 0.196 | 0.186 – 0.206 |
| 15 | 0.206 | 0.196 – 0.216 |
| 16 | 0.209 | 0.199 – 0.219 |
| 17 | 0.208 | 0.198 – 0.218 |
| 18 | 0.212 | 0.201 – 0.223 |

Each verdict comes with a one-sentence `comment`, for example *"AI = 0.253,
normal range 0.210 - 0.260. The midfoot (B) contact is in the normal range, so
the arch has a normal height."*

### 6.6 Result images

| Image | Content |
|---|---|
| `images.footprint` | Footprint on white: heel blue `#0078ff`, midfoot yellow `#ffdc00`, forefoot green `#50c800`, toes grey `#c8c8c8`; outline, zone lines across the panel, letters A/B/C, red dots K and J |
| `images.overlay` | The same zones blended onto the analysed LED-on photo (55% opacity, toes 30%), white outline and cut lines, the K–J line and the K/J dots |

Both are returned as base64 JPEG data URIs (quality 88), so the client needs
no extra request.

### 6.7 Tunable constants

| Constant | Value | Role |
|---|---|---|
| `MIN_AREA_RATIO` / `MAX_AREA_RATIO` | 0.015 / 0.65 | Allowed footprint area (fraction of the frame) |
| `MIN_LED_GAIN` | 15 | Minimum brightness gain (0–255) to count as lit (pair mode, swap detection) |
| `LED_CONTACT_FRACTION` | 0.35 | Pair-mode threshold, relative to the contact brightness |
| `LED_HOLE_RATIO` | 0.01 | Only holes smaller than 1% of the footprint are filled |
| `LED_OPEN_RATIO` | 0.02 | Opening kernel that cuts thin lines (fraction of the short side) |
| `STRAY_MAX_ELONGATION` | 3.0 | Extra blobs longer than 3× their width are dropped |
| `SILHOUETTE_MAX_CORE_RATIO` | 0.6 | Backlit test: contact area darker than 60% of the background |
| `MIN_BLOB_RATIO` | 0.01 | Blobs smaller than 1% of the largest are noise |
| `EDGE_BLOB_RATIO` | 0.10 | Small blobs touching the border are glare / glass frame |
| `MIN_COLOR_STRENGTH` | 25 | Minimum chroma for a pixel to count as LED-coloured |
| `MIN_COLOR_CONTACT` | 40 | Minimum median chroma of the contact area (rejects a faint tint) |
| `LED_HUE_TOLERANCE` | 24 | Hue window around the LED hue (0–255 scale, about 34°) |
| `TOE_MIN_DIP` | 0.08 | Toe gap must be ≥ 8% of the ball width narrower |
| `TOE_MAX_BLOB` | 0.10 | A separate toe print is < 10% of the largest blob |
| `TOE_TRIM` (analysis.py) | 0.18 | > 0 enables toe removal |
| `CHILD_TOLERANCE` | 0.05 | ±5% around the child reference |

Changing any of these breaks parity with `thien.py`. The parity test will
tell you.

### 6.8 Parity with FootSense `thien.py`

`camera/test_fixtures/` contains three LED-off / LED-on pairs taken with
different LEDs. Each has a `*_expected.json` produced by `thien.py`:

| Pair | LED | Mask pixels | Areas A / B / C | Arch Index | Verdict (age 25) |
|---|---|---|---|---|---|
| `ref_red` | red | 20 272 | 5 737 / 4 630 / 7 962 | 0.2526 | normal |
| `ref_white` | mint green | 21 133 | 5 729 / 5 920 / 7 614 | 0.3073 | flat |
| `ref_blue` | blue | 26 613 | 5 947 / 5 798 / 9 323 | 0.2752 | flat |

`FootprintParityTests` runs pair mode on each pair and requires the **exact**
mask pixel count, the exact zone areas, AI to 9 decimals, the same verdict and
the same toe detection. Colour mode on the LED-on photo alone must give the
same verdict, with AI within 0.01. `green_on.png` is an extra single-photo
case (green LED, high arch, detached heel).

---

## 7. HTTP API

The complete reference, with request and response examples, is in
**[API.md](API.md)**. Summary:

| Method and path | Purpose | Success | Errors |
|---|---|---|---|
| `GET /` | Web page; sets the CSRF cookie | 200 HTML | — |
| `GET /api/status` | Camera readiness, resolution, orientation, API limits | 200 JSON | — |
| `GET /stream.mjpg` | Live MJPEG preview | 200 stream | — |
| `POST /api/capture` | One still photo (median of N new frames) | 200 `image/jpeg` | 400, 403, 503 |
| `POST /api/analyze` | Analyse LED-on (+ LED-off) photo | 200 JSON | 400, 403, 422, 500 |
| `POST /api/settings` | Orientation, resolution, preview quality | 200 JSON | 400, 403 |

A complete scan:

```mermaid
sequenceDiagram
  autonumber
  actor U as User
  participant C as Client (web page / app)
  participant P as Pi (Django views)
  participant K as CameraService thread

  C->>P: GET /
  P-->>C: HTML + csrftoken cookie
  C->>P: GET /api/status
  P-->>C: ok, api_version 2, limits
  C->>P: GET /stream.mjpg
  P-->>C: multipart JPEG frames (live view)
  U->>U: Stand on the glass, switch the LED on
  C->>P: POST /api/capture {"frames": 5} + X-CSRFToken
  P->>K: wait for 5 NEW frames
  K-->>P: frames → per-pixel median
  P-->>C: image/jpeg → kept as photo_on
  opt Backup for a white LED
    U->>U: Switch the LED off, keep still
    C->>P: POST /api/capture
    P-->>C: image/jpeg → kept as photo_off
  end
  C->>P: POST /api/analyze (photo_on, photo_off?, age, flip)
  alt Footprint found
    P-->>C: 200 JSON report + footprint / overlay images
  else No footprint
    P-->>C: 422 {"error", "reason"}
  end
  opt Heel and toes detected the wrong way round
    C->>P: POST /api/analyze … flip=1
  end
```

---

## 8. Web client

Files: [`camera/templates/camera/index.html`](camera/templates/camera/index.html),
[`camera/static/camera/js/footscan.js`](camera/static/camera/js/footscan.js),
[`camera/static/camera/css/footscan.css`](camera/static/camera/css/footscan.css).

- **No build step**: plain HTML, CSS and an IIFE in vanilla JavaScript. The
  template injects the endpoint URLs and the default frame count into
  `window.FOOTSCAN`.
- **Status pill**: polls `GET /api/status` every 5 s (only while the tab is
  visible) and shows "Camera ready · W×H", the camera error, or "Pi not
  reachable".
- **Live view**: an `<img>` pointing at `/stream.mjpg?t=<timestamp>`. Removing
  the `src` closes the connection.
- **Orientation**: Rotate / Mirror / Flip buttons send `POST /api/settings`.
- **Photo slots**: "LED on" (required) and "LED off" (optional). Each slot can
  be filled by capturing, by choosing a file, or by drag and drop. Photos
  stay in the browser as `Blob`s / object URLs.
- **Analysis**: sends a `FormData` with `photo_on`, `photo_off`, `age` and
  `flip`. The result card shows the LED-on / LED-off / analysed panels, the
  AI, the verdict with its age range, the comment, the length L and L/3, the
  mode and LED colour swatch, a zone bar, the toe note, the edge warning and
  the overlay image (collapsible). If the Pi swapped the photos, the panels
  are swapped too.
- **Actions**: *Retake the photos* (clears both and restarts the live view)
  and *Swap heel / toes* (re-analyses with `flip` toggled).
- **CSRF**: the token is read from the `csrftoken` cookie and sent in
  `X-CSRFToken`.

---

## 9. Flutter app (`App-Foot-Raspi4/`)

The app is a thin client of the same API: it captures, uploads and displays.
It never re-implements the analysis.

### 9.1 Structure

```mermaid
flowchart TD
  MAIN["main.dart · FootScanApp"] --> SHELL["AppShell<br/>auto-connects to the saved Pi URL"]
  SHELL -->|"no Pi, camera not ready, or api_version below 2"| CONNECT["ConnectScreen<br/>enter / pick the Pi address"]
  SHELL -->|connected| SCAN["ScanScreen<br/>live view · capture · age · analyse"]
  CONNECT -->|onConnected| SCAN
  SCAN -->|"push (live view paused)"| RESULT["ResultScreen<br/>report · swap heel/toes"]
  SCAN -->|"push (live view paused)"| SETTINGS["SettingsScreen<br/>orientation · frames · change Pi"]
  RESULT -->|"pop RetakeAction<br/>retakeBoth / keepPhotos"| SCAN
  SETTINGS -->|"pop true → onChangePi"| CONNECT

  subgraph Services
    API["PiCameraApi<br/>dio + cookie jar + CSRF"]
    MJ["MjpegStreamClient<br/>dart:io HttpClient"]
    PREF["AppPreferences<br/>shared_preferences"]
  end
  SCAN --> API
  SCAN --> MJ
  RESULT --> API
  SETTINGS --> API
  CONNECT --> API
  SCAN --> PREF
  SETTINGS --> PREF
  CONNECT --> PREF
```

| Folder | Content |
|---|---|
| `lib/main.dart` | `FootScanApp` (Material app, theme) and `AppShell`. At start-up it tries the saved URL (`GET /`, then `GET /api/status`) and shows `ScanScreen` if the camera is ready and `api_version ≥ 2`, otherwise `ConnectScreen`. |
| `lib/services/pi_camera_api.dart` | `PiCameraApi`: `initialize()`, `getStatus()`, `capturePhoto()`, `analyze()`, `updateSettings()`, error mapping to `PiCameraException` |
| `lib/services/mjpeg_stream_client.dart` | Hand-written MJPEG reader |
| `lib/services/app_preferences.dart` | Saved Pi URL, last age, frames per photo; URL normalisation and validation |
| `lib/models/camera_status.dart` | `CameraStatus` (incl. `apiVersion`, `supportsAnalysis`, limits), `CameraOrientation` |
| `lib/models/foot_analysis.dart` | `FootPhoto`, `FootAnalysis`, `ArchVerdict`, `FootZone`, `FootPoint`, `FootprintMode`, `decodeDataUri`, `parseHexColor` |
| `lib/screens/` | `connect_screen.dart`, `scan_screen.dart`, `result_screen.dart`, `settings_screen.dart` |
| `lib/widgets/` | `MjpegView` (live view with LIVE badge, states and retry), `StatusPill` |
| `lib/theme/app_theme.dart` | `AppColors` (verdict colours match the web page: high `#D97706`, normal `#12A150`, flat `#D92D20`) and `AppTheme.light` |

### 9.2 Networking

- **HTTP client**: `dio` with `connectTimeout` 6 s, `send/receiveTimeout`
  20 s; `analyze()` allows 60 s to receive. A `CookieManager(CookieJar())`
  keeps Django's `csrftoken` cookie.
- **CSRF**: `initialize()` does `GET /`. Each POST reads the token from the
  cookie jar and sends it in `X-CSRFToken`. If the token is missing, the client
  calls `GET /` again before the POST.
- **Capture**: `POST /api/capture` with `{"frames": n}` (or `{}` for the Pi
  default). The response is read as bytes and must start with the JPEG
  signature `FF D8`. The size comes from `X-Image-Width` / `X-Image-Height`.
- **Analyse**: `multipart/form-data` with `photo_on`, optional `photo_off`,
  `age` and `flip`. The two result images are decoded from their data URIs.
  Older servers without `mode`, `landmarks`, `led_color` or `comment` still
  parse.
- **Errors** become `PiCameraException(message, statusCode, isTimeout,
  isNetworkError, reason)`. The server's `error` text is shown when present,
  otherwise a message per status code (400, 403, 404 = outdated Pi server,
  422 = no footprint, 500, 503). For 422 the scan screen adds tips (LED on?
  foot pressed? white LED → also capture LED off).
- **Live view** (`MjpegStreamClient`): a `dart:io` `HttpClient` (connect
  timeout 5 s) reads `/stream.mjpg` and cuts JPEG frames out of the byte
  stream by their start / end markers (`FF D8` … `FF D9`), independently of
  the multipart boundary. The buffer is capped (512 KiB without a frame
  start). On error or end of stream it reconnects up to **5 times** with a
  growing delay (1, 3, 4, 6, 7 s), then shows *Retry*. Frames go to a
  broadcast `Stream<Uint8List>` that `MjpegView` displays with
  `gaplessPlayback`. The live view is stopped while the result or settings
  screen is open.

### 9.3 Screens

| Screen | Behaviour |
|---|---|
| **Connect** | Base URL field (pre-filled with the saved URL) and preset chips (`192.168.1.31:8000`, `192.168.4.1:8000`, `raspberrypi.local:8000`). Validates and normalises the URL (adds `http://`, strips trailing `/`). Refuses servers with `api_version < 2` ("older camera server") and a camera that is not ready. Saves the URL. |
| **Scan** | Status badge (polls `GET /api/status` every 5 s). Live view toggle. Two photo slots, *LED on* (required) and *LED off* (optional backup), each with capture / recapture. Age field (limits from the status, last value remembered). *Analyse footprint* → result screen. *Clear photos*. Haptic feedback on capture. |
| **Result** | Photo panels (swapped back if the Pi swapped them), analysed footprint, AI, verdict and range, comment, L and L/3, mode / LED colour, zones, toe note, edge warning, overlay. Actions: *Retake photos* (clear both), *Recapture one photo* (keep both, retake the bad one), *Swap heel / toes* (re-analyse with `flip` toggled). |
| **Settings** | *Connect to another Pi*. Orientation (Rotate 90°, Mirror, Flip → `POST /api/settings`). **Photo noise reduction**: frames per photo, 1–15 slider, stored on the phone, or *Use the Pi default*. |

### 9.4 Local storage (`shared_preferences`)

| Key | Content | Default |
|---|---|---|
| `pi_base_url` | Normalised Pi address | `http://192.168.1.31:8000` |
| `last_age` | Last age analysed | 25 |
| `capture_frames` | Frames per photo; absent = Pi default | absent |

No photos or results are stored on the phone.

### 9.5 Platforms

| Platform | Network configuration |
|---|---|
| Android | `INTERNET` permission; `android:usesCleartextTraffic="true"` (the Pi uses plain HTTP). Application id `com.example.foot_app`. |
| iOS | `NSAppTransportSecurity › NSAllowsLocalNetworking` and `NSLocalNetworkUsageDescription` |
| macOS | `com.apple.security.network.client` entitlement |
| Windows / Linux | No extra configuration |
| Web | Not supported: the live view uses `dart:io` |

---

## 10. Install and run

### 10.1 Raspberry Pi server

```bash
sudo apt install python3-venv python3-opencv python3-numpy v4l-utils
git clone https://github.com/Lghthien/Flat-Foot-Detection-raspi4.git
cd Flat-Foot-Detection-raspi4
python3 -m venv --system-site-packages .venv   # reuse apt's OpenCV and NumPy
. .venv/bin/activate
python -m pip install -r requirements.txt
```

On a Linux host other than the Pi, also install `numpy` and
`opencv-python-headless` in the virtual environment. The user that runs the
server needs access to `/dev/video*` (the `video` group).

Check the camera:

```bash
v4l2-ctl --list-devices
v4l2-ctl -d /dev/video0 --list-formats-ext
```

Run (development):

```bash
. .venv/bin/activate
python manage.py runserver 0.0.0.0:8000     # or: python ds325_cam.py
```

Open `http://<Pi-IP>:8000`. No migration or admin account is needed.

Using the web page:

1. **Start live view** and position the foot. Use **Rotate / Mirror / Flip**
   once so the foot appears upright.
2. Switch the LED on → **Capture LED on**.
3. Optional backup: switch the LED off without moving → **Capture LED off**.
4. Enter the age → **Analyse footprint**.
5. If HEEL and TOES are the wrong way round, select **Swap heel / toes**.

You can also drop existing photos into the photo slots.

### 10.2 Permanent installation

`runserver` is for development. For a permanent installation:

- Run **one process** (the camera cannot be shared between processes) with
  **several threads**, because each open live view keeps a thread busy. For
  example, with gunicorn installed in the virtual environment:
  `gunicorn ds325_project.wsgi --workers 1 --threads 8 --bind 0.0.0.0:8000`.
- Set `DJANGO_DEBUG=0`, a fixed `DJANGO_SECRET_KEY` and
  `DJANGO_ALLOWED_HOSTS` (the Pi's IP / host name).
- With `DEBUG` off, Django no longer serves `/static/`. Run
  `python manage.py collectstatic` and serve `staticfiles/` at `/static/`,
  for example from a reverse proxy. If you use one, keep MJPEG buffering off
  (the server already sends `X-Accel-Buffering: no`).

### 10.3 Flutter app

```bash
cd App-Foot-Raspi4
flutter pub get
flutter analyze
flutter test
flutter run                     # or: flutter build apk --release
```

1. Start the Pi server.
2. Open the app, enter the Pi address (for example `http://192.168.1.31:8000`)
   and tap **Connect**. The phone and the Pi must be on the same network.
3. Position the foot with the live view, LED on → **Capture LED on**.
4. Optional: LED off, keep still → **Capture LED off**.
5. Enter the age → **Analyse footprint**.

---

## 11. Configuration

Environment variables read by `ds325_project/settings.py`:

| Variable | Default | Meaning |
|---|---|---|
| `DS325_CAMERA_INDEX` | `0` | `/dev/videoN`. If N is not an external camera, the first external camera is used. |
| `DS325_CAMERA_WIDTH` / `DS325_CAMERA_HEIGHT` | `1280` / `720` | Capture resolution |
| `DS325_CAMERA_FPS` | `15` | Capture frame rate |
| `FOOTSCAN_CAPTURE_FRAMES` | `5` | Frames combined (median) into each still photo; clamped to 1–15 |
| `DJANGO_SECRET_KEY` | random at each start | Set a fixed value for deployment |
| `DJANGO_DEBUG` | `1` | `0` turns debug off (set it for deployment) |
| `DJANGO_ALLOWED_HOSTS` | `*` | Comma-separated host names / IPs |

Other fixed settings: `TIME_ZONE = "Asia/Ho_Chi_Minh"`, `LANGUAGE_CODE =
"en-us"`, upload limits 12 MB per file and 25 MB per request.

Orientation, resolution, FPS and preview quality can also be changed at
runtime with `POST /api/settings`. Those changes last until the server
restarts.

---

## 12. Testing

```bash
python manage.py check
python manage.py test camera          # 25 tests, no camera needed
cd App-Foot-Raspi4 && flutter test    # 24 tests
```

Backend (`camera/tests.py`) — the views run against a `FakeCamera`, so no
hardware is needed:

| Test class | Covers |
|---|---|
| `FootprintParityTests` | Exact parity with `thien.py` on the three reference pairs; `classify_arch` for adults, children and under-4s; identical photos → 422 |
| `CameraServiceTests` | Median removes noise; `orient`; `capture_still` skips the stale frame and waits for new ones; no frames → 503; settings validation |
| `ApiTests` | Index page and CSRF cookie; status fields; POST without CSRF → 403; capture JPEG and errors; settings; full analysis report (mode, landmarks, L = \|KJ\|, thirds, images); child age + flip; single photo with red, mint and blue LEDs; swapped slots; LED-off photo alone → 422; green single photo with a detached heel; colour mode is tried before the LED-off photo; input validation; removed endpoints return 404 |

Flutter (`App-Foot-Raspi4/test/`):

| File | Covers |
|---|---|
| `app_preferences_test.dart` | URL normalisation and validation; stored age and frames |
| `pi_camera_api_test.dart` | Status parsing; old server rejected; capture with CSRF and frames; CSRF fetched automatically; error bodies; multipart analysis with and without LED-off; old-server responses; 422 reason; 404 message; settings patch; data URI and colour parsing |
| `widget_test.dart` | Connect screen (saved address, outdated server); scan screen enables analysis after the LED-on photo; result screen with and without an age reference; status pill |

---

## 13. Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| Status: *Could not open /dev/videoN or read a frame* | Camera not plugged in, wrong index, or no permission. Check `v4l2-ctl --list-devices`, add the user to the `video` group, or set `DS325_CAMERA_INDEX`. |
| Status: *Camera signal lost; attempting to reconnect…* | More than 40 failed reads in a row (USB power or cable). The service reconnects on its own. |
| Capture returns 503 | No frame arrived within 5 s. See the `error` text in the status. |
| Any POST returns 403 | CSRF: `GET /` first, then send the `csrftoken` cookie **and** the `X-CSRFToken` header. |
| 422 *no coloured LED light found (LED on? white LEDs need the LED-off photo)* | LED was off, or it is white. Recapture with the LED on; for a white LED also capture LED off. |
| 422 *no LED-lit area found (LED on? foot still?)* | Pair mode saw no brightness change. Check the LED, keep the foot still, keep the exposure stable. |
| 422 *detected area too small (x% of frame)* | Foot not pressed on the glass, LED too weak, or the foot is too far away / too small in the frame. |
| 422 *detected area too large (x% of frame)* | The whole scene changed (room light, exposure). Lock the exposure, shade the room light. |
| HEEL and TOES reversed | Use **Swap heel / toes** (`flip=1`). |
| `touches_edge: true` | Part of the foot is outside the frame. Move the foot to the middle and retake. |
| App: *older camera server without foot analysis* | The Pi runs a server with `api_version < 2`. Pull this repository on the Pi. |
| App cannot connect | Same Wi-Fi as the Pi? Server started with `0.0.0.0:8000`? Firewall? Address entered with the port? |
| Web page has no styles with `DJANGO_DEBUG=0` | Static files are not served with debug off; see [10.2](#102-permanent-installation). |

---

## 14. Security, privacy and limitations

**Security**

- The server has **no login** and uses **plain HTTP**. Anyone on the network
  can watch the camera and change its settings. Run it only on a private,
  trusted network.
- `DJANGO_DEBUG` defaults to `1` and `DJANGO_ALLOWED_HOSTS` to `*`. Change
  both for a permanent installation.
- Uploads are limited in size (12 MB, 18 MP) and decoded with OpenCV in memory.

**Privacy**

- Photos are never written to disk on the Pi. They live in the client (browser
  memory or app memory) and are uploaded only for analysis.
- No names or personal details are asked for; only the age, to pick the
  reference range.

**Limitations**

- Lengths (`length_px`, `third_px`) are in **pixels**. There is no camera
  calibration, so they are not millimetres. The Arch Index is a ratio and is
  not affected.
- The analysis assumes one foot, roughly upright in the frame, with the whole
  footprint visible.
- Colour mode needs a coloured LED. A white LED needs the LED-off photo
  (pair mode).
- The adult thresholds (0.21 / 0.26) and the child references are fixed in
  `camera/footprint.py`.
- The result is an indicative screening aid, **not a diagnosis**.
