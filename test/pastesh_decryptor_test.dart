import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/iptv/pastesh_decryptor.dart';

/// The real payload lives in a scratch file that only exists on the machine
/// that captured it. Both tests skip when it is absent instead of failing the
/// suite with a PathNotFoundException on every other checkout.
const _fixture = r'C:\Users\user\AppData\Local\Temp\opencode\pastesh.html';

void main() {
  final hasFixture = File(_fixture).existsSync();

  test('decrypt real paste.sh payload via PasteShDecryptor.decrypt', () async {
    if (!hasFixture) {
      // ignore: avoid_print
      print('skipped: $_fixture is not present');
      return;
    }
    final bytes = await File(_fixture).readAsBytes();
    final cleanBytes = bytes.where((b) => b != 0).toList();
    final html = utf8.decode(cleanBytes, allowMalformed: true);

    final out = await PasteShDecryptor.decrypt(
      'https://paste.sh/0XpSQClk#HMIaw3dQRltajcsiEQpYPdWk',
      (url) async => html,
    );

    expect(out, isNotEmpty);
    expect(out, contains('http://play01.online/get.php'));
  });

  test('decrypt plaintext format payload fallback', () async {
    if (!hasFixture) {
      // ignore: avoid_print
      print('skipped: $_fixture is not present');
      return;
    }
    final bytes = await File(_fixture).readAsBytes();
    final cleanBytes = bytes.where((b) => b != 0).toList();
    final html = utf8.decode(cleanBytes, allowMalformed: true);
    final mContent = RegExp(r'name="?content"?\s+value="([^"]+)"').firstMatch(html)!;
    final b64 = mContent.group(1)!;

    final plainText = '\n$b64';
    final out = await PasteShDecryptor.decrypt(
      'https://paste.sh/0XpSQClk#HMIaw3dQRltajcsiEQpYPdWk',
      (url) async => plainText,
    );

    expect(out, isNotEmpty);
    expect(out, contains('http://play01.online/get.php'));
  });
}
