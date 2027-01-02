#!/usr/bin/env python3
"""Run the B-Link network simulation (after `flutter pub get`):
    python sim/run.py                      all scenarios -> sim/report.md
    python sim/run.py --only weak,dip      some scenarios
    python sim/run.py --project ../other   test another copy of the app
Encoder, decoder and Wi-Fi are simulated; this does not replace real devices."""
import argparse, json, os, pathlib, re, shutil, subprocess, sys, tempfile
from urllib.parse import urljoin

HERE = pathlib.Path(__file__).resolve().parent
# name: (settings, max allowed freezes >0.5 s)
S = {
 'ideal': ({'mbps': 40}, 0), 'normal': ({'mbps': 12}, 0), 'weak': ({'mbps': 5}, 0),
 'very_weak': ({'mbps': 2.5}, 2), 'high_delay': ({'mbps': 12, 'delay': 60}, 0),
 'jitter': ({'mbps': 12, 'jitter': 80}, 0),
 'dip': ({'mbps': 20, 'dipAt': 7000, 'dipMs': 6000, 'dipMbps': 2, 'sec': 25}, 2),
 'outage_3s': ({'mbps': 20, 'outAt': 8000, 'outMs': 3000}, 1),
 'decoder_hiccup': ({'mbps': 40, 'rejectAt': 3000}, 1),
 'rotation': ({'mbps': 20, 'rotateAt': 8000}, 1),
 'udp_2pct_loss': ({'mbps': 40, 'udp': 1, 'loss': 0.02}, 1),
}
S['qr_scan'] = ({'mbps': 40, 'sec': 8, 'qr': str(HERE / 'qr.py'), 'py': sys.executable}, 0)
S['game_keys'] = ({'mbps': 40, 'sec': 8, 'game': 1}, 0)
S['game_aim'] = ({'mbps': 40, 'sec': 8, 'game': 2}, 0)
S['file_fast'] = ({'mbps': 100, 'sec': 20, 'fileMb': 20}, 0)
S['file_wifi_weak'] = ({'mbps': 12, 'sec': 25, 'fileMb': 8}, 0)
S['soak'] = ({'mbps': 20, 'sec': 150, 'game': 2, 'fileMb': 30, 'rejectAt': 20000, 'dipAt': 40000, 'dipMs': 8000, 'dipMbps': 3,
             'outAt': 70000, 'outMs': 3000, 'rotateAt': 90000}, 8)

S['file_wifi'] = ({'mbps': 100, 'delay': 10, 'sec': 20, 'fileMb': 40}, 0)

def find(path, pattern, default):
    m = re.search(pattern, path.read_text(encoding='utf-8')) if path.exists() else None
    return int(m.group(1).replace('_', '')) if m else default

def build(project, cfg_path, dart):
    w = pathlib.Path(tempfile.mkdtemp(prefix='blink_sim_'))
    shutil.copytree(project / 'lib', w / 'app' / 'lib')
    shutil.copytree(HERE / 'shim', w / 'flutter' / 'lib')
    lib = w / 'app' / 'lib'
    def patch(f, old, new):
        s = (lib / f).read_text(encoding='utf-8')
        assert old in s, f'cannot patch {f}'
        (lib / f).write_text(s.replace(old, new, 1), encoding='utf-8')
    patch('native/viewer_pipeline.dart', "'dart:ui'", "'package:flutter/ui.dart'")
    patch('blp/udp_video.dart', '_sock.send(d, h, port);', 'if (Random().nextDouble() >= simLoss) _sock.send(d, h, port);')
    patch('blp/udp_video.dart', 'const int udpChunk', 'double simLoss = 0;\nconst int udpChunk')
    cfg = json.loads(cfg_path.read_text(encoding='utf-8'))
    for p in cfg['packages']:
        p['rootUri'] = urljoin(cfg_path.as_uri(), p['rootUri'])
    pk = [p for p in cfg['packages'] if p['name'] not in ('blink', 'flutter')]
    for name, d in (('blink', w / 'app'), ('flutter', w / 'flutter')):
        pk.append({'name': name, 'rootUri': d.as_uri(), 'packageUri': 'lib/', 'languageVersion': '3.5'})
    (w / '.dart_tool').mkdir()
    (w / '.dart_tool' / 'package_config.json').write_text(json.dumps({'configVersion': 2, 'packages': pk}))
    shutil.copy(HERE / 'sim.dart.in', w / 'sim.dart')
    exe = w / ('sim.exe' if os.name == 'nt' else 'sim')
    r = subprocess.run([dart, 'compile', 'exe', 'sim.dart', '-o', str(exe)], cwd=w, capture_output=True, text=True)
    if r.returncode: sys.exit(r.stdout + r.stderr)
    return exe

def main():
    a = argparse.ArgumentParser()
    a.add_argument('--project', default=str(HERE.parent))
    a.add_argument('--packages', default=str(HERE.parent / '.dart_tool' / 'package_config.json'))
    a.add_argument('--only')
    a.add_argument('--out', default=str(HERE / 'report.md'))
    o = a.parse_args()
    dart = os.environ.get('DART') or shutil.which('dart')
    cfg = pathlib.Path(o.packages).resolve()
    if not dart or not cfg.exists(): sys.exit('need dart in PATH and `flutter pub get` first')
    project = pathlib.Path(o.project).resolve()
    kt = project / 'android_overlay' / 'kotlin'
    base = {'gop': find(kt / 'VideoEncoder.kt', r'I_FRAME_INTERVAL, (\d+)', 2),
            'akbps': find(kt / 'AudioCapture.kt', r'BIT_RATE, ([\d_]+)', 128000) // 1000}
    exe = build(project, cfg, dart)
    rows = ['| scenario | ok | link | fps | freezes | worst ms | video ms p50/p95 | touch p95 | audio % | rebuilds | notes |',
            '|---|---|---|---|---|---|---|---|---|---|---|']
    for name in (o.only.split(',') if o.only else S):
        c, allowed = S[name]
        try:
            out = subprocess.run([str(exe), json.dumps({**base, **c})], capture_output=True, text=True, timeout=c.get('sec', 20) + 30).stdout
            r = json.loads(out.split('RESULT ')[1])
            ok = r['alive'] and r['fps'] > 0 and r['freezes'] <= allowed and r['audio'] >= 90 and (name in ('outage_3s', 'dip') or r['lat95'] < 500) and (name != 'game_keys' or r['extra'] == 'fingers 2 stuck 0') and (name != 'game_aim' or r['extra'] == 'fingers 3 stuck 0') and (not name.startswith('file') or r['extra'].startswith('f_done'))
            row = f"| {name} | {'PASS' if ok else 'FAIL'} | {'up' if r['alive'] else 'LOST'} | {r['fps']} | {r['freezes']} | {r['worst']} | {r['lat']}/{r['lat95']} | {r['touch95']} | {r['audio']} | {r['rebuilds']} | {r['extra']} |"
        except Exception as e:
            row = f'| {name} | ERROR {type(e).__name__} | | | | | | | |'
        print(row, flush=True)
        rows.append(row)
    pathlib.Path(o.out).write_text('\n'.join(rows) + '\n', encoding='utf-8')

main()
