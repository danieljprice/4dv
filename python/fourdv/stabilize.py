"""Stabilise handheld clips: warp every frame onto one reference frame of the same camera.

Background features are tracked from frame to frame (Lucas-Kanade optical flow,
the person's region excluded), each step is fitted with a homography (a
handheld phone mostly rotates, which a homography models exactly), and the
steps are chained to map every frame onto the reference (middle) frame.
"""
import numpy as np


def frame_homographies(frames, exclude=None, max_corners=800):
    """3x3 matrices mapping each frame onto frames[len // 2].

    frames  -- sequence of RGB uint8 images from one camera
    exclude -- optional per-frame boxes (x0, y0, x1, y1) to ignore (the person)
    """
    import cv2
    grey = [cv2.cvtColor(f, cv2.COLOR_RGB2GRAY) for f in frames]
    h, w = grey[0].shape
    steps = [np.eye(3)]                       # steps[i]: frame i -> frame i-1
    for i in range(1, len(grey)):
        mask = np.full((h, w), 255, np.uint8)
        if exclude is not None:
            x0, y0, x1, y1 = (int(v) for v in exclude[i - 1])
            mask[max(y0, 0):y1, max(x0, 0):x1] = 0
        p0 = cv2.goodFeaturesToTrack(grey[i - 1], max_corners, 0.005, 8, mask=mask)
        if p0 is None or len(p0) < 12:
            steps.append(np.eye(3))
            continue
        p1, ok, _ = cv2.calcOpticalFlowPyrLK(grey[i - 1], grey[i], p0, None, winSize=(21, 21),
                                             maxLevel=4)
        good = ok.ravel() == 1
        hom, inliers = cv2.findHomography(p1[good], p0[good], cv2.RANSAC, 2.0)
        steps.append(hom if hom is not None and inliers.sum() >= 10 else np.eye(3))
    # chain: to_first[i] maps frame i onto frame 0
    to_first = [np.eye(3)]
    for s in steps[1:]:
        to_first.append(to_first[-1] @ s)
    ref = len(frames) // 2
    to_ref = np.linalg.inv(to_first[ref])
    return [to_ref @ m for m in to_first]


def stabilise(frame, hom):
    """Warp a frame onto the reference view (areas it doesn't cover become black)."""
    import cv2
    h, w = frame.shape[:2]
    return cv2.warpPerspective(frame, hom, (w, h), flags=cv2.INTER_LINEAR)


def keep_fraction(warps, size):
    """Largest scale s such that the centred box of s * size is covered by every warped frame."""
    import cv2
    w, h = size
    corners = np.float32([[0, 0], [w, 0], [w, h], [0, h]])
    polys = [cv2.perspectiveTransform(corners[None], m)[0].reshape(-1, 1, 2) for m in warps]

    def covered(s):
        bw, bh = w * s, h * s
        box = [((w - bw) / 2, (h - bh) / 2), ((w + bw) / 2, (h - bh) / 2),
               ((w + bw) / 2, (h + bh) / 2), ((w - bw) / 2, (h + bh) / 2)]
        return all(cv2.pointPolygonTest(p, c, False) >= 0 for p in polys for c in box)

    lo, hi = 0.0, 1.0
    for _ in range(16):
        mid = (lo + hi) / 2
        lo, hi = (mid, hi) if covered(mid) else (lo, mid)
    return lo


def smoothed(homs, sigma):
    """Homographies low-pass filtered over time (Gaussian, sigma in frames)."""
    from scipy.ndimage import gaussian_filter1d
    stack = np.stack([m / m[2, 2] for m in homs])
    return list(gaussian_filter1d(stack, sigma, axis=0, mode="nearest"))


def stabilising_warps(homs, size, min_keep=0.85, sigmas=(60, 30, 15, 8, 4)):
    """Per-frame warps that steady a clip, including the zoom that hides the borders.

    Holds the view completely still (every frame onto the reference) when that keeps at
    least `min_keep` of the frame; otherwise removes only the shake, following the slow
    drift (the longest smoothing time in `sigmas`, frames, that keeps enough).
    Returns (warps, description).
    """
    w, h = size
    candidates = [("still", list(homs))]
    for sigma in sigmas:
        path = smoothed(homs, sigma)
        candidates.append((f"shake removed ({sigma} frame smoothing)",
                           [np.linalg.inv(p) @ m for p, m in zip(path, homs)]))
    for name, warps in candidates:
        keep = keep_fraction(warps, size)
        if keep >= min_keep or name == candidates[-1][0]:
            break
    zoom = np.array([[1 / keep, 0, w / 2 * (1 - 1 / keep)], [0, 1 / keep, h / 2 * (1 - 1 / keep)], [0, 0, 1]])
    return [zoom @ m for m in warps], f"{name}, keeps {keep * 100:.0f}% of the frame"
