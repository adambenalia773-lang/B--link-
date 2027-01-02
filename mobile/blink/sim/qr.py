"""Render the app's QR text, distort it like a camera would, and decode it.
Needs: pip install qrcode opencv-python-headless"""
import json, sys
import cv2, numpy as np, qrcode

text = sys.argv[1]
img = np.array(qrcode.make(text).convert('L'))
n = img.shape[0]
quad = lambda p: np.float32(p)
tilt = cv2.getPerspectiveTransform(quad([[0, 0], [n, 0], [n, n], [0, n]]), quad([[n*.12, n*.08], [n*.9, 0], [n, n], [0, n*.9]]))
rng = np.random.default_rng(1)
cases = {
    'clean': img,
    'rotated': cv2.warpAffine(img, cv2.getRotationMatrix2D((n/2, n/2), 25, .7), (n, n), borderValue=255),
    'tilted': cv2.warpPerspective(img, tilt, (n, n), borderValue=255),
    'blur': cv2.GaussianBlur(img, (9, 9), 0),
    'dim': (img * .25 + 20).astype(np.uint8),
    'noise': np.clip(img + rng.normal(0, 40, img.shape), 0, 255).astype(np.uint8),
}
read = {k: cv2.QRCodeDetector().detectAndDecode(v)[0] for k, v in cases.items()}
good = [k for k, t in read.items() if t == text]
print(json.dumps({'text': text if good else '', 'ok': len(good), 'total': len(cases),
                  'failed': [k for k in cases if k not in good]}))
