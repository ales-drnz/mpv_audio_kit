// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
part of 'player.dart';

/// The source resolver of a player ([Player.setSourceResolver]): the
/// resolver installed, the single retry of a load it allows, and the URL
/// it gave ahead of a load (the prefetch of the next entry, a server at
/// another address), which that load takes once. [_HooksModule] runs it
/// from the `on_load`, `on_load_fail` and `on_prefetch` hooks.
final class _SourceResolverDriver {
  _SourceResolverDriver(this._player);

  final _PlayerBase _player;

  // The installed [SourceResolver]; null = feature off. Set by
  // [Player.setSourceResolver], consulted by `_routeHookEvent` on every
  // `on_load`, `on_load_fail` or `on_prefetch` event.
  SourceResolver? _installed;

  /// The installed [SourceResolver], `null` when the feature is off.
  SourceResolver? get installed => _installed;

  // Latched when the resolver services an `on_load_fail` for the current
  // load attempt, cleared on the next START_FILE only (not on `on_load`,
  // which mpv re-enters for the same attempt after the retry). Caps the
  // resolver-driven retry at ONE per load: a resolver that keeps minting
  // fresh-but-broken URLs (e.g. a timestamped query string) would
  // otherwise put mpv in an infinite open-fail-reopen loop.
  bool _retried = false;

  // What the resolver gave ahead of a load, for the prefetch of the next
  // entry or for one that opens again ([keep]): the URL mpv was about to
  // open (`from`), the one to open instead (`to`), the load epoch then
  // (`load`), and the entry (`null` when its read failed). The load of that
  // entry, or of that URL without one, in the same epoch takes it once (F10,
  // kit-core-3).
  ({String from, String to, _LoadTicket load, int? entry})? _kept;

  /// Installs [resolver], `null` to turn the feature off. A URL kept from
  /// the resolver before is dropped.
  void install(SourceResolver? resolver) {
    _installed = resolver;
    _player._recovery.hasResolver = resolver != null;
    _kept = null;
    _analysed.clear();
  }

  /// A new load attempt (START_FILE) re-arms the single retry: see
  /// [_retried].
  void onStartFile() {
    _retried = false;
    _running = false;
    _failed = null;
  }

  // Whether the resolver runs for the load in course.
  bool _running = false;

  // The entry whose load the resolver failed, and whether the network did:
  // `null` when it gave a URL.
  ({int? entry, bool network})? _failed;

  /// Whether the resolver failed for the load of entry [entryId], and not
  /// for the network: a server of the app that refuses, or a bug.
  bool refused(int entryId) {
    final failed = _failed;
    return failed != null && failed.entry == entryId && !failed.network;
  }

  /// The deadline of a hook [name] ran out: a resolver that still runs for
  /// the load did not get an answer.
  Future<void> expire(String name) async {
    if (!_running || name == Hook.prefetch.mpvValue) return;
    await _unresolved(_player._entries.loading, network: true);
  }

  // The resolver gave a URL for the load: a failure before it is over.
  Future<void> _resolved() async {
    _running = false;
    if (_failed == null) return;
    _failed = null;
    await _player._calls.propRc('network-unresolved', 'no');
  }

  // The resolver gave no URL for the load of [entry]. mpv opens the one of
  // the entry, which can be a name only the app knows (`resolve://1`): when
  // that fails, the entry waits as for the network, instead of the whole
  // playlist failing in an instant (patch network_hold of libmpv-scripts,
  // `network-unresolved`).
  Future<void> _unresolved(int? entry, {required bool network}) async {
    _running = false;
    if (_player._disposed) return;
    _failed = (entry: entry, network: network);
    await _player._calls.propRc('network-unresolved', 'yes');
  }

  /// One resolver pass: read the URL mpv is about to open, look up the
  /// original [Media] of the entry, invoke the consumer callback, and
  /// rewrite `stream-open-filename` (`prefetch-open-filename` for
  /// `on_prefetch`) when it returns a different URL.
  ///
  /// A result that comes back once the hook is no longer [pending] (the
  /// deadline continued it) is dropped: mpv is past that load, and the
  /// write would land on whatever entry is loading now.
  ///
  /// Never throws: the hook MUST reach its continue in
  /// `_HooksModule._routeHookEvent` regardless of what the consumer
  /// callback does, so failures are logged on [PlayerStream.internalLog]
  /// and resolution is skipped.
  Future<void> run(
    SourceResolver resolver,
    Hook hook,
    bool Function() pending,
  ) async {
    // The entry mpv is loading, `null` outside a START_FILE.
    final loading = _player._entries.loading;
    // The recovery opens the entry again because its server refused the URL
    // it had, or no longer has what it gives: this ask is the one retry of
    // the load, before a URL known to fail.
    final renews = hook == Hook.load && _player._recovery.renews(loading);
    final isRetry = renews || hook == Hook.loadFail;
    // mpv runs `on_prefetch` for the prefetch of the next entry.
    final early = hook == Hook.prefetch;
    try {
      // One resolver-driven retry per load attempt: see
      // [_retried] for the loop hazard this caps. The flag is
      // cleared on START_FILE only, NOT on `on_load`: after an
      // `on_load_fail` rewrite mpv re-enters the load cycle from
      // `on_load` for the same attempt, and re-arming there would
      // reopen the infinite loop the flag exists to prevent.
      if (isRetry && _retried) return;
      if (renews) _retried = true;
      // The load epoch mpv asked in: an open, stop or clear while the
      // resolver runs supersedes the URL it gives for the prefetch.
      final asked = _player._transport.snapshotLoad();
      final current =
          await _player._readString(
            early ? 'prefetch-open-filename' : 'stream-open-filename',
          ) ??
          '';
      if (current.isEmpty || _player._disposed) return;
      // A load gets the Media of its own entry, which another entry with the
      // same URL does not share (F14). So does the prefetch, which names its
      // entry.
      final entry = early ? await _prefetchEntryId() : loading;
      final media = _mediaOf(entry, current);
      _running = !early || _running;
      final target = await _targetUrl(
        resolver,
        SourceResolveRequest(media: media, uri: current, isRetry: isRetry),
        loads: hook == Hook.load,
        loading: loading,
      );
      if (target == null) return;
      if (!early && pending()) await _resolved();
      if (early) {
        await _settlePrefetch(current, target, media, asked, pending, entry);
        return;
      }
      if (target == current) return;
      // No timer runs between this check and the write below: the write is
      // queued in mpv before control goes back to the event loop.
      if (!pending()) {
        _player._internalLog(
          'Source resolver for ${hook.mpvValue} returned after its hook '
          'timed out; the result is dropped',
          level: LogLevel.warn,
        );
        return;
      }
      if (isRetry) _retried = true;
      await _player._calls.prop('stream-open-filename', target);
      // Keep the original Media reachable under the rewritten URL, so a
      // later `on_load_fail` on this entry (expired token on the resolved
      // URL) still hands the resolver the same Media and extras.
      _player._mediaCache.putResolved(
        target,
        media,
        load: true,
        kept: _kept?.to,
      );
    } catch (e, st) {
      _player._internalLog(
        'Source resolver threw for ${hook.mpvValue}: $e\n$st',
        level: LogLevel.warn,
      );
      if (early || !pending()) return;
      await _unresolved(loading, network: isNetworkException(e));
    }
  }

  /// The URL to open for [request], `null` once the player was disposed.
  /// When mpv [loads] the entry [loading], which was resolved ahead, it
  /// opens the same URL without asking again: a resolver that gives a new
  /// URL on every call (a salt, a signed URL) would make mpv drop the
  /// prefetch. Another entry with the same URL asks for its own
  /// [Media]. A retry asks as before, so an expired URL is still renewed.
  Future<String?> _targetUrl(
    SourceResolver resolver,
    SourceResolveRequest request, {
    required bool loads,
    required int? loading,
  }) async {
    final current = request.uri;
    if (loads) {
      final kept = _takeKept(request, loading);
      if (kept != null) return kept;
    }
    final resolved = await resolver(request);
    if (_player._disposed) return null;
    // A file:// URL goes to mpv as its path, as the URL of a Media does:
    // the waveform and loudness scans hand the name to FFmpeg, whose file
    // protocol does not decode it.
    return resolved == null || resolved.isEmpty
        ? current
        : fileUrlToPath(resolved) ?? resolved;
  }

  // The URL kept for the load of the entry [loading], which takes it once;
  // null when it is of another load, or no longer works.
  String? _takeKept(SourceResolveRequest request, int? loading) {
    final kept = _kept;
    _kept = null;
    if (kept == null || request.isRetry || kept.load.superseded) return null;
    if (kept.from != request.uri) return null;
    return kept.entry == null || kept.entry == loading ? kept.to : null;
  }

  /// The `playlist_entry_id` of the entry `on_prefetch` opens, `null` when
  /// mpv dropped the prefetch.
  Future<int?> _prefetchEntryId() async {
    final (rc, id) = await _player._calls.get(
      'prefetch-playlist-entry-id',
      MpvFormat.mpvFormatInt64,
    );
    return rc < 0 || id is! int ? null : id;
  }

  /// Hands mpv the URL the resolver gave for the prefetch ([target], for
  /// [current]) and keeps it for the load of [entry] in the epoch mpv
  /// [asked] in, only while mpv still holds the prefetch: when the entry
  /// starts, or leaves the next place, before the resolver returns, mpv
  /// drops it, and the write (or, for an unchanged URL, the read) of
  /// `prefetch-open-filename` fails. The load then asks the resolver again.
  Future<void> _settlePrefetch(
    String current,
    String target,
    Media media,
    _LoadTicket asked,
    bool Function() pending,
    int? entry,
  ) async {
    final changed = target != current;
    // As for a load: no timer runs between this check and the request.
    if (!pending()) {
      if (changed) {
        _player._internalLog(
          'Source resolver for on_prefetch returned after its hook timed '
          'out; the result is dropped',
          level: LogLevel.warn,
        );
      }
      return;
    }
    final rc = changed
        ? await _player._calls.propRc('prefetch-open-filename', target)
        : (await _player._calls.get(
            'prefetch-open-filename',
            MpvFormat.mpvFormatString,
          )).$1;
    if (_player._disposed) return;
    if (rc < 0) {
      if (changed) {
        _player._internalLog(
          'Source resolver for on_prefetch returned after mpv dropped the '
          'prefetch; the result is dropped',
          level: LogLevel.warn,
        );
      }
      return;
    }
    _kept = (from: current, to: target, load: asked, entry: entry);
    if (changed) _player._mediaCache.putResolved(target, media, load: false);
  }

  // The addresses the resolver gave for the analysis of entries that do not
  // play yet, by entry: a second look at one asks nothing.
  final Map<int, String> _analysed = {};

  /// The address to open for the analysis of [entry], which does not play
  /// yet: `null` for its own. The one the prefetch opened stands. With
  /// [retry] the last one did not open, and the resolver is asked again.
  Future<String?> addressOf(AnalysedEntry entry, {required bool retry}) async {
    final resolver = _installed;
    if (resolver == null) return null;
    final known = retry ? null : _knownAddress(entry.id);
    if (known != null) return known;
    final url = await _ask(
      resolver,
      SourceResolveRequest(
        media: entry.media ?? Media(entry.uri),
        uri: entry.uri,
        isRetry: retry,
      ),
      // The deadline a load gives it.
      limit: _player._hooks.timeouts[Hook.load.mpvValue],
      what: 'an analysis',
    );
    if (url != null && identical(resolver, _installed)) {
      _analysed[entry.id] = url;
    }
    return url;
  }

  // Asks [resolver] outside of a load: `null` when it throws, or takes
  // longer than [limit].
  Future<String?> _ask(
    SourceResolver resolver,
    SourceResolveRequest request, {
    required Duration? limit,
    required String what,
  }) async {
    try {
      final asked = _targetUrl(resolver, request, loads: false, loading: null);
      return await (limit == null ? asked : asked.timeout(limit));
    } catch (e, st) {
      _player._internalLog(
        'Source resolver threw for $what: $e\n$st',
        level: LogLevel.warn,
      );
      return null;
    }
  }

  // How long the resolver has to tell where an entry is now: nothing waits
  // for it, but no other question goes out meanwhile.
  static const _moveLimit = Duration(seconds: 10);

  /// The URL of entry [id], which plays, when its server is at another
  /// address than the one it was opened from: `null` for the same scheme,
  /// host and port, whatever the rest of the URL (a signed one differs at
  /// every question), and when the resolver has no answer.
  Future<String?> movedTo(int id) async {
    final resolver = _installed;
    if (resolver == null) return null;
    final uri = await _player._readString('path');
    if (uri == null || _player._disposed) return null;
    final url = await _ask(
      resolver,
      SourceResolveRequest(media: _mediaOf(id, uri), uri: uri, isRetry: false),
      limit: _moveLimit,
      what: 'an entry that waits for the network',
    );
    if (url == null || url == uri || !identical(resolver, _installed)) {
      return null;
    }
    final open = await _player._readString('stream-open-filename');
    return open == null || _origin(open) == _origin(url) ? null : url;
  }

  static (String?, String?, int?) _origin(String url) {
    final uri = Uri.tryParse(url);
    return (uri?.scheme, uri?.host, uri?.port);
  }

  /// Keeps [url] for the load of entry [id] that follows, which mpv opens as
  /// [uri]: it does not ask for one.
  void keep(int id, String uri, String url) => _kept = (
    from: uri,
    to: url,
    load: _player._transport.snapshotLoad(),
    entry: id,
  );

  String? _knownAddress(int entry) {
    final kept = _kept;
    if (kept != null && kept.entry == entry && !kept.load.superseded) {
      return kept.to;
    }
    return _analysed[entry];
  }

  /// Forgets the addresses of the entries that are not among [ids].
  void onPlaylist(Set<int> ids) =>
      _analysed.removeWhere((id, _) => !ids.contains(id));

  /// The [Media] of [entry], which mpv opens as [uri].
  Media _mediaOf(int? entry, String uri) =>
      _player._entries.mediaOf(entry) ?? _cachedMedia(uri) ?? Media(uri);

  /// The [Media] cached under [uri]. On Windows mpv hands a local path
  /// back with backslashes, so a path the resolver returned with forward
  /// slashes is matched with the separators ignored.
  Media? _cachedMedia(String uri) {
    final hit = _player._mediaCache[uri];
    if (hit != null || !hostIsWindows) return hit;
    final key = uri.replaceAll('/', r'\');
    for (final entry in _player._mediaCache.byUri.entries) {
      if (entry.key.replaceAll('/', r'\') == key) return entry.value;
    }
    return null;
  }
}
