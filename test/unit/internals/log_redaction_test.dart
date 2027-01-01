// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/src/internals/common/log_redaction.dart';

void main() {
  const cases = {
    'Failed to open http://u:p@h:80/a.flac?api_key=k&fmt=flac':
        'Failed to open http://REDACTED@h:80/a.flac?api_key=REDACTED&fmt=REDACTED',
    'http://u:p@w@h/a': 'http://REDACTED@h/a',
    'smb2://DOMAIN;user:p@host/share/a b.flac':
        'smb2://REDACTED@host/share/a b.flac',
    "Error when loading first segment 'https://h/s.ts?t=k'":
        "Error when loading first segment 'https://h/s.ts?t=REDACTED'",
    "http://h/a?p=it's&u=me": 'http://h/a?p=REDACTED&u=REDACTED',
    'http://h/a?SIGNATURE': 'http://h/a?REDACTED',
    'http://h/a#access_token=k': 'http://h/a#access_token=REDACTED',
    'request: GET /a?p=k HTTP/1.1': 'request: GET /a?p=REDACTED HTTP/1.1',
    'request: GET /a?SIGNATURE HTTP/1.1': 'request: GET /a?REDACTED HTTP/1.1',
    'Authorization: Basic dTpw': 'Authorization: REDACTED',
    "Setting option 'http-header-fields' = 'X-Plex-Token: k, Cookie: a=b'":
        "Setting option 'http-header-fields' = 'X-Plex-Token: REDACTED",
    'edl://%30%http://u:p@h/a?t=k': 'edl://%30%http://REDACTED@h/a?t=REDACTED',
    'http://h/a?SIGNATURE&x=1': 'http://h/a?REDACTED&x=REDACTED',
    'http://h/a?x=1&SIGNATURE': 'http://h/a?x=REDACTED&REDACTED',
    'http://h/a?c2lnbg==': 'http://h/a?REDACTED',
    'http://h/a?t=c2lnbg==': 'http://h/a?t=REDACTED',
    'http://h/a?p=my pass&u=me': 'http://h/a?p=REDACTED pass&u=REDACTED',
    'Opening seg.ts?t=k': 'Opening seg.ts?t=REDACTED',
    'Api-Key: k': 'Api-Key: REDACTED',
    'CF-Access-Client-Secret: k': 'CF-Access-Client-Secret: REDACTED',
    'apikey: k': 'apikey: REDACTED',
    'Cookie: a=b\r\nRange: bytes=0-': 'Cookie: REDACTED\r\nRange: bytes=0-',
  };
  for (final MapEntry(:key, :value) in cases.entries) {
    test('redacts $key', () => expect(redactSecrets(key), value));
  }

  const kept = [
    'Opening done: /home/me/a?b.flac',
    'http://h:8096/Audio/42/stream.flac',
    'me@example.com wrote this comment',
    'AO: [pipewire] 48000Hz stereo 2ch float',
    'equalizer=f=1000:t=q:w=1:g=2,volume=0.5',
    'The key: C minor',
    'HTTP error 403 Forbidden',
    'Playing: /music/Rock&Roll=Life.flac',
    'http://h/a#chapter-2',
    'Content-Type: audio/flac',
  ];
  for (final text in kept) {
    test('keeps $text', () => expect(redactSecrets(text), text));
  }
  // The line is made by whoever wrote the playlist, and it is read on the
  // isolate of the interface.
  final long = {
    'header names': 'http://h/${'x-auth-' * 30000}',
    'schemes': 'a://' * 50000,
    'letters before a scheme': '${'a' * 200000}:/',
    'users': 'http://${'a@' * 100000}',
    'questions': 'http://h/${'?' * 200000}',
    'question marks after addresses': 'a://b?' * 30000,
    'parameters': 'http://h/a?${'a=b&' * 50000}',
    'quotes': "http://h/a?a=${"'" * 200000}",
    'colons': 'a: ' * 60000,
    'spaces': 'cookie${' ' * 200000}',
    'requests': 'GET /' * 40000,
  };
  for (final MapEntry(:key, :value) in long.entries) {
    test(
      'a line of 200 KB of $key takes no time',
      () {
        final watch = Stopwatch()..start();
        redactSecrets(value);
        expect(watch.elapsedMilliseconds, lessThan(500));
      },
      timeout: const Timeout(Duration(seconds: 20)),
      tags: 'alone',
    );
  }
}
