import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';

/// Crypto behind one small interface so it can later be swapped for
/// Monocypher via FFI without touching the protocol code.
/// Primitives: X25519, HKDF-SHA256, ChaCha20-Poly1305 (no custom algorithms).
final _x25519 = X25519();
final _aead = Chacha20.poly1305Aead();
final _hkdf64 = Hkdf(hmac: Hmac.sha256(), outputLength: 64);
final _hkdf4 = Hkdf(hmac: Hmac.sha256(), outputLength: 4);
final _aad = utf8.encode('BLP1');

class SessionKeys {
  final SecretKey sendKey;
  final SecretKey recvKey;
  /// Short authentication string, 6 digits, equal on both sides.
  final String sas;
  /// Unique to this session (both ends derive the same value). A man in the
  /// middle has a different one on each leg, so a proof cannot be relayed.
  final Uint8List binding;
  /// Separate key for the optional UDP video path.
  final SecretKey udpKey;
  SessionKeys(this.sendKey, this.recvKey, this.sas, this.binding, this.udpKey);
}

Future<Uint8List> commitment(Uint8List senderPub) async =>
    Uint8List.fromList((await Sha256().hash([...utf8.encode('BLP1-COMMIT'), ...senderPub])).bytes);

Uint8List randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

Future<SimpleKeyPair> newKeyPair() => _x25519.newKeyPair();

Future<Uint8List> publicBytes(SimpleKeyPair kp) async =>
    Uint8List.fromList((await kp.extractPublicKey()).bytes);

bool bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

Future<SessionKeys> deriveKeys({
  required SimpleKeyPair mine,
  required Uint8List theirPub,
  required Uint8List senderPub,
  required Uint8List receiverPub,
  required String code,
  required bool isSender,
  Uint8List? nonce,
}) async {
  final shared = await _x25519.sharedSecretKey(
    keyPair: mine,
    remotePublicKey: SimplePublicKey(theirPub, type: KeyPairType.x25519),
  );
  final sharedBytes = await shared.extractBytes();
  if (sharedBytes.every((b) => b == 0)) {
    throw StateError('degenerate shared secret');
  }
  final salt = utf8.encode(code);
  final keys = [...senderPub, ...receiverPub, ...?nonce];
  final okm = await (await _hkdf64.deriveKey(
    secretKey: shared,
    nonce: salt,
    info: [...utf8.encode('BLP1'), ...keys],
  )).extractBytes();
  final sasRaw = await (await _hkdf4.deriveKey(
    secretKey: shared,
    nonce: salt,
    info: [...utf8.encode('BLP1-SAS'), ...keys],
  )).extractBytes();
  final binding = await (await _hkdf64.deriveKey(
    secretKey: shared,
    nonce: salt,
    info: [...utf8.encode('BLP1-BIND'), ...keys],
  )).extractBytes();
  final udp = await (await _hkdf64.deriveKey(
    secretKey: shared,
    nonce: salt,
    info: [...utf8.encode('BLP1-UDP'), ...keys],
  )).extractBytes();
  final n = ByteData.sublistView(Uint8List.fromList(sasRaw)).getUint32(0) % 1000000;
  final s2r = SecretKey(okm.sublist(0, 32));
  final r2s = SecretKey(okm.sublist(32, 64));
  return SessionKeys(isSender ? s2r : r2s, isSender ? r2s : s2r, n.toString().padLeft(6, '0'), Uint8List.fromList(binding.sublist(0, 32)), SecretKey(udp.sublist(0, 32)));
}

Uint8List _nonce(int counter) {
  final b = Uint8List(12);
  ByteData.sublistView(b).setUint64(4, counter);
  return b;
}

/// Returns ciphertext || 16-byte tag. The nonce is an implicit counter.
Future<Uint8List> seal(SecretKey key, int counter, Uint8List plain) async {
  final box = await _aead.encrypt(plain, secretKey: key, nonce: _nonce(counter), aad: _aad);
  final n = box.cipherText.length;
  return Uint8List(n + box.mac.bytes.length)
    ..setRange(0, n, box.cipherText)
    ..setRange(n, n + box.mac.bytes.length, box.mac.bytes);
}

Future<Uint8List> open(SecretKey key, int counter, Uint8List data) async {
  if (data.length < 16) throw StateError('short ciphertext');
  final ct = Uint8List.sublistView(data, 0, data.length - 16);
  final tag = Uint8List.sublistView(data, data.length - 16);
  final box = SecretBox(ct, nonce: _nonce(counter), mac: Mac(tag));
  return Uint8List.fromList(await _aead.decrypt(box, secretKey: key, aad: _aad));
}

/// Proof that the holder of [token] is on THIS session, in the given role.
Future<Uint8List> trustProof(Uint8List token, Uint8List binding, {required bool sender}) async {
  final mac = await Hmac.sha256().calculateMac([...binding, sender ? 1 : 2], secretKey: SecretKey(token));
  return Uint8List.fromList(mac.bytes);
}
