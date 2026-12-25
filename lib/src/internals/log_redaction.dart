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
/// playlist wrote. So each step reads the line a fixed number of times, with
/// no regular expression that can go back over it.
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
    if (_endsAddress(c)) {
      inAddress = false;
      inQuery = false;
    } else if (_startsAddress(text, i)) {
      inAddress = true;
    } else if (_startsParameter(c, hasQuery)) {
      // A bare value counts in the query, not in the fragment.
      if (c != _and) inQuery = c == _question;
      hasQuery = true;
      final (:from, :end, :named) = _parameter(text, i + 1);
      if (from < end && (named || inAddress && inQuery)) {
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

/// The value of the parameter at [start], up to `end`, and whether a name
/// comes before it.
({int from, int end, bool named}) _parameter(String text, int start) {
  var end = start;
  var equals = -1;
  while (end < text.length && !_endsParameter(text, end)) {
    final c = text.codeUnitAt(end);
    // Before the value a `?` starts the query again.
    if (c == _question && equals < 0) break;
    if (c == _equals && equals < 0 && end > start) equals = end;
    end++;
  }
  // `?c2lnbg==`: the `=` that end a value in base64 give it no name.
  final named = equals >= 0 && !_isPadding(text, equals, end);
  return (from: named ? equals + 1 : start, end: end, named: named);
}

/// Without the values of the headers that carry a credential, each to the
/// end of its line: a value can hold commas and spaces.
String _withoutHeaders(String text) {
  final out = StringBuffer();
  var copied = 0;
  var colon = text.indexOf(':');
  while (colon >= 0) {
    var end = colon + 1;
    if (_isCredential(_nameBefore(text, colon))) {
      while (end < text.length && _isBlank(text.codeUnitAt(end))) {
        end++;
      }
      final start = end;
      while (end < text.length && !_isNewline(text.codeUnitAt(end))) {
        end++;
      }
      if (start < end) {
        out
          ..write(text.substring(copied, start))
          ..write(_redacted);
        copied = end;
      }
    }
    colon = text.indexOf(':', end);
  }
  out.write(text.substring(copied));
  return out.toString();
}

/// The word, with its hyphens, that ends at [colon] or at the blanks before
/// it. It goes back to the colon before at most, so a line is read twice.
String _nameBefore(String text, int colon) {
  var end = colon;
  while (end > 0 && _isBlank(text.codeUnitAt(end - 1))) {
    end--;
  }
  var start = end;
  while (start > 0 &&
      (_isWord(text.codeUnitAt(start - 1)) ||
          text.codeUnitAt(start - 1) == _hyphen)) {
    start--;
  }
  return text.substring(start, end);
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

/// Whether there is a `/` at [i] that is the second of a `://`, or starts
/// the target of an HTTP request.
bool _startsAddress(String text, int i) =>
    text.codeUnitAt(i) == _slash &&
    (i > 1 && text.startsWith(':/', i - 2) ||
        i > 3 && text.startsWith('GET ', i - 4) ||
        i > 4 && text.startsWith('HEAD ', i - 5) ||
        i > 4 && text.startsWith('POST ', i - 5));

bool _startsParameter(int c, bool hasQuery) =>
    c == _question || c == _hash || c == _and && hasQuery;

bool _endsAddress(int c) => c == _doubleQuote || _isSpace(c);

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

bool _isBlank(int c) => c == _space || c == _tab;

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
const _equals = 0x3d;
const _question = 0x3f;
const _at = 0x40;
