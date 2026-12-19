#!/usr/bin/env python3
"""Static regression checks for the embedded viewer's session and key bindings."""
from pathlib import Path
import ast
import unittest

APP_PATH = Path(__file__).resolve().parents[2] / "desktop" / "app.py"
SOURCE = APP_PATH.read_text(encoding="utf-8")
TREE = ast.parse(SOURCE)


def method_source(class_name: str, method_name: str) -> str:
    for node in TREE.body:
        if isinstance(node, ast.ClassDef) and node.name == class_name:
            for member in node.body:
                if isinstance(member, (ast.FunctionDef, ast.AsyncFunctionDef)) and member.name == method_name:
                    return ast.get_source_segment(SOURCE, member) or ""
    raise AssertionError(f"missing {class_name}.{method_name}")


class ViewerSessionRegressionTest(unittest.TestCase):
    def test_single_key_dispatch_owns_fullscreen_and_escape(self):
        opener = method_source("BLinkDesktop", "open_phone_viewer")
        key_handler = method_source("BLinkDesktop", "_viewer_key_press")
        self.assertIn('window.bind("<KeyPress>", self._viewer_key_press)', opener)
        self.assertNotIn('window.bind("<F11>"', opener)
        self.assertNotIn('window.bind("<Escape>"', opener)
        self.assertIn('event.keysym == "F11"', key_handler)
        self.assertIn('event.keysym == "Escape"', key_handler)
        self.assertIn('self._set_viewer_fullscreen(False)', key_handler)
        self.assertIn('self._send_system(SYSTEM_BACK)', key_handler)

    def test_new_video_generation_clears_previous_preview(self):
        starter = method_source("BLinkDesktop", "start_video_receiver")
        self.assertIn("self.video_session_generation += 1", starter)
        self.assertIn("video_generation = self.video_session_generation", starter)
        self.assertIn("self._clear_viewer_frame()", starter)
        self.assertIn("args=(decoder, video_generation)", starter)

    def test_late_frames_are_tagged_and_filtered(self):
        reader = method_source("BLinkDesktop", "_read_decoded_frames")
        renderer = method_source("BLinkDesktop", "_render_viewer_frame")
        self.assertIn("(generation, frame)", reader)
        self.assertIn("frame_generation != self.video_session_generation", renderer)
        self.assertIn("frame.close()", renderer)


if __name__ == "__main__":
    unittest.main(verbosity=2)
