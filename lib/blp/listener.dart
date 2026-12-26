import 'dart:async';
import 'dart:io';
import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:flutter/foundation.dart';
import '../connection_info.dart';
import 'controller.dart';
import 'session.dart';
import 'trust.dart';

enum ListenerState { idle, listening, handshaking, connected, locked, error }

/// Receiver side: accepts one sender at a time and hands the authenticated
/// session to a [SessionController]. After [maxFailures] failed
/// authentications it stops listening.
class BlpListener {
  BlpListener({
    required this.keyPair,
    required this.code,
    this.port = ConnectionInfo.defaultPort,
    this.onRequest,
    this.trust,
  });

  final TrustStore? trust;

  final SimpleKeyPair keyPair;
  final String code;
  final int port;
  /// Decides requests coming from the sender (default: deny).
  final Future<bool> Function(PermKind)? onRequest;
  static const int maxFailures = 5;

  final ValueNotifier<ListenerState> state = ValueNotifier(ListenerState.idle);
  final ValueNotifier<SessionController?> controller = ValueNotifier(null);
  String? sas;
  int failures = 0;
  ServerSocket? _server;
  bool _busy = false;

  int get boundPort => _server!.port;

  Future<void> start() async {
    try {
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, port);
      state.value = ListenerState.listening;
      _server!.listen(_onSocket, onError: (_) => state.value = ListenerState.error);
    } catch (_) {
      state.value = ListenerState.error;
    }
  }

  Future<void> stop() async {
    final server = _server;
    _server = null; // first, so a closing session cannot resume listening
    await server?.close();
    await controller.value?.close();
  }

  Future<void> _onSocket(Socket s) async {
    if (_busy) {
      s.destroy();
      return;
    }
    _busy = true;
    state.value = ListenerState.handshaking;
    BlpSession? session;
    var authed = false;
    try {
      session = await BlpSession.accept(s, keyPair, code);
      if (_server == null) throw BlpException('stopped');
      final first = await session.receive().timeout(const Duration(seconds: 10));
      if (first == null) throw BlpException('closed before first message');
      authed = true;
      failures = 0;
      sas = session.sas;
      final ctl = SessionController(session, onRequest: onRequest, trust: trust);
      controller.value = ctl;
      state.value = ListenerState.connected;
      await ctl.run(first: first);
    } catch (_) {
      // Only a real pairing attempt counts; a port scan or stray connect does not.
      if (!authed && session != null) failures++;
    } finally {
      controller.value = null;
      await session?.close();
      s.destroy();
      _busy = false;
      if (failures >= maxFailures) {
        await stop();
        state.value = ListenerState.locked;
      } else if (_server != null) {
        state.value = ListenerState.listening;
      }
    }
  }
}
