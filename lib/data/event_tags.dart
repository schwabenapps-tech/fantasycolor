import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';

import '../models/coloring_page.dart';
import '../providers/sticker_collection_store.dart';
import '../services/advent_service.dart';
import '../services/remote_pack_service.dart';
import 'event_catalog.dart';

/// Event-/Neu-Markierungen für Galerie-Reihenfolge und Badges.
class EventTags {
  EventTags._({
    required this.events,
    required this.halloweenColoring,
    required this.featuredColoring,
    required this.halloweenPuzzle,
    required this.featuredPuzzle,
    required this.newSinceColoring,
    required this.newSincePuzzle,
  });

  /// „NEW“-Badge verschwindet nach einer Woche.
  static const newBadgeDuration = Duration(days: 7);

  final List<ContentEvent> events;
  final Set<String> halloweenColoring;
  final List<String> featuredColoring;
  final Set<String> halloweenPuzzle;
  final List<String> featuredPuzzle;

  /// id → ISO-Datum (YYYY-MM-DD), ab dem das Motiv als neu gilt.
  final Map<String, DateTime> newSinceColoring;
  final Map<String, DateTime> newSincePuzzle;

  static EventTags? _cache;

  /// Sync-Zugriff für Wallet/Preise (null bis [load] lief).
  static EventTags? get cachedOrNull => _cache;

  static Future<EventTags> load() async {
    if (_cache != null) return _cache!;
    try {
      final raw = await rootBundle.loadString('assets/event_tags.json');
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final events = <ContentEvent>[];
      final rawEvents = json['events'];
      if (rawEvents is List) {
        for (final item in rawEvents) {
          if (item is Map<String, dynamic>) {
            events.add(ContentEvent.fromJson(item));
          } else if (item is Map) {
            events.add(ContentEvent.fromJson(Map<String, dynamic>.from(item)));
          }
        }
      }
      _cache = EventTags._(
        events: events,
        halloweenColoring: _stringSet(json['halloween_coloring']),
        featuredColoring: _stringList(json['featured_coloring']),
        halloweenPuzzle: _stringSet(json['halloween_puzzle']),
        featuredPuzzle: _stringList(json['featured_puzzle']),
        newSinceColoring: _pruneNewSince(_dateMap(json['new_since_coloring'])),
        newSincePuzzle: _pruneNewSince(_dateMap(json['new_since_puzzle'])),
      );
    } catch (_) {
      _cache = EventTags._(
        events: const [],
        halloweenColoring: const {},
        featuredColoring: const [],
        halloweenPuzzle: const {},
        featuredPuzzle: const [],
        newSinceColoring: const {},
        newSincePuzzle: const {},
      );
    }
    return _cache!;
  }

  /// Nur für Tests / Hot-Reload nach Asset-Update.
  static void clearCache() => _cache = null;

  /// Abgelaufene Bundle-New-Daten verwerfen (Badge max. [newBadgeDuration]).
  static Map<String, DateTime> _pruneNewSince(Map<String, DateTime> raw) {
    final now = DateTime.now();
    return {
      for (final e in raw.entries)
        if (_isNew(e.value, now: now)) e.key: e.value,
    };
  }

  bool isHalloweenColoring(String id) => halloweenColoring.contains(id);
  bool isHalloweenPuzzle(String id) => halloweenPuzzle.contains(id);
  bool isFeaturedColoring(String id) => featuredColoring.contains(id);
  bool isFeaturedPuzzle(String id) => featuredPuzzle.contains(id);

  bool isNewColoring(String id, {DateTime? now}) {
    // Frisch geschenkt / frisch eingebaut / Remote → NEW (auch Event-Reihen).
    if (_isRecentlyUnlockedAdvent(id, coloring: true, now: now)) return true;
    return _isNew(newSinceColoring[id], now: now) ||
        RemotePackService.instance.isNewPage(id, now: now);
  }

  bool isNewPuzzle(String id, {DateTime? now}) {
    if (_isRecentlyUnlockedAdvent(id, coloring: false, now: now)) return true;
    return _isNew(newSincePuzzle[id], now: now) ||
        RemotePackService.instance.isNewPage(id, now: now);
  }

  bool _isRecentlyUnlockedAdvent(
    String id, {
    required bool coloring,
    DateTime? now,
  }) {
    final at = AdventService.instance.unlockedAt(id, coloring: coloring);
    return _isNew(at, now: now);
  }

  DateTime? coloringAddedAt(String id) => newSinceColoring[id];
  DateTime? puzzleAddedAt(String id) => newSincePuzzle[id];

  /// Laufende Events (nicht upcoming, nicht past), neueste zuerst.
  List<ContentEvent> activeEvents({DateTime? now}) {
    final active = [
      for (final e in allEvents())
        if (e.isActive(now: now) && !e.isUpcoming(now: now) && !e.isPast(now: now))
          e,
    ];
    active.sort((a, b) {
      final as = a.startsAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bs = b.startsAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bs.compareTo(as);
    });
    return active;
  }

  /// Abgelaufene Events, neueste zuerst (nach `ends_at`).
  List<ContentEvent> pastEvents({DateTime? now}) {
    final past = [
      for (final e in allEvents())
        if (e.isPast(now: now)) e,
    ];
    past.sort((a, b) {
      final ae = a.endsAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final be = b.endsAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return be.compareTo(ae);
    });
    return past;
  }

  /// Zuletzt abgelaufenes Event (nach `ends_at`), sonst null.
  ContentEvent? lastPastEvent({DateTime? now}) {
    final past = pastEvents(now: now);
    if (past.isEmpty) return null;
    return past.first;
  }

  /// Neueste zuerst — Bundle-`new_since_*` + Remote-Pack-Daten.
  List<ColoringPage> sortNewestFirst(
    List<ColoringPage> pages, {
    required bool coloring,
  }) {
    final sorted = List<ColoringPage>.from(pages);
    sorted.sort((a, b) {
      final da = addedAt(a.id, coloring: coloring);
      final db = addedAt(b.id, coloring: coloring);
      if (da == null && db == null) return a.id.compareTo(b.id);
      if (da == null) return 1;
      if (db == null) return -1;
      final cmp = db.compareTo(da);
      if (cmp != 0) return cmp;
      return a.id.compareTo(b.id);
    });
    return sorted;
  }

  /// Effektives „seit“-Datum für Sortierung / Neu-Logik.
  DateTime? addedAt(String id, {required bool coloring}) {
    final fromTags = coloring ? newSinceColoring[id] : newSincePuzzle[id];
    final fromRemote = RemotePackService.instance.pageAddedAt(id);
    // Advent-Geschenk: Unlock-Zeitpunkt → frisch freigeschaltet = ganz vorne.
    final fromAdvent =
        AdventService.instance.unlockedAt(id, coloring: coloring);
    DateTime? best = fromTags;
    if (fromRemote != null && (best == null || fromRemote.isAfter(best))) {
      best = fromRemote;
    }
    if (fromAdvent != null && (best == null || fromAdvent.isAfter(best))) {
      best = fromAdvent;
    }
    return best;
  }

  bool isEventPage(String id, {required bool coloring}) {
    for (final event in allEvents()) {
      if (event.idsFor(coloring: coloring).contains(id)) return true;
    }
    return false;
  }

  static const winterEventId = 'winter-2026';
  static const halloweenEventId = 'halloween-2026';

  /// Saison-Remote-Packs → in das passende Bundle-Event mergen.
  static String _eventMergeId(String packId) {
    final lower = packId.toLowerCase();
    if (lower.contains('winter') ||
        lower.contains('christmas') ||
        lower.contains('silvester')) {
      return winterEventId;
    }
    if (lower.contains('halloween')) {
      return halloweenEventId;
    }
    return packId;
  }

  /// Bundle-Events + Remote-Pack-Events (Remote überschreibt gleiche ID).
  /// Advent-Türchen-IDs + Winter-Packs werden ins Merry-Christmas-Event gemerged.
  List<ContentEvent> allEvents() {
    final byId = <String, ContentEvent>{
      for (final e in events) e.id: e,
    };
    for (final remote in RemotePackService.instance.remoteEvents()) {
      final mergeId = _eventMergeId(remote.id);
      final existing = byId[mergeId];
      if (existing == null) {
        byId[mergeId] = ContentEvent(
          id: mergeId,
          title: remote.title,
          startsAt: remote.startsAt,
          endsAt: remote.endsAt,
          coloringIds: remote.coloringIds,
          puzzleIds: remote.puzzleIds,
        );
      } else {
        byId[mergeId] = ContentEvent(
          id: existing.id,
          // Bundle-Titel („Merry Christmas“) hat Vorrang vor Pack-Titel.
          title: existing.title.isNotEmpty ? existing.title : remote.title,
          startsAt: existing.startsAt ?? remote.startsAt,
          endsAt: existing.endsAt ?? remote.endsAt,
          coloringIds: {...existing.coloringIds, ...remote.coloringIds},
          puzzleIds: {...existing.puzzleIds, ...remote.puzzleIds},
        );
      }
    }
    final advent = AdventService.instance;
    final adventColoring = advent.configuredColoringIds;
    final adventPuzzle = advent.configuredPuzzleIds;
    if (adventColoring.isNotEmpty || adventPuzzle.isNotEmpty) {
      String? winterKey;
      if (byId.containsKey(winterEventId)) {
        winterKey = winterEventId;
      } else {
        for (final id in byId.keys) {
          if (id.contains('winter') || id.contains('christmas')) {
            winterKey = id;
            break;
          }
        }
      }
      if (winterKey != null) {
        final existing = byId[winterKey]!;
        byId[winterKey] = ContentEvent(
          id: existing.id,
          title: existing.title,
          startsAt: existing.startsAt,
          endsAt: existing.endsAt,
          coloringIds: {...existing.coloringIds, ...adventColoring},
          puzzleIds: {...existing.puzzleIds, ...adventPuzzle},
        );
      }
    }
    return byId.values.toList(growable: false);
  }

  /// Baut aktive Event-Hubs → Standard → abgelaufene Event-Hubs.
  GalleryCatalog buildCatalog(
    List<ColoringPage> pages, {
    required bool coloring,
    bool shuffleStandard = true,
    Random? random,
  }) {
    final byId = {for (final p in pages) p.id: p};
    final claimed = <String>{};
    final active = <GallerySection>[];
    final past = <GallerySection>[];

    final silvesterOpen = StickerCollectionStore.silvesterPackRevealedCached;
    final silvesterColoringIds =
        RemotePackService.instance.silvesterGiftColoringIds();
    final advent = AdventService.instance;
    for (final event in allEvents()) {
      if (event.isUpcoming()) continue;
      final ids = event.idsFor(coloring: coloring);
      final eventPages = <ColoringPage>[
        for (final id in ids)
          if (byId.containsKey(id))
            if (coloring
                ? (!advent.isHiddenAdventColoringGift(id) &&
                    (!silvesterColoringIds.contains(id) || silvesterOpen))
                : (!advent.isHiddenAdventPuzzleGift(id) &&
                    (!AdventService.isSilvesterPuzzle(id) || silvesterOpen)))
              byId[id]!,
      ];
      if (eventPages.isEmpty) continue;
      for (final p in eventPages) {
        claimed.add(p.id);
      }
      // Advent-/Silvester-Geschenke nicht in der Standard-Galerie leaken.
      for (final id in ids) {
        if (coloring) {
          if (advent.isHiddenAdventColoringGift(id)) claimed.add(id);
          if (!silvesterOpen && silvesterColoringIds.contains(id)) {
            claimed.add(id);
          }
        } else {
          if (advent.isHiddenAdventPuzzleGift(id)) claimed.add(id);
          if (!silvesterOpen && AdventService.isSilvesterPuzzle(id)) {
            claimed.add(id);
          }
        }
      }
      final section = GallerySection(
        id: event.id,
        title: event.title,
        pages: List.unmodifiable(eventPages),
        isEvent: true,
        isActiveEvent: event.isActive(),
        isPastEvent: event.isPast(),
      );
      if (event.isPast()) {
        past.add(section);
      } else {
        active.add(section);
      }
    }

    final featuredOrder = coloring ? featuredColoring : featuredPuzzle;
    // Silvester-/Advent-Geschenke nicht in der Standard-Galerie leaken.
    if (!coloring && !silvesterOpen) {
      claimed.addAll(AdventService.silvesterPuzzleIds);
    }
    if (coloring && !silvesterOpen) {
      claimed.addAll(silvesterColoringIds);
    }
    if (!coloring) {
      claimed.addAll(
        advent.configuredPuzzleIds.where(advent.isHiddenAdventPuzzleGift),
      );
    }
    if (coloring) {
      claimed.addAll(
        advent.configuredColoringIds.where(advent.isHiddenAdventColoringGift),
      );
    }
    final restIds = byId.keys.where((id) => !claimed.contains(id)).toList();

    bool isNewId(String id) =>
        coloring ? isNewColoring(id) : isNewPuzzle(id);

    // Innerhalb von Event-Hubs ebenfalls neueste zuerst.
    for (var i = 0; i < active.length; i++) {
      final s = active[i];
      active[i] = GallerySection(
        id: s.id,
        title: s.title,
        pages: List.unmodifiable(sortNewestFirst(s.pages, coloring: coloring)),
        isEvent: s.isEvent,
        isActiveEvent: s.isActiveEvent,
        isPastEvent: s.isPastEvent,
      );
    }
    for (var i = 0; i < past.length; i++) {
      final s = past[i];
      past[i] = GallerySection(
        id: s.id,
        title: s.title,
        pages: List.unmodifiable(sortNewestFirst(s.pages, coloring: coloring)),
        isEvent: s.isEvent,
        isActiveEvent: s.isActiveEvent,
        isPastEvent: s.isPastEvent,
      );
    }

    // Standard: NEU zuerst → Featured → Rest.
    final newPages = sortNewestFirst(
      [
        for (final id in restIds)
          if (isNewId(id)) byId[id]!,
      ],
      coloring: coloring,
    );
    final newIds = {for (final p in newPages) p.id};
    final featuredPages = <ColoringPage>[
      for (final id in featuredOrder)
        if (restIds.contains(id) && !newIds.contains(id)) byId[id]!,
    ];
    final featuredIds = {for (final p in featuredPages) p.id};
    final rest = [
      for (final id in restIds)
        if (!newIds.contains(id) && !featuredIds.contains(id)) byId[id]!,
    ];
    if (shuffleStandard) {
      rest.shuffle(random ?? Random());
    } else {
      rest.sort((a, b) => a.id.compareTo(b.id));
    }

    return GalleryCatalog(
      activeEvents: List.unmodifiable(active),
      standard: GallerySection(
        id: 'standard',
        title: 'Gallery',
        pages: List.unmodifiable([...newPages, ...featuredPages, ...rest]),
      ),
      pastEvents: List.unmodifiable(past),
    );
  }

  static bool _isNew(DateTime? since, {DateTime? now}) {
    if (since == null) return false;
    final n = now ?? DateTime.now();
    final age = n.difference(since);
    return !age.isNegative && age <= newBadgeDuration;
  }

  /// Neu zuerst → Featured → Rest (optional gemischt).
  List<ColoringPage> prioritize(
    List<ColoringPage> pages, {
    required List<String> featuredOrder,
    bool shuffleRest = true,
    Random? random,
    bool coloring = true,
  }) {
    // Advent-Geschenke hier NICHT ausfiltern — Kalender/Reveal braucht die Pages
    // vor dem Unlock. Home/Event blendet sie in [buildCatalog] aus.
    final silvesterOpen = StickerCollectionStore.silvesterPackRevealedCached;
    final silvesterColoringIds =
        RemotePackService.instance.silvesterGiftColoringIds();
    final filtered = [
      for (final p in pages)
        if (coloring
            ? (silvesterOpen || !silvesterColoringIds.contains(p.id))
            : (!AdventService.isSilvesterPuzzle(p.id) || silvesterOpen))
          p,
    ];
    final byId = {for (final p in filtered) p.id: p};
    final newPages = sortNewestFirst(
      [
        for (final p in filtered)
          if (coloring ? isNewColoring(p.id) : isNewPuzzle(p.id)) p,
      ],
      coloring: coloring,
    );
    for (final p in newPages) {
      byId.remove(p.id);
    }
    final front = <ColoringPage>[
      for (final id in featuredOrder)
        if (byId.containsKey(id)) byId.remove(id)!,
    ];
    final rest = byId.values.toList();
    if (shuffleRest) {
      rest.shuffle(random ?? Random());
    } else {
      rest.sort((a, b) => a.id.compareTo(b.id));
    }
    return List<ColoringPage>.unmodifiable([...newPages, ...front, ...rest]);
  }

  static Set<String> _stringSet(Object? value) {
    if (value is! List) return {};
    return {for (final e in value) e.toString()};
  }

  static List<String> _stringList(Object? value) {
    if (value is! List) return const [];
    return [for (final e in value) e.toString()];
  }

  static Map<String, DateTime> _dateMap(Object? value) {
    if (value is! Map) return const {};
    final out = <String, DateTime>{};
    value.forEach((key, raw) {
      final parsed = DateTime.tryParse(raw.toString());
      if (parsed != null) {
        out[key.toString()] = DateTime(parsed.year, parsed.month, parsed.day);
      }
    });
    return Map.unmodifiable(out);
  }
}
