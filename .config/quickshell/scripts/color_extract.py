#!/usr/bin/env python3
"""
Incremental wallpaper color extractor + thumbnail generator for the
QuickShell wallpaper picker.

Scans the wallpaper directory and, for every image, generates a small
thumbnail and extracts a dominant-color bucket. Results are cached (keyed by
file size + mtime) so only new/changed images are re-processed.

Usage:
    color_extract.py <wallpaper_dir> <cache_dir>
"""

import os
import sys
import json
import hashlib
import colorsys
import tempfile

try:
    from PIL import Image
except Exception:
    Image = None

BUCKETS = [
    ("Red",      (345, 360)),
    ("Orange",   (15, 45)),
    ("Yellow",   (45, 70)),
    ("Green",    (70, 160)),
    ("Blue",     (160, 255)),
    ("Purple",   (255, 300)),
    ("Pink",     (300, 345)),
]

IMAGE_EXT = {".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".heic", ".avif"}

THUMB_HEIGHT = 420
# Hard cap so a huge first run doesn't block the shell; large dirs are
# processed across several invocations.
CHUNK_MAX = 80


def bucket_from_rgb(r, g, b):
    """Bucket a dominant color.

    Ordered by perception: pitch (near-black) first, then monochrome
    (desaturated), then dark-red maroon before bright red, and pale/muted
    purple as mauve before straight purple.
    """
    h, s, _ = colorsys.rgb_to_hsv(r / 255.0, g / 255.0, b / 255.0)
    hd = h * 360.0
    _, l, _ = colorsys.rgb_to_hls(r / 255.0, g / 255.0, b / 255.0)
    if l <= 0.12:
        return "Pitch"
    if s < 0.15:
        return "Monochrome"
    if 235 <= hd < 275 and l >= 0.6:
        return "Mauve"
    if hd >= 345 or hd < 15:
        return "Maroon" if l < 0.45 else "Red"
    for name, (lo, hi) in BUCKETS:
        if lo <= hd < hi:
            return name
    return "Red"


def bucket_from_hex(hexcolor):
    """Reclassify a cached entry from its stored dominant hex (no image work)."""
    try:
        hexcolor = hexcolor.lstrip("#")
        if len(hexcolor) != 6:
            return None
        r, g, b = (int(hexcolor[i:i + 2], 16) for i in (0, 2, 4))
        return bucket_from_rgb(r, g, b)
    except Exception:
        return None


def ranked_colors(image, size, count):
    sample = image.copy()
    sample.thumbnail((size, size))
    indexed = sample.quantize(colors=count, method=Image.MEDIANCUT)
    palette = indexed.getpalette()
    return [tuple(palette[index * 3:index * 3 + 3])
            for _, index in sorted(indexed.getcolors(), reverse=True)]


def process_image(path, thumb_path):
    """Decode the first frame once for both palette samples and the thumbnail."""
    dominant, swatches = (128, 128, 128), []
    try:
        if Image is None:
            return dominant, swatches, path
        with Image.open(path) as source:
            image = source.convert("RGB")
        dominant = ranked_colors(image, 200, 16)[0]
        seen = set()
        for rgb in ranked_colors(image, 120, 10):
            key = tuple(channel // 16 for channel in rgb)
            if max(rgb) < 20 or min(rgb) > 235 or key in seen:
                continue
            seen.add(key)
            swatches.append("#{:02x}{:02x}{:02x}".format(*rgb))
            if len(swatches) == 6:
                break
        image.thumbnail((10000, THUMB_HEIGHT))
        image.save(thumb_path, "JPEG", quality=82)
        return dominant, swatches, thumb_path
    except (OSError, ValueError, Image.DecompressionBombError):
        return dominant, swatches, path


def load_cache(cache_dir):
    path = os.path.join(cache_dir, "wallpaper-cache.json")
    if os.path.isfile(path):
        try:
            with open(path) as f:
                return json.load(f)
        except Exception:
            return {}
    return {}


def write_json(path, data):
    content = json.dumps(data)
    try:
        with open(path) as existing:
            if existing.read() == content:
                return
    except FileNotFoundError:
        pass
    tmp = tempfile.NamedTemporaryFile("w", dir=os.path.dirname(path), delete=False)
    try:
        with tmp:
            tmp.write(content)
        os.replace(tmp.name, path)
    finally:
        if os.path.exists(tmp.name):
            os.unlink(tmp.name)


def main():
    if len(sys.argv) < 3:
        print(json.dumps({"error": "usage: color_extract.py <dir> <cache_dir>"}))
        sys.exit(1)

    src_dir = os.path.abspath(sys.argv[1])
    cache_dir = os.path.abspath(sys.argv[2])
    os.makedirs(cache_dir, exist_ok=True)
    thumb_dir = os.path.join(cache_dir, "thumbs")
    os.makedirs(thumb_dir, exist_ok=True)

    cache = load_cache(cache_dir)

    files = []
    try:
        with os.scandir(src_dir) as directory:
            for entry in directory:
                if os.path.splitext(entry.name)[1].lower() not in IMAGE_EXT:
                    continue
                try:
                    if entry.is_file():
                        files.append((entry.name, entry.path, entry.stat()))
                except FileNotFoundError:
                    continue
    except FileNotFoundError:
        pass
    files.sort(key=lambda entry: entry[2].st_mtime, reverse=True)

    cur_names = set()
    processed = 0
    items = []

    pending = False
    for name, path, stat in files:
        cur_names.add(name)
        sig = f"{stat.st_size}:{stat.st_mtime_ns}:{stat.st_ino}"
        cached = cache.get(name)

        # Reuse cached result if the file is unchanged and the thumb exists.
        if cached and cached.get("filePath") == path and cached.get("sig") == sig and \
           os.path.isfile(cached.get("thumbPath", "")):
            rb = bucket_from_hex(cached.get("hex", ""))
            if rb:
                cached["bucket"] = rb
            cached["mtime"] = stat.st_mtime
            items.append(cached)
            continue

        if processed >= CHUNK_MAX:
            pending = True
            # Reached this run's budget; carry remaining names forward from
            # cache when available (they'll be resolved next run).
            if cached:
                items.append(cached)
            continue

        digest = hashlib.md5(name.encode("utf-8")).hexdigest()[:12]
        thumbnail = os.path.join(thumb_dir, "thumb_" + digest + ".jpg")
        rgb, palette, thumb_path = process_image(path, thumbnail)
        bucket = bucket_from_rgb(*rgb)
        hexcolor = "#{:02x}{:02x}{:02x}".format(*rgb)

        entry = {
            "fileName": name,
            "filePath": path,
            "thumbUrl": "file://" + thumb_path,
            "thumbPath": thumb_path,
            "hex": hexcolor,
            "colors": palette,
            "bucket": bucket,
            "mtime": stat.st_mtime,
            "sig": sig,
        }
        cache[name] = entry
        items.append(entry)
        processed += 1

    # Drop entries for deleted files.
    for old in list(cache.keys()):
        if old not in cur_names:
            del cache[old]

    write_json(os.path.join(cache_dir, "wallpaper-cache.json"), cache)
    write_json(os.path.join(cache_dir, "wallpaper-list.json"), {
        "srcDir": src_dir,
        "done": not pending,
        "items": items,
    })

    print(json.dumps({"processed": processed, "total": len(files)}))


if __name__ == "__main__":
    main()
