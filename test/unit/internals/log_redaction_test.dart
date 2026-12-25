// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/src/internals/log_redaction.dart';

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
  ];
  for (final text in kept) {
    test('keeps $text', () => expect(redactSecrets(text), text));
  }
}
