"""Footprint segmentation and Arch Index analysis from an LED-off / LED-on photo pair.

Principle:
  * Photo 1: foot resting on the glass, LED OFF -> the foot is a dark shadow.
  * Photo 2: same position, LED ON -> only the parts of the sole that TOUCH the
    glass light up (the arch does not touch the glass, so it stays dark).
  * Photo 2 minus photo 1 -> footprint -> split into heel / midfoot / forefoot
    -> Arch Index (AI) = midfoot area / total area (toes excluded)
    -> age-based assessment:
         > 18 years : AI < 0.21 high arch | 0.21 - 0.26 normal | AI > 0.26 flat foot
         4-18 years : compared with the age reference (±5%): lower = high arch,
                      higher = flat foot

The algorithm is the same as ``thien.py`` in the FootSense project (and its Dart
port), so results from the Raspberry Pi match the other FootSense tools. Only
the camera and desktop-window code was left out.
"""

import cv2
import numpy as np

MIN_AREA_RATIO = 0.015  # the footprint must cover at least 1.5% of the frame
MAX_AREA_RATIO = 0.65  # and at most 65% of the frame

# --- LED mode ---
MIN_LED_GAIN = 15.0  # minimum brightness gain (mean of 3 channels, 0-255) to count as "lit by the LED"
LED_LINK_RATIO = 0.10  # join blobs closer than 10% of the short side (heel split from forefoot)
LED_HOLE_RATIO = 0.01  # only fill holes smaller than 1% of the footprint; the arch hollow stays
LED_CONTACT_FRACTION = 0.35  # contact = gain >= 35% of the typical gain of the contact area
LED_OPEN_RATIO = 0.02  # morphological opening (2% of short side) that cuts thin lines
STRAY_MAX_ELONGATION = 3.0  # extra blobs longer than 3x their width (light streaks, shin edge) are dropped
SILHOUETTE_MAX_CORE_RATIO = 0.6  # backlit if the contact area is darker than 60% of the background
LED_ATTACH_RATIO = 0.35  # large clusters (detached heel) are joined if within 35% of the short side
ATTACH_MIN_AREA = 0.15  # "large cluster" = at least 15% of the main cluster area

# --- Arch Index references by age ---
CHILD_TOLERANCE = 0.05  # "Normal Arch Index ±5%" (relative)
ADULT_HIGH_BELOW = 0.21  # > 18 years: AI < 0.21 -> high arch
ADULT_FLAT_ABOVE = 0.26  # > 18 years: AI > 0.26 -> flat foot
CHILD_NORMAL_AI = {
    4: 0.223, 5: 0.227, 6: 0.216, 7: 0.203, 8: 0.201, 9: 0.192, 10: 0.184,
    11: 0.185, 12: 0.189, 13: 0.192, 14: 0.196, 15: 0.206, 16: 0.209, 17: 0.208, 18: 0.212,
}
# code: (label drawn on images - ASCII only, display label, BGR colour)
VERDICTS = {
    "high": ("HIGH ARCH FOOT", "High arch", (0, 165, 255)),
    "normal": ("NORMAL FOOT", "Normal arch", (0, 255, 0)),
    "flat": ("FLAT FOOT", "Flat foot", (0, 0, 255)),
}

ZONE_NAMES = ("Heel", "Midfoot", "Forefoot")
ZONE_KEYS = ("heel", "midfoot", "forefoot")
ZONE_COLORS = [(255, 120, 0), (0, 220, 255), (0, 200, 80)]  # BGR: heel, midfoot, forefoot
TOE_COLOR = (200, 200, 200)
PANEL_LINE_COLOR = (190, 140, 110)  # BGR: blue-grey zone lines on the footprint panel
FONT = cv2.FONT_HERSHEY_SIMPLEX


# --------------------------------------------------------------------------- #
# Helpers
# --------------------------------------------------------------------------- #
def odd(value):
    """Round down to an odd integer >= 3 (kernel sizes)."""
    value = max(3, int(value))
    return value if value % 2 == 1 else value + 1


def ellipse_kernel(size):
    return cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (size, size))


def put_text(image, text, origin, color, scale=0.6, thickness=1):
    """Draw text with a black outline so it is readable on any background."""
    cv2.putText(image, text, origin, FONT, scale, (0, 0, 0), thickness + 2, cv2.LINE_AA)
    cv2.putText(image, text, origin, FONT, scale, color, thickness, cv2.LINE_AA)


def to_point(vector):
    return tuple(int(v) for v in np.rint(vector))


def bgr_to_hex(color):
    blue, green, red = color
    return "#%02x%02x%02x" % (red, green, blue)


# --------------------------------------------------------------------------- #
# Assessment
# --------------------------------------------------------------------------- #
def classify_arch(index, age, tolerance=CHILD_TOLERANCE):
    """Classify the foot type from the Arch Index and the age.

    > 18 years : AI < 0.21 high arch | 0.21 - 0.26 normal | AI > 0.26 flat.
    4-18 years : compared with the age reference ±tolerance (relative, default ±5%).
    Returns a dict, or None when there is no reference for this age (under 4).
    """
    if age > 18:
        low, high = ADULT_HIGH_BELOW, ADULT_FLAT_ABOVE
    elif age in CHILD_NORMAL_AI:
        reference = CHILD_NORMAL_AI[age]
        low, high = reference * (1 - tolerance), reference * (1 + tolerance)
    else:
        return None

    if index < low:
        code = "high"
    elif index > high:
        code = "flat"
    else:
        code = "normal"
    label_en, label, color = VERDICTS[code]
    return {"code": code, "en": label_en, "label": label, "color": color, "low": low, "high": high}


# --------------------------------------------------------------------------- #
# Segmentation
# --------------------------------------------------------------------------- #
def foot_silhouette(off_blur, lit, strong):
    """Dark shadow of the foot in the LED-OFF photo (photo backlit through the glass).

    The foot blocks the room light so it is very dark; the shin, background and
    glass frame are brighter. Only used when the scene really is backlit (contact
    area much darker than the background); otherwise returns None.
    """
    lum = off_blur.mean(axis=2)
    if (~lit).sum() < 100 or not strong.any():
        return None
    core = float(np.median(lum[strong]))
    background = float(np.median(lum[~lit]))
    if core >= SILHOUETTE_MAX_CORE_RATIO * background:
        return None
    limit = core + 0.4 * (background - core)
    silhouette = np.where(lum < limit, 255, 0).astype(np.uint8)
    silhouette = cv2.dilate(silhouette, ellipse_kernel(odd(min(lum.shape) * 0.01)))  # keep foot edge
    return silhouette > 0


def led_gain_mask(frame_off, frame_on, info=None):
    """Raw footprint mask = pixels that GET BRIGHTER IN THE LED COLOUR when the LED is on.

    - The LED colour (white/red/green/blue/orange...) is estimated from the most
      strongly lit area; the gain is measured along that colour so coloured LEDs
      are not "diluted".
    - The threshold is relative to the brightness of the contact area: the arch
      only gets weak scattered light and is rejected, even with a very bright LED.
    - Backlit photo: only the part inside the dark foot shadow of the LED-off
      photo is kept, which removes the shin, background and glass frame.
    """
    off = cv2.GaussianBlur(frame_off, (7, 7), 0).astype(np.float32)
    on = cv2.GaussianBlur(frame_on, (7, 7), 0).astype(np.float32)
    diff = on - off

    # Remove the global offset (the camera changes its exposure when the LED turns on).
    diff -= np.median(diff[::4, ::4].reshape(-1, 3), axis=0)

    mean_gain = np.clip(diff, 0, None).mean(axis=2)
    lit = mean_gain > MIN_LED_GAIN
    if lit.sum() < 0.005 * lit.size:  # almost nothing got brighter
        return np.zeros(lit.shape, np.uint8)

    # LED colour = mean gain direction of the 25% most strongly lit pixels.
    strong = mean_gain >= np.percentile(mean_gain[lit], 75)
    color = np.clip(diff[strong].mean(axis=0), 0, None)
    norm = float(np.linalg.norm(color))
    if norm < 1e-6:
        return np.zeros(lit.shape, np.uint8)
    gain = np.clip(diff @ (color / norm), 0, None)

    silhouette = foot_silhouette(off, lit, strong)
    region = lit if silhouette is None else (lit & silhouette)
    if not region.any():
        region = lit
    contact = float(np.percentile(gain[region], 75))  # typical brightness of the contact area
    limit = max(MIN_LED_GAIN, LED_CONTACT_FRACTION * contact)
    mask = gain > limit
    if silhouette is not None:
        mask &= silhouette
    if info is not None:
        info["led_color_bgr"] = tuple(round(float(c), 2) for c in color / norm)
        info["backlit"] = silhouette is not None
    return np.where(mask, 255, 0).astype(np.uint8)


def drop_stray_components(mask):
    """Drop extra blobs touching the image edge (glass frame, background) or long and thin
    (shin edge, light streaks).

    The largest blob is always kept; toes (round) and a detached heel (high arch) stay.
    """
    count, labels, stats, _ = cv2.connectedComponentsWithStats(mask, connectivity=8)
    if count <= 2:
        return mask
    height, width = mask.shape[:2]
    main_id = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
    keep = np.zeros(count, dtype=bool)
    keep[main_id] = True
    for index in range(1, count):
        if index == main_id:
            continue
        x, y, w, h = stats[index, :4]
        if x == 0 or y == 0 or x + w == width or y + h == height:
            continue
        ys, xs = np.nonzero(labels[y:y + h, x:x + w] == index)
        if len(xs) >= 3:
            low, high = np.linalg.eigvalsh(np.cov(np.vstack([xs, ys]).astype(np.float64)))
            if np.sqrt(high / max(low, 1e-6)) > STRAY_MAX_ELONGATION:
                continue
        keep[index] = True
    return np.where(keep[labels], 255, 0).astype(np.uint8)


def clean_footprint(mask, hole_ratio):
    """Drop crumbs (< 1% of the largest blob) and fill only SMALL holes; the arch hollow stays."""
    count, labels, stats, _ = cv2.connectedComponentsWithStats(mask, connectivity=8)
    if count <= 1:
        return None
    areas = stats[1:, cv2.CC_STAT_AREA]
    keep = 1 + np.flatnonzero(areas >= 0.01 * areas.max())
    foot = np.where(np.isin(labels, keep), 255, 0).astype(np.uint8)

    # RETR_CCOMP: a contour with a parent is a hole inside the footprint.
    contours, hierarchy = cv2.findContours(foot, cv2.RETR_CCOMP, cv2.CHAIN_APPROX_SIMPLE)
    limit = hole_ratio * cv2.countNonZero(foot)
    if hierarchy is not None:
        for contour, node in zip(contours, hierarchy[0]):
            if node[3] != -1 and cv2.contourArea(contour) <= limit:
                cv2.drawContours(foot, [contour], -1, 255, cv2.FILLED)
    return foot


def cluster_boundary(selection):
    """(x, y) coordinates of the boundary pixels (a 4-neighbour outside) of a region."""
    padded = np.pad(selection, 1)
    inner = padded[1:-1, :-2] & padded[1:-1, 2:] & padded[:-2, 1:-1] & padded[2:, 1:-1]
    ys, xs = np.nonzero(selection & ~inner)
    return np.stack([xs, ys], axis=1).astype(np.float64)


def attach_large_clusters(labels, stats, main_id, max_gap):
    """Main cluster + LARGE clusters (>= 15% of the main one) no more than max_gap pixels away.

    With a high arch the heel is fully separated from the forefoot, by a gap larger
    than the normal linking distance; the heel is a large cluster so it is kept,
    while small distant crumbs are not.
    """
    selected = labels == main_id
    main_edge = cluster_boundary(selected)
    main_area = stats[main_id, cv2.CC_STAT_AREA]
    for index in range(1, stats.shape[0]):
        if index == main_id or stats[index, cv2.CC_STAT_AREA] < ATTACH_MIN_AREA * main_area:
            continue
        candidate = labels == index
        edge = cluster_boundary(candidate)
        gap2 = min(
            float(((main_edge[:, None, :] - chunk[None, :, :]) ** 2).sum(axis=2).min())
            for chunk in np.array_split(edge, max(1, len(edge) // 256))
        )
        if gap2 <= max_gap * max_gap:
            selected |= candidate
    return selected


def finalize_mask(mask, info=None):
    """Clean the raw mask: keep the largest cluster, fill small holes, smooth the outline."""
    height, width = mask.shape[:2]
    small_side = min(height, width)

    # Remove grain noise and close small gaps.
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, ellipse_kernel(odd(small_side * 0.012)))
    close_kernel = ellipse_kernel(odd(small_side * 0.025))
    mask = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, close_kernel)

    # Group nearby blobs (e.g. separated toes) and keep the largest cluster only.
    linked = cv2.dilate(mask, ellipse_kernel(odd(small_side * LED_LINK_RATIO)))
    count, labels, stats, _ = cv2.connectedComponentsWithStats(linked, connectivity=8)
    if count <= 1:
        if info is not None:
            info["reason"] = "no candidate pixels found"
        return None
    main_id = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
    selected = attach_large_clusters(labels, stats, main_id, LED_ATTACH_RATIO * small_side)
    mask = np.where(selected, mask, 0).astype(np.uint8)

    foot = clean_footprint(mask, LED_HOLE_RATIO)
    if foot is None:
        if info is not None:
            info["reason"] = "no candidate pixels found"
        return None
    foot = cv2.morphologyEx(foot, cv2.MORPH_CLOSE, close_kernel)
    foot = cv2.medianBlur(foot, odd(small_side * 0.015))  # smooth the outline

    ratio = cv2.countNonZero(foot) / float(height * width)
    if info is not None:
        info["ratio"] = ratio
    if ratio < MIN_AREA_RATIO:
        if info is not None:
            info["reason"] = f"detected area too small ({ratio * 100:.1f}% of frame)"
        return None
    if ratio > MAX_AREA_RATIO:
        if info is not None:
            info["reason"] = f"detected area too large ({ratio * 100:.0f}% of frame)"
        return None
    return foot


def segment_foot_led(frame_off, frame_on, info=None):
    """Segment the footprint from an LED-OFF (frame_off) and LED-ON (frame_on) photo pair."""
    if frame_off.shape != frame_on.shape:
        if info is not None:
            info["reason"] = "the two photos have different sizes"
        return None

    mask = led_gain_mask(frame_off, frame_on, info)
    # Cut thin lines (glass frame, shin edge) and drop stray blobs before clustering.
    small_side = min(mask.shape[:2])
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, ellipse_kernel(odd(small_side * LED_OPEN_RATIO)))
    mask = drop_stray_components(mask)
    if info is not None:
        info["candidate"] = mask
    foot = finalize_mask(mask, info=info)
    if foot is None and info is not None and info.get("reason") == "no candidate pixels found":
        info["reason"] = "no LED-lit area found (LED on? foot still?)"
    return foot


def touches_border(mask, margin=2):
    """True when the footprint touches the frame edge (part of the foot is cut off)."""
    return bool(
        mask[:margin].any() or mask[-margin:].any()
        or mask[:, :margin].any() or mask[:, -margin:].any()
    )


# --------------------------------------------------------------------------- #
# Analysis
# --------------------------------------------------------------------------- #
TOE_MIN_DIP = 0.08  # the toe gap must be at least 8% of the ball width narrower than what lies ahead


def find_toe_line(projection, heel):
    """Position of the gap between the ball of the foot and the toes (along the foot axis), or None.

    The footprint width (pixel count per 1 px slice along the axis) is largest at the
    ball, drops at the toe gap (to 0 if the toes are separate) and RISES AGAIN at the
    toes. The toe gap = the deepest dip relative to what lies ahead of it. No such
    dip (toes not touching the glass) -> None. Integer sums are used (no averaging)
    so the result is identical to the Dart port.
    """
    tip = float(projection.max())
    length = tip - heel
    if length < 20:
        return None
    edges = np.arange(heel, tip + 1.0, 1.0)
    counts, _ = np.histogram(projection, bins=edges)
    window = max(3, int(round(length * 0.02)) | 1)
    smooth = np.convolve(counts.astype(np.float64), np.ones(window), mode="same")
    centers = edges[:-1] + 0.5
    # The ball lies at 45-85% of the length (toes / glass frame touching the toes lie further).
    start = int(np.searchsorted(centers, heel + 0.45 * length))
    stop = int(np.searchsorted(centers, heel + 0.85 * length))
    if stop - start < 3:
        return None
    ball = start + int(np.argmax(smooth[start:stop]))
    ahead_max = np.maximum.accumulate(smooth[::-1])[::-1]  # widest slice from i towards the toes
    dips = ahead_max[ball:] - smooth[ball:]
    valley = ball + int(np.argmax(dips))
    if dips[valley - ball] < TOE_MIN_DIP * smooth[ball] or centers[valley] < heel + 0.6 * length:
        return None
    return float(centers[valley]), float(centers[ball])


def width_in_band(projection, cross, start, stop):
    """Width (5-95 percentile) of the points inside the band [start, stop] along the foot axis."""
    selected = cross[(projection >= start) & (projection <= stop)]
    if len(selected) < 10:
        return 0.0
    low, high = np.percentile(selected, [5, 95])
    return float(high - low)


def draw_footprint_panel(mask, px, py, zones, toes, center, longitudinal, transverse, cuts,
                         heel_point, toe_point):
    """Analysed footprint panel: zone-coloured footprint on white, zone lines across the
    whole panel and red dots at the heel / front of the sole."""
    height, width = mask.shape[:2]
    panel = np.full((height, width, 3), 255, np.uint8)
    for zone, color in zip(zones, ZONE_COLORS):
        panel[py[zone], px[zone]] = color
    if toes is not None:
        panel[py[toes], px[toes]] = TOE_COLOR
    contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
    cv2.drawContours(panel, contours, -1, (70, 70, 70), 1)
    reach = float(height + width)
    for boundary in cuts:
        base = center + boundary * longitudinal
        cv2.line(panel, to_point(base - reach * transverse), to_point(base + reach * transverse),
                 PANEL_LINE_COLOR, 1, cv2.LINE_AA)
    for point in (heel_point, toe_point):
        cv2.circle(panel, to_point(point), 6, (0, 0, 255), -1, cv2.LINE_AA)
    return panel


def analyze_foot(frame, mask, toe_trim=0.18, flip=False, age=25, tolerance=CHILD_TOLERANCE, info=None):
    """Split the foot into 3 zones (heel, midfoot, forefoot), compute the Arch Index and
    assess it for the age.

    toe_trim: > 0 cuts the toes off at the toe gap (0 keeps the toes).
    flip:     swap heel and toes if the automatic direction is wrong.
    age:      age in years, selects the reference range.
    Returns (overlay image, [3 zone areas], Arch Index, verdict) or None.
    """
    points = cv2.findNonZero(mask)
    if points is None or len(points) < 100:
        return None
    pixels = points.reshape(-1, 2)
    coords = pixels.astype(np.float64)
    center = coords.mean(axis=0)
    centered = coords - center

    # Long axis of the foot = direction of largest variance (PCA).
    eigenvalues, eigenvectors = np.linalg.eigh(np.cov(centered.T))
    longitudinal = eigenvectors[:, np.argmax(eigenvalues)]
    transverse = np.array([-longitudinal[1], longitudinal[0]])
    projection = centered @ longitudinal
    cross = centered @ transverse

    low, high = np.percentile(projection, [1, 99])
    length = float(high - low)
    if length < 20:
        return None

    # The end whose 10-30% band is wider is the forefoot (toes).
    low_width = width_in_band(projection, cross, low + 0.10 * length, low + 0.30 * length)
    high_width = width_in_band(projection, cross, high - 0.30 * length, high - 0.10 * length)
    toes_at_low = low_width > high_width
    if flip:
        toes_at_low = not toes_at_low
    if toes_at_low:
        longitudinal = -longitudinal
        projection = -projection
        low, high = -high, -low
    # From here on: heel at low projection values, toes at high values.

    # Analyse the SOLE only: cut the toes off at the gap between the ball and the toes.
    toes_found = False
    analysis_end = float(projection.max())
    ball_position = None
    if toe_trim > 0:
        toe_line = find_toe_line(projection, low)
        if toe_line is not None:
            (analysis_end, ball_position), toes_found = toe_line, True
    if analysis_end <= low:
        return None
    first_cut = low + (analysis_end - low) / 3
    second_cut = low + 2 * (analysis_end - low) / 3

    in_toes = projection > analysis_end
    if toes_found:
        # The toe line is slanted (little toe further back), so any separate blob ahead of
        # the ball is a toe; a detached heel (high arch) lies behind and is kept.
        count, labels = cv2.connectedComponents(mask, connectivity=8)
        if count > 2:
            pixel_labels = labels[pixels[:, 1], pixels[:, 0]]
            main_id = 1 + int(np.argmax(np.bincount(pixel_labels, minlength=count)[1:]))
            for label in range(1, count):
                selected = pixel_labels == label
                if label != main_id and selected.any() and projection[selected].mean() > ball_position:
                    in_toes |= selected
    included = ~in_toes
    zones = [
        included & (projection < first_cut),
        included & (projection >= first_cut) & (projection < second_cut),
        included & (projection >= second_cut),
    ]
    areas = [int(zone.sum()) for zone in zones]
    total_area = sum(areas)
    if total_area == 0:
        return None
    middle_ratio = areas[1] / total_area
    verdict = classify_arch(middle_ratio, age, tolerance)

    # ---- Draw the result ----
    overlay = frame.copy()
    px, py = pixels[:, 0], pixels[:, 1]

    def tint(selection, color, alpha):
        xs, ys = px[selection], py[selection]
        blended = (1 - alpha) * overlay[ys, xs] + alpha * np.array(color)
        overlay[ys, xs] = blended.astype(np.uint8)

    for zone, color in zip(zones, ZONE_COLORS):
        tint(zone, color, 0.55)
    if toes_found:
        tint(in_toes, TOE_COLOR, 0.30)

    contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    cv2.drawContours(overlay, contours, -1, (255, 255, 255), 2)

    def draw_cut(boundary):
        near = np.abs(projection - boundary) <= max(2.0, length * 0.01)
        section = cross[near]
        if len(section) < 2:
            return
        cross_low, cross_high = np.percentile(section, [2, 98])
        base = center + boundary * longitudinal
        cv2.line(
            overlay,
            to_point(base + cross_low * transverse),
            to_point(base + cross_high * transverse),
            (255, 255, 255),
            2,
        )

    for boundary in (first_cut, second_cut):
        draw_cut(boundary)
    if toes_found:
        draw_cut(analysis_end)

    # Foot axis and HEEL / TOES labels so the detected direction can be checked.
    heel_point = center + low * longitudinal
    toe_point = center + high * longitudinal
    cv2.line(overlay, to_point(heel_point), to_point(toe_point), (255, 255, 255), 1, cv2.LINE_AA)
    img_h, img_w = overlay.shape[:2]
    for name, point in (("HEEL", heel_point), ("TOES", toe_point)):
        center_point = to_point(point)
        cv2.circle(overlay, center_point, 11, (255, 255, 255), -1)
        cv2.circle(overlay, center_point, 8, (0, 0, 255), -1)
        label_x = int(np.clip(center_point[0] + 14, 0, img_w - 70))
        label_y = int(np.clip(center_point[1] + 5, 15, img_h - 5))
        put_text(overlay, name, (label_x, label_y), (255, 255, 255), 0.55, 1)

    if info is not None:
        cuts = [first_cut, second_cut] + ([analysis_end] if toes_found else [])
        sole_end_point = center + analysis_end * longitudinal  # front edge of the sole
        info["panel"] = draw_footprint_panel(
            mask, px, py, zones, in_toes if toes_found else None,
            center, longitudinal, transverse, cuts, heel_point, sole_end_point,
        )
        info["toes_excluded"] = toes_found
    return overlay, areas, middle_ratio, verdict
