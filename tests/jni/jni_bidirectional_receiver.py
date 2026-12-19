#!/usr/bin/env python3
"""Host-JVM bidirectional JNI test: secure UDP receiver callbacks + sender; not an Android test."""
import os
import pathlib
import shutil
import socket
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]


def need(command):
    if shutil.which(command) is None:
        raise SystemExit(f"SKIP bidirectional JNI test: {command} is not installed")


def main():
    for command in ("g++", "javac", "java", "ldconfig"):
        need(command)
    javac = pathlib.Path(shutil.which("javac")).resolve()
    jdk = javac.parents[1]
    jni = jdk / "include"
    platform = jni / ("win32" if os.name == "nt" else "darwin" if os.sys.platform == "darwin" else "linux")
    if not (jni / "jni.h").exists() or not platform.exists():
        raise SystemExit(f"SKIP bidirectional JNI test: JNI headers unavailable under {jdk}")
    libs = subprocess.run(["ldconfig", "-p"], check=True, capture_output=True, text=True).stdout
    sodium = next((pathlib.Path(line.split("=>", 1)[1].strip()) for line in libs.splitlines()
                   if "libsodium.so" in line and "=>" in line and
                   pathlib.Path(line.split("=>", 1)[1].strip()).exists()), None)
    if sodium is None:
        raise SystemExit("SKIP bidirectional JNI test: shared libsodium not found")

    with tempfile.TemporaryDirectory(prefix="blink-jni-receiver-") as temp:
        temp = pathlib.Path(temp)
        libdir, classes = temp / "lib", temp / "classes"
        libdir.mkdir(); classes.mkdir()
        native = libdir / "libblink_native.so"
        subprocess.run([
            "g++", "-std=c++17", "-O0", "-Wall", "-Wextra", "-Werror=return-type",
            "-fPIC", "-shared", "-I", str(ROOT), "-I", str(jni), "-I", str(platform),
            str(ROOT / "android/app/src/main/cpp/blink_jni.cpp"),
            str(ROOT / "android/app/src/main/cpp/blink_receiver_jni.cpp"),
            str(sodium), "-pthread", "-o", str(native)
        ], check=True)
        java_sources = [
            ROOT / "tests/jni/org/blink/app/capture/NativeVideoTransport.java",
            ROOT / "tests/jni/org/blink/app/capture/NativeVideoReceiver.java",
            ROOT / "tests/jni/JniReceiverHarness.java",
        ]
        subprocess.run(["javac", "-d", str(classes), *map(str, java_sources)], check=True)
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
        sock.close()
        result = subprocess.run([
            "java", f"-Djava.library.path={libdir}", "-cp", str(classes),
            "JniReceiverHarness", str(port)
        ], capture_output=True, text=True, timeout=15)
        if result.returncode != 0:
            raise RuntimeError(f"bidirectional JNI harness failed:\n{result.stdout}\n{result.stderr}")
        print(result.stdout.strip())
        print("Native Responder -> JNI callbacks -> Java listener: PASS")
        print("Native Sender -> Noise/BLP -> UDP -> Native Responder: PASS")
        print("NOTE: host JVM / loopback only; Android runtime and Wi-Fi not tested.")


if __name__ == "__main__":
    main()
