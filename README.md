# Pi FootScan

Footprint capture and analysis station on a Raspberry Pi 4 with a SoftKinetic
DS325 camera (any V4L2 camera works) under a glass plate.

1. The person stands on the glass and the **LED** is switched on; one photo is
   taken. Any LED colour works (green, mint, red, blue, ...).
2. Only the parts of the sole that touch the glass glow in the LED colour. The
   Pi finds that colour (the hue of the most strongly coloured pixels), cuts out
   every pixel of that hue, splits it into heel, midfoot and forefoot, computes
   the **Arch Index** and compares it with the reference range for the age.

Optionally a second photo is taken with the LED **off** (foot not moved). It is
used as a backup: when the LED colour cannot be separated (e.g. a white LED),
the Pi takes the pixels that get brighter when the LED is switched on
(LED on − LED off). Photos put in the wrong slots are detected and swapped.

The analysis is the FootSense algorithm (`thien.py`), ported in
[camera/footprint.py](camera/footprint.py); the test suite checks that it gives
identical results on the FootSense reference photo pairs (two-photo mode).

Use the web page on the Pi, or the Flutter app (`Foot_app`). Both use the
[HTTP API](API.md).

## Project structure

```text
camera/
├── footprint.py        # Footprint segmentation + Arch Index (port of thien.py)
├── analysis.py         # Decode uploads, run the analysis, build the JSON report
├── services.py         # DS325 / V4L2 camera thread, still capture, orientation
├── views.py, urls.py   # Web page and API
├── templates/, static/ # Web page (HTML, CSS, JS)
├── test_fixtures/      # Reference photo pairs with thien.py results
└── tests.py
ds325_project/          # Django settings
manage.py, ds325_cam.py # Entry points
```

## Install on the Raspberry Pi

```bash
sudo apt install python3-venv python3-opencv python3-numpy v4l-utils
python3 -m venv --system-site-packages .venv
. .venv/bin/activate
python -m pip install -r requirements.txt
```

On another Linux host, also install `numpy` and `opencv-python-headless` in
the virtual environment.

## Run

```bash
. .venv/bin/activate
python manage.py runserver 0.0.0.0:8000     # or: python ds325_cam.py
```

Open `http://<Pi-IP>:8000`. No database migration or admin account is needed:
photos are analysed in memory and never stored.

On the page:

1. **Start live view** and position the foot. Use **Rotate / Mirror / Flip**
   once so the foot appears upright; the setting is kept until the server
   restarts.
2. Switch the LED on → **Capture LED on**.
3. Optional backup: switch the LED off without moving → **Capture LED off**.
4. Enter the age → **Analyse footprint**.

You can also drop existing photos into the photo slots.
If HEEL and TOES are detected the wrong way round, select **Swap heel / toes**.

## Configuration

| Environment variable | Default | Meaning |
|---|---|---|
| `DS325_CAMERA_INDEX` | `0` | `/dev/videoN`; the first external camera is used if N is not one |
| `DS325_CAMERA_WIDTH` / `DS325_CAMERA_HEIGHT` | `1280` / `720` | Capture resolution (HD, the largest the DS325 camera supports; MJPG at 15 fps) |
| `DS325_CAMERA_FPS` | `15` | Capture frame rate |
| `FOOTSCAN_CAPTURE_FRAMES` | `5` | Frames combined (median) into each still photo |
| `DJANGO_SECRET_KEY`, `DJANGO_ALLOWED_HOSTS`, `DJANGO_DEBUG` | | Set for deployment (`DJANGO_DEBUG=0`) |

Tips for reliable results: keep the camera's exposure stable between the two
photos (lock it with `v4l2-ctl` if your camera adjusts exposure when the LED
turns on), keep the whole foot inside the frame, and do not move between the
two photos.

## Security

The server controls the camera and has no login. Run it only on a private,
trusted network. For a permanent installation use a production WSGI server
with a **single** worker process (one camera cannot be shared between
workers); `runserver` is for development. The Arch Index is a screening aid,
not a diagnosis.

## Tests

```bash
python manage.py check
python manage.py test camera
```
