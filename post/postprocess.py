"""Finishing pass for AI upscales: denoise strength, texture blend-back and enhance.

Runs after Real-ESRGAN (and face restore) on the 4x PNGs, in place. Everything is local.

  --denoise 0..1   1 = keep the AI's full smoothing (default). Lower values mix the brightness
                   detail of a lightly cleaned traditional upscale back in, for a more natural,
                   less "painted" look. Colour always comes from the AI result, so colour noise
                   stays gone.
  --texture 0..1   Adds the source's fine grain (brightness only) back on top. 0 = none.
  --enhance 0..1   Tone / colour / sharpness pass. 0 = off, 0.5 = normal, 1 = strong.

Usage: postprocess.py --list pairs.tsv [--denoise D] [--texture T] [--enhance E]
       (pairs.tsv: one "source<TAB>upscaled.png" per line, UTF-8)
"""
import argparse
import sys

import cv2
import numpy as np

AI_SCALE = 4  # the upscaler always produces 4x


def imread(path, flags):
    data = np.fromfile(path, dtype=np.uint8)  # handles non-ASCII paths
    return cv2.imdecode(data, flags)


def imwrite_png(path, img):
    ok, buf = cv2.imencode(".png", img, [cv2.IMWRITE_PNG_COMPRESSION, 1])
    if not ok:
        raise IOError("could not encode " + path)
    buf.tofile(path)


def split_alpha(img):
    """-> (BGR uint8, alpha or None)"""
    if img.ndim == 2:
        return cv2.cvtColor(img, cv2.COLOR_GRAY2BGR), None
    if img.shape[2] == 4:
        return np.ascontiguousarray(img[:, :, :3]), np.ascontiguousarray(img[:, :, 3])
    return img, None


def blend_detail(ai, src, denoise, texture):
    """Mix source brightness detail back into the AI result. Colour stays the AI's."""
    h, w = ai.shape[:2]
    lab = cv2.cvtColor(ai, cv2.COLOR_BGR2LAB)
    L = lab[:, :, 0].astype(np.float32)
    src_l = cv2.cvtColor(src, cv2.COLOR_BGR2LAB)[:, :, 0]

    if denoise < 1.0:
        # Light, edge-preserving clean-up of the source, then a plain upscale: natural texture,
        # softer edges. Blending toward it dials the AI's smoothing down.
        ref = cv2.fastNlMeansDenoising(src_l, None, h=3, templateWindowSize=5, searchWindowSize=15)
        ref = cv2.resize(ref, (w, h), interpolation=cv2.INTER_LANCZOS4).astype(np.float32)
        L = denoise * L + (1.0 - denoise) * ref
        del ref

    if texture > 0.0:
        # Fine grain only: what a blur at about one source pixel removes.
        up = cv2.resize(src_l, (w, h), interpolation=cv2.INTER_CUBIC).astype(np.float32)
        grain = up - cv2.GaussianBlur(up, (0, 0), 0.6 * w / src.shape[1])
        L += texture * grain
        del up, grain

    lab[:, :, 0] = np.clip(L, 0, 255).astype(np.uint8)
    return cv2.cvtColor(lab, cv2.COLOR_LAB2BGR)


def enhance(img, amount):
    """White balance, shadow lift, local contrast, vibrance, sharpening. amount 0.5 = normal."""
    k = amount / 0.5

    # Partial grey-world white balance; gains capped so one dominant colour (a grass field,
    # a sunset) can't push the picture toward its opposite.
    small = cv2.resize(img, (256, 256), interpolation=cv2.INTER_AREA).reshape(-1, 3).astype(np.float32)
    means = np.maximum(small.mean(axis=0), 1.0)
    gain = np.clip(means.mean() / means, 0.9, 1.1)
    gain = 1.0 + min(0.3 * k, 1.0) * (gain - 1.0)
    ramp = np.arange(256, dtype=np.float32)
    for c in range(3):
        img[:, :, c] = cv2.LUT(img[:, :, c], np.clip(ramp * gain[c], 0, 255).astype(np.uint8))

    # Local contrast (CLAHE, partly blended) and a shadow / midtone lift, on brightness only.
    lab = cv2.cvtColor(img, cv2.COLOR_BGR2LAB)
    L = lab[:, :, 0]
    eq = cv2.createCLAHE(clipLimit=1.6, tileGridSize=(8, 8)).apply(L)
    a = min(0.4 * k, 0.9)
    L = cv2.addWeighted(L, 1.0 - a, eq, a, 0)
    gamma = 1.0 - 0.12 * k
    lab[:, :, 0] = cv2.LUT(L, np.clip(np.power(ramp / 255.0, gamma) * 255.0, 0, 255).astype(np.uint8))
    img = cv2.cvtColor(lab, cv2.COLOR_LAB2BGR)

    # Vibrance: lifts muted colours more than ones that are already saturated.
    hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
    s = ramp / 255.0
    hsv[:, :, 1] = cv2.LUT(hsv[:, :, 1], np.clip((s + 0.18 * k * s * (1.0 - s)) * 255.0, 0, 255).astype(np.uint8))
    img = cv2.cvtColor(hsv, cv2.COLOR_HSV2BGR)

    # Unsharp mask, sized for the 4x image.
    blur = cv2.GaussianBlur(img, (0, 0), 0.8 * AI_SCALE)
    amt = 0.45 * k
    return cv2.addWeighted(img, 1.0 + amt, blur, -amt, 0)


def process(src_path, up_path, denoise, texture, enh):
    raw = imread(up_path, cv2.IMREAD_UNCHANGED)
    if raw is None:
        return "upscaled image unreadable"
    if raw.dtype != np.uint8:
        return "unsupported bit depth"
    img, alpha = split_alpha(raw)
    del raw

    if denoise < 1.0 or texture > 0.0:
        src = imread(src_path, cv2.IMREAD_COLOR | cv2.IMREAD_IGNORE_ORIENTATION)
        if src is None:
            return "source unreadable"
        # The staged source must be the same picture at 1/4 size (it is, unless something upstream changed).
        if abs(src.shape[1] * img.shape[0] - src.shape[0] * img.shape[1]) > 4 * max(img.shape[:2]):
            return "source and upscale shapes differ"
        img = blend_detail(img, src, denoise, texture)
        del src

    if enh > 0.0:
        img = enhance(img, enh)

    if alpha is not None:
        img = np.dstack([img, alpha])
    imwrite_png(up_path, img)
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--list", required=True, help="file of 'source<TAB>upscaled' lines")
    ap.add_argument("--denoise", type=float, default=1.0)
    ap.add_argument("--texture", type=float, default=0.0)
    ap.add_argument("--enhance", type=float, default=0.0)
    args = ap.parse_args()
    denoise = min(max(args.denoise, 0.0), 1.0)
    texture = min(max(args.texture, 0.0), 1.0)
    enh = min(max(args.enhance, 0.0), 1.0)

    with open(args.list, encoding="utf-8-sig") as f:
        pairs = [line.rstrip("\r\n").split("\t") for line in f if line.strip()]
    failed = 0
    for i, pair in enumerate(pairs, 1):
        if len(pair) != 2:
            continue
        try:
            why = process(pair[0], pair[1], denoise, texture, enh)
        except Exception as e:  # keep the plain upscale for this image and carry on
            why = str(e)
        if why:
            failed += 1
            print(f"  finish {i}/{len(pairs)}: skipped ({why})", flush=True)
        else:
            print(f"  finish {i}/{len(pairs)}", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
