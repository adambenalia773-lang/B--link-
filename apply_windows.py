#!/usr/bin/env python3
"""Run from the project root AFTER:
     flutter create . --platforms=android,windows --project-name blink --org com.blink
Copies the B-Link Windows native code into windows/runner and patches the runner.
Safe to run twice."""
import pathlib, re, shutil, sys

root = pathlib.Path('windows/runner')
if not root.is_dir():
    sys.exit('windows/runner not found: run flutter create first (see README)')

for f in ('blink_native.h', 'blink_native.cpp'):
    shutil.copy(pathlib.Path('windows_overlay/runner') / f, root / f)

# --- CMakeLists.txt: add the source and the libraries
cm = root / 'CMakeLists.txt'
t = cm.read_text()
if 'blink_native.cpp' not in t:
    t, n = re.subn(r'("flutter_window\.cpp")', r'\1\n  "blink_native.cpp"', t, count=1)
    if n == 0:
        sys.exit('could not find "flutter_window.cpp" in runner/CMakeLists.txt; add blink_native.cpp by hand')
if 'mfplat' not in t:
    t += '\ntarget_link_libraries(${BINARY_NAME} PRIVATE mfplat mf mfuuid mfreadwrite wmcodecdspuuid d3d11 dxgi strmiids ole32 propsys)\n'
if 'flutter_wrapper_plugin' not in t:
    t += '\ntarget_link_libraries(${BINARY_NAME} PRIVATE flutter_wrapper_plugin)\n'
cm.write_text(t)

# --- flutter_window.cpp: install after plugins, pump on our message
fw = root / 'flutter_window.cpp'
t = fw.read_text()
if 'blink_native.h' not in t:
    t = t.replace('#include "flutter_window.h"', '#include "flutter_window.h"\n#include "blink_native.h"', 1)
if 'BlinkNative::Install' not in t:
    t, n = re.subn(r'(RegisterPlugins\(flutter_controller_->engine\(\)\);)',
                   r'\1\n  BlinkNative::Install(flutter_controller_->engine(), GetHandle());', t, count=1)
    if n == 0:
        sys.exit('could not find RegisterPlugins(...) in flutter_window.cpp; patch by hand (see README)')
if 'WM_BLINK_PUMP' not in t:
    t, n = re.subn(r'(\n\s*)(// Give Flutter, including plugins, an opportunity to handle window messages\.)',
                   r'\1if (message == WM_BLINK_PUMP) {\1  BlinkNative::PumpStatic();\1  return 0;\1}\1\2', t, count=1)
    if n == 0:
        n2 = 0
        t, n2 = re.subn(r'(\n\s*)(if \(flutter_controller_\) \{\s*\n\s*std::optional<LRESULT> result)',
                        r'\1if (message == WM_BLINK_PUMP) {\1  BlinkNative::PumpStatic();\1  return 0;\1}\1\2', t, count=1)
        if n2 == 0:
            sys.exit('could not find MessageHandler anchor in flutter_window.cpp; patch by hand (see README)')
fw.write_text(t)
print('Windows overlay applied.')
