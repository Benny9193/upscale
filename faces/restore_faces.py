"""Face restoration step for PhotoUpscaler (GFPGAN v1.4, ONNX, runs locally).

Called by upscale.ps1 after Real-ESRGAN. For each pair in the job list it:
  1. finds faces (YuNet) on the AI-upscaled image,
  2. cuts each face out of the ORIGINAL image, aligned to the 512x512 FFHQ template,
  3. restores it with GFPGAN, blended with the unrestored crop by --strength,
  4. pastes it back into the upscaled image with a feathered mask (overwrites in place).

Job list: UTF-8 text, one "original<TAB>upscaled" pair per line.
"""
import argparse
import os
import sys
import time

import cv2
import numpy as np
import onnxruntime as ort

HERE = os.path.dirname(os.path.abspath(__file__))
GFPGAN = os.path.join(HERE, "models", "gfpgan_1.4.onnx")
YUNET = os.path.join(HERE, "models", "yunet_2023_mar.onnx")

# 5-point FFHQ template for a 512x512 face crop (eyes, nose, mouth corners; image-left first).
TEMPLATE = np.array(
    [[192.98138, 239.94708], [318.90277, 240.19360], [256.63416, 314.01935],
     [201.26117, 371.41043], [313.08905, 371.15118]], dtype=np.float32)
SIZE = 512
DETECT_MAX_SIDE = 2048     # detection runs on a copy of the upscaled image no larger than this
MIN_FACE_ORIG_PX = 12      # ignore faces narrower than this in the original (too little to restore)
MAX_TEMPLATE_UPSCALE = 2.0  # skip faces already >2x the 512 crop in the output (restoring would blur them)


def imread(path, flags):
    data = np.fromfile(path, dtype=np.uint8)
    return cv2.imdecode(data, flags)


def imwrite_png(path, img):
    ok, buf = cv2.imencode(".png", img)
    if not ok:
        raise RuntimeError("PNG encode failed")
    buf.tofile(path)


def to_bgr(img):
    if img.ndim == 2:
        return cv2.cvtColor(img, cv2.COLOR_GRAY2BGR), None
    if img.shape[2] == 4:
        return np.ascontiguousarray(img[:, :, :3]), img[:, :, 3]
    return img, None


def make_session():
    # DirectML on the high-performance (discrete NVIDIA) GPU, CPU as fallback.
    providers = []
    if "DmlExecutionProvider" in ort.get_available_providers():
        providers.append(("DmlExecutionProvider", {"performance_preference": "high_performance",
                                                   "device_filter": "gpu"}))
    providers.append("CPUExecutionProvider")
    so = ort.SessionOptions()
    so.log_severity_level = 3
    try:
        sess = ort.InferenceSession(GFPGAN, sess_options=so, providers=providers)
    except Exception as e:  # older/newer DML builds may reject an option: retry plain
        print(f"  (DirectML options rejected: {e}; retrying with defaults)")
        sess = ort.InferenceSession(GFPGAN, sess_options=so,
                                    providers=["DmlExecutionProvider", "CPUExecutionProvider"])
    return sess


class YuNet:
    """YuNet face detector run directly with ONNX Runtime (fixed 640x640 input).

    detect() returns rows of [x, y, w, h, 5 x (lx, ly), score] in the coordinates of the image
    given. Big images are scanned whole (large faces) and in overlapping 640px tiles (small faces).
    """
    IN = 640

    def __init__(self, path, score=0.7, nms=0.3):
        so = ort.SessionOptions()
        so.log_severity_level = 3
        self.sess = ort.InferenceSession(path, sess_options=so, providers=["CPUExecutionProvider"])
        self.name = self.sess.get_inputs()[0].name
        self.score, self.nms = score, nms
        self.grids = {}
        for stride in (8, 16, 32):
            n = self.IN // stride
            ys, xs = np.mgrid[0:n, 0:n]
            self.grids[stride] = np.stack([xs.ravel(), ys.ravel()], 1).astype(np.float32)

    def _run(self, patch):
        """patch: BGR uint8, at most 640x640. Returns detections in patch coordinates."""
        h, w = patch.shape[:2]
        canvas = np.zeros((self.IN, self.IN, 3), np.float32)
        canvas[:h, :w] = patch
        outs = self.sess.run(None, {self.name: canvas.transpose(2, 0, 1)[None]})
        dets = []
        for i, stride in enumerate((8, 16, 32)):
            cls, obj, box, kps = outs[i][0, :, 0], outs[3 + i][0, :, 0], outs[6 + i][0], outs[9 + i][0]
            score = np.sqrt(np.clip(cls, 0, 1) * np.clip(obj, 0, 1))
            keep = score >= self.score
            if not keep.any():
                continue
            g, box, kps, score = self.grids[stride][keep], box[keep], kps[keep], score[keep]
            cxy = (g + box[:, :2]) * stride
            wh = np.exp(box[:, 2:4]) * stride
            pts = (kps.reshape(-1, 5, 2) + g[:, None, :]) * stride
            dets.append(np.hstack([cxy - wh / 2, wh, pts.reshape(-1, 10), score[:, None]]))
        return np.vstack(dets) if dets else np.zeros((0, 15), np.float32)

    def detect(self, img):
        H, W = img.shape[:2]
        found = []
        # whole image, shrunk to fit
        k = min(1.0, self.IN / max(H, W))
        small = cv2.resize(img, (max(1, round(W * k)), max(1, round(H * k))), interpolation=cv2.INTER_AREA) if k < 1 else img
        d = self._run(small)
        d[:, :14] /= k
        found.append(d)
        # overlapping tiles at full resolution
        if max(H, W) > self.IN:
            step = self.IN - 160
            ys = sorted(set(list(range(0, max(H - self.IN, 0) + 1, step)) + [max(H - self.IN, 0)]))
            xs = sorted(set(list(range(0, max(W - self.IN, 0) + 1, step)) + [max(W - self.IN, 0)]))
            for y in ys:
                for x in xs:
                    d = self._run(img[y:y + self.IN, x:x + self.IN])
                    d[:, 0] += x; d[:, 1] += y
                    d[:, 4:14:2] += x; d[:, 5:14:2] += y
                    found.append(d)
        d = np.vstack(found)
        if not len(d):
            return d
        # non-maximum suppression
        order = d[:, 14].argsort()[::-1]
        d = d[order]
        x1, y1 = d[:, 0], d[:, 1]
        x2, y2 = x1 + d[:, 2], y1 + d[:, 3]
        area = d[:, 2] * d[:, 3]
        keep, alive = [], np.ones(len(d), bool)
        for i in range(len(d)):
            if not alive[i]:
                continue
            keep.append(i)
            iw = np.clip(np.minimum(x2[i], x2) - np.maximum(x1[i], x1), 0, None)
            ih = np.clip(np.minimum(y2[i], y2) - np.maximum(y1[i], y1), 0, None)
            inter = iw * ih
            # IoU, plus "mostly inside a bigger kept box" (tile-edge partial detections)
            overlap = np.maximum(inter / (area[i] + area - inter + 1e-6), inter / (np.minimum(area[i], area) + 1e-6) * 0.5)
            alive &= overlap <= self.nms
        return d[keep]


def feather_mask():
    m = np.zeros((SIZE, SIZE), np.float32)
    pad = 28
    m[pad:SIZE - pad, pad:SIZE - pad] = 1.0
    return cv2.GaussianBlur(m, (0, 0), sigmaX=14)


def restore_face(sess, crop_bgr, strength):
    x = crop_bgr[:, :, ::-1].astype(np.float32) / 255.0
    x = (x - 0.5) / 0.5
    x = np.ascontiguousarray(x.transpose(2, 0, 1)[None])
    out = sess.run(None, {sess.get_inputs()[0].name: x})[0][0]
    out = np.clip(out, -1, 1)
    out = ((out + 1) / 2).transpose(1, 2, 0)[:, :, ::-1] * 255.0
    if strength < 1.0:
        out = strength * out + (1.0 - strength) * crop_bgr.astype(np.float32)
    return out


def process(sess, detector, mask512, orig_path, up_path, strength):
    orig = imread(orig_path, cv2.IMREAD_COLOR | cv2.IMREAD_IGNORE_ORIENTATION)
    up_raw = imread(up_path, cv2.IMREAD_UNCHANGED)
    if orig is None or up_raw is None:
        print(f"  ! could not read {orig_path} / {up_path}")
        return 0, 0
    up, alpha = to_bgr(up_raw)
    H, W = up.shape[:2]
    s = W / orig.shape[1]                      # Real-ESRGAN scale (4)

    # --- detect on a size-capped copy of the upscaled image
    d = min(1.0, DETECT_MAX_SIDE / max(H, W))
    det_img = cv2.resize(up, (round(W * d), round(H * d)), interpolation=cv2.INTER_AREA) if d < 1 else up
    faces = detector.detect(det_img)
    if not len(faces):
        return 0, 0

    restored = skipped = 0
    out = up.astype(np.float32)
    for f in faces:
        lm_up = f[4:14].reshape(5, 2) / d                  # landmarks in upscaled coords
        lm_orig = (lm_up - (s - 1) / 2) / s                 # pixel-centre aware mapping back
        face_w_orig = f[2] / d / s
        M, _ = cv2.estimateAffinePartial2D(lm_orig, TEMPLATE, method=cv2.LMEDS)
        if M is None or face_w_orig < MIN_FACE_ORIG_PX:
            skipped += 1
            continue
        # template->upscaled transform
        Minv = cv2.invertAffineTransform(M) * s
        Minv[:, 2] += (s - 1) / 2
        if np.sqrt(abs(np.linalg.det(Minv[:, :2]))) > MAX_TEMPLATE_UPSCALE:
            skipped += 1                                    # face already high-res; leave it
            continue

        crop = cv2.warpAffine(orig, M, (SIZE, SIZE), flags=cv2.INTER_CUBIC,
                              borderMode=cv2.BORDER_CONSTANT, borderValue=(135, 133, 132))
        face = restore_face(sess, crop, strength)

        # paste back only inside the face's bounding box (keeps memory low on huge images)
        corners = np.array([[0, 0, 1], [SIZE, 0, 1], [0, SIZE, 1], [SIZE, SIZE, 1]], np.float32) @ Minv.T
        x0, y0 = np.floor(corners.min(0)).astype(int)
        x1, y1 = np.ceil(corners.max(0)).astype(int)
        x0, y0, x1, y1 = max(x0, 0), max(y0, 0), min(x1, W), min(y1, H)
        if x1 <= x0 or y1 <= y0:
            skipped += 1
            continue
        Mroi = Minv.copy()
        Mroi[:, 2] -= (x0, y0)
        size = (x1 - x0, y1 - y0)
        face_w = cv2.warpAffine(face, Mroi, size, flags=cv2.INTER_LINEAR)
        m = cv2.warpAffine(mask512, Mroi, size, flags=cv2.INTER_LINEAR)[:, :, None]
        roi = out[y0:y1, x0:x1]
        out[y0:y1, x0:x1] = roi * (1 - m) + face_w * m
        restored += 1

    if restored:
        result = np.clip(out + 0.5, 0, 255).astype(np.uint8)
        if alpha is not None:
            result = np.dstack([result, alpha])
        imwrite_png(up_path, result)
    return restored, skipped


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--list", required=True, help="file of 'original<TAB>upscaled' lines")
    ap.add_argument("--strength", type=float, default=0.8, help="0..1, how much of the restored face to use")
    a = ap.parse_args()

    for p in (GFPGAN, YUNET):
        if not os.path.exists(p):
            sys.exit(f"Missing model: {p}")

    with open(a.list, encoding="utf-8-sig") as fh:
        jobs = [ln.rstrip("\r\n").split("\t") for ln in fh if ln.strip()]

    t = time.time()
    sess = make_session()
    print(f"Face restore: GFPGAN v1.4 on {sess.get_providers()[0]}, strength {a.strength}")
    detector = YuNet(YUNET)
    mask = feather_mask()

    total = 0
    for i, (orig, up) in enumerate(jobs, 1):
        r, sk = process(sess, detector, mask, orig, up, a.strength)
        total += r
        note = f", {sk} skipped (too small or already sharp)" if sk else ""
        print(f"  [{i}/{len(jobs)}] {r} face(s) restored{note}")
    print(f"Face restore done: {total} face(s) in {time.time() - t:.1f}s")


if __name__ == "__main__":
    main()
