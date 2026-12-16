import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/event_catalog.dart';
import '../data/sticker_catalog.dart';
import '../models/coloring_page.dart';
import '../utils/image_source.dart';
import 'advent_service.dart';

/// Lädt Pack-Manifest + Dateien von Cloudflare R2.
class RemotePackService extends ChangeNotifier {
  RemotePackService._();

  static final RemotePackService instance = RemotePackService._();

  static const cdnBase = 'https://cdn.schwabenapps.com';
  static const _prefsManifestVersion = 'remote_packs_manifest_version';
  static const _prefsPackVersions = 'remote_packs_versions_json';
  static const _prefsNewSince = 'remote_packs_new_since_json';

  /// Wie [EventTags.newBadgeDuration] — hier lokal, um Zyklen zu vermeiden.
  static const newBadgeDuration = Duration(days: 7);

  bool _syncing = false;
  bool get isSyncing => _syncing;

  /// true, wenn dieser Sync mindestens eine Datei herunterlädt.
  bool _downloading = false;
  bool get isDownloading => _downloading;

  int _downloadDone = 0;
  int _downloadTotal = 0;

  /// 0..1 während [isDownloading], sonst 0.
  double get downloadProgress {
    if (_downloadTotal <= 0) return 0;
    return (_downloadDone / _downloadTotal).clamp(0.0, 1.0);
  }

  int get generation => _generation;
  int _generation = 0;

  List<RemotePack> _packs = const [];
  List<RemotePack> get packs => List.unmodifiable(_packs);

  /// pageId → Lock (aus Manifest `locks`); cost 0 = bewusst frei.
  final Map<String, RemotePageLock> _pageLocks = {};

  /// Remote-Seiten-ID → Datum, ab dem sie als „neu“ gelten.
  Map<String, DateTime> _newSince = {};

  /// Cache für [pageAddedAt] / [isNewPage] — kein O(Packs×Files) pro Kachel.
  Map<String, DateTime> _pageAddedAtIndex = {};

  bool _indexLoaded = false;
  DateTime? _lastSyncAt;

  /// Mindestabstand zwischen Resume-Syncs (Kaltstart / force ignoriert das).
  static const syncThrottle = Duration(minutes: 15);

  Future<void> sync({bool force = false}) async {
    if (_syncing) return;
    if (!force &&
        _lastSyncAt != null &&
        DateTime.now().difference(_lastSyncAt!) < syncThrottle) {
      return;
    }
    _syncing = true;
    _downloading = false;
    _downloadDone = 0;
    _downloadTotal = 0;
    notifyListeners();
    try {
      await _ensureIndexLoaded();
      final remote = await _fetchManifest();
      if (remote == null) return;

      final prefs = await SharedPreferences.getInstance();
      final packVersions = _readPackVersions(prefs);
      _newSince = _readNewSince(prefs);
      _pruneNewSince();
      final root = await _packsRoot();
      var changed = false;
      final beforeSignature = _packsSignature(_packs);

      // Vorab zählen, ob (und wie viele) Dateien fehlen → Preload-UI.
      final pendingPacks = <RemotePack>[];
      var pendingFiles = 0;
      for (final pack in remote.packs) {
        final localVersion = packVersions[pack.id] ?? 0;
        if (localVersion >= pack.version && await _packComplete(root, pack)) {
          _rememberNewPages(pack);
          continue;
        }
        pendingPacks.add(pack);
        pendingFiles += await _missingFileCount(root, pack);
      }
      if (pendingFiles > 0) {
        _downloading = true;
        _downloadTotal = pendingFiles;
        _downloadDone = 0;
        notifyListeners();
      }

      for (final pack in pendingPacks) {
        final localVersion = packVersions[pack.id] ?? 0;
        // Neue Pack-Version: alte Dateien entfernen, sonst bleiben stale PNGs.
        if (localVersion > 0 && localVersion < pack.version) {
          final dir = Directory('${root.path}/${pack.id}');
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        }
        await _downloadPack(root, pack);
        _rememberNewPages(pack, forceFresh: localVersion < pack.version);
        // Version erst merken, wenn alle Dateien da sind — sonst bleibt der
        // Sync bei Resume hängen und Stickers fehlen still.
        if (await _packComplete(root, pack)) {
          packVersions[pack.id] = pack.version;
        } else {
          debugPrint(
            'RemotePackService: pack ${pack.id} incomplete — retry next sync',
          );
        }
        changed = true;
      }

      final remoteIds = {for (final p in remote.packs) p.id};
      for (final id in packVersions.keys.toList()) {
        if (!remoteIds.contains(id)) {
          packVersions.remove(id);
          final dir = Directory('${root.path}/$id');
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
          changed = true;
        }
      }

      await prefs.setInt(_prefsManifestVersion, remote.version);
      await prefs.setString(_prefsPackVersions, jsonEncode(packVersions));
      await prefs.setString(
        _prefsNewSince,
        jsonEncode({
          for (final e in _newSince.entries)
            e.key: e.value.toIso8601String().split('T').first,
        }),
      );
      await _cacheManifest(remote);

      _packs = remote.packs;
      _rebuildPageLocks();
      _rebuildPageAddedAtIndex();
      _indexLoaded = true;
      _lastSyncAt = DateTime.now();
      final afterSignature = _packsSignature(_packs);
      if (changed || beforeSignature != afterSignature) {
        _generation++;
      }
      notifyListeners();
    } catch (e, st) {
      debugPrint('RemotePackService.sync failed: $e\n$st');
    } finally {
      _syncing = false;
      _downloading = false;
      notifyListeners();
    }
  }

  /// Home/Galerie: nur echte Remote-IDs innerhalb von [newBadgeDuration].
  /// Bundle-Stems (`fee_clean_*`) werden absichtlich nicht markiert.
  bool isNewPage(String pageId, {DateTime? now}) {
    if (!_isRemoteStyleId(pageId)) return false;
    return _isWithinNewBadge(pageAddedAt(pageId), now: now);
  }

  RemotePack? packForPage(String pageId) {
    for (final pack in _packs) {
      for (final relative in pack.files) {
        if (!_isTrackedRemoteFile(relative)) continue;
        if (_matchesRemotePageId(pack.id, relative, pageId)) return pack;
      }
    }
    return null;
  }

  bool isPageInActivePackEvent(String pageId, {DateTime? now}) {
    final pack = packForPage(pageId);
    if (pack == null) return false;
    if (pack.startsAt == null && pack.endsAt == null) return false;
    return ContentEvent(
      id: pack.id,
      title: pack.title,
      startsAt: pack.startsAt,
      endsAt: pack.endsAt,
    ).isActive(now: now);
  }

  /// Sternen-Sperre aus Remote-Manifest (`locks`).
  bool isPageLocked(String pageId, {required bool coloring}) {
    return lockCostFor(pageId, coloring: coloring) != null;
  }

  /// Effektiver Stern-Preis (Event-Rabatt wenn Pack-Fenster aktiv).
  /// `null` = nicht gesperrt / frei.
  int? lockCostFor(String pageId, {required bool coloring}) {
    final lock = _pageLocks[pageId];
    if (lock == null) return null;
    if (lock.section == 'coloring' && !coloring) return null;
    if (lock.section == 'puzzle' && coloring) return null;
    final inEvent = isPageInActivePackEvent(pageId);
    if (inEvent && lock.eventCost != null) {
      return lock.eventCost! > 0 ? lock.eventCost : null;
    }
    if (lock.cost <= 0) return null;
    return lock.cost;
  }

  void _rebuildPageLocks() {
    _pageLocks.clear();
    for (final pack in _packs) {
      for (final lock in pack.locks) {
        final id = lock.resolvePageId(pack.id);
        if (id.isEmpty) continue;
        _pageLocks[id] = lock;
      }
    }
  }

  void _rebuildPageAddedAtIndex() {
    final index = <String, DateTime>{..._newSince};
    for (final pack in _packs) {
      // Event-Packs: nie unter Home-„Neu“ / Sort-Boost über released_at.
      if (pack.startsAt != null || pack.endsAt != null) continue;
      final released = pack.releasedAt;
      if (released == null) continue;
      final day = DateTime(released.year, released.month, released.day);
      for (final relative in pack.files) {
        if (!_isTrackedRemoteFile(relative)) continue;
        final id = remotePageId(pack.id, relative);
        final prev = index[id];
        if (prev == null || day.isAfter(prev)) {
          index[id] = day;
        }
      }
    }
    _pageAddedAtIndex = index;
  }

  /// Remote-Page-/Sticker-IDs beginnen mit `remote_`.
  static bool _isRemoteStyleId(String pageId) => pageId.startsWith('remote_');

  /// raw Stem-ID, normalisierte Stem-ID oder nackter normalize-Key.
  static bool _matchesRemotePageId(
    String packId,
    String relative,
    String pageId,
  ) {
    if (remotePageId(packId, relative) == pageId) return true;
    final stem = normalizeImageKey(relative.split('/').last);
    if (stem.isEmpty) return false;
    return pageId == stem || pageId == 'remote_${packId}_$stem';
  }

  void _rememberNewPages(RemotePack pack, {bool forceFresh = false}) {
    // Event-Packs gehören nicht unter Home-„Neu“.
    if (pack.startsAt != null || pack.endsAt != null) return;
    final released = pack.releasedAt ?? DateTime.now();
    final day = DateTime(released.year, released.month, released.day);
    for (final relative in pack.files) {
      if (!_isTrackedRemoteFile(relative)) continue;
      // Nur Remote-IDs — keine Bundle-Stems, sonst kleben NEW-Badges überall.
      final key = remotePageId(pack.id, relative);
      if (forceFresh) {
        _newSince[key] = day;
      } else {
        _newSince.putIfAbsent(key, () => day);
      }
    }
  }

  /// Abgelaufene + fälschlich gespeicherte Bundle-Stems entfernen.
  void _pruneNewSince() {
    _newSince.removeWhere(
      (id, since) => !_isRemoteStyleId(id) || !_isWithinNewBadge(since),
    );
  }

  /// Coloring/Puzzle/Print/Stickers (ohne catalog.json).
  static bool _isTrackedRemoteFile(String relative) {
    if (relative.endsWith('/catalog.json') || relative.endsWith('catalog.json')) {
      return false;
    }
    return relative.contains('/coloring/') ||
        relative.contains('/puzzle/') ||
        relative.contains('/print/') ||
        relative.contains('/stickers/');
  }

  /// Alias für Stickers — gleiche New-Badge-Fenster wie Galerie.
  bool isNewSticker(String stickerId, {DateTime? now}) =>
      isNewPage(stickerId, now: now);

  DateTime? stickerAddedAt(String stickerId) => pageAddedAt(stickerId);

  /// Datum für Sortierung „neueste zuerst“ (Prefs + Pack `released_at`).
  DateTime? pageAddedAt(String pageId) {
    if (_pageAddedAtIndex.isEmpty && (_newSince.isNotEmpty || _packs.isNotEmpty)) {
      _rebuildPageAddedAtIndex();
    }
    return _pageAddedAtIndex[pageId] ?? _newSince[pageId];
  }

  /// CDN-URL mit korrektem Path-Encoding (Kommas, Spaces, Unicode).
  static Uri cdnUriFor(String relative) {
    final base = Uri.parse(cdnBase);
    final segments = <String>[
      ...base.pathSegments.where((s) => s.isNotEmpty),
      ...relative.split('/').where((s) => s.isNotEmpty),
    ];
    return base.replace(pathSegments: segments);
  }

  static bool _isWithinNewBadge(DateTime? since, {DateTime? now}) {
    if (since == null) return false;
    final n = now ?? DateTime.now();
    final age = n.difference(since);
    return !age.isNegative && age <= newBadgeDuration;
  }

  static String _packsSignature(List<RemotePack> packs) {
    return [
      for (final p in packs)
        '${p.id}:${p.version}:${p.files.length}:${p.startsAt}:${p.endsAt}:${p.releasedAt}',
    ].join('|');
  }

  Future<List<ColoringPage>> coloringPages({
    required Set<String> bundleSourceKeys,
  }) {
    return _pagesForSection(
      section: 'coloring',
      bundleSourceKeys: bundleSourceKeys,
    );
  }

  Future<List<ColoringPage>> puzzlePages({
    required Set<String> bundleSourceKeys,
  }) {
    return _pagesForSection(
      section: 'puzzle',
      bundleSourceKeys: bundleSourceKeys,
    );
  }

  /// Druckvorlagen aus gecachten Packs (`packs/{id}/print/`).
  /// IDs = Datei-Stem (wie Bundle), damit Halloween-Source-Map weiter greift.
  Future<List<ColoringPage>> printPages({
    required Set<String> bundleSourceKeys,
  }) {
    return _pagesForSection(
      section: 'print',
      bundleSourceKeys: bundleSourceKeys,
      idMode: _RemotePageIdMode.stem,
    );
  }

  /// Stickers aus gecachten Packs (`packs/{id}/stickers/` + optional `catalog.json`).
  Future<List<StickerEntry>> remoteStickerEntries() async {
    await _ensureIndexLoaded();
    final root = await _packsRoot();
    final out = <StickerEntry>[];
    final seenIds = <String>{};
    // Neueste Packs zuerst — neue Stickers landen vorne im Album.
    final packsNewestFirst = _packs.reversed.toList(growable: false);
    for (final pack in packsNewestFirst) {
      final stickerDir = Directory('${root.path}/${pack.id}/stickers');
      if (!await stickerDir.exists()) continue;

      var loadedFromCatalog = 0;
      final catalogFile = File('${stickerDir.path}/catalog.json');
      if (await catalogFile.exists()) {
        try {
          final json = jsonDecode(await catalogFile.readAsString());
          if (json is Map<String, dynamic>) {
            final list = json['stickers'];
            if (list is List) {
              for (final item in list) {
                if (item is! Map) continue;
                final map = Map<String, dynamic>.from(item);
                final id = map['id']?.toString();
                final assetName = map['asset']?.toString();
                if (id == null || id.isEmpty || assetName == null) continue;
                final fileName = assetName.split('/').last;
                final file = await _resolveStickerFile(stickerDir, fileName);
                if (file == null) continue;
                if (!seenIds.add(id)) continue;
                out.add(
                  StickerEntry(
                    id: id,
                    assetPath: file.path,
                    coloringId: map['coloringId'] as String?,
                    puzzleId: map['puzzleId'] as String?,
                  ),
                );
                loadedFromCatalog++;
              }
            }
          }
        } catch (e) {
          debugPrint('RemotePackService: sticker catalog ${pack.id}: $e');
        }
      }

      // Fallback wenn kein Katalog oder Katalog 0 Treffer (Name-Mismatch).
      if (loadedFromCatalog > 0) continue;

      final images = stickerDir
          .listSync()
          .whereType<File>()
          .where((f) {
            final n = f.path.toLowerCase();
            return n.endsWith('.png') ||
                n.endsWith('.jpg') ||
                n.endsWith('.jpeg') ||
                n.endsWith('.webp');
          })
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      for (final file in images) {
        final name = file.uri.pathSegments.last;
        final id = 'remote_${pack.id}_${normalizeImageKey(name)}';
        if (!seenIds.add(id)) continue;
        out.add(StickerEntry(id: id, assetPath: file.path));
      }
    }
    return out;
  }

  /// Direkter Dateiname, Space→`_`, oder normalizeImageKey-Match.
  Future<File?> _resolveStickerFile(Directory stickerDir, String fileName) async {
    final candidates = <String>{
      fileName,
      fileName.replaceAll(' ', '_'),
      fileName.replaceAll(' ', '-'),
    };
    for (final name in candidates) {
      final file = File('${stickerDir.path}/$name');
      if (await file.exists()) return file;
    }
    final want = normalizeImageKey(fileName);
    if (want.isEmpty) return null;
    try {
      for (final entity in stickerDir.listSync()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        final lower = name.toLowerCase();
        if (!(lower.endsWith('.png') ||
            lower.endsWith('.jpg') ||
            lower.endsWith('.jpeg') ||
            lower.endsWith('.webp'))) {
          continue;
        }
        if (normalizeImageKey(name) == want) return entity;
      }
    } catch (_) {}
    return null;
  }

  List<ContentEvent> remoteEvents() {
    return [
      for (final pack in _packs)
        if (pack.startsAt != null || pack.endsAt != null)
          ContentEvent(
            id: pack.id,
            title: pack.title,
            startsAt: pack.startsAt,
            endsAt: pack.endsAt,
            coloringIds: {
              for (final f in pack.files)
                if (f.contains('/coloring/')) remotePageId(pack.id, f),
            },
            puzzleIds: {
              for (final f in pack.files)
                if (f.contains('/puzzle/')) remotePageId(pack.id, f),
            },
          ),
    ];
  }

  /// IDs aus Silvester-Remote-Packs (Pack-ID enthält „silvester“).
  Set<String> silvesterGiftColoringIds() {
    return {
      for (final pack in _packs)
        if (AdventService.isSilvesterRemotePack(pack.id))
          for (final f in pack.files)
            if (f.contains('/coloring/')) remotePageId(pack.id, f),
    };
  }

  bool isSilvesterGiftColoring(String id) =>
      silvesterGiftColoringIds().contains(id);

  /// Bereits heruntergeladene Silvester-Ausmalbilder (für Extra-Boxen).
  Future<List<ColoringPage>> silvesterGiftColoringPages() async {
    await _ensureIndexLoaded();
    final root = await _packsRoot();
    final out = <ColoringPage>[];
    for (final pack in _packs) {
      if (!AdventService.isSilvesterRemotePack(pack.id)) continue;
      for (final relative in pack.files) {
        if (!relative.contains('/coloring/')) continue;
        final fileName = relative.split('/').last;
        final file = File('${root.path}/${pack.id}/coloring/$fileName');
        if (!await file.exists()) continue;
        final size = await _pngSize(file);
        out.add(
          ColoringPage(
            id: remotePageId(pack.id, relative),
            title: ColoringPage.titleFromPath(file.path),
            assetPath: file.path,
            width: size.$1,
            height: size.$2,
          ),
        );
      }
    }
    return out;
  }

  static String remotePageId(String packId, String relative) {
    final stem = relative.split('/').last.replaceAll(
          RegExp(r'\.(png|jpg|jpeg|webp)$', caseSensitive: false),
          '',
        );
    return 'remote_${packId}_$stem';
  }

  Future<List<ColoringPage>> _pagesForSection({
    required String section,
    required Set<String> bundleSourceKeys,
    _RemotePageIdMode idMode = _RemotePageIdMode.remotePrefixed,
  }) async {
    await _ensureIndexLoaded();
    final root = await _packsRoot();
    final out = <ColoringPage>[];
    for (final pack in _packs) {
      for (final relative in pack.files) {
        if (!relative.contains('/$section/')) continue;
        final fileName = relative.split('/').last;
        final key = normalizeImageKey(fileName);
        if (bundleSourceKeys.contains(key)) {
          debugPrint(
            'RemotePackService: skip $relative (already in bundle as $key)',
          );
          continue;
        }
        final file = File('${root.path}/${pack.id}/$section/$fileName');
        if (!await file.exists()) continue;
        final size = await _pngSize(file);
        final id = switch (idMode) {
          _RemotePageIdMode.stem => key,
          _RemotePageIdMode.remotePrefixed => remotePageId(pack.id, relative),
        };
        out.add(
          ColoringPage(
            id: id,
            title: ColoringPage.titleFromPath(file.path),
            assetPath: file.path,
            width: size.$1,
            height: size.$2,
          ),
        );
      }
    }
    return out;
  }

  Future<void> _ensureIndexLoaded() async {
    if (_indexLoaded) return;
    final cached = await _readCachedManifest();
    if (cached != null) {
      _packs = cached.packs;
      _rebuildPageLocks();
    }
    final prefs = await SharedPreferences.getInstance();
    _newSince = _readNewSince(prefs);
    final before = _newSince.length;
    _pruneNewSince();
    if (_newSince.length != before) {
      await prefs.setString(
        _prefsNewSince,
        jsonEncode({
          for (final e in _newSince.entries)
            e.key: e.value.toIso8601String().split('T').first,
        }),
      );
    }
    _rebuildPageAddedAtIndex();
    _indexLoaded = true;
  }

  Future<Directory> _packsRoot() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/packs');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _manifestCacheFile() async {
    final docs = await getApplicationDocumentsDirectory();
    return File('${docs.path}/remote_manifest.json');
  }

  Future<void> _cacheManifest(_RemoteManifest manifest) async {
    final file = await _manifestCacheFile();
    await file.writeAsString(
      jsonEncode({
        'version': manifest.version,
        'packs': [
          for (final p in manifest.packs) p.toJson(),
        ],
      }),
    );
  }

  Future<_RemoteManifest?> _readCachedManifest() async {
    try {
      final file = await _manifestCacheFile();
      if (!await file.exists()) return null;
      final json = jsonDecode(await file.readAsString());
      if (json is! Map<String, dynamic>) return null;
      return _RemoteManifest.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  Future<_RemoteManifest?> _fetchManifest() async {
    final uri = Uri.parse('$cdnBase/manifest.json');
    final response = await http.get(uri).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      debugPrint('RemotePackService: manifest HTTP ${response.statusCode}');
      return null;
    }
    final json = jsonDecode(response.body);
    if (json is! Map<String, dynamic>) return null;
    return _RemoteManifest.fromJson(json);
  }

  Future<void> _downloadPack(Directory root, RemotePack pack) async {
    for (final relative in pack.files) {
      final parts = relative.split('/');
      if (parts.length < 4) continue;
      final section = parts[2];
      final fileName = parts.last;
      final dest = File('${root.path}/${pack.id}/$section/$fileName');
      if (await dest.exists()) continue;
      await dest.parent.create(recursive: true);
      final uri = cdnUriFor(relative);
      final response =
          await http.get(uri).timeout(const Duration(seconds: 60));
      if (response.statusCode != 200) {
        debugPrint(
          'RemotePackService: fail $relative (${response.statusCode})',
        );
        continue;
      }
      await dest.writeAsBytes(response.bodyBytes, flush: true);
      if (_downloading) {
        _downloadDone++;
        notifyListeners();
      }
    }
  }

  Future<bool> _packComplete(Directory root, RemotePack pack) async {
    for (final relative in pack.files) {
      final parts = relative.split('/');
      if (parts.length < 4) continue;
      final file = File('${root.path}/${pack.id}/${parts[2]}/${parts.last}');
      if (!await file.exists()) return false;
    }
    return true;
  }

  Future<int> _missingFileCount(Directory root, RemotePack pack) async {
    var n = 0;
    for (final relative in pack.files) {
      final parts = relative.split('/');
      if (parts.length < 4) continue;
      final file = File('${root.path}/${pack.id}/${parts[2]}/${parts.last}');
      if (!await file.exists()) n++;
    }
    return n;
  }

  Map<String, int> _readPackVersions(SharedPreferences prefs) {
    final raw = prefs.getString(_prefsPackVersions);
    if (raw == null || raw.isEmpty) return {};
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return {};
      return {
        for (final e in json.entries)
          e.key.toString(): int.tryParse(e.value.toString()) ?? 0,
      };
    } catch (_) {
      return {};
    }
  }

  Map<String, DateTime> _readNewSince(SharedPreferences prefs) {
    final raw = prefs.getString(_prefsNewSince);
    if (raw == null || raw.isEmpty) return {};
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return {};
      final out = <String, DateTime>{};
      for (final e in json.entries) {
        final parsed = ContentEvent.parseDate(e.value.toString());
        if (parsed != null) out[e.key.toString()] = parsed;
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<(double, double)> _pngSize(File file) async {
    try {
      final bytes = await loadImageBytes(file.path);
      // Prefer image package via decode — avoid ui import issues on tests.
      // PNG IHDR: width/height at bytes 16..23 big-endian.
      if (bytes.length >= 24 &&
          bytes[0] == 0x89 &&
          bytes[1] == 0x50 &&
          bytes[2] == 0x4E &&
          bytes[3] == 0x47) {
        final w = (bytes[16] << 24) |
            (bytes[17] << 16) |
            (bytes[18] << 8) |
            bytes[19];
        final h = (bytes[20] << 24) |
            (bytes[21] << 16) |
            (bytes[22] << 8) |
            bytes[23];
        if (w > 0 && h > 0) return (w.toDouble(), h.toDouble());
      }
    } catch (_) {}
    return (1.0, 1.0);
  }
}

/// Sternen-Lock für ein Remote-Motiv (Manifest `locks`).
class RemotePageLock {
  const RemotePageLock({
    required this.section,
    required this.fileOrStem,
    required this.cost,
    this.eventCost,
  });

  /// `coloring` oder `puzzle`.
  final String section;

  /// Dateiname (`foo.png`) oder Stem — wird zur Remote-Page-ID aufgelöst.
  final String fileOrStem;
  final int cost;
  final int? eventCost;

  String resolvePageId(String packId) {
    if (fileOrStem.startsWith('remote_')) return fileOrStem;
    final name = fileOrStem.contains('/')
        ? fileOrStem.split('/').last
        : fileOrStem;
    final withExt = name.contains('.') ? name : '$name.png';
    return RemotePackService.remotePageId(
      packId,
      'packs/$packId/$section/$withExt',
    );
  }

  Map<String, dynamic> toJson() => {
        'section': section,
        'file': fileOrStem,
        'cost': cost,
        if (eventCost != null) 'event_cost': eventCost,
      };

  factory RemotePageLock.fromJson(Map<String, dynamic> json) {
    return RemotePageLock(
      section: json['section']?.toString() ?? 'coloring',
      fileOrStem: (json['file'] ?? json['id'] ?? json['stem'] ?? '').toString(),
      cost: (json['cost'] as num?)?.toInt() ?? 0,
      eventCost: (json['event_cost'] as num?)?.toInt(),
    );
  }
}

class RemotePack {
  const RemotePack({
    required this.id,
    required this.version,
    required this.title,
    required this.files,
    this.startsAt,
    this.endsAt,
    this.releasedAt,
    this.locks = const [],
  });

  final String id;
  final int version;
  final String title;
  final List<String> files;
  final DateTime? startsAt;
  final DateTime? endsAt;

  /// Ab diesem Datum gelten Pack-Motive als „neu“ (Home / Badges).
  final DateTime? releasedAt;

  /// Optionale Sternen-Sperren (Ausmalen länger → nachträglich per CDN).
  final List<RemotePageLock> locks;

  Map<String, dynamic> toJson() => {
        'id': id,
        'version': version,
        'title': title,
        'files': files,
        if (startsAt != null)
          'starts_at': startsAt!.toIso8601String().split('T').first,
        if (endsAt != null)
          'ends_at': endsAt!.toIso8601String().split('T').first,
        if (releasedAt != null)
          'released_at': releasedAt!.toIso8601String().split('T').first,
        if (locks.isNotEmpty)
          'locks': [for (final l in locks) l.toJson()],
      };

  factory RemotePack.fromJson(Map<String, dynamic> json) {
    final files = <String>[];
    final rawFiles = json['files'];
    if (rawFiles is List) {
      for (final f in rawFiles) {
        files.add(f.toString());
      }
    }
    final locks = <RemotePageLock>[];
    final rawLocks = json['locks'];
    if (rawLocks is List) {
      for (final item in rawLocks) {
        if (item is Map<String, dynamic>) {
          locks.add(RemotePageLock.fromJson(item));
        } else if (item is Map) {
          locks.add(RemotePageLock.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return RemotePack(
      id: json['id']?.toString() ?? '',
      version: int.tryParse(json['version']?.toString() ?? '') ?? 1,
      title: json['title']?.toString() ?? 'Pack',
      files: files,
      startsAt: ContentEvent.parseDate(json['starts_at']),
      endsAt: ContentEvent.parseDate(json['ends_at']),
      releasedAt: ContentEvent.parseDate(json['released_at']),
      locks: locks,
    );
  }
}

enum _RemotePageIdMode {
  /// `remote_{packId}_{stem}` — Coloring/Puzzle.
  remotePrefixed,

  /// Nur Stem — Druckvorlagen (kompatibel zu Bundle-IDs / Source-Map).
  stem,
}

class _RemoteManifest {
  const _RemoteManifest({required this.version, required this.packs});

  final int version;
  final List<RemotePack> packs;

  factory _RemoteManifest.fromJson(Map<String, dynamic> json) {
    final packs = <RemotePack>[];
    final raw = json['packs'];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          packs.add(RemotePack.fromJson(item));
        } else if (item is Map) {
          packs.add(RemotePack.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return _RemoteManifest(
      version: int.tryParse(json['version']?.toString() ?? '') ?? 1,
      packs: packs,
    );
  }
}
