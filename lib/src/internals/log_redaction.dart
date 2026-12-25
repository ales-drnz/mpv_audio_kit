// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

/// What stands in a log line for a secret, as in dart_jellyfin and dart_plex.
const _redacted = 'REDACTED';

/// The user and the password of an address, up to the last `@` before its
/// path.
final _userInfo = RegExp(
  r'''([a-z][a-z0-9+.\-]*://)[^/?#\s"]*@''',
  caseSensitive: false,
);

/// The value of a parameter. Every value and not those of a list of names:
/// the package opens any server, and Subsonic calls its password `p`. A
/// quote ends the value only where it closes one: an address can hold it.
final _parameter = RegExp(r'''([?&#][^=&?#\s'"]+=)(?:[^&#\s'"]|'(?=[\w%]))+''');

/// A query that is one bare value, without a name, in an address or in the
/// first line of an HTTP request.
final _bareQuery = RegExp(
  r'''((?:://|\b(?:GET|HEAD|POST) /)[^\s?#"]*\?)[^\s=&#'"]+(?=[\s#'"]|$)''',
  multiLine: true,
);

/// The value of a header that carries a credential, to the end of its line:
/// a value can hold commas and spaces.
final _header = RegExp(
  r'''\b((?:proxy-)?authorization|(?:set-)?cookie'''
  r'''|x-[\w-]*(?:token|auth|key|secret|password)[\w-]*)(\s*:\s*)[^\r\n]+''',
  caseSensitive: false,
);

/// [text], a log line, without the credentials of the addresses and of the
/// HTTP headers in it. The names of the parameters and the paths stay: a
/// secret that is part of a path cannot be told from one that is not.
String redactSecrets(String text) {
  var out = text;
  if (out.contains('://')) {
    out = out.replaceAllMapped(_userInfo, (m) => '${m[1]}$_redacted@');
  }
  if (out.contains('?')) {
    out = out.replaceAllMapped(_bareQuery, (m) => '${m[1]}$_redacted');
  }
  if (out.contains('=')) {
    out = out.replaceAllMapped(_parameter, (m) => '${m[1]}$_redacted');
  }
  if (out.contains(':')) {
    out = out.replaceAllMapped(_header, (m) => '${m[1]}${m[2]}$_redacted');
  }
  return out;
}
