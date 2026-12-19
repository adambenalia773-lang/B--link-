#!/usr/bin/env python3
"""B-Link Nova Desktop 0.9.1-dev.

Tkinter front end for the shared authenticated BLP/Noise C++ transport.
Live screen capture and embedded preview use FFmpeg; pairing is local-network-only.
"""
from __future__ import annotations

import ipaddress
import io
import os
import platform
import queue
import re
import shutil
import socket
import subprocess
import sys
import threading
import time
import tkinter as tk
from pathlib import Path
from tkinter import filedialog, messagebox, ttk

try:
    import arabic_reshaper
    from bidi.algorithm import get_display
    _ARABIC_RESHAPER = arabic_reshaper.ArabicReshaper({
        "delete_harakat": False,
        "support_ligatures": True,
        "shift_harakat_position": True,
    })
    ARABIC_LAYOUT_AVAILABLE = True
except ImportError:
    _ARABIC_RESHAPER = None
    get_display = None
    ARABIC_LAYOUT_AVAILABLE = False


def ui_text(value: str) -> str:
    """Shape Arabic and apply bidi ordering for Tk widgets (which do not do either natively)."""
    if not isinstance(value, str) or not any("\u0600" <= char <= "\u06ff" for char in value):
        return value
    if _ARABIC_RESHAPER is None or get_display is None:
        return value
    try:
        return get_display(_ARABIC_RESHAPER.reshape(value), base_dir="R")
    except (ValueError, TypeError):
        return value

from audio_bridge import AacPlaybackReceiver
from pairing_qr import create_qr_image, pairing_uri

from remote_input import (
    ACTION_CANCEL, ACTION_DOWN, ACTION_MOVE, ACTION_UP,
    KEY_DOWN, KEY_UP, SYSTEM_BACK, SYSTEM_HOME, SYSTEM_RECENTS,
    SYSTEM_NOTIFICATIONS, SYSTEM_QUICK_SETTINGS,
    ControlPipeWriter, encode_key, encode_system, encode_text, encode_touch,
)

APP_VERSION = "0.9.1-dev"
DEFAULT_PORT = 47000
SERVICE_TYPE = "_blink._udp.local."
BG = "#080f1d"
PANEL = "#101d31"
PANEL_ALT = "#172840"
TEXT = "#f4f7ff"
MUTED = "#9aabc2"
ACCENT = "#16b9d4"
ACCENT_DARK = "#087f9b"
VIOLET = "#855cf5"
SUCCESS = "#32c995"
DANGER = "#df6477"


def write_all(pipe, payload: bytes) -> int:
    """Write every byte to an unbuffered pipe, handling legal short writes."""
    view = memoryview(payload)
    offset = 0
    while offset < len(view):
        written = pipe.write(view[offset:])
        if written is None or written <= 0:
            raise BrokenPipeError("pipe closed before the complete H.264 chunk was written")
        offset += written
    return offset


_ENCODER_CACHE: dict[tuple[str, str], list[str] | None] = {}


def hardware_h264_candidates(system: str) -> list[tuple[str, list[str]]]:
    """Low-latency option sets for each platform's hardware H.264 encoders (best first)."""
    if system == "Windows":
        return [
            ("h264_nvenc", ["-c:v", "h264_nvenc", "-preset", "p1", "-tune", "ll", "-rc", "cbr", "-bf", "0"]),
            ("h264_qsv", ["-c:v", "h264_qsv", "-preset", "veryfast", "-look_ahead", "0", "-bf", "0"]),
            ("h264_amf", ["-c:v", "h264_amf", "-usage", "ultralowlatency", "-quality", "speed", "-bf", "0"]),
        ]
    if system == "Darwin":
        return [("h264_videotoolbox", ["-c:v", "h264_videotoolbox", "-realtime", "1", "-allow_sw", "0"])]
    return [
        ("h264_nvenc", ["-c:v", "h264_nvenc", "-preset", "p1", "-tune", "ll", "-rc", "cbr", "-bf", "0"]),
        ("h264_qsv", ["-c:v", "h264_qsv", "-preset", "veryfast", "-look_ahead", "0", "-bf", "0"]),
    ]


def pick_hardware_h264(ffmpeg: str, system: str) -> list[str] | None:
    """Return encoder options for the first hardware encoder that really encodes, else None.

    Listing an encoder in `ffmpeg -encoders` is not enough (no GPU, missing driver), so every
    candidate must encode a few synthetic frames before it is used. Result is cached per process.
    """
    key = (ffmpeg or "", system)
    if key in _ENCODER_CACHE:
        return _ENCODER_CACHE[key]
    chosen: list[str] | None = None
    try:
        listing = subprocess.run([ffmpeg, "-hide_banner", "-encoders"], capture_output=True, text=True, timeout=8).stdout
    except Exception:
        listing = ""
    for name, options in hardware_h264_candidates(system):
        if name not in listing:
            continue
        probe = [ffmpeg, "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30",
                 "-frames:v", "5", "-pix_fmt", "yuv420p", *options, "-f", "null", "-"]
        try:
            if subprocess.run(probe, capture_output=True, timeout=12).returncode == 0:
                chosen = options
                break
        except Exception:
            continue
    _ENCODER_CACHE[key] = chosen
    return chosen


def private_ipv4() -> str | None:
    """Return the source IPv4 address selected for the local LAN route."""
    candidates: list[str] = []
    try:
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            probe.connect(("192.0.2.1", 9))
            candidates.append(probe.getsockname()[0])
        finally:
            probe.close()
    except OSError:
        pass
    try:
        candidates.extend(socket.gethostbyname_ex(socket.gethostname())[2])
    except OSError:
        pass
    for candidate in candidates:
        try:
            address = ipaddress.ip_address(candidate)
            if isinstance(address, ipaddress.IPv4Address) and (
                address in ipaddress.ip_network("10.0.0.0/8")
                or address in ipaddress.ip_network("172.16.0.0/12")
                or address in ipaddress.ip_network("192.168.0.0/16")
            ):
                return str(address)
        except ValueError:
            continue
    return None


def find_binary(name: str) -> str | None:
    return shutil.which(name)


class MdnsBridge:
    """Optional cross-platform DNS-SD browser/advertiser using zeroconf."""

    def __init__(self, event_queue: queue.Queue):
        self.events = event_queue
        self.zeroconf = None
        self.browser = None
        self.info = None
        self.listener = None
        self.generation = 0
        self.available = False
        try:
            from zeroconf import IPVersion, ServiceBrowser, Zeroconf
            self.IPVersion = IPVersion
            self.ServiceBrowser = ServiceBrowser
            self.Zeroconf = Zeroconf
            self.zeroconf = Zeroconf(ip_version=IPVersion.All)
            self.available = True
        except Exception:
            self.events.put(("log", "مكتبة zeroconf غير مثبتة؛ سيظل الاتصال عبر QR وIP متاحاً."))

    def advertise(self, port: int, host: str) -> bool:
        if not self.available or not self.zeroconf:
            return False
        try:
            self.unadvertise()
            from zeroconf import ServiceInfo
            hostname = re.sub(r"[^A-Za-z0-9-]", "-", socket.gethostname())[:32] or "Computer"
            name = f"B-Link-PC-{hostname}.{SERVICE_TYPE}"
            self.info = ServiceInfo(
                SERVICE_TYPE,
                name,
                addresses=[socket.inet_aton(host)],
                port=port,
                properties={b"version": b"1", b"platform": platform.system().encode("ascii", "ignore")[:24]},
                server=f"{hostname.lower()}.local.",
            )
            self.zeroconf.register_service(self.info, allow_name_change=True)
            self.events.put(("log", f"اكتشاف B-Link نشط على {host}:{port}"))
            return True
        except Exception as exc:
            self.events.put(("log", f"تعذر إعلان الجهاز عبر mDNS: {exc}"))
            return False

    def unadvertise(self):
        if self.zeroconf and self.info:
            try:
                self.zeroconf.unregister_service(self.info)
            except Exception:
                pass
        self.info = None

    def start_browse(self, restart: bool = False):
        if not self.available or not self.zeroconf:
            return
        if self.browser and not restart:
            return
        self.generation += 1
        generation = self.generation
        if self.browser and restart:
            try:
                self.browser.cancel()
            except Exception:
                pass
            self.browser = None
        bridge = self

        class Listener:
            def add_service(self, zc, service_type, name):
                self.resolve(zc, service_type, name)

            def update_service(self, zc, service_type, name):
                self.resolve(zc, service_type, name)

            def resolve(self, zc, service_type, name):
                try:
                    info = zc.get_service_info(service_type, name, timeout=1800)
                    # A lookup may complete after a refresh or service-loss event.
                    # Never resurrect a stale device from an older browser generation.
                    if generation != bridge.generation or not bridge.browser or not info:
                        return
                    addresses = info.parsed_addresses()
                    address = next((a for a in addresses if a and ":" not in a), None)
                    if not address or not info.port:
                        return
                    label = name.split(".")[0]
                    props = {k.decode("utf-8", "ignore"): v.decode("utf-8", "ignore")
                             for k, v in (info.properties or {}).items()}
                    bridge.events.put(("device", {"name": label, "host": address,
                                                   "port": info.port, "platform": props.get("platform", "")}))
                except Exception as exc:
                    bridge.events.put(("log", f"فشل حل جهاز مكتشف: {exc}"))

            def remove_service(self, zc, service_type, name):
                if generation == bridge.generation:
                    bridge.events.put(("device_lost", name.split(".")[0]))

        try:
            self.listener = Listener()
            self.browser = self.ServiceBrowser(self.zeroconf, SERVICE_TYPE, self.listener)
            self.events.put(("log", "يبحث B-Link عن أجهزة Android والحاسوب على الشبكة المحلية…"))
        except Exception as exc:
            self.events.put(("log", f"تعذر بدء اكتشاف الأجهزة: {exc}"))

    def close(self):
        self.generation += 1
        if self.zeroconf:
            try:
                if self.browser:
                    self.browser.cancel()
                if self.info:
                    self.zeroconf.unregister_service(self.info)
                self.zeroconf.close()
            except Exception:
                pass
        self.browser = self.info = self.zeroconf = None


class BLinkDesktop:
    def __init__(self, root: tk.Tk):
        self.root = root
        self.events: queue.Queue = queue.Queue()
        self.mdns = MdnsBridge(self.events)
        self.devices: dict[str, dict] = {}
        self.active_processes: dict[str, subprocess.Popen] = {}
        self.player: subprocess.Popen | None = None  # FFmpeg H.264 -> MJPEG low-latency decoder
        self.audio_receiver: AacPlaybackReceiver | None = None
        self.receiver_host: str | None = None
        self.video_file = None
        self.receive_thread: threading.Thread | None = None
        self.decode_thread: threading.Thread | None = None
        self.frame_queue: queue.Queue = queue.Queue(maxsize=1)
        self.video_session_generation = 0
        self.viewer_window = None
        self.viewer_toolbar = None
        self.viewer_canvas = None
        self.viewer_photo = None
        self.viewer_current_frame = None
        self.viewer_image_box = None
        self.viewer_render_after = None
        self.viewer_frame_generation = 0
        self.viewer_rendered_generation = -1
        self.viewer_rendered_size = None
        self.viewer_is_fullscreen = False
        self.control_writer: ControlPipeWriter | None = None
        self.touch_sequence = 0
        self.keyboard_sequence = 0
        self.mouse_gesture_started = 0.0
        self.last_mouse_move = 0.0
        self.mouse_down = False
        self.remote_modifiers = set()
        self.code_expiry = 0
        self.pairing_display = None
        self._qr_timer_after = None
        self.last_qr_image = None
        self.brand_photo = None
        self.log_expanded = False
        self._build_ui()
        self.mdns.start_browse()
        self._poll_events()
        self.root.protocol("WM_DELETE_WINDOW", self.close)

    def _make_scrollable_page(self, parent):
        """Create a tab page whose content remains reachable on small displays."""
        shell = tk.Frame(parent, bg=BG)
        canvas = tk.Canvas(shell, bg=BG, highlightthickness=0, borderwidth=0)
        scrollbar = ttk.Scrollbar(shell, orient="vertical", command=canvas.yview)
        canvas.configure(yscrollcommand=scrollbar.set)
        content = tk.Frame(canvas, bg=BG)
        window_id = canvas.create_window((0, 0), window=content, anchor="nw")

        def update_region(_event=None):
            canvas.configure(scrollregion=canvas.bbox("all"))

        def fit_width(event):
            canvas.itemconfigure(window_id, width=max(1, event.width))

        def wheel(event):
            # Embedded Tk widgets receive pointer events instead of the canvas.
            # Walk their parent chain so the page still scrolls over labels/buttons.
            target = self.root.winfo_containing(event.x_root, event.y_root)
            while target is not None:
                if target is canvas:
                    if getattr(event, "num", None) == 4:
                        canvas.yview_scroll(-3, "units")
                    elif getattr(event, "num", None) == 5:
                        canvas.yview_scroll(3, "units")
                    elif getattr(event, "delta", 0):
                        units = max(1, min(5, abs(int(event.delta / 120))))
                        canvas.yview_scroll(-units if event.delta > 0 else units, "units")
                    return "break"
                target = getattr(target, "master", None)
            return None

        content.bind("<Configure>", update_region)
        canvas.bind("<Configure>", fit_width)
        # Install once per page; only the canvas containing the pointer handles the event.
        self.root.bind_all("<MouseWheel>", wheel, add="+")
        self.root.bind_all("<Button-4>", wheel, add="+")
        self.root.bind_all("<Button-5>", wheel, add="+")
        canvas.pack(side="left", fill="both", expand=True)
        scrollbar.pack(side="right", fill="y")
        return shell, content

    def _build_ui(self):
        self.root.title(f"B-Link Nova · Desktop  |  {APP_VERSION}")
        self.root.geometry("1080x760")
        self.root.minsize(820, 580)
        self.root.configure(bg=BG)
        self.root.option_add("*tearOff", False)
        style = ttk.Style()
        try:
            style.theme_use("clam")
        except tk.TclError:
            pass
        style.configure("TNotebook", background=BG, borderwidth=0, tabmargins=(2, 4, 2, 0))
        style.configure("TNotebook.Tab", background=PANEL_ALT, foreground=TEXT, padding=(18, 11),
                        font=("Segoe UI", 10, "bold"))
        style.map("TNotebook.Tab", background=[("selected", ACCENT_DARK)], foreground=[("selected", "#ffffff")])
        style.configure("TCombobox", fieldbackground=PANEL_ALT, background=PANEL_ALT, foreground=TEXT,
                        arrowcolor=TEXT, padding=5)
        style.configure("TEntry", fieldbackground=PANEL_ALT, foreground=TEXT)
        style.configure("Vertical.TScrollbar", background=PANEL_ALT, troughcolor=BG, bordercolor=BG,
                        arrowcolor=MUTED)

        header = tk.Frame(self.root, bg=PANEL, highlightthickness=1, highlightbackground="#203650")
        header.pack(fill="x", padx=20, pady=(16, 10))
        brand_path = Path(__file__).resolve().parent / "assets" / "b-link-nova-mark.png"
        try:
            source_image = tk.PhotoImage(file=str(brand_path))
            factor = max(1, round(source_image.width() / 58))
            self.brand_photo = source_image.subsample(factor, factor)
            self.root.iconphoto(True, self.brand_photo)
            if sys.platform == "win32":
                self.root.iconbitmap(default=str(brand_path.with_suffix(".ico")))
            tk.Label(header, image=self.brand_photo, bg=PANEL).pack(side="left", padx=(14, 10), pady=9)
        except (tk.TclError, OSError) as exc:
            self.log_startup_error = f"تعذر تحميل شعار التطبيق: {exc}"
            tk.Label(header, text="B", bg=ACCENT_DARK, fg="white", font=("Segoe UI", 22, "bold"),
                     width=2, height=1).pack(side="left", padx=(14, 10), pady=9)

        title_area = tk.Frame(header, bg=PANEL)
        title_area.pack(side="left", padx=(0, 12), pady=9)
        tk.Label(title_area, text="B-LINK NOVA", bg=PANEL, fg=TEXT,
                 font=("Segoe UI", 20, "bold")).pack(anchor="w")
        tk.Label(title_area, text=ui_text("اتصال خاص ومشفّر بين الهاتف والحاسوب"), bg=PANEL, fg=MUTED,
                 font=("Segoe UI", 9)).pack(anchor="w", pady=(1, 0))
        tk.Label(title_area, text=f"DESKTOP  ·  {APP_VERSION}", bg=PANEL, fg="#74d9e8",
                 font=("Segoe UI", 8, "bold")).pack(anchor="w", pady=(3, 0))
        self.header_status = tk.Label(header, text=ui_text("● غير متصل"), bg=PANEL, fg=MUTED,
                                      font=("Segoe UI", 10, "bold"), padx=12)
        self.header_status.pack(side="right", padx=10)

        quick_bar = tk.Frame(self.root, bg=BG)
        quick_bar.pack(fill="x", padx=22, pady=(0, 8))
        tk.Label(quick_bar, text=ui_text("ابدأ بسرعة"), bg=BG, fg=MUTED,
                 font=("Segoe UI", 9, "bold")).pack(side="left", padx=(0, 10))
        self._button(quick_bar, "استقبال شاشة الهاتف", self._quick_start_receive, SUCCESS).pack(side="left", padx=3)
        self._button(quick_bar, "الأجهزة القريبة", self._quick_open_devices, PANEL_ALT).pack(side="left", padx=3)
        self._button(quick_bar, "نقل الملفات", self._quick_open_files, PANEL_ALT).pack(side="left", padx=3)

        self.tabs = ttk.Notebook(self.root)
        self.tabs.pack(fill="both", expand=True, padx=20, pady=(0, 8))
        self.screen_tab_shell, self.screen_tab = self._make_scrollable_page(self.tabs)
        self.files_tab_shell, self.files_tab = self._make_scrollable_page(self.tabs)
        self.devices_tab_shell, self.devices_tab = self._make_scrollable_page(self.tabs)
        self.help_tab_shell, self.help_tab = self._make_scrollable_page(self.tabs)
        self.tabs.add(self.screen_tab_shell, text=ui_text("مشاركة الشاشة"))
        self.tabs.add(self.files_tab_shell, text=ui_text("نقل الملفات"))
        self.tabs.add(self.devices_tab_shell, text=ui_text("الأجهزة"))
        self.tabs.add(self.help_tab_shell, text=ui_text("المساعدة والإعدادات"))
        self._build_screen_tab()
        self._build_files_tab()
        self._build_devices_tab()
        self._build_help_tab()

        self.log_frame = tk.Frame(self.root, bg=PANEL, highlightthickness=1, highlightbackground="#203650")
        self.log_frame.pack(fill="x", padx=20, pady=(0, 14))
        log_header = tk.Frame(self.log_frame, bg=PANEL)
        log_header.pack(fill="x", padx=10, pady=6)
        tk.Label(log_header, text=ui_text("تشخيص الاتصال"), bg=PANEL, fg=MUTED,
                 font=("Segoe UI", 9, "bold")).pack(side="left")
        self.log_toggle = tk.Button(log_header, text=ui_text("عرض السجل  +"), command=self._toggle_log_view,
                                    bg=PANEL_ALT, fg=TEXT, activebackground=ACCENT_DARK,
                                    activeforeground="white", relief="flat", bd=0, padx=10, pady=4,
                                    font=("Segoe UI", 8, "bold"), cursor="hand2")
        self.log_toggle.pack(side="right")
        self.log_body = tk.Frame(self.log_frame, bg=PANEL)
        tk.Label(self.log_body, text=ui_text("آخر رسائل الاتصال والأخطاء"), bg=PANEL, fg=MUTED,
                 font=("Segoe UI", 8)).pack(anchor="w", padx=12, pady=(1, 3))
        self.log_text = tk.Text(self.log_body, height=5, bg="#07111f", fg="#c5d5e8", relief="flat",
                                insertbackground=TEXT, font=("Consolas", 9), state="disabled", wrap="word")
        self.log_text.pack(fill="x", padx=10, pady=(0, 9))
        self.log("مرحباً بك في B-Link Nova. وصّل الهاتف والحاسوب بالشبكة نفسها للبدء.")
        if not ARABIC_LAYOUT_AVAILABLE:
            self.log("Arabic shaping packages are missing; install desktop/requirements.txt for correct Arabic text layout.")
        if hasattr(self, "log_startup_error"):
            self.log(self.log_startup_error)

    def _toggle_log_view(self):
        if self.log_expanded:
            self.log_body.pack_forget()
            self.log_toggle.configure(text=ui_text("عرض السجل  +"))
            self.log_expanded = False
        else:
            self.log_body.pack(fill="x")
            self.log_toggle.configure(text=ui_text("إخفاء السجل  −"))
            self.log_expanded = True
            self.log_text.see("end")

    def _quick_start_receive(self):
        self.tabs.select(self.screen_tab_shell)
        self.start_video_receiver()

    def _quick_open_devices(self):
        self.tabs.select(self.devices_tab_shell)
        self.refresh_devices()

    def _quick_open_files(self):
        self.tabs.select(self.files_tab_shell)

    def _card(self, parent, title: str, subtitle: str | None = None):
        card = tk.Frame(parent, bg=PANEL, highlightthickness=1, highlightbackground="#20334d")
        card.pack(fill="x", padx=14, pady=8)
        tk.Label(card, text=ui_text(title), bg=PANEL, fg=TEXT, font=("Segoe UI", 12, "bold")).pack(
            anchor="w", padx=14, pady=(12, 2))
        if subtitle:
            tk.Label(card, text=ui_text(subtitle), bg=PANEL, fg=MUTED, font=("Segoe UI", 9),
                     justify="left", wraplength=820).pack(anchor="w", padx=14, pady=(0, 10))
        return card

    def _entry(self, parent, label, default="", width=24, show=None):
        wrap = tk.Frame(parent, bg=PANEL)
        tk.Label(wrap, text=ui_text(label), bg=PANEL, fg=MUTED, font=("Segoe UI", 9)).pack(anchor="w")
        value = tk.StringVar(value=default)
        field = tk.Entry(wrap, textvariable=value, width=width, show=show, bg=PANEL_ALT, fg=TEXT,
                         insertbackground=TEXT, relief="flat", font=("Consolas", 11))
        field.pack(fill="x", ipady=7, pady=(4, 0))
        return wrap, value

    def _button(self, parent, text, command, color=ACCENT, width=None):
        return tk.Button(parent, text=ui_text(text), command=command, bg=color, fg="white", activebackground=color,
                         activeforeground="white", relief="flat", bd=0, padx=16, pady=9,
                         font=("Segoe UI", 10, "bold"), cursor="hand2", width=width)

    def _build_screen_tab(self):
        intro = tk.Frame(self.screen_tab, bg=BG)
        intro.pack(fill="x", padx=14, pady=(8, 0))
        tk.Label(intro, text=ui_text("شارك الشاشة في الاتجاهين"), bg=BG, fg=TEXT,
                 font=("Segoe UI", 18, "bold")).pack(anchor="w")
        tk.Label(intro, text=ui_text("الهاتف ↔ الحاسوب عبر شبكة محلية، دون خادم وسيط."), bg=BG, fg=MUTED,
                 font=("Segoe UI", 10)).pack(anchor="w", pady=(2, 6))

        receive = self._card(self.screen_tab, "استقبال شاشة الهاتف على الحاسوب",
                             "يعرض الحاسوب رمز QR مؤقتاً. امسحه من تطبيق B-Link Nova على الهاتف لبدء جلسة مشفّرة.")
        row = tk.Frame(receive, bg=PANEL)
        row.pack(fill="x", padx=14, pady=(0, 12))
        self.receive_btn = self._button(row, "بدء استقبال الشاشة", self.start_video_receiver, SUCCESS)
        self.receive_btn.pack(side="left")
        self.stop_btn = self._button(row, "إيقاف الجلسة", self.stop_screen_session, DANGER)
        self.stop_btn.pack(side="left", padx=8)
        self.viewer_btn = self._button(row, "نافذة التحكم ملء الشاشة", self.open_phone_viewer, PANEL_ALT)
        self.viewer_btn.pack(side="left", padx=4)
        self.qr_hint = tk.Label(row, text=ui_text("لم يبدأ الاستقبال بعد"), bg=PANEL, fg=MUTED, font=("Segoe UI", 9))
        self.qr_hint.pack(side="left", padx=8)
        qrrow = tk.Frame(receive, bg=PANEL)
        qrrow.pack(fill="x", padx=14, pady=(0, 14))
        self.qr_label = tk.Label(qrrow, text=ui_text("سيظهر رمز الاقتران هنا"), bg="#ffffff", fg="#24354b",
                                 width=27, height=12, font=("Segoe UI", 10))
        self.qr_label.pack(side="left", padx=(0, 14))
        self.qr_details = tk.Label(qrrow, text=ui_text("الرمز المؤقت: —\nالعنوان: —\nالمنفذ: 47000\nالصلاحية: 10 دقائق"),
                                  bg=PANEL, fg=TEXT, justify="left", font=("Consolas", 10))
        self.qr_details.pack(side="left", anchor="n", pady=12)
        self.audio_hint = tk.Label(receive, text=ui_text("صوت الهاتف: ينتظر بدء الاتصال"),
                                   bg=PANEL, fg=MUTED, font=("Segoe UI", 9), anchor="w")
        self.audio_hint.pack(fill="x", padx=16, pady=(0, 10))

        send = self._card(self.screen_tab, "إرسال شاشة الحاسوب إلى الهاتف أو حاسوب آخر",
                          "يتطلب FFmpeg. اختر جهازاً مكتشفاً أو أدخل عنوانه ورمز الاقتران الظاهر على المستقبل.")
        grid = tk.Frame(send, bg=PANEL)
        grid.pack(fill="x", padx=14, pady=(0, 8))
        self.host_wrap, self.host_var = self._entry(grid, "عنوان IP للمستقبل", "192.168.1.10", 20)
        self.port_wrap, self.port_var = self._entry(grid, "المنفذ", str(DEFAULT_PORT), 9)
        self.code_wrap, self.code_var = self._entry(grid, "رمز الاقتران (20 خانة)", "", 22, show="•")
        for i, widget in enumerate((self.host_wrap, self.port_wrap, self.code_wrap)):
            widget.grid(row=0, column=i, sticky="ew", padx=(0, 10))
            grid.columnconfigure(i, weight=1)
        row2 = tk.Frame(send, bg=PANEL)
        row2.pack(fill="x", padx=14, pady=(0, 12))
        tk.Label(row2, text=ui_text("الجودة"), bg=PANEL, fg=MUTED).pack(side="left")
        self.resolution_var = tk.StringVar(value="1280x720")
        ttk.Combobox(row2, textvariable=self.resolution_var, state="readonly", width=12,
                     values=("854x480", "1280x720", "1600x900", "1920x1080", "2560x1440", "3840x2160")).pack(side="left", padx=8)
        tk.Label(row2, text="FPS", bg=PANEL, fg=MUTED).pack(side="left", padx=(10, 0))
        self.fps_var = tk.StringVar(value="30")
        ttk.Combobox(row2, textvariable=self.fps_var, state="readonly", width=6,
                     values=("15", "24", "30", "48", "60")).pack(side="left", padx=8)
        self.capture_source_wrap, self.capture_source_var = self._entry(row2, "مصدر التقاط الشاشة (متقدم)",
                                                                        self._default_capture_source(), 18)
        self.capture_source_wrap.pack(side="left", padx=8)
        self.send_screen_btn = self._button(row2, "بدء إرسال الشاشة", self.start_video_sender)
        self.send_screen_btn.pack(side="right")

    def _build_files_tab(self):
        intro = tk.Frame(self.files_tab, bg=BG)
        intro.pack(fill="x", padx=14, pady=12)
        tk.Label(intro, text=ui_text("نقل الملفات المشفّر"), bg=BG, fg=TEXT, font=("Segoe UI", 18, "bold")).pack(anchor="w")
        tk.Label(intro, text=ui_text("هذا الإصدار يدعم نقل الملفات بين نسختي الحاسوب. استقبال الملفات داخل Android سيضاف في مرحلة لاحقة."),
                 bg=BG, fg=MUTED, font=("Segoe UI", 10), wraplength=850, justify="left").pack(anchor="w", pady=4)
        receive = self._card(self.files_tab, "استقبال ملف على هذا الحاسوب", "اختر مكان الحفظ ثم شارك رمز الاقتران مع جهاز الحاسوب المرسل.")
        r = tk.Frame(receive, bg=PANEL)
        r.pack(fill="x", padx=14, pady=(0, 12))
        self.file_dest_var = tk.StringVar(value=str(Path.home() / "Downloads" / "blink_received.bin"))
        tk.Entry(r, textvariable=self.file_dest_var, bg=PANEL_ALT, fg=TEXT, insertbackground=TEXT,
                 relief="flat", font=("Consolas", 10)).pack(side="left", fill="x", expand=True, ipady=7)
        self._button(r, "اختيار…", self.choose_file_destination, PANEL_ALT).pack(side="left", padx=7)
        self._button(r, "بدء استقبال ملف", self.start_file_receiver, SUCCESS).pack(side="left")
        self._button(r, "إيقاف", self.stop_file_receiver, DANGER).pack(side="left", padx=(7, 0))

        send = self._card(self.files_tab, "إرسال ملف إلى حاسوب آخر", "النقل يستخدم قناة Noise المشفّرة مع إقرار كل كتلة وإعادة محاولات محدودة.")
        s = tk.Frame(send, bg=PANEL)
        s.pack(fill="x", padx=14, pady=(0, 8))
        self.file_source_var = tk.StringVar(value="")
        tk.Entry(s, textvariable=self.file_source_var, bg=PANEL_ALT, fg=TEXT, insertbackground=TEXT,
                 relief="flat", font=("Consolas", 10)).pack(side="left", fill="x", expand=True, ipady=7)
        self._button(s, "اختيار ملف…", self.choose_file_source, PANEL_ALT).pack(side="left", padx=7)
        sg = tk.Frame(send, bg=PANEL)
        sg.pack(fill="x", padx=14, pady=(0, 12))
        self.file_host_wrap, self.file_host_var = self._entry(sg, "عنوان المستقبل", "192.168.1.10", 20)
        self.file_code_wrap, self.file_code_var = self._entry(sg, "رمز الاقتران", "", 22, show="•")
        self.file_host_wrap.pack(side="left", fill="x", expand=True, padx=(0, 8))
        self.file_code_wrap.pack(side="left", fill="x", expand=True, padx=(0, 8))
        self._button(sg, "إرسال الملف", self.send_file).pack(side="right")

    def _build_devices_tab(self):
        frame = tk.Frame(self.devices_tab, bg=BG)
        frame.pack(fill="both", expand=True, padx=14, pady=14)
        tk.Label(frame, text=ui_text("الأجهزة القريبة"), bg=BG, fg=TEXT, font=("Segoe UI", 18, "bold")).pack(anchor="w")
        tk.Label(frame, text=ui_text("يعمل الاكتشاف عبر DNS-SD/mDNS على شبكة Wi-Fi أو Ethernet نفسها. الاكتشاف لا يثبت هوية الجهاز؛ الاقتران المشفّر ما زال مطلوباً."),
                 bg=BG, fg=MUTED, wraplength=850, justify="left").pack(anchor="w", pady=(4, 10))
        bar = tk.Frame(frame, bg=BG)
        bar.pack(fill="x", pady=(0, 10))
        self._button(bar, "تحديث البحث", self.refresh_devices).pack(side="left")
        self.device_count = tk.Label(bar, text=ui_text("0 جهاز"), bg=BG, fg=MUTED)
        self.device_count.pack(side="right")
        self.device_list = tk.Listbox(frame, bg=PANEL, fg=TEXT, selectbackground=ACCENT,
                                      relief="flat", font=("Segoe UI", 11), height=16)
        self.device_list.pack(fill="both", expand=True)
        self.device_list.bind("<<ListboxSelect>>", self.select_device)
        self.device_hint = tk.Label(frame, text=ui_text("اختر جهازاً لإدخال عنوانه في صفحة مشاركة الشاشة."),
                                    bg=BG, fg=MUTED, anchor="w")
        self.device_hint.pack(fill="x", pady=8)

    def _build_help_tab(self):
        frame = tk.Frame(self.help_tab, bg=BG)
        frame.pack(fill="both", expand=True, padx=18, pady=14)
        tk.Label(frame, text=ui_text("التوافق والمتطلبات"), bg=BG, fg=TEXT, font=("Segoe UI", 18, "bold")).pack(anchor="w")
        paragraphs = [
            ("Windows 10/11", "تطبيق سطح المكتب يستخدم FFmpeg gdigrab لالتقاط الشاشة وFFmpeg لعرض H.264 داخل نافذة B-Link Nova القابلة لملء الشاشة. افتح المنفذ UDP 47000 على الشبكات الخاصة في جدار الحماية."),
            ("macOS", "يستخدم FFmpeg AVFoundation. امنح Python/التطبيق إذن Screen Recording من إعدادات الخصوصية. رقم مصدر الشاشة الافتراضي 1 ويمكن تغييره."),
            ("Linux X11", "يستخدم FFmpeg x11grab. يتطلب جلسة X11 ومتغير DISPLAY. التقاط Wayland الأصلي غير مكتمل في هذا الإصدار الأول."),
            ("Android ↔ PC", "لبث الهاتف إلى الحاسوب: ابدأ استقبال الشاشة هنا ثم امسح QR بالهاتف. عند اتصال الهاتف تُفتح نافذة التحكم ملء الشاشة تلقائياً."),
            ("الماوس ولوحة المفاتيح", "داخل نافذة الهاتف: النقر والسحب يتحولان إلى لمس Android، وعجلة الفأرة إلى تمرير. في ملء الشاشة تختفي الأدوات كي تملأ صورة الهاتف الشاشة؛ F11 يعيد/يخفي الشريط، Escape يرسل رجوعاً وShift+Escape يخرج من ملء الشاشة. الكتابة والمفاتيح تمر عبر قناة مشفّرة بعد تفعيل موافقة الهاتف."),
            ("حدود إدخال لوحة المفاتيح", "أوامر Home/Back/Recents تعمل عبر خدمة إمكانية الوصول. النص والمفاتيح القياسية تعمل عند وجود حقل إدخال مركّز وبعد اختيار لوحة B-Link Nova الاختيارية. Android لا يسمح لتطبيق عادي بحقن جميع مفاتيح العتاد في كل التطبيقات أو الألعاب؛ هذا ليس محاكي Android ولا يضمن التحكم الكامل بالألعاب."),
            ("الصوت والملفات", "عرض وتحكم الهاتف متاحان عبر الحاسوب. صوت AAC من الهاتف إلى حاسوب، ونقل الملفات مع تطبيق Android، ما زالا في مراحل التطوير التالية."),
            ("الأمان", "رموز QR قصيرة العمر. الإعلان عن الجهاز لا يحمل كلمة السر. لا تستخدم B-Link Nova على شبكة عامة غير موثوقة، ولا تعتبر هذا الإصدار مدققاً أمنياً بشكل مستقل."),
        ]
        for heading, body in paragraphs:
            card = self._card(frame, heading, body)
        self._card(frame, "أدوات مطلوبة", "C++17 وCMake وlibsodium لبناء النواة، وPython 3 مع Tkinter وFFmpeg/FFplay. راجع desktop/README.md للخطوات.")

    def _default_capture_source(self) -> str:
        system = platform.system()
        if system == "Windows":
            return "desktop"
        if system == "Darwin":
            return "1:none"
        return (os.environ.get("DISPLAY") or ":0.0") + "+0,0"

    def _find_blink(self) -> str | None:
        env_path = os.environ.get("BLINK_BIN")
        candidates = [env_path] if env_path else []
        base = Path(__file__).resolve().parent
        root = base.parent
        candidates += [
            str(base / "build" / "blink"),
            str(base / "build" / "Release" / "blink.exe"),
            str(root / "build" / "blink"),
            str(base / "bin" / "blink"),
            str(base / "bin" / "blink.exe"),
        ]
        candidates += [shutil.which("blink")]
        for item in candidates:
            if item and Path(item).is_file():
                return str(Path(item).resolve())
        return None

    def _require_tools(self, names):
        missing = [name for name in names if not find_binary(name)]
        if missing:
            messagebox.showerror(ui_text("أدوات ناقصة"), ui_text("لم أجد: ") + ", ".join(missing) +
                                 "\nثبّت FFmpeg/FFplay وأعد تشغيل B-Link Nova.")
            return False
        if not self._find_blink():
            messagebox.showerror(ui_text("النواة غير مبنية"), ui_text("لم أجد البرنامج التنفيذي blink.\nشغّل desktop/run.sh أو ابنِ desktop/CMakeLists.txt أولاً."))
            return False
        return True

    def log(self, message: str):
        self.log_text.configure(state="normal")
        self.log_text.insert("end", ui_text(f"{time.strftime('%H:%M:%S')}  {message}") + "\n")
        self.log_text.see("end")
        self.log_text.configure(state="disabled")

    def _poll_events(self):
        try:
            while True:
                event = self.events.get_nowait()
                kind = event[0]
                if kind == "log":
                    self.log(event[1])
                elif kind == "pairing":
                    self._show_pairing(event[1])
                elif kind == "audio_status":
                    if hasattr(self, "audio_hint"):
                        self.audio_hint.configure(text=ui_text(event[1]), fg=SUCCESS if "جاهز" in event[1] or "وصل" in event[1] or "مباشر" in event[1] else MUTED)
                elif kind == "device":
                    data = event[1]
                    self.devices[data["name"]] = data
                    self._render_devices()
                elif kind == "device_lost":
                    self.devices.pop(event[1], None)
                    self._render_devices()
                elif kind == "process_end":
                    self.log(event[1])
                    label = event[2] if len(event) > 2 else ""
                    if label in ("video_receiver", "file_receive"):
                        self.mdns.unadvertise()
                    if label in ("video_receiver", "video_sender", "file_receive", "file_send"):
                        self.header_status.configure(text=ui_text("● غير متصل"), fg=MUTED)
                        if label == "video_receiver":
                            self._clear_viewer_frame()
                elif kind == "connected":
                    self.header_status.configure(text=ui_text("● متصل · جارٍ إرسال الشاشة"), fg=SUCCESS)
                elif kind == "viewer_open":
                    self.open_phone_viewer(fullscreen=True)
        except queue.Empty:
            pass
        self.root.after(120, self._poll_events)

    def _show_pairing(self, data):
        code, host, port = data
        self.code_expiry = int(time.time() * 1000) + 10 * 60 * 1000
        self.pairing_display = (code, host, port)
        if self._qr_timer_after is not None:
            try:
                self.root.after_cancel(self._qr_timer_after)
            except tk.TclError:
                pass
            self._qr_timer_after = None
        self._update_pairing_countdown()
        try:
            payload = pairing_uri(host, port, code, self.code_expiry)
            image = create_qr_image(payload, box_size=4)
            try:
                from PIL import ImageTk
                self.last_qr_image = ImageTk.PhotoImage(image, master=self.root)
            finally:
                image.close()
            self.qr_label.configure(image=self.last_qr_image, text="", width=0, height=0,
                                    anchor="center", padx=10, pady=10)
            self.qr_label.image = self.last_qr_image
            self.qr_hint.configure(text=ui_text("امسح الرمز من هاتف Android للاقتران"), fg=SUCCESS)
            self.log(f"QR ready for {host}:{port}; payload length={len(payload)} characters")
        except Exception as exc:
            self.last_qr_image = None
            self.qr_label.configure(image="", text=ui_text("تعذر عرض QR\n" + str(code)), width=27, height=12)
            self.qr_label.image = None
            reason = f"فشل عرض QR: {type(exc).__name__}: {exc}"
            self.qr_hint.configure(text=ui_text(reason + " — راجع سجل التشخيص."), fg=DANGER)
            self.log(reason)
        self.root.update_idletasks()

    def _update_pairing_countdown(self):
        if not self.pairing_display or not self.code_expiry:
            return
        code, host, port = self.pairing_display
        remaining = max(0, (self.code_expiry - int(time.time() * 1000) + 999) // 1000)
        minutes, seconds = divmod(remaining, 60)
        self.qr_details.configure(
            text=ui_text(f"الرمز المؤقت: {code}\nالعنوان: {host}\nالمنفذ: {port}\nتنتهي الصلاحية خلال: {minutes:02d}:{seconds:02d}")
        )
        if remaining == 0:
            self.qr_hint.configure(text=ui_text("انتهت صلاحية الرمز؛ يجري تحديث QR تلقائياً من المستقبل."))
            self._qr_timer_after = None
            return
        self._qr_timer_after = self.root.after(1000, self._update_pairing_countdown)

    def _spawn_reader(self, proc: subprocess.Popen, *, label="video_sender"):
        audio_receiver_at_start = self.audio_receiver if label == "video_receiver" else None

        def read_stderr():
            if proc.stderr is None:
                return
            for raw in iter(proc.stderr.readline, b""):
                line = raw.decode("utf-8", "replace").strip()
                if not line:
                    continue
                match = re.search(r"pairing code:\s*([0-9a-fA-F]{20})", line)
                if match:
                    self.events.put(("pairing", (match.group(1).lower(), self.receiver_host or private_ipv4() or "", DEFAULT_PORT)))
                else:
                    self.events.put(("log", line))
                    lowered = line.lower()
                    if label == "video_sender" and "live h.264 stream paired" in lowered:
                        self.events.put(("connected", "sender"))
                    if label == "video_receiver" and "encrypted video session established" in lowered:
                        self.events.put(("viewer_open", None))
            rc = proc.wait()
            key = "video" if label in ("video_receiver", "video_sender") else label
            if self.active_processes.get(key) is proc:
                self.active_processes.pop(key, None)
            self.events.put(("process_end", f"انتهت عملية B-Link (exit={rc}).", label, audio_receiver_at_start))
        threading.Thread(target=read_stderr, daemon=True).start()

    def start_video_receiver(self):
        if "file_receive" in self.active_processes:
            messagebox.showwarning(ui_text("المنفذ مشغول"), ui_text("أوقف استقبال الملفات أولاً؛ كلا الخدمتين تستخدمان المنفذ 47000."))
            return
        if "video" in self.active_processes:
            messagebox.showinfo("B-Link Nova", ui_text("استقبال الشاشة يعمل بالفعل."))
            self.open_phone_viewer(fullscreen=True)
            return
        if not self._require_tools(["ffmpeg"]):
            return
        try:
            import qrcode  # noqa: F401
            from PIL import Image, ImageTk  # noqa: F401
        except Exception as exc:
            messagebox.showerror(ui_text("مكتبات QR ناقصة"),
                ui_text(f"تعذر تجهيز QR ({type(exc).__name__}: {exc}).\nشغّل desktop\\run.bat مجدداً أو نفّذ: python -m pip install -r desktop/requirements.txt"))
            self.log(f"QR preflight failed: {type(exc).__name__}: {exc}")
            return
        binary = self._find_blink()
        host = private_ipv4()
        if not host:
            messagebox.showerror(ui_text("لا يوجد عنوان LAN"), ui_text("تعذر تحديد عنوان IPv4 خاص. اتصل بشبكة Wi-Fi أو Ethernet أولاً."))
            return
        try:
            self.receiver_host = host
            self.video_session_generation += 1
            video_generation = self.video_session_generation
            audio_args = []
            ffplay = find_binary("ffplay")
            if ffplay:
                try:
                    self.audio_receiver = AacPlaybackReceiver(
                        ffplay, on_status=lambda message: self.events.put(("audio_status", message)))
                    audio_args = ["--audio-port", str(self.audio_receiver.port)]
                    self.log("تم تفعيل استقبال AAC محلياً بعد التحقق المشفر؛ الصوت لا يُفتح كمنفذ LAN.")
                except Exception as audio_exc:
                    # Audio is optional: an unavailable output device or broken FFplay
                    # must never prevent the video/control session from starting.
                    self.audio_receiver = None
                    self.events.put(("audio_status", f"تعذر بدء الصوت ({type(audio_exc).__name__}: {audio_exc})؛ سيستمر الفيديو دون صوت."))
                    self.log(f"Audio playback could not start; continuing video-only: {audio_exc}")
            else:
                self.events.put(("audio_status", "FFplay غير مثبت؛ سيعمل الفيديو دون تشغيل صوت الهاتف."))
                self.log("FFplay is unavailable; phone audio playback is disabled on this PC.")
            # Clear the previous preview before starting a new receive generation.
            self._clear_viewer_frame()
            proc = subprocess.Popen([binary, "video-receive", str(DEFAULT_PORT), "-", "1", "0.0.0.0", *audio_args],
                                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
            self.active_processes["video"] = proc
            if self.control_writer:
                self.control_writer.stop()
            self.control_writer = ControlPipeWriter(
                proc, on_error=lambda exc: self.events.put(("log", f"توقف إرسال أوامر التحكم: {exc}"))
            )
            # Keep decoded frames in a bounded latest-frame path. Unlike a separate
            # FFplay window this lets Tk receive mouse/keyboard events over the image.
            decoder = subprocess.Popen([
                find_binary("ffmpeg"), "-hide_banner", "-loglevel", "error",
                "-fflags", "nobuffer", "-flags", "low_delay", "-probesize", "32",
                "-analyzeduration", "0", "-f", "h264", "-i", "pipe:0",
                "-vf", "scale=w='min(1920,iw)':h='min(1920,ih)':force_original_aspect_ratio=decrease:flags=fast_bilinear",
                "-an", "-sn", "-threads", "2", "-q:v", "4", "-flush_packets", "1",
                "-f", "image2pipe", "-vcodec", "mjpeg", "pipe:1"
            ], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
            self.player = decoder
            self.mdns.advertise(DEFAULT_PORT, host)
            self.header_status.configure(text=ui_text("● بانتظار الهاتف"), fg=SUCCESS)
            self.events.put(("log", f"بدأ استقبال H.264 على UDP {DEFAULT_PORT}; عنوان هذا الحاسوب {host}"))
            self._spawn_reader(proc, label="video_receiver")
            self.receive_thread = threading.Thread(target=self._pump_video_to_player,
                                                   args=(proc, decoder), daemon=True)
            self.receive_thread.start()
            self.decode_thread = threading.Thread(target=self._read_decoded_frames,
                                                  args=(decoder, video_generation), daemon=True)
            self.decode_thread.start()
            self.open_phone_viewer(fullscreen=False)
        except Exception as exc:
            self.stop_screen_session()
            messagebox.showerror(ui_text("تعذر بدء الاستقبال"), ui_text(str(exc)))

    def _pump_video_to_player(self, receiver: subprocess.Popen, player: subprocess.Popen):
        try:
            assert receiver.stdout is not None
            while True:
                chunk = receiver.stdout.read(16384)
                if not chunk:
                    break
                if player.poll() is not None or player.stdin is None:
                    continue  # keep draining receiver stdout to avoid blocking the UDP worker
                try:
                    write_all(player.stdin, chunk)
                except (BrokenPipeError, OSError):
                    self.events.put(("log", "تعذر تمرير H.264 إلى مفكك الترميز؛ يستمر استقبال الحزم."))
                    continue
        except Exception as exc:
            self.events.put(("log", f"توقف مسار الفيديو: {exc}"))
        finally:
            try:
                if player.stdin and not player.stdin.closed:
                    player.stdin.close()
            except Exception:
                pass

    def _read_decoded_frames(self, decoder: subprocess.Popen, generation: int):
        """Read MJPEG frames for one receiver generation; discard frames after shutdown/restart."""
        if decoder.stdout is None:
            return
        buffer = bytearray()
        max_jpeg = 12 * 1024 * 1024
        try:
            while decoder.poll() is None or not decoder.stdout.closed:
                chunk = decoder.stdout.read(32768)
                if not chunk:
                    break
                buffer.extend(chunk)
                while True:
                    start = buffer.find(b"\xff\xd8")
                    if start < 0:
                        if len(buffer) > 1:
                            del buffer[:-1]
                        break
                    if start:
                        del buffer[:start]
                    end = buffer.find(b"\xff\xd9", 2)
                    if end < 0:
                        if len(buffer) > max_jpeg:
                            buffer.clear()
                            self.events.put(("log", "إطار MJPEG أكبر من الحد؛ أُسقط الإطار التالف."))
                        break
                    jpeg = bytes(buffer[:end + 2])
                    del buffer[:end + 2]
                    try:
                        from PIL import Image
                        with Image.open(io.BytesIO(jpeg)) as image:
                            image.load()
                            frame = image.convert("RGB")
                        if generation != self.video_session_generation:
                            frame.close()
                            return
                        try:
                            self.frame_queue.put_nowait((generation, frame))
                        except queue.Full:
                            try:
                                old_item = self.frame_queue.get_nowait()
                                old_frame = old_item[1] if isinstance(old_item, tuple) else old_item
                                if hasattr(old_frame, "close"):
                                    old_frame.close()
                            except queue.Empty:
                                pass
                            try:
                                self.frame_queue.put_nowait((generation, frame))
                            except queue.Full:
                                pass
                    except Exception:
                        continue
        except Exception as exc:
            self.events.put(("log", f"تعذر فك إطار الفيديو: {exc}"))

    def _clear_viewer_frame(self):
        if self.viewer_current_frame is not None:
            try:
                self.viewer_current_frame.close()
            except Exception:
                pass
        self.viewer_current_frame = None
        self.viewer_frame_generation += 1
        self.viewer_rendered_generation = -1
        while True:
            try:
                old_item = self.frame_queue.get_nowait()
                old = old_item[1] if isinstance(old_item, tuple) else old_item
                if hasattr(old, "close"):
                    old.close()
            except queue.Empty:
                break
        if self.viewer_canvas:
            try:
                self.viewer_canvas.delete("all")
                self.viewer_canvas.create_text(40, 40, anchor="nw", fill="#9eb0c6",
                                               text=ui_text("بانتظار اتصال الهاتف…"), font=("Segoe UI", 16))
            except tk.TclError:
                pass

    def open_phone_viewer(self, fullscreen: bool = True):
        if self.viewer_window and self.viewer_window.winfo_exists():
            self.viewer_window.deiconify()
            self.viewer_window.lift()
            self.viewer_window.focus_force()
            if fullscreen:
                self._set_viewer_fullscreen(True)
            return
        window = tk.Toplevel(self.root)
        self.viewer_window = window
        window.title("B-Link Nova | التحكم بالهاتف")
        window.configure(bg="#000000")
        window.geometry("1180x760+80+50")
        window.minsize(480, 360)
        toolbar = tk.Frame(window, bg="#101a2a", height=42)
        self.viewer_toolbar = toolbar
        toolbar.pack(fill="x", side="top")
        tk.Label(toolbar, text=ui_text("B-LINK NOVA  ·  هاتف متصل"), bg="#101a2a", fg=TEXT,
                 font=("Segoe UI", 10, "bold")).pack(side="left", padx=12)
        for caption, action in (("رجوع", lambda: self._send_system(SYSTEM_BACK)),
                                ("الرئيسية", lambda: self._send_system(SYSTEM_HOME)),
                                ("التطبيقات", lambda: self._send_system(SYSTEM_RECENTS)),
                                ("الإشعارات", lambda: self._send_system(SYSTEM_NOTIFICATIONS)),
                                ("الإعدادات السريعة", lambda: self._send_system(SYSTEM_QUICK_SETTINGS)),
                                ("ملء الشاشة F11", lambda: self._toggle_viewer_fullscreen()),
                                ("إيقاف التحكم", self.stop_screen_session)):
            self._button(toolbar, caption, action, PANEL_ALT).pack(side="right", padx=4, pady=5)
        canvas = tk.Canvas(window, bg="#02050a", highlightthickness=0, cursor="crosshair")
        canvas.pack(fill="both", expand=True)
        self.viewer_canvas = canvas
        canvas.bind("<ButtonPress-1>", self._viewer_mouse_down)
        canvas.bind("<B1-Motion>", self._viewer_mouse_move)
        canvas.bind("<ButtonRelease-1>", self._viewer_mouse_up)
        canvas.bind("<ButtonPress-3>", self._viewer_right_click)
        canvas.bind("<MouseWheel>", self._viewer_mouse_wheel)
        canvas.bind("<Button-4>", lambda event: self._viewer_scroll_step(event, -1))
        canvas.bind("<Button-5>", lambda event: self._viewer_scroll_step(event, 1))
        canvas.bind("<Configure>", lambda _event: self._render_viewer_frame())
        # Route function/system keys through one handler so Tk does not toggle
        # fullscreen or dispatch Android Back twice from overlapping bindings.
        window.bind("<KeyPress>", self._viewer_key_press)
        window.bind("<KeyRelease>", self._viewer_key_release)
        window.protocol("WM_DELETE_WINDOW", self._close_viewer)
        self._clear_viewer_frame()
        self._set_viewer_fullscreen(fullscreen)
        self._schedule_viewer_render()
        canvas.focus_set()

    def _set_viewer_fullscreen(self, enabled: bool):
        if not self.viewer_window or not self.viewer_window.winfo_exists():
            return
        self.viewer_is_fullscreen = bool(enabled)
        try:
            self.viewer_window.attributes("-fullscreen", self.viewer_is_fullscreen)
            if self.viewer_toolbar and self.viewer_toolbar.winfo_exists():
                if self.viewer_is_fullscreen:
                    self.viewer_toolbar.pack_forget()
                elif not self.viewer_toolbar.winfo_manager():
                    self.viewer_toolbar.pack(fill="x", side="top")
            if not enabled:
                self.viewer_window.geometry("1180x760+80+50")
            if self.viewer_canvas and self.viewer_canvas.winfo_exists():
                self.viewer_canvas.focus_set()
        except tk.TclError:
            pass

    def _toggle_viewer_fullscreen(self):
        self._set_viewer_fullscreen(not self.viewer_is_fullscreen)

    def _close_viewer(self):
        if self.mouse_down:
            self._send_touch(ACTION_UP, *self._last_pointer, clamp=True)
        if self.viewer_render_after is not None:
            try:
                self.root.after_cancel(self.viewer_render_after)
            except tk.TclError:
                pass
            self.viewer_render_after = None
        window = self.viewer_window
        self.viewer_window = None
        self.viewer_toolbar = None
        self.viewer_canvas = None
        self.viewer_photo = None
        self.viewer_image_box = None
        self.mouse_down = False
        self.viewer_render_after = None
        if window:
            try:
                window.destroy()
            except tk.TclError:
                pass

    def _schedule_viewer_render(self):
        if not self.viewer_window or not self.viewer_window.winfo_exists():
            return
        self._render_viewer_frame()
        self.viewer_render_after = self.root.after(16, self._schedule_viewer_render)

    def _render_viewer_frame(self):
        if not self.viewer_canvas or not self.viewer_canvas.winfo_exists():
            return
        try:
            while True:
                item = self.frame_queue.get_nowait()
                if isinstance(item, tuple) and len(item) == 2:
                    frame_generation, frame = item
                else:  # compatibility with any frame queued before a hot reload
                    frame_generation, frame = self.video_session_generation, item
                if frame_generation != self.video_session_generation:
                    if hasattr(frame, "close"):
                        frame.close()
                    continue
                if self.viewer_current_frame is not None:
                    self.viewer_current_frame.close()
                self.viewer_current_frame = frame
                self.viewer_frame_generation += 1
        except queue.Empty:
            pass
        frame = self.viewer_current_frame
        canvas = self.viewer_canvas
        if frame is None:
            return
        width, height = max(1, canvas.winfo_width()), max(1, canvas.winfo_height())
        source_w, source_h = frame.size
        scale = min(width / source_w, height / source_h)
        render_w = max(1, int(source_w * scale))
        render_h = max(1, int(source_h * scale))
        left, top = (width - render_w) / 2.0, (height - render_h) / 2.0
        try:
            from PIL import Image, ImageTk
            size = (render_w, render_h)
            changed = (self.viewer_rendered_generation != self.viewer_frame_generation or
                       self.viewer_rendered_size != size or self.viewer_photo is None)
            if changed:
                resized = frame.resize(size, Image.Resampling.BILINEAR)
                self.viewer_photo = ImageTk.PhotoImage(resized, master=canvas)
                resized.close()
                canvas.delete("video")
                canvas.create_image(left, top, anchor="nw", image=self.viewer_photo, tags="video")
                self.viewer_rendered_generation = self.viewer_frame_generation
                self.viewer_rendered_size = size
            else:
                canvas.coords("video", left, top)
            self.viewer_image_box = (left, top, render_w, render_h)
        except Exception as exc:
            self.events.put(("log", f"تعذر عرض إطار الهاتف: {exc}"))

    def _viewer_point(self, event, clamp=False):
        if not self.viewer_image_box:
            return None
        left, top, width, height = self.viewer_image_box
        x = (event.x - left) / width
        y = (event.y - top) / height
        if clamp:
            return max(0.0, min(1.0, x)), max(0.0, min(1.0, y))
        if not (0.0 <= x <= 1.0 and 0.0 <= y <= 1.0):
            return None
        return x, y

    def _next_touch_sequence(self):
        self.touch_sequence = (self.touch_sequence + 1) & 0xFFFFFFFF or 1
        return self.touch_sequence

    def _send_touch(self, action, x=None, y=None, clamp=False):
        now = time.monotonic()
        if action == ACTION_DOWN:
            self.mouse_gesture_started = now
            self.last_mouse_move = 0.0

        # A long-held mouse button must release remotely without recursive calls.
        # Reset local state before sending the one bounded CANCEL packet.
        if action != ACTION_CANCEL and self.mouse_gesture_started and now - self.mouse_gesture_started > 4.8:
            elapsed = 5000
            self.mouse_gesture_started = 0.0
            self.last_mouse_move = 0.0
            self.mouse_down = False
            cancel = encode_touch(ACTION_CANCEL, self._next_touch_sequence(), elapsed)
            return self._send_control_payload(cancel)

        if action == ACTION_MOVE and now - self.last_mouse_move < (1.0 / 65.0):
            return False
        if action == ACTION_MOVE:
            self.last_mouse_move = now
        elapsed = int(max(0.0, min(5.0, now - self.mouse_gesture_started)) * 1000)
        if action == ACTION_CANCEL:
            payload = encode_touch(action, self._next_touch_sequence(), elapsed)
        else:
            if x is None or y is None:
                return False
            payload = encode_touch(action, self._next_touch_sequence(), elapsed, x, y)
        sent = self._send_control_payload(payload)
        if action in (ACTION_UP, ACTION_CANCEL):
            self.mouse_gesture_started = 0.0
            self.last_mouse_move = 0.0
        return sent

    def _send_control_payload(self, payload: bytes) -> bool:
        proc = self.active_processes.get("video")
        writer = self.control_writer
        if not proc or proc.poll() is not None or proc.stdin is None or not writer or writer.process is not proc:
            return False
        try:
            return writer.send(payload)
        except (BrokenPipeError, OSError, ValueError):
            return False

    def _send_system(self, action):
        self.keyboard_sequence = (self.keyboard_sequence + 1) & 0xFFFFFFFF or 1
        return self._send_control_payload(encode_system(self.keyboard_sequence, action))

    def _send_key(self, action, keycode, meta=0):
        self.keyboard_sequence = (self.keyboard_sequence + 1) & 0xFFFFFFFF or 1
        return self._send_control_payload(encode_key(self.keyboard_sequence, action, keycode, meta))

    def _viewer_mouse_down(self, event):
        point = self._viewer_point(event)
        if point is None:
            return "break"
        self.mouse_down = True
        self._last_pointer = point
        self._send_touch(ACTION_DOWN, *point)
        if self.viewer_canvas:
            self.viewer_canvas.focus_set()
        return "break"

    def _viewer_mouse_move(self, event):
        if not self.mouse_down:
            return "break"
        point = self._viewer_point(event, clamp=True)
        if point:
            self._last_pointer = point
            self._send_touch(ACTION_MOVE, *point)
        return "break"

    def _viewer_mouse_up(self, event):
        if self.mouse_down:
            point = self._viewer_point(event, clamp=True) or getattr(self, "_last_pointer", (0.5, 0.5))
            self._last_pointer = point
            self._send_touch(ACTION_UP, *point, clamp=True)
        self.mouse_down = False
        return "break"

    def _viewer_right_click(self, _event):
        self._send_system(SYSTEM_BACK)
        return "break"

    def _viewer_scroll_step(self, event, direction):
        point = self._viewer_point(event)
        if point is None:
            return "break"
        x, y = point
        target_y = max(0.02, min(0.98, y + (0.18 if direction > 0 else -0.18)))
        self._send_touch(ACTION_DOWN, x, y)
        self._send_touch(ACTION_MOVE, x, target_y)
        self._send_touch(ACTION_UP, x, target_y, clamp=True)
        return "break"

    def _viewer_mouse_wheel(self, event):
        delta = -1 if event.delta > 0 else 1
        return self._viewer_scroll_step(event, delta)

    @staticmethod
    def _android_keycode(keysym):
        if len(keysym) == 1 and keysym.isalpha():
            return 29 + ord(keysym.upper()) - ord("A")
        if len(keysym) == 1 and keysym.isdigit():
            digit = int(keysym)
            return 7 if digit == 0 else 7 + digit
        mapping = {
            "Return": 66, "KP_Enter": 66, "BackSpace": 67, "Tab": 61,
            "space": 62, "Delete": 112, "Left": 21, "Right": 22,
            "Up": 19, "Down": 20, "Home": 122, "End": 123,
            "Prior": 92, "Next": 93, "Insert": 124,
            "Shift_L": 59, "Shift_R": 60, "Control_L": 113, "Control_R": 114,
            "Alt_L": 57, "Alt_R": 58, "Meta_L": 117, "Meta_R": 118,
            "space": 62, "Escape": 111,
        }
        if keysym in mapping:
            return mapping[keysym]
        if keysym.startswith("F") and keysym[1:].isdigit():
            number = int(keysym[1:])
            if 1 <= number <= 12:
                return 130 + number
        return None

    def _viewer_key_press(self, event):
        if event.keysym == "F11":
            self._toggle_viewer_fullscreen()
            return "break"
        if event.keysym == "Escape":
            if event.state & 0x0001:
                self._set_viewer_fullscreen(False)
            else:
                self._send_system(SYSTEM_BACK)
            return "break"
        if (event.state & 0x0004) and (event.state & 0x0001) and event.keysym.lower() == "h":
            self._send_system(SYSTEM_HOME)
            return "break"
        if (event.state & 0x0004) and (event.state & 0x0001) and event.keysym.lower() == "r":
            self._send_system(SYSTEM_RECENTS)
            return "break"
        meta = 0
        if event.state & 0x0001: meta |= 0x00000001  # SHIFT_ON
        if event.state & 0x0008: meta |= 0x00000002  # ALT_ON
        if event.state & 0x0004: meta |= 0x00001000  # CTRL_ON
        keycode = self._android_keycode(event.keysym)
        has_modifier = bool(meta & (0x2 | 0x1000))
        char = event.char or ""
        if has_modifier and keycode is not None:
            self._send_key(KEY_DOWN, keycode, meta)
            self._send_key(KEY_UP, keycode, meta)
        elif keycode is not None and event.keysym in {
            "Return", "KP_Enter", "BackSpace", "Tab", "Delete", "Left", "Right",
            "Up", "Down", "Home", "End", "Prior", "Next", "Insert",
            "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
        }:
            self._send_key(KEY_DOWN, keycode, meta)
            self._send_key(KEY_UP, keycode, meta)
        elif char and char.isprintable() and not (event.state & 0x0004):
            # Chunk Unicode text as UTF-8; it is delivered by the optional B-Link IME.
            data = char
            chunks, current = [], ""
            for character in data:
                candidate = current + character
                if len(candidate.encode("utf-8")) > 256:
                    if current: chunks.append(current)
                    current = character
                else:
                    current = candidate
            if current: chunks.append(current)
            for chunk in chunks:
                self.keyboard_sequence = (self.keyboard_sequence + 1) & 0xFFFFFFFF or 1
                self._send_control_payload(encode_text(self.keyboard_sequence, chunk))
        return "break"

    def _viewer_key_release(self, _event):
        return "break"

    def _capture_command(self, width: int, height: int, fps: int):
        ffmpeg = find_binary("ffmpeg")
        system = platform.system()
        source = self.capture_source_var.get().strip()
        common = [ffmpeg, "-hide_banner", "-loglevel", "warning"]
        # Rate control is bounded so a detailed desktop frame cannot create a
        # huge burst that fills the UDP sender and delays audio/control records.
        target_bitrate = max(700_000, min(24_000_000, (width * height * fps) // 12))
        max_rate = int(target_bitrate * 1.15)
        buffer_size = target_bitrate  # about one second of VBV, not a multi-second queue
        if system == "Windows":
            capture = ["-thread_queue_size", "4", "-f", "gdigrab", "-framerate", str(fps), "-i", source or "desktop"]
        elif system == "Darwin":
            capture = ["-thread_queue_size", "4", "-f", "avfoundation", "-framerate", str(fps), "-i", source or "1:none"]
        else:
            if os.environ.get("WAYLAND_DISPLAY") and not os.environ.get("DISPLAY"):
                raise RuntimeError("جلسة Wayland الأصلية غير مدعومة بعد. استخدم جلسة X11 أو XWayland مع DISPLAY.")
            capture_size = "1920x1080"
            xrandr = find_binary("xrandr")
            if xrandr:
                try:
                    probe = subprocess.run([xrandr, "--current"], capture_output=True, text=True, timeout=2)
                    match = re.search(r"current\s+(\d+)\s+x\s+(\d+)", probe.stdout)
                    if match:
                        capture_size = f"{match.group(1)}x{match.group(2)}"
                except Exception:
                    pass
            capture = ["-thread_queue_size", "4", "-f", "x11grab", "-framerate", str(fps), "-video_size", capture_size,
                       "-i", source or (os.environ.get("DISPLAY", ":0.0") + "+0,0")]
        # BLINK_ENCODER=auto|hardware tries a GPU encoder (validated with a test encode first);
        # the default "software" keeps the proven libx264 path. Any failure falls back to libx264.
        mode = os.environ.get("BLINK_ENCODER", "software").strip().lower()
        hardware = pick_hardware_h264(ffmpeg, system) if mode in ("auto", "hardware") else None
        if hardware:
            self.events.put(("log", "المرمّز العتادي مفعّل: " + hardware[1]))
            encoder_args = ["-vsync", "0", *hardware, "-pix_fmt", "yuv420p", "-b:v", str(target_bitrate),
                            "-maxrate", str(max_rate), "-bufsize", str(buffer_size), "-g", str(max(1, fps)),
                            "-flush_packets", "1", "-avioflags", "direct", "-f", "h264", "pipe:1"]
        else:
            if mode == "hardware":
                self.events.put(("log", "لم يتوفر مرمّز عتادي صالح؛ سيُستخدم libx264."))
            encoder_args = None
        x264 = ["-an", "-vf", f"scale={width}:{height}:force_original_aspect_ratio=decrease:flags=fast_bilinear,pad={width}:{height}:(ow-iw)/2:(oh-ih)/2",
                "-vsync", "0", "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
                "-pix_fmt", "yuv420p", "-threads", "0", "-b:v", str(target_bitrate),
                "-maxrate", str(max_rate), "-bufsize", str(buffer_size), "-g", str(max(1, fps)),
                "-bf", "0", "-refs", "1", "-x264-params",
                f"aud=1:repeat-headers=1:keyint={fps}:min-keyint={fps}:scenecut=0:bframes=0:rc-lookahead=0:sync-lookahead=0:sliced-threads=1",
                "-flush_packets", "1", "-avioflags", "direct", "-f", "h264", "pipe:1"]
        if encoder_args is not None:
            # Same scaling filter as the software path; only the codec options differ.
            return common + capture + ["-an", "-vf", x264[2]] + encoder_args
        return common + capture + x264

    def start_video_sender(self):
        if "video" in self.active_processes:
            messagebox.showinfo("B-Link Nova", ui_text("هناك جلسة شاشة نشطة بالفعل."))
            return
        if not self._require_tools(["ffmpeg"]):
            return
        host = self.host_var.get().strip()
        code = re.sub(r"[\s-]", "", self.code_var.get()).lower()
        ffmpeg = None
        sender = None
        try:
            port = int(self.port_var.get())
            ipaddress.IPv4Address(host)
            if not (1 <= port <= 65535) or not re.fullmatch(r"[0-9a-f]{20}", code):
                raise ValueError("المنفذ غير صالح أو رمز الاقتران لا يحتوي 20 خانة hex.")
            width, height = [int(x) for x in self.resolution_var.get().split("x")]
            fps = int(self.fps_var.get())
            capture_cmd = self._capture_command(width, height, fps)
            ffmpeg = subprocess.Popen(capture_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
            sender = subprocess.Popen([self._find_blink(), "video-live-send", host, str(port), code,
                                       str(width), str(height), str(fps)], stdin=ffmpeg.stdout,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, bufsize=0)
            if ffmpeg.stdout:
                ffmpeg.stdout.close()
            self.active_processes["video"] = sender
            self.active_processes["capture"] = ffmpeg
            self.header_status.configure(text=ui_text("● جارٍ الاتصال بالمستقبل…"), fg=MUTED)
            self.events.put(("log", f"بدأ التقاط الشاشة وإرسال H.264 إلى {host}:{port} بجودة {width}x{height}@{fps}."))
            self._spawn_reader(sender, label="video_sender")
            threading.Thread(target=self._read_capture_errors, args=(ffmpeg,), daemon=True).start()
            threading.Thread(target=self._watch_sender, args=(sender, ffmpeg), daemon=True).start()
        except Exception as exc:
            for proc in (sender, ffmpeg):
                if proc and proc.poll() is None:
                    try:
                        proc.terminate()
                        proc.wait(timeout=2)
                    except Exception:
                        try:
                            proc.kill()
                        except Exception:
                            pass
            messagebox.showerror(ui_text("تعذر بدء الإرسال"), ui_text(str(exc)))

    def _read_capture_errors(self, proc: subprocess.Popen):
        if not proc.stderr:
            return
        for line in iter(proc.stderr.readline, b""):
            text = line.decode("utf-8", "replace").strip()
            if text:
                self.events.put(("log", "FFmpeg: " + text))

    def _watch_sender(self, sender: subprocess.Popen, capture: subprocess.Popen):
        sender.wait()
        if capture.poll() is None:
            capture.terminate()
        try:
            capture.wait(timeout=3)
        except subprocess.TimeoutExpired:
            capture.kill()
        # The stderr reader emits the single process_end event and removes the
        # sender from active_processes. This watcher only owns FFmpeg cleanup.
        self.active_processes.pop("capture", None)

    def stop_screen_session(self, restart_discovery=True):
        # Stop the local AAC playback side channel before closing the receiver process.
        if self.audio_receiver:
            try:
                self.audio_receiver.close()
            except Exception as exc:
                self.events.put(("log", f"تعذر إغلاق مشغل الصوت: {exc}"))
            self.audio_receiver = None
        self.receiver_host = None
        # Fence any late FFmpeg decoder callbacks before terminating child processes.
        self.video_session_generation += 1
        if self.control_writer:
            self.control_writer.stop()
            self.control_writer = None
        for key in ("video", "capture"):
            proc = self.active_processes.pop(key, None)
            if proc and key == "video" and proc.stdin:
                try:
                    proc.stdin.close()  # wakes the bounded stdin control reader in blink
                except Exception:
                    pass
            if proc and proc.poll() is None:
                try:
                    proc.terminate()
                    proc.wait(timeout=2)
                except Exception:
                    try:
                        proc.kill()
                    except Exception:
                        pass
        if self.player:
            try:
                if self.player.stdin:
                    self.player.stdin.close()
                if self.player.poll() is None:
                    self.player.terminate()
                    self.player.wait(timeout=2)
            except Exception:
                try:
                    self.player.kill()
                except Exception:
                    pass
            self.player = None
        self._clear_viewer_frame()
        self.header_status.configure(text=ui_text("● غير متصل"), fg=MUTED)
        self.qr_hint.configure(text=ui_text("تم إيقاف استقبال/إرسال الشاشة"))
        self.mdns.unadvertise()
        if restart_discovery:
            self.mdns.start_browse(restart=True)
        self.log("تم إيقاف جلسة الشاشة وتحرير عمليات FFmpeg.")

    def choose_file_destination(self):
        path = filedialog.asksaveasfilename(title="حفظ الملف المستلم", initialfile="blink_received.bin")
        if path:
            self.file_dest_var.set(path)

    def choose_file_source(self):
        path = filedialog.askopenfilename(title="اختيار ملف للإرسال")
        if path:
            self.file_source_var.set(path)

    def start_file_receiver(self):
        if "video" in self.active_processes:
            messagebox.showwarning(ui_text("المنفذ مشغول"), ui_text("أوقف جلسة الشاشة أولاً؛ الاستقبال يستخدم المنفذ 47000."))
            return
        if "file_receive" in self.active_processes:
            messagebox.showinfo("B-Link Nova", ui_text("استقبال الملفات يعمل بالفعل."))
            return
        if not self._require_tools([]):
            return
        path = self.file_dest_var.get().strip()
        if not path:
            messagebox.showerror(ui_text("مسار ناقص"), ui_text("حدد مكان حفظ الملف."))
            return
        host = private_ipv4()
        if not host:
            messagebox.showerror(ui_text("الشبكة"), ui_text("تعذر تحديد عنوان IPv4 محلي."))
            return
        try:
            proc = subprocess.Popen([self._find_blink(), "receive", str(DEFAULT_PORT), path, "1", "0.0.0.0"],
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                    encoding="utf-8", errors="replace", bufsize=1)
            self.active_processes["file_receive"] = proc
            self.mdns.advertise(DEFAULT_PORT, host)
            self.header_status.configure(text=ui_text("● بانتظار ملف"), fg=SUCCESS)
            threading.Thread(target=self._read_file_receiver, args=(proc, host), daemon=True).start()
        except Exception as exc:
            messagebox.showerror(ui_text("تعذر بدء استقبال الملف"), ui_text(str(exc)))

    def _read_file_receiver(self, proc: subprocess.Popen, host: str):
        if proc.stdout:
            for line in proc.stdout:
                line = line.strip()
                self.events.put(("log", line))
                match = re.search(r"pairing code:\s*([0-9a-fA-F]{20})", line)
                if match:
                    self.events.put(("log", f"رمز استقبال الملف: {match.group(1).lower()} — أدخله في الحاسوب المرسل فقط."))
        rc = proc.wait()
        self.active_processes.pop("file_receive", None)
        self.events.put(("process_end", f"انتهى استقبال الملف (exit={rc}).", "file_receive"))

    def stop_file_receiver(self):
        proc = self.active_processes.pop("file_receive", None)
        if proc and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=2)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass
        self.mdns.unadvertise()
        self.header_status.configure(text=ui_text("● غير متصل"), fg=MUTED)
        self.log("تم إيقاف خدمة استقبال الملفات.")

    def send_file(self):
        if not self._require_tools([]):
            return
        path = self.file_source_var.get().strip()
        host = self.file_host_var.get().strip()
        code = re.sub(r"[\s-]", "", self.file_code_var.get()).lower()
        if not path or not Path(path).is_file():
            messagebox.showerror(ui_text("ملف غير صالح"), ui_text("اختر ملفاً موجوداً للإرسال."))
            return
        if not re.fullmatch(r"[0-9a-f]{20}", code):
            messagebox.showerror(ui_text("رمز الاقتران"), ui_text("أدخل 20 خانة hexadecimal."))
            return
        try:
            ipaddress.IPv4Address(host)
            proc = subprocess.Popen([self._find_blink(), "send", host, str(DEFAULT_PORT), code, path],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                    encoding="utf-8", errors="replace")
            self.active_processes["file_send"] = proc
            threading.Thread(target=self._read_simple_process, args=(proc, "إرسال الملف"), daemon=True).start()
            self.header_status.configure(text=ui_text("● جارٍ نقل الملف"), fg=SUCCESS)
        except Exception as exc:
            messagebox.showerror(ui_text("تعذر إرسال الملف"), ui_text(str(exc)))

    def _read_simple_process(self, proc, label):
        if proc.stdout:
            for line in proc.stdout:
                self.events.put(("log", line.strip()))
        rc = proc.wait()
        for key, value in list(self.active_processes.items()):
            if value is proc:
                self.active_processes.pop(key, None)
        self.events.put(("process_end", f"{label}: {'نجح' if rc == 0 else 'فشل'} (exit={rc}).", "file_send"))

    def refresh_devices(self):
        self.devices.clear()
        self._render_devices()
        if self.mdns:
            self.mdns.start_browse(restart=True)
        self.log("تم طلب تحديث قائمة الأجهزة. قد يستغرق mDNS عدة ثوانٍ.")

    def _render_devices(self):
        if not hasattr(self, "device_list"):
            return
        self.device_list.delete(0, "end")
        for name, data in sorted(self.devices.items()):
            suffix = f" [{data.get('platform')}]" if data.get("platform") else ""
            self.device_list.insert("end", ui_text(f"{name}  —  {data['host']}:{data['port']}{suffix}"))
        if hasattr(self, "device_count"):
            self.device_count.configure(text=ui_text(f"{len(self.devices)} جهاز"))

    def select_device(self, _event=None):
        selection = self.device_list.curselection()
        if not selection:
            return
        name = self.device_list.get(selection[0]).split("  —  ")[0]
        data = self.devices.get(name)
        if data:
            self.host_var.set(data["host"])
            self.port_var.set(str(data["port"]))
            self.file_host_var.set(data["host"])
            self.device_hint.configure(text=ui_text(f"تم اختيار {name}. أدخل رمز الاقتران الظاهر على الجهاز لإكمال المصادقة."))

    def close(self):
        if self._qr_timer_after is not None:
            try:
                self.root.after_cancel(self._qr_timer_after)
            except tk.TclError:
                pass
            self._qr_timer_after = None
        for key, proc in list(self.active_processes.items()):
            if proc and proc.poll() is None:
                try:
                    proc.terminate()
                except Exception:
                    pass
        self.stop_screen_session(restart_discovery=False)
        self._close_viewer()
        self.stop_file_receiver()
        self.mdns.close()
        self.root.destroy()


def main():
    root = tk.Tk()
    BLinkDesktop(root)
    root.mainloop()


if __name__ == "__main__":
    main()
