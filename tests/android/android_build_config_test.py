#!/usr/bin/env python3
"""Static guardrails for the Android build configuration (not an APK build)."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
checks = []

def check(condition: bool, label: str) -> None:
    checks.append((condition, label))
    print(("ok   " if condition else "FAIL ") + label)

root_gradle = (ROOT / "android/build.gradle").read_text()
app_gradle = (ROOT / "android/app/build.gradle").read_text()
manifest = (ROOT / "android/app/src/main/AndroidManifest.xml").read_text()
workflow = (ROOT / ".github/workflows/android-apk.yml").read_text()
build_script = (ROOT / "build.sh").read_text()
cmake = (ROOT / "android/app/src/main/cpp/CMakeLists.txt").read_text()
aar_script = (ROOT / "android/scripts/build-libsodium-aar.sh").read_text()
capture = (ROOT / "android/app/src/main/java/org/blink/app/capture/CaptureService.kt").read_text()
video_sink = (ROOT / "android/app/src/main/java/org/blink/app/capture/NativeBLinkVideoSink.kt").read_text()
bitrate_controller = (ROOT / "android/app/src/main/java/org/blink/app/capture/AdaptiveBitrateController.kt").read_text()
recovery_gate = (ROOT / "android/app/src/main/java/org/blink/app/capture/VideoRecoveryGate.kt").read_text()
decoder = (ROOT / "android/app/src/main/java/org/blink/app/capture/H264SurfaceDecoder.kt").read_text()
main_activity = (ROOT / "android/app/src/main/java/org/blink/app/MainActivity.kt").read_text()
remote_control = (ROOT / "android/app/src/main/java/org/blink/app/RemoteControlAccessibilityService.kt").read_text()
remote_touch_protocol = (ROOT / "android/app/src/main/java/org/blink/app/capture/RemoteTouchProtocol.kt").read_text()
remote_touch_coordinates = (ROOT / "android/app/src/main/java/org/blink/app/capture/RemoteTouchCoordinates.kt").read_text()
quality_profile = (ROOT / "android/app/src/main/java/org/blink/app/capture/VideoQualityProfile.kt").read_text()
receiver_activity = (ROOT / "android/app/src/main/java/org/blink/app/ReceiverActivity.kt").read_text()
audio_capture = (ROOT / "android/app/src/main/java/org/blink/app/capture/AudioPlaybackStreamer.kt").read_text()
audio_decoder = (ROOT / "android/app/src/main/java/org/blink/app/capture/AacAudioDecoder.kt").read_text()
audio_freshness = (ROOT / "android/app/src/main/java/org/blink/app/capture/AudioFrameFreshnessGate.kt").read_text()
audio_profile = (ROOT / "android/app/src/main/java/org/blink/app/capture/AudioStreamProfile.kt").read_text()
audio_enhancer = (ROOT / "android/app/src/main/java/org/blink/app/capture/PcmAudioEnhancer.kt").read_text()
jni_suite = (ROOT / "tests/jni/jni_suite.py").read_text()
audio_transport = (ROOT / "core/transport/audio_stream.hpp").read_text()
receiver_native = (ROOT / "android/app/src/main/cpp/blink_receiver_jni.cpp").read_text()
sender_native = (ROOT / "android/app/src/main/cpp/blink_jni.cpp").read_text()
protocol = (ROOT / "core/protocol/blp.hpp").read_text()
accessibility_config = (ROOT / "android/app/src/main/res/xml/remote_control_accessibility_service.xml").read_text()

agp = re.search(r"com\.android\.application' version '([^']+)'", root_gradle)
kgp = re.search(r"org\.jetbrains\.kotlin\.android' version '([^']+)'", root_gradle)
gradle = re.search(r"gradle-version:\s*'([^']+)'", workflow)
ndk = re.search(r"ndkVersion\s*'([^']+)'", app_gradle)

check(bool(agp and agp.group(1) == "8.6.1"), "AGP is pinned to 8.6.1")
check(bool(kgp and kgp.group(1) == "2.1.20"), "Kotlin Gradle Plugin 2.1.20 supports the selected AGP/Gradle line")
check(bool(gradle and gradle.group(1) == "8.7"), "Gradle 8.7 matches the AGP 8.6 minimum")
check(bool(ndk and ndk.group(1) == "27.2.12479018" and ndk.group(1) in workflow), "Android NDK version is consistent between Gradle and CI")
check("versionCode 20" in app_gradle and "versionName '0.9.2-phone-ui-dev'" in app_gradle,
      "Android package version is 0.9.2-phone-ui-dev with a fresh versionCode")
check("compileSdk 35" in app_gradle and "targetSdk 35" in app_gradle and "minSdk 26" in app_gradle,
      "Android API levels are explicitly pinned")
qr_codec = (ROOT / "android/app/src/main/java/org/blink/app/PairingQrCodec.kt").read_text()
check("put(EncodeHintType.MARGIN, 4)" in qr_codec,
      "Android QR renderer includes the standard four-module quiet zone")
check('B-Link Nova' in (ROOT / "android/app/src/main/res/values/strings.xml").read_text() and
      '@mipmap/ic_launcher' in manifest and
      (ROOT / "android/app/src/main/res/drawable-nodpi/b_link_nova_logo.png").is_file(),
      "Android uses the B-Link Nova name and shared high-resolution brand artwork")
check('B-LINK NOVA' in main_activity and 'showQuickGuide()' in main_activity and
      'B-LINK NOVA' in receiver_activity,
      "Sender and receiver screens share the new brand and quick-start guidance")
check("abiFilters 'arm64-v8a', 'armeabi-v7a', 'x86_64'" in app_gradle,
      "APK targets the documented Android ABIs")
check('android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION' in manifest and
      'android:foregroundServiceType="mediaProjection"' in manifest,
      "Manifest declares MediaProjection foreground-service permission and type")
check('android:usesCleartextTraffic="false"' in manifest,
      "Application does not opt into cleartext network traffic")
check("FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION" in capture and
      "createScreenCaptureIntent()" in main_activity,
      "Capture flow uses explicit user consent and typed foreground service")
check('HandlerThread("BLink-H264-encoder")' in capture and
      "handler.post { configureAndStartEncoder(width, height, density, handler) }" in capture and
      "private fun configureAndStartEncoder" in capture,
      "MediaCodec discovery/configuration runs off the Android main thread")
check("capturePermissionPending" in main_activity and
      "if (capturePermissionPending)" in main_activity and
      "startForegroundService(service)" in main_activity and "catch (error: Exception)" in main_activity,
      "Screen/audio permission prompts are de-duplicated and foreground-service failures are surfaced")
check('HandlerThread("BLink-Connection-Setup")' in capture and
      "streamingSink.awaitConnected(55" in capture and
      "mainHandler.post" in capture and
      "worker.interrupt()" in capture and "setupThread = null" in capture,
      "Secure pairing wait runs off the Android main thread and can be cancelled")
check("awaitTermination" not in video_sink and
      "executor.shutdown()" in video_sink,
      "Native sender shutdown does not block Android lifecycle callbacks")
check("CaptureService.ACTION_STATUS" in main_activity and
      "registerReceiver(captureStatusReceiver" in main_activity,
      "Sender UI receives live capture and connection status updates")
check("recordEncodedFrame(bytes.size)" in capture and "الترميز: %.1f إطار/ث" in capture,
      "Sender reports measured encoder FPS and encoded bitrate")
check("transport?.snapshot()" in capture and "encoder?.setParameters(parameters)" in capture,
      "Sender applies adaptive MediaCodec bitrate updates from transport telemetry")
check("PARAMETER_KEY_VIDEO_BITRATE" in capture and "PARAMETER_KEY_REQUEST_SYNC_FRAME" in capture,
      "Adaptive sender can reduce bitrate and request an IDR after congestion")
check("queueCapacity" in bitrate_controller and "droppedFrames" in bitrate_controller and
      "cleanWindows >= 3" in bitrate_controller and "floorBitrate" in bitrate_controller,
      "Adaptive bitrate controller has bounded queue-pressure response and recovery hysteresis")
check("recoveryGate.shouldSend(keyFrame)" in video_sink and
      "recoveryGate.onSendResult(keyFrame, sent)" in video_sink and
      "waitingForKeyFrame = false" in recovery_gate and
      "fun onSendResult" in recovery_gate,
      "Sender recovery gate reopens only after successful keyframe submission")
check("ArrayBlockingQueue<Runnable>(2)" in video_sink,
      "Sender queue limits stale-frame latency to two queued access units")
check("onKeyFrameNeeded" in video_sink and "requestKeyFrameSafely()" in video_sink and
      "requestSyncFrame(\"transport recovery\")" in capture and
      "PARAMETER_KEY_REQUEST_SYNC_FRAME" in capture and
      "@Volatile private var encoder: MediaCodec?" in capture,
      "New transport recovery requests a MediaCodec IDR immediately rather than waiting for telemetry")
check("codecConfigNeedsSend" in video_sink and
      "latestConfig" in video_sink and
      "nativeSetFormat(handle, latestConfig.first" in video_sink,
      "A keyframe retries codec configuration if its earlier send failed")
check("cancelOnReject = false" in video_sink and "task.cancel()" in video_sink,
      "Rejected keyframe tasks remain owned until overflow recovery retries or wipes them")
check("AtomicLong(0L)" in video_sink and "fun snapshot(): VideoTransportSnapshot" in video_sink and
      "lastSuccessfulSendElapsedMs" in video_sink,
      "Transport exports atomic send/drop/error telemetry for adaptive control")
check("إطار/ث" in decoder and "droppedFrames" in decoder and
      "droppedFrames.incrementAndGet()" in decoder,
      "Receiver reports decoder FPS and counts backpressure/keyframe-recovery drops")
video_stream = (ROOT / "core/transport/video_stream.hpp").read_text()
check("kMaxVideoQueueBytes" in video_stream and "pendingBytes_" in video_stream and
      "partialLifetime_" in video_stream and "expiredFrames()" in video_stream,
      "Native receiver bounds partial H.264 reassembly memory and expires stale fragments")
check("find_package(sodium REQUIRED CONFIG)" in cmake and
      "sodium::sodium" in cmake,
      "Native Android target links the Prefab libsodium module")
check("minisign -Vm" in aar_script and
      "libsodium-" in aar_script and
      "stable.tar.gz" in aar_script and
      ".minisig" in aar_script and
      "MINISIGN_PUBLIC_KEY" in aar_script,
      "Pinned libsodium source archive is verified before native compilation")
check(":app:assembleDebug" in workflow and "B-Link-debug-apk" in workflow,
      "GitHub Actions assembles and uploads the debug APK")
check("tests/jni/jni_suite.py" in build_script and
      "tests/jni/jni_video_roundtrip.py" not in build_script and
      "tests/jni/jni_bidirectional_receiver.py" not in build_script,
      "Native CI compiles the host JNI library once for both harnesses")
check("ECONOMY" in quality_profile and "BALANCED" in quality_profile and "SMOOTH" in quality_profile and "HIGH" in quality_profile and
      "fun dimensions(sourceWidth: Int, sourceHeight: Int)" in quality_profile and
      "fun resolutionCandidates" in quality_profile and "fun frameRateCandidates" in quality_profile and
      "selectEncoder(width, height)" in capture and "widthAlignment" in capture and "heightAlignment" in capture and
      "areSizeAndRateSupported(alignedWidth, alignedHeight" in capture,
      "Capture presets preserve aspect ratio and negotiate codec-aligned device-supported resolution and frame rate")
check("qualityProfile.dimensions" in capture and "MediaFormat.KEY_FRAME_RATE, fps" in capture and
      "bitrateCeiling" in capture,
      "Sender applies selected capture resolution, frame rate and adaptive bitrate ceiling")
check("sendH264AccessUnitPackets" in sender_native and "sessionGeneration" in sender_native,
      "Large video access units release the session lock per UDP fragment and abort across reconnect generations")
check("CAPTURE_BUFFER_MS = 40" in audio_capture and "TARGET_TRACK_BUFFER_MS = 50" in audio_decoder and "MAX_AUDIO_LATENESS_US = 80_000L" in audio_decoder,
      "Audio capture/playback queues are bounded for a tighter live-edge budget")
check("STUDIO" in audio_profile and "256_000" in audio_profile,
      "AAC profile supports up to 256 kbps without changing its 48 kHz capture clock")
check("3840" in quality_profile and "ULTRA" in quality_profile,
      "Video quality presets include a negotiated 4K/30 target with fallback tiers")
check("maxQueuedFrames = 3" in decoder and "MediaFormat.KEY_LOW_LATENCY" in decoder and
      "INPUT_WAIT_US" in decoder and "OUTPUT_WAIT_US" in decoder,
      "Receiver uses a three-frame low-latency decode queue with bounded input/output waits")
check("enum class RemoteTouchProtocol" not in remote_touch_protocol and "fun encode(event: TouchEvent)" in remote_touch_protocol and "fun decode(bytes: ByteArray)" in remote_touch_protocol and
      "MAX_POINTERS = 5" in remote_touch_protocol and "SequenceGate" in remote_touch_protocol and
      "normalized" in remote_touch_protocol,
      "Remote touch messages support up to five validated, sequenced pointers")
check('android:name=".RemoteControlAccessibilityService"' in manifest and
      'android.permission.BIND_ACCESSIBILITY_SERVICE' in manifest and
      'android:exported="true"' in manifest and 'android:canPerformGestures="true"' in accessibility_config,
      "Remote-control service is declared as an explicit Android Accessibility opt-in")
check("dispatchGesture" in remote_control and "visible text" in remote_control and
      "ACTION_CANCEL" in remote_control and "getRealMetrics(metrics)" in remote_control and
      "override fun onUnbind" in remote_control and "StrokeDescription(path" in remote_control and
      "MAX_POINTERS" in remote_control and "sequenceGate.accept" in remote_control and
      "continueStroke(path" in remote_control and "SEGMENT_DURATION_MS" in remote_control and
      "MAX_QUEUED_EVENTS" in remote_control and "activePointers.keys + pointerById.keys" in remote_control and
      "lastElapsedMs = -1L" in remote_control,
      "Remote touch streams bounded continued multi-stroke segments with stale-sequence and queue protection")
check("EXTRA_REMOTE_CONTROL_ENABLED" in capture and "RemoteControlAccessibilityService.isAvailable()" in capture and
      "remoteStillAllowed" in capture and "remoteControlEnabled" in capture and
      "cancelPendingGesture()" in capture and "controlWasAllowed" in capture,
      "Remote touch is gated by live app opt-in and revocation cancels any incomplete gesture")
check("ACTION_POINTER_DOWN" in receiver_activity and "ACTION_POINTER_UP" in receiver_activity and
      "event.getPointerId(index)" in receiver_activity and "receiver?.sendControl(payload)" in receiver_activity and
      "controlEnabled" in receiver_activity and "nextTouchSequence()" in receiver_activity and
      "RemoteTouchCoordinates.map" in receiver_activity,
      "Viewer sends sequenced multi-pointer touch snapshots, including pointer-down/up and cancel")
check("clampToImage" in remote_touch_coordinates and "rawX.isFinite()" in remote_touch_coordinates and
      "rawY.isFinite()" in remote_touch_coordinates,
      "Touch coordinate mapping rejects invalid geometry and excludes letterbox bars")
check("Control = 8" in protocol and "sendControl(const Bytes& payload)" in (ROOT / "core/transport/secure_link.hpp").read_text() and
      "controlSendTimes.size() >= 120" in receiver_native and
      "payload.size() > 320" in receiver_native and "payload.size() > 320" in (ROOT / "core/transport/secure_link.hpp").read_text() and
      "nativeSendControl" in receiver_native and "nativePollControl" in sender_native and
      "packet->payload.size() >= 9 && packet->payload.size() <= 320" in sender_native,
      "Remote touch/keyboard uses bounded authenticated reverse-direction packets with a native rate limit")
check("FLAG_KEEP_SCREEN_ON" in receiver_activity and "KEY_KEEP_SCREEN_AWAKE" in receiver_activity and
      "receiverConnected &&" in receiver_activity and "applyKeepScreenAwake()" in receiver_activity,
      "Receiver can keep its preview awake only while connected, with a battery-saving user toggle")
check("TONE_PROP_ACK" in (ROOT / "android/app/src/main/java/org/blink/app/SoundFeedback.kt").read_text() and
      "أصوات تنبيه الاتصال والانقطاع" in main_activity and
      "تم إنشاء الاتصال المشفّر" in main_activity and "انقطع" in main_activity,
      "Connection/disconnection sound alerts remain optional and separate from streamed playback audio")
check("updatingRemoteSwitch = true" in main_activity and
      'setNegativeButton("لاحقاً", null)' in main_activity and
      'setPositiveButton("موافقة وفتح الإعدادات")' in main_activity and
      'prefs.edit().putBoolean(KEY_REMOTE, true).apply()' in main_activity,
      "Remote-control consent is persisted only after the user explicitly accepts")
keyboard_protocol = (ROOT / "android/app/src/main/java/org/blink/app/capture/RemoteKeyboardProtocol.kt").read_text()
keyboard_ime = (ROOT / "android/app/src/main/java/org/blink/app/RemoteKeyboardInputMethodService.kt").read_text()
check("RemoteKeyboardInputMethodService" in remote_control and
      "RemoteKeyboardInputMethodService.dispatchRemoteKey" in remote_control and
      "RemoteKeyboardInputMethodService.dispatchRemoteText" in remote_control and
      'android:name=".RemoteKeyboardInputMethodService"' in manifest and
      "android.permission.BIND_INPUT_METHOD" in manifest,
      "Keyboard events are delivered through the correctly declared optional B-Link IME service")
check("MAX_MESSAGE_SIZE = 320" in keyboard_protocol and "SequenceGate" in keyboard_protocol and
      "CodingErrorAction.REPORT" in keyboard_protocol and "KeyCharacterMap.VIRTUAL_KEYBOARD" in keyboard_ime and
      "onEvaluateInputViewShown(): Boolean = false" in keyboard_ime,
      "Keyboard protocol bounds UTF-8 text, sequences key/system actions, and uses an explicit hidden IME")
check("GLOBAL_ACTION_HOME" in remote_control and "GLOBAL_ACTION_RECENTS" in remote_control and
      "SYSTEM_QUICK_SETTINGS" in remote_control and "ClipboardManager" not in remote_control,
      "System navigation is supported without silently replacing the phone clipboard")


check('android.permission.RECORD_AUDIO' in manifest and
      'REQUEST_AUDIO_PERMISSION' in main_activity and 'AudioPlaybackCaptureConfiguration.Builder(projection)' in audio_capture,
      "Android playback capture requires an explicit runtime RECORD_AUDIO grant and active MediaProjection consent")
check('AudioAttributes.USAGE_MEDIA' in audio_capture and 'AudioAttributes.USAGE_GAME' in audio_capture and
      'AudioAttributes.USAGE_UNKNOWN' in audio_capture and 'Build.VERSION_CODES.Q' in audio_capture,
      "Playback capture is limited to eligible media/game usages on Android 10+")
check('enhancementEnabled' in audio_capture and 'enhancer.process(input, aligned)' in audio_capture and
      'audioEnhancementSwitch' in main_activity and 'EXTRA_AUDIO_ENHANCEMENT_ENABLED' in capture,
      "Sender applies user-selectable PCM loudness enhancement before AAC encoding")
check('TARGET_RMS' in audio_enhancer and 'MAX_GAIN' in audio_enhancer and
      'softLimit' in audio_enhancer and 'COMPRESSOR_RATIO' in audio_enhancer,
      "PCM enhancer uses smoothed AGC, compression, DC/rumble filtering and peak limiting")
check('MediaFormat.MIMETYPE_AUDIO_AAC' in audio_capture and
      'AACObjectLC' in audio_capture and 'SAMPLE_RATE = 48_000' in audio_capture and
      'CHANNELS = 2' in audio_capture and 'MediaCodec.CONFIGURE_FLAG_ENCODE' in audio_capture,
      "Sender encodes captured playback as 48 kHz stereo AAC-LC")
check('48_000' in audio_profile and '64_000' in audio_profile and '128_000' in audio_profile and '192_000' in audio_profile and '256_000' in audio_profile and
      'KEY_AUDIO_PROFILE' in main_activity and 'selectedAudioProfile().bitrate' in main_activity,
      "Sender exposes five persisted AAC quality presets from 48 to 256 kbps")
check('nativeSendAudio' in video_sink and 'nativeSendAudio' in sender_native and
      'sendAacAudioPacket' in sender_native and 'sendAacAudioPacket' in audio_transport,
      "AAC packets use the same authenticated encrypted session as screen video")
check('Audio = 9' in protocol and 'kMaxAudioAccessUnit = 1150' in audio_transport and
      'sampleRate > 65535' in audio_transport and 'kAudioFlagCodecConfig' in audio_transport,
      "AAC packet type has bounded payloads and explicit codec-configuration metadata")
check('onNativeAudioConfig' in receiver_native and 'onNativeAudioFrame' in receiver_native and
      'onAudioConfig' in receiver_activity and 'onAudioFrame' in receiver_activity,
      "Receiver JNI routes AAC configuration and timed audio access units to Kotlin")
check('MediaFormat.MIMETYPE_AUDIO_AAC' in audio_decoder and 'AudioTrack.MODE_STREAM' in audio_decoder and
      'PERFORMANCE_MODE_LOW_LATENCY' in audio_decoder and 'maxPending = 8' in audio_decoder and
      'AudioFrameFreshnessGate(MAX_AUDIO_LATENESS_US)' in audio_decoder and 'isFresh(ptsUs, streamGeneration)' in audio_decoder and 'freshnessGate.reset()' in audio_decoder and
      'cachedCodecConfig?.contentEquals(copy)' in audio_decoder and 'reportDecodeStats()' in audio_decoder,
      "Receiver decodes AAC on a bounded worker, resyncs configs and reports output quality")
check('AudioFrameOrderGate audioOrder' in receiver_native and 'audioOrder.acceptConfig(audio.frame)' in receiver_native and
      'audioOrder.acceptFrame(audio.frame)' in receiver_native,
      "Receiver drops late/reordered AAC access units and waits for codec configuration first")
check('تشغيل صوت الهاتف المرسل' in receiver_activity and 'audioVolumeSeek' in receiver_activity and
      'setMuted' in audio_decoder and 'setVolume' in audio_decoder,
      "Receiver provides independent mute and output-volume controls")
check('audioOutputEnabled' in receiver_activity and 'audioOutputVolume' in receiver_activity and
      'audioDecoderLock' in receiver_activity and 'audioOutputSwitch.isChecked' not in receiver_activity,
      "JNI audio callbacks avoid touching Android Views from the native worker thread")
check('if (state == "DISCONNECTED" || state == "STOPPED") stopAudioDecoder()' in receiver_activity and
      receiver_activity.index('if (state == "DISCONNECTED" || state == "STOPPED") stopAudioDecoder()') < receiver_activity.index('runOnUiThread {', receiver_activity.index('override fun onState')),
      "Receiver tears down the old audio session before dispatching UI state and accepting a reconnect")
check('MediaMuxer(outputFile.absolutePath' in (ROOT / 'android/app/src/main/java/org/blink/app/capture/RecordingMuxerSink.kt').read_text() and
      'B-Link-MP4-writer' in (ROOT / 'android/app/src/main/java/org/blink/app/capture/RecordingMuxerSink.kt').read_text() and
      'MediaMuxer' in (ROOT / 'android/app/src/main/java/org/blink/app/capture/RecordingMuxerSink.kt').read_text() and
      'waitingForKeyFrame = true' in (ROOT / 'android/app/src/main/java/org/blink/app/capture/RecordingMuxerSink.kt').read_text(),
      "MP4 muxer lifecycle is confined to one writer thread and recording begins on a keyframe")
check('resolveNextDiscoveredService' in main_activity and 'pendingNsdResolves' in main_activity and
      'activeNsdServiceNames' in main_activity and 'discoveryGeneration' in main_activity,
      "NSD service resolution is serialized and stale callbacks are fenced after loss/stop")
check('isPrivateIpv4Address(ip)' in main_activity and 'resolvedPort in 1..65535' in main_activity and
      'pendingNsdResolves.none { it.serviceName == name }' in main_activity and
      'pendingNsdResolves.any { it.serviceName == name }' in main_activity and
      'discoveredReceivers[name] = DiscoveredReceiver(name, ip, resolvedPort)' in main_activity,
      "LAN discovery validates endpoints, queues reappearing devices, and deduplicates service rows")
check('safeNsdServiceName' in main_activity and 'onDiscoveryStopped' in main_activity and
      'clearDiscoveredReceivers()' in main_activity and 'discoveryGeneration++' in main_activity,
      "NSD service names are sanitized and terminal discovery callbacks clear stale state")
check('refreshReconnectCountOnSenderWorker' in video_sink and 'nativeReconnectCount(current)' in video_sink and
      'reconnectCount = reconnectCount.get()' in video_sink,
      "Reconnect diagnostics are queried on the serialized JNI sender worker")
check('registerDefaultNetworkCallback' in receiver_activity and 'pairingQrExpiresAtEpochMs' in receiver_activity and
      'preferredLocalIpv4Address' in receiver_activity,
      "Receiver refreshes QR endpoint after network changes without extending its fixed expiry")

check('ScrollView(this)' in receiver_activity and 'panelHeight' in receiver_activity and
      'معاينة الشاشة' in receiver_activity and 'تحكم اختياري متعدد اللمس' in receiver_activity,
      "Receiver settings are grouped in a bounded scroll panel while preview keeps remaining screen space")
check('CONFIG_REPEAT_INTERVAL_MS = 3000L' in audio_capture and 'sendCodecConfig(config' in audio_capture,
      "Sender periodically refreshes AAC codec config to recover from UDP config loss")
check('AudioRecord.read failed' in audio_capture and 'read == 0' in audio_capture and
      'AAC encoder returned a null input buffer' in audio_capture,
      "Sender distinguishes temporary empty reads from AudioRecord failures")
check('written <= 0' in audio_decoder and 'remaining -= written' in audio_decoder,
      "Receiver handles partial AudioTrack writes instead of silently truncating PCM output")
check('tests/audio/aac_quality_loopback.sh' in build_script,
      "Native build runs AAC-LC bitrate encode/decode compatibility checks when FFmpeg is available")
check('JniAacHarness.java' in jni_suite and 'make_aac_fixture' in jni_suite and
      'JNI_REAL_AAC_ACCESS_UNITS_PASS' in (ROOT / 'tests/jni/JniAacHarness.java').read_text(),
      "Host JNI suite transmits genuine FFmpeg AAC access units over the encrypted session")
check('EXTRA_AUDIO_STREAM_ENABLED' in capture and 'AudioPlaybackStreamer' in capture and
      'audioStreamer?.close()' in capture,
      "Audio capture starts only for a paired stream and is stopped before MediaProjection teardown")

check('val createdEncoder = MediaCodec.createByCodecName' in capture and
      'encoder = createdEncoder' in capture and 'createdEncoder.configure' in capture,
      "Sender retains MediaCodec ownership before configure/start so partial failures are released")
check('val createdCodec = MediaCodec.createEncoderByType' in audio_capture and
      'codec = createdCodec' in audio_capture and 'createdCodec.configure' in audio_capture,
      "AAC capture encoder is retained for cleanup if configure/start fails")
check('val createdDecoder = MediaCodec.createDecoderByType' in audio_decoder and
      'codec = createdDecoder' in audio_decoder and 'createdDecoder.configure' in audio_decoder,
      "AAC receiver decoder is retained for cleanup if configure/start fails")
check('val createdDecoder = MediaCodec.createDecoderByType' in decoder and
      'decoder = createdDecoder' in decoder and 'createdDecoder.configure' in decoder,
      "H.264 receiver decoder is retained for cleanup if configure/start fails")
check('val createdTrack = builder.build()' in audio_decoder and 'track = createdTrack' in audio_decoder and
      'TARGET_TRACK_BUFFER_MS = 50' in audio_decoder,
      "AudioTrack is owned before play and uses a bounded low-latency buffer target")
check('AudioFrameFreshnessGate' in audio_decoder and 'MAX_AUDIO_LATENESS_US = 80_000L' in audio_decoder and
      'newestPtsUs - ptsUs <= maxLatenessUs' in audio_freshness,
      "Audio playback discards stale queued frames instead of playing far behind live video")
check('"الفيديو", "الصوت", "التحكم", "الاتصال"' in main_activity and
      'makeCollapsible(connectCard, initiallyExpanded = false)' in main_activity and
      'last_receiver_host' in main_activity and 'last_receiver_port' in main_activity,
      "Sender groups settings into four tabs, keeps manual connection collapsed and remembers non-secret receiver address fields")
check('android:supportsRtl="true"' in manifest and 'POST_NOTIFICATIONS' in manifest and
      'UiKit.applyInsets' in main_activity and 'installInsets' in receiver_activity,
      "Manifest enables RTL and notifications; both screens handle edge-to-edge system-bar insets")
check('WAKE_LOCK' in manifest and 'PARTIAL_WAKE_LOCK' in capture and 'wakeLock?.takeIf { it.isHeld }?.release()' in capture,
      "Capture holds a bounded partial wake lock and always releases it on teardown")
check('@Volatile var isActive' in capture and 'CaptureService.isActive' in main_activity and
      'setContentIntent(openIntent)' in capture,
      "Capture service exposes session state so a re-opened UI shows the running session; notification opens the app")


recording_sink = (ROOT / "android/app/src/main/java/org/blink/app/capture/RecordingMuxerSink.kt").read_text()
check("MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4" in recording_sink and
      "MediaFormat.MIMETYPE_VIDEO_AVC" in recording_sink and
      "lastPtsUs + 1L" in recording_sink and "ArrayBlockingQueue<Command>(FRAME_QUEUE_CAPACITY + 1)" in recording_sink and
      "FRAME_QUEUE_CAPACITY = 8" in recording_sink,
      "Optional MP4 recorder muxes encoded AVC with monotonic timestamps on a bounded worker")
check("writerFinished.countDown()" in recording_sink and "finalizedSuccessfully.set(true)" in recording_sink and
      "completedRecordingPath()" in recording_sink and "muxer?.release()" in recording_sink,
      "Capture reports MP4 only after muxer stop/release succeeds; incomplete recordings are not advertised")
check("@Synchronized\n    override fun close()" in recording_sink and
      "System.nanoTime()" in recording_sink and "writerFinished.count == 0L" in recording_sink,
      "Recorder close is serialized against codec callbacks and reports only completed unique output files")
check("BUFFER_FLAG_CODEC_CONFIG" in recording_sink and
      "runCatching { recorder?.onFrame" in recording_sink and
      "EXTRA_RECORD_ENABLED" in capture and "KEY_RECORD" in main_activity,
      "Recording skips codec-config samples, is user-opt-in, and fails independently of live streaming")
check("allBlank && !recordSwitch.isChecked" in main_activity and
      "recordSwitch.isChecked" in main_activity,
      "Local-only capture requires explicit MP4 recording consent")
check("recording_muxer_stub_compile.sh" in build_script,
      "Standard build/test script includes the MP4 writer-thread and failure-cleanup harness")

pairing_qr = (ROOT / "android/app/src/main/java/org/blink/app/PairingQrCodec.kt").read_text()
transport_kt = (ROOT / "android/app/src/main/java/org/blink/app/capture/NativeVideoTransport.kt").read_text()
check("com.journeyapps:zxing-android-embedded:4.3.0" in app_gradle and
      "IntentIntegrator.REQUEST_CODE" in main_activity and "PairingQrCodec.decode(contents)" in main_activity and
      ".scheme(\"blink\")" in pairing_qr and ".authority(\"pair\")" in pairing_qr and
      "queryParameterNames == requiredParameters" in pairing_qr and "MAX_FUTURE_MS" in pairing_qr,
      "QR scanner accepts only versioned, bounded-lifetime B-Link pairing payloads")
check('"_blink._udp."' in receiver_activity and "registerService" in receiver_activity and
      "discoverServices(NSD_SERVICE_TYPE" in main_activity and "resolveService" in main_activity,
      "Receiver advertises an NSD service and sender resolves IPv4 endpoints on the local network")
check('android.permission.CAMERA' in manifest and 'android.permission.CHANGE_WIFI_MULTICAST_STATE' in manifest and
      'android:hardwareAccelerated=\"true\"' in manifest and
      "multicastLock" in main_activity,
      "Manifest and multicast lock support the QR scanner and local service discovery")
check("Ping = 10, Pong = 11" in protocol and "event.packet->type == Ping" in receiver_native and
      "packet->type == Pong" in sender_native and "nativeReconnectCount" in sender_native,
      "Transport negotiates authenticated heartbeat and reports native reconnects")
check("Clock::now() - lastAuthenticatedActivity >= std::chrono::seconds(8)" in receiver_native and
      'state("RECONNECTING")' in receiver_native and
      '"RECONNECTING" -> "انقطع تدفق البيانات مؤقتاً.' in receiver_activity,
      "Receiver visibly reports the smart reconnect state after authenticated traffic times out")
check("'B', 'L', 'R', '1'" in receiver_native and "'B', 'L', 'A', '1'" in sender_native and
      "confirmCodeUpdate()" in receiver_native and "resendCachedConfigLocked" in sender_native,
      "Pairing-code rotation is transferred only over the established encrypted session and codec config is restored")
check("longArrayOf(0L, 750L, 1_500L, 3_000L, 6_000L, 10_000L)" in video_sink and
      "awaitConnected(55" in capture,
      "Initial encrypted pairing uses bounded exponential retry without blocking the UI thread")

check('fun fitVideoSurface' in receiver_activity and 'fun setViewerMode' in receiver_activity and
      'SENSOR_LANDSCAPE' in receiver_activity and 'configChanges="orientation|screenSize' in manifest and
      'setViewerMode(true)' in receiver_activity and 'setViewerMode(false)' in receiver_activity,
      "Receiver shows the whole phone screen in an aspect-fit immersive viewer that survives rotation")
check('KEY_REPEAT_PREVIOUS_FRAME_AFTER' in capture and 'KEY_OPERATING_RATE' in capture and
      'KEY_MAX_B_FRAMES' in capture,
      "Sender encoder is configured with real-time hints and keeps static screens fresh")

check('override fun onConfigurationChanged' in capture and 'fun rotateEncoder' in capture and
      capture.count('codec !== encoder') == 3 and 'display.resize(' in capture and
      'if (recordingEnabled)' in capture,
      "Sender adapts to screen rotation by rebuilding the encoder (stale callbacks ignored, MP4 recording excluded)")
check('PORT_ATTEMPTS' in receiver_activity and 'port = candidate' in receiver_activity and
      'DEFAULT_PORT + offset' in receiver_activity and 'port = this@ReceiverActivity.port' in receiver_activity,
      "Receiver falls back to the next free UDP port and advertises the one actually bound")
check('renderReceiverState' in receiver_activity and 'receiverPulse?.cancel()' in receiver_activity,
      "Receiver shows a colour-coded live connection state")

check('data class DecoderStats' in decoder and 'onStats(DecoderStats(' in decoder and
      'statsBytes.addAndGet' in receiver_activity and 'fun updateStatsOverlay' in receiver_activity,
      "Viewer can show live FPS, bitrate, decode time and drops")
check('PixelCopy.request' in receiver_activity and 'Pictures/B-Link' in receiver_activity and
      'getExternalFilesDir(Environment.DIRECTORY_PICTURES)' in receiver_activity,
      "Viewer saves screenshots without needing storage permission")
tile = (Path(__file__).resolve().parents[2] / 'android/app/src/main/java/org/blink/app/QuickSendTileService.kt').read_text(encoding='utf-8')
check('BIND_QUICK_SETTINGS_TILE' in manifest and 'QuickSendTileService' in manifest and
      'ACTION_QUICK_SEND' in tile and 'handleLaunchIntent' in main_activity and
      'launchMode="singleTop"' in manifest,
      "Quick Settings tile opens the QR scanner (tile service is permission-protected)")

def test_android_build_configuration_contracts() -> None:
    """Expose the static contracts to pytest without exiting during import."""
    failed = [label for ok, label in checks if not ok]
    assert not failed, "Android build configuration checks failed: " + "; ".join(failed)


if __name__ == "__main__":
    failed = sum(not ok for ok, _ in checks)
    print(f"ANDROID_BUILD_CONFIG: {len(checks) - failed}/{len(checks)} passed")
    sys.exit(1 if failed else 0)
