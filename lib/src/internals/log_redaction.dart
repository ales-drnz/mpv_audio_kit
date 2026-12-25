// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

/// What stands in a log line for a secret, as in dart_jellyfin and dart_plex.
const _redacted = 'REDACTED';

/// [text], a log line, without the credentials of the addresses and of the
/// HTTP headers in it. The names of the parameters and the paths stay: a
/// secret that is part of a path cannot be told from one that is not.
///
/// It runs on the isolate of the interface, on lines that hold whatever a
/// playlist wrote. So each step reads the line once, from its start to its
/// end, and no regular expression that can go back over it.
String redactSecrets(String text) {
  var out = text;
  if (out.contains('://')) out = _withoutUserInfo(out);
  if (out.contains('?') || out.contains('#')) out = _withoutValues(out);
  if (out.contains(':')) out = _withoutHeaders(out);
  return out;
}

/// Without the user and the password of each address, which go up to the
/// last `@` before its path.
String _withoutUserInfo(String text) {
  final out = StringBuffer();
  var copied = 0;
  var at = text.indexOf('://');
  while (at >= 0) {
    final start = at + 3;
    var end = start;
    var user = -1;
    while (end < text.length && !_endsHost(text.codeUnitAt(end))) {
      if (text.codeUnitAt(end) == _at) user = end;
      end++;
    }
    if (user >= 0 && at > 0 && _isWord(text.codeUnitAt(at - 1))) {
      out
        ..write(text.substring(copied, start))
        ..write(_redacted);
      copied = user;
    }
    // The host can end at the `://` of an address inside this one (edl).
    at = text.indexOf('://', end > start ? end - 1 : end);
  }
  out.write(text.substring(copied));
  return out.toString();
}

/// Without the values of the parameters. Every value and not those of a
/// list of names: the package opens any server, and Subsonic calls its
/// password `p`. In an address, and in the first line of an HTTP request, a
/// parameter with no name is a value too.
///
/// `&` starts a parameter only after a `?` or a `#`: without one it is part
/// of a title.
String _withoutValues(String text) {
  final out = StringBuffer();
  var copied = 0;
  var inAddress = false;
  var inQuery = false;
  var hasQuery = false;
  var i = 0;
  while (i < text.length) {
    final c = text.codeUnitAt(i);
    if (_isSpace(c) || c == _doubleQuote) {
      inAddress = false;
      inQuery = false;
    } else if (c == _slash) {
      inAddress = inAddress || _startsAddress(text, i);
    } else if (c == _question || c == _hash || c == _and && hasQuery) {
      // A bare value counts in the query, not in the fragment.
      inQuery = c == _question || c == _and && inQuery;
      hasQuery = true;
      final start = i + 1;
      var end = start;
      var equals = -1;
      while (end < text.length && !_endsParameter(text, end)) {
        final d = text.codeUnitAt(end);
        // Before the value a `?` starts the query again.
        if (d == _question && equals < 0) break;
        if (d == _equals && equals < 0 && end > start) equals = end;
        end++;
      }
      // `?c2lnbg==`: the `=` that end a value in base64 give it no name.
      if (equals >= 0 && _isPadding(text, equals, end)) equals = -1;
      final from = equals >= 0 ? equals + 1 : start;
      if (from < end && (equals >= 0 || inAddress && inQuery)) {
        out
          ..write(text.substring(copied, from))
          ..write(_redacted);
        copied = end;
      }
      i = end;
      continue;
    }
    i++;
  }
  out.write(text.substring(copied));
  return out.toString();
}

/// Without the values of the headers that carry a credential, each to the
/// end of its line: a value can hold commas and spaces.
String _withoutHeaders(String text) {
  final out = StringBuffer();
  var copied = 0;
  // Where the name that may end here starts, and where it ends.
  var name = -1;
  var nameEnd = -1;
  var i = 0;
  while (i < text.length) {
    final c = text.codeUnitAt(i);
    if (_isWord(c) || c == _hyphen) {
      if (name < 0 || nameEnd >= 0) name = i;
      nameEnd = -1;
    } else if (c == _space || c == _tab) {
      if (name >= 0 && nameEnd < 0) nameEnd = i;
    } else {
      if (c == _colon && name >= 0) {
        if (_isCredential(text.substring(name, nameEnd < 0 ? i : nameEnd))) {
          var start = i + 1;
          while (start < text.length &&
              (text.codeUnitAt(start) == _space ||
                  text.codeUnitAt(start) == _tab)) {
            start++;
          }
          var end = start;
          while (end < text.length && !_isNewline(text.codeUnitAt(end))) {
            end++;
          }
          if (start < end) {
            out
              ..write(text.substring(copied, start))
              ..write(_redacted);
            copied = end;
          }
          i = end;
          name = nameEnd = -1;
          continue;
        }
      }
      name = nameEnd = -1;
    }
    i++;
  }
  out.write(text.substring(copied));
  return out.toString();
}

/// The words of a header name that say its value is a credential.
const _credentials = ['token', 'auth', 'key', 'secret', 'password'];

/// Whether [name] is a header that carries a credential: a standard one, or
/// a name in several words, such as `X-Plex-Token` or `Api-Key`, that says
/// so. A single word such as `key` is also the start of a plain sentence.
bool _isCredential(String name) {
  // No header has a name this long, and the start of a path can be one.
  if (name.length > 128) return false;
  final lower = name.toLowerCase();
  if (lower == 'authorization' ||
      lower == 'cookie' ||
      lower == 'set-cookie' ||
      lower == 'apikey') {
    return true;
  }
  if (!lower.contains('-')) return false;
  if (lower.startsWith('x-')) return _credentials.any(lower.contains);
  return lower == 'proxy-authorization' ||
      lower.split('-').any(_credentials.contains);
}

/// Whether the `/` at [i] is the second of a `://`, or starts the target of
/// an HTTP request.
bool _startsAddress(String text, int i) =>
    i > 1 && text.startsWith(':/', i - 2) ||
    i > 3 && text.startsWith('GET ', i - 4) ||
    i > 4 &&
        (text.startsWith('HEAD ', i - 5) || text.startsWith('POST ', i - 5));

/// Whether the parameter ends at [i]. A single quote ends it only where it
/// closes a quote: an address can hold one.
bool _endsParameter(String text, int i) {
  final c = text.codeUnitAt(i);
  if (c == _quote) {
    return i + 1 == text.length ||
        !_isWord(text.codeUnitAt(i + 1)) && text.codeUnitAt(i + 1) != _percent;
  }
  return c == _and || c == _hash || c == _doubleQuote || _isSpace(c);
}

bool _isPadding(String text, int start, int end) {
  // Base64 ends with two at most.
  if (end - start > 2) return false;
  for (var i = start; i < end; i++) {
    if (text.codeUnitAt(i) != _equals) return false;
  }
  return true;
}

bool _endsHost(int c) =>
    c == _slash ||
    c == _question ||
    c == _hash ||
    c == _doubleQuote ||
    _isSpace(c);

bool _isWord(int c) =>
    c >= 0x30 && c <= 0x39 ||
    c >= 0x41 && c <= 0x5a ||
    c >= 0x61 && c <= 0x7a ||
    c == 0x5f;

bool _isNewline(int c) => c == 0x0a || c == 0x0d;

bool _isSpace(int c) => c == _space || c >= _tab && c <= 0x0d;

const _tab = 0x09;
const _space = 0x20;
const _doubleQuote = 0x22;
const _hash = 0x23;
const _percent = 0x25;
const _and = 0x26;
const _quote = 0x27;
const _hyphen = 0x2d;
const _slash = 0x2f;
const _colon = 0x3a;
const _equals = 0x3d;
const _question = 0x3f;
const _at = 0x40;
