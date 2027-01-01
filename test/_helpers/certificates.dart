// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Only dart:io: suite_app.py runs this file by itself.
import 'dart:io';

/// Makes the certificates in the folder the argument names.
Future<void> main(List<String> args) =>
    makeCertificates(Directory(args.single)..createSync(recursive: true));

/// Writes a CA (ca.pem) and a localhost certificate it signs (chain.pem,
/// with leaf.key) into [dir] with openssl, and returns the CA's path.
/// Subjects and extensions live in config files, which OpenSSL and the
/// LibreSSL of macOS read alike.
///
/// An app on a device has no openssl: the ones its build made
/// (scripts/ci/suite_app.py) are copied there.
Future<String> makeCertificates(Directory dir) async {
  final made = Directory('test/fixtures/tls/made');
  if (made.existsSync()) {
    for (final file in made.listSync().whereType<File>()) {
      file.copySync('${dir.path}/${file.uri.pathSegments.last}');
    }
    return '${dir.path}/ca.pem';
  }
  File('${dir.path}/ca.cnf').writeAsStringSync('''
[req]
prompt = no
distinguished_name = dn
x509_extensions = ext
[dn]
CN = mpv_audio_kit test CA
[ext]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
''');
  File('${dir.path}/leaf.cnf').writeAsStringSync('''
[req]
prompt = no
distinguished_name = dn
[dn]
CN = localhost
[ext]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost, IP:127.0.0.1
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
''');
  Future<void> openssl(List<String> args) async {
    final result = await Process.run(
      'openssl',
      args,
      workingDirectory: dir.path,
    );
    if (result.exitCode != 0) {
      throw StateError('openssl ${args.join(' ')}: ${result.stderr}');
    }
  }

  await openssl([
    'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-sha256', //
    '-days', '365', '-config', 'ca.cnf', //
    '-keyout', 'ca.key', '-out', 'ca.pem',
  ]);
  await openssl([
    'req', '-new', '-newkey', 'rsa:2048', '-nodes', '-sha256', //
    '-config', 'leaf.cnf', '-keyout', 'leaf.key', '-out', 'leaf.csr',
  ]);
  await openssl([
    'x509', '-req', '-in', 'leaf.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', //
    '-set_serial', '2', '-sha256', '-days', '365', //
    '-extfile', 'leaf.cnf', '-extensions', 'ext', '-out', 'leaf.pem',
  ]);
  final ca = File('${dir.path}/ca.pem').readAsStringSync();
  final leaf = File('${dir.path}/leaf.pem').readAsStringSync();
  File('${dir.path}/chain.pem').writeAsStringSync('$leaf$ca');
  return '${dir.path}/ca.pem';
}
