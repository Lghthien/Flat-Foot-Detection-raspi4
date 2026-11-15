# Pi FootScan app

Flutter app for the Raspberry Pi 4 foot camera station
([Flat-Foot-Detection-raspi4](https://github.com/Lghthien/Flat-Foot-Detection-raspi4)).
It captures a photo of the foot on the glass with the LED on (any LED colour),
sends it to the Pi and shows the footprint report: heel / midfoot / forefoot
areas (A / B / C), Arch Index AI = B ÷ (A + B + C), foot length L (K → J) and
an age-based assessment. An optional LED-off photo is a backup for when the LED
colour cannot be separated (e.g. a white LED).

The analysis runs on the Pi; the API is described in [API.md](API.md).

## Use

1. Start the Pi server (`python manage.py runserver 0.0.0.0:8000` on the Pi).
2. Open the app, enter the Pi address (e.g. `http://192.168.1.31:8000`) and
   tap **Connect**. The phone and the Pi must be on the same network.
3. Position the foot using the live view, LED on → **Capture LED on**.
4. Optional: LED off, keep still → **Capture LED off** (backup).
5. Enter the age → **Analyse footprint**.

The Pi address is entered in the **Base URL** box of the first screen (and can
be changed later in **Settings**); it is saved on the phone. If the photos were
put in the wrong slots, the Pi detects it and swaps them.

On the result screen, **Swap heel / toes** re-runs the analysis when the foot
direction was detected the wrong way round; **Recapture one photo** keeps the
photos so only the bad one is retaken.

**Settings** (gear icon): change the Pi, rotate / mirror / flip the camera
image, and choose how many frames are combined into each photo.

## Develop

```bash
flutter pub get
flutter analyze
flutter test
flutter run                         # or: flutter build apk --release
```

The Pi API is plain HTTP without login: use it only on a private network.
The result is a screening aid, not a diagnosis.
