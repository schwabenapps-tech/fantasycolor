#!/usr/bin/env python3
"""Sync Desktop-Ausmalbilder → assets/coloring_pages (stabile IDs).

Quellen:
- ~/Desktop/bilder_fantasycolor/einfachere bilder
- ~/Desktop/fantasycolor_puzzle/fantasycolor_event_halloween/halloween ausmalbilder

Schreibt außerdem:
- assets/coloring_asset_hashes.json
- assets/coloring_invalidate_ids.json  (nur geänderte IDs → Fortschritt löschen)
- assets/coloring_source_map.json     (fee_clean_XX → Quelldateiname)
"""

from __future__ import annotations

import hashlib
import json
import shutil
import subprocess
import sys
import unicodedata
from pathlib import Path


def _norm_name(name: str) -> str:
    """macOS speichert oft NFD — ORDER/JSON nutzen NFC."""
    return unicodedata.normalize("NFC", name)

ROOT = Path(__file__).resolve().parents[1]
SRC_DIRS = [
    Path.home() / "Desktop/bilder_fantasycolor/einfachere bilder",
    Path.home()
    / "Desktop/fantasycolor_puzzle/fantasycolor_event_halloween/halloween ausmalbilder",
]
DEST = ROOT / "assets/coloring_pages"
MAP_PATH = ROOT / "assets/coloring_source_map.json"
HASH_PATH = ROOT / "assets/coloring_asset_hashes.json"

# Reihenfolge = fee_clean_01 … (nicht nach mtime neu nummerieren!)
# Neue Desktop-Dateien werden unten angehängt; entfernte fliegen raus.
ORDER = [
    "ChatGPT Image 5. Sept. 2026, 21_43_42.png",
    # Ersetzt 22_42_49
    "ChatGPT-Bild 11. Okt. 2026, 09_11_35.png",
    "ChatGPT Image 5. Sept. 2026, 21_40_45.png",
    "wasserfee_vereinfacht.png",
    "ChatGPT Image 5. Sept. 2026, 22_03_54.png",
    "ChatGPT Image 5. Sept. 2026, 22_39_37.png",
    # Ersetzt 9. Sept. 22_19_30 / 22_26_35 / vereinfacht / 22_42_09 / 10. Sept. 21_17_41
    "ChatGPT-Bild 11. Okt. 2026, 09_14_58.png",
    "ChatGPT-Bild 11. Okt. 2026, 09_24_16.png",
    "ChatGPT-Bild 11. Okt. 2026, 09_37_48.png",
    "ChatGPT-Bild 11. Okt. 2026, 09_49_36.png",
    "ChatGPT-Bild 11. Okt. 2026, 10_05_46.png",
    "ChatGPT Image 10. Sept. 2026, 21_49_51.png",
    "ChatGPT Image 5. Sept. 2026, 22_59_11.png",
    "ChatGPT Image 10. Sept. 2026, 22_00_55.png",
    "ChatGPT Image 10. Sept. 2026, 22_07_36.png",
    "ChatGPT Image 10. Sept. 2026, 22_09_45.png",
    "ChatGPT Image 10. Sept. 2026, 22_35_51.png",
    "ChatGPT Image 10. Sept. 2026, 22_38_35.png",
    "ChatGPT Image 10. Sept. 2026, 22_42_15.png",
    "ChatGPT Image 10. Sept. 2026, 22_50_22.png",
    # Ersetzt 22_52_23 / 21_59_12
    "ChatGPT-Bild 11. Okt. 2026, 10_12_49.png",
    "ChatGPT-Bild 11. Okt. 2026, 12_33_26.png",
    "ChatGPT Image 11. Sept. 2026, 22_04_46.png",
    "ChatGPT Image 11. Sept. 2026, 22_07_20.png",
    "ChatGPT Image 11. Sept. 2026, 22_13_20.png",
    "ChatGPT Image 11. Sept. 2026, 22_15_13.png",
    # Neu ab 19. Sept.
    "ChatGPT Image 19. Sept. 2026, 11_00_50.png",
    "ChatGPT Image 19. Sept. 2026, 11_04_45.png",
    "ChatGPT Image 19. Sept. 2026, 11_10_24.png",
    "ChatGPT Image 19. Sept. 2026, 11_15_58.png",
    "ChatGPT Image 19. Sept. 2026, 11_21_15.png",
    "ChatGPT Image 19. Sept. 2026, 11_29_36.png",
    # Halloween Ausmalbilder
    "227F10E2-C21E-43BE-8187-A571E6BF30A4.png",
    "ChatGPT Image 24. Sept. 2026, 11_08_41.png",
    "ChatGPT-Bild 27. Sept. 2026, 00_06_29.png",
    "ChatGPT-Bild 27. Sept. 2026, 00_51_02.png",
    "ChatGPT-Bild 28. Sept. 2026, 22_16_32.png",
    "ChatGPT-Bild 28. Sept. 2026, 11_35_41.png",
    "ChatGPT-Bild 30. Sept. 2026, 22_20_30.png",
    "ChatGPT-Bild 30. Sept. 2026, 22_41_59.png",
    "ChatGPT-Bild 30. Sept. 2026, 23_00_17.png",
    "ChatGPT-Bild 30. Sept. 2026, 23_48_21.png",
    "DA68D204-2D9D-411F-B112-5F03F1961B2B.png",
    # Herbst / Nov 2026 — IDs fee_clean_44…55 stabil halten
    "ChatGPT-Bild 4. Nov. 2026, 12_10_57.png",
    "Chibi-Feenjunge als Malvorlage, Daumen hoch.png",
    "Chibi-Herzfee mit fröhlich geschlossenen Augen.png",
    "Chibi-Schmetterlingsfee zum Ausmalen.png",
    "Feen-Malvorlage mit Zuckerwatte und Flügeln.png",
    "Fünf fliegende Drachen zum Ausmalen.png",
    "Mutmacher-Malbild mit offenen Augen.png",
    "Märchenfee mit Blütenhaarreif.png",
    "Schlafende Sternenfee auf der Mondsichel.png",
    "Schmetterlingsfee mit fröhlichen Augenbrauen.png",
    "Unterwasserfee mit Bettafisch zum Ausmalen.png",
    "Winkende Chibi-Lichtfee mit Schmetterlingsflügeln.png",
    # Neu 6. Nov. 2026 — fee_clean_56…65
    "15C770B5-1393-4373-BCFD-2CD428659990.png",
    "25BD8A64-4448-40E6-82D9-18D27071D584.png",
    "340FF59D-FD60-4E2C-AF14-5389D5DBE352.png",
    "43BB333E-D7DC-4083-8D8B-EE34E54A5053.png",
    "52FDD18D-D985-476D-BB7E-E151DEE275AF.png",
    "5A0FCCFC-6855-4275-A719-013BA6E79439.png",
    "65A972A4-BEFC-4DBB-9211-3CF8DA12AACE.png",
    "818D04DD-8263-4BD4-A275-78805286ED99.png",
    "D34F3A4D-6512-4418-81EE-62B9A899594D.png",
    "Elian mit fröhlich geschlossenen Augen.png",
    # Remote einfache-bilder → lokal fee_clean_66…72
    "51A24B18-C2CF-4D80-A729-0DA28808297F.png",
    "727B5D5E-EB93-417A-A85C-D28D61427F7D.png",
    "C612F2B7-46D5-4BE8-9A64-1A0595CA7115.png",
    "Elian und Casian mit Flügeln.png",
    "F852A578-3E7A-4FCD-BE7F-261F05382432.png",
    "F8CBF316-96BF-4807-8B7D-BF65F98805BA.png",
    "FA4449EC-6920-40D6-9906-60E71B19422B.png",
    # Winter / Merry Christmas 2026 — fee_clean_73…87
    "Beste Freundinnen beim Eislaufen.png",
    "Chibi-Fee mit Tiermütze – bereinigte Linien.png",
    "Chibi-Fee mit Violine und Musiknoten.png",
    "Chibi-Feen im Schneeballspaß.png",
    "Chibi-Kinder auf dem Winters leiten.png",
    "Märchenschloss mit geschlossenem Wasserfall.png",
    "Niedliche Lebkuchenhütte im Winterzauber.png",
    "Niedliches Weihnachtsgeschenk mit Kuschelhase.png",
    "Ornamentale Glocken mit Winterdekoration.png",
    "Ornate Schmetterlinge und Schneeflocken.png",
    "Sack mit glatten Linien.png",
    "Schwarz-weiße Linienkunst mit geschlossenem Flügelkonturstrich.png",
    "Symmetrischer Weihnachtskranz mit Schneeflocken.png",
    "Weihnachtsfee mit Süßigkeiten und Strümpfen.png",
    "Winterliches Lebkuchenhaus mit Feenmädchen.png",
    # Winter Extra 26. Nov. — fee_clean_88…89
    "Merry Christmas Fee und Junge mit Geschenk.png",
    "Chibi im Kuschelwinter mit Erkaeltung.png",
    # Winter Extra 30. Nov. — fee_clean_90…92
    "Fee mit Sternenhaarband im Winterzauber.png",
    "Feenmädchen mit Schmetterlingen und Flügeln.png",
    "43E63435-5A09-4AF8-A1FB-80C28276D46D.png",

]


def md5(path: Path) -> str:
    return hashlib.md5(path.read_bytes()).hexdigest()


def collect_desktop() -> dict[str, Path]:
    found: dict[str, Path] = {}
    for folder in SRC_DIRS:
        if not folder.is_dir():
            print(f"Missing source folder: {folder}", file=sys.stderr)
            continue
        for f in folder.glob("*.png"):
            key = _norm_name(f.name)
            if key in found:
                print(
                    f"Name collision: {f} and {found[key]}",
                    file=sys.stderr,
                )
                raise SystemExit(1)
            found[key] = f
    return found


def resolve_order(desk: dict[str, Path]) -> list[str]:
    """ORDER bereinigen + neue Desktop-Dateien anhängen.

    Extras: zuerst bekannte source_map-Reihenfolge (stabile IDs), dann
    alphabetisch — verhindert, dass neue Dateien fee_clean_XX umnummerieren.
    """
    order_nfc = [_norm_name(n) for n in ORDER]
    kept = [n for n in order_nfc if n in desk]
    known = set(kept)
    extras = [n for n in desk if n not in known]

    map_order: list[str] = []
    if MAP_PATH.exists():
        try:
            raw = json.loads(MAP_PATH.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                for key in sorted(
                    raw,
                    key=lambda k: int(str(k).split("_")[-1])
                    if str(k).startswith("fee_clean_")
                    else 10**9,
                ):
                    name = _norm_name(str(raw[key]))
                    if name in extras and name not in map_order:
                        map_order.append(name)
        except (json.JSONDecodeError, OSError, ValueError):
            map_order = []
    rest = sorted(n for n in extras if n not in set(map_order))
    extras = map_order + rest

    if extras:
        print("Appending new desktop files:")
        for n in extras:
            print(f"  + {n}")
    removed = [n for n in order_nfc if n not in desk]
    if removed:
        print("Removed (not on desktop anymore):")
        for n in removed:
            print(f"  - {n}")
    return kept + extras


def main() -> int:
    desk = collect_desktop()
    if not desk:
        print("No coloring images found on desktop", file=sys.stderr)
        return 1

    order = resolve_order(desk)
    DEST.mkdir(parents=True, exist_ok=True)
    changed: list[str] = []
    hashes: dict[str, str] = {}
    source_map: dict[str, str] = {}

    # Quell-Hashes (vor Kompression). Asset-Bytes weichen nach compress ab —
    # deshalb nicht md5(out) vergleichen.
    prev_hashes: dict[str, str] = {}
    if HASH_PATH.exists():
        try:
            raw = json.loads(HASH_PATH.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                prev_hashes = {str(k): str(v) for k, v in raw.items()}
        except json.JSONDecodeError:
            prev_hashes = {}

    for i, name in enumerate(order, 1):
        out = DEST / f"fee_clean_{i:02d}.png"
        src_f = desk[name]
        new_h = md5(src_f)
        old_h = prev_hashes.get(out.stem)
        # Migration: alte Dateien speicherten oft den komprimierten Asset-Hash.
        # Dann Quell-Hash ≠ Asset-Hash → einmalig neu kopieren nur wenn Quelle
        # wirklich neuer ist als das Asset (mtime), sonst nur Hash migrieren.
        if old_h == new_h and out.exists():
            print(f"same    {out.name} <- {name}")
        elif (
            old_h is not None
            and out.exists()
            and old_h == md5(out)
            and src_f.stat().st_mtime <= out.stat().st_mtime + 1
        ):
            # Gespeicherter Hash = komprimiertes Asset, Quelle nicht neuer.
            print(f"same    {out.name} <- {name} (hash migrate)")
        else:
            shutil.copy2(src_f, out)
            changed.append(out.stem)
            print(f"UPDATED {out.name} <- {name}")
        hashes[out.stem] = new_h
        source_map[out.stem] = name

    for p in list(DEST.glob("fee_clean_*.png")):
        num = int(p.stem.split("_")[-1])
        if num > len(order):
            print(f"DELETE  {p.name}")
            changed.append(p.stem)
            p.unlink()

    HASH_PATH.write_text(
        json.dumps(hashes, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    (ROOT / "assets/coloring_invalidate_ids.json").write_text(
        json.dumps(changed, indent=2) + "\n", encoding="utf-8"
    )
    MAP_PATH.write_text(
        json.dumps(source_map, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )

    halloween_ids = [
        f"fee_clean_{i:02d}"
        for i, name in enumerate(order, 1)
        if "halloween" in str(desk[name].parent).lower()
    ]
    # Neueste zuerst (höhere fee_clean-Nummer).
    halloween_ids = list(reversed(halloween_ids))
    featured_ids = list(
        reversed([f"fee_clean_{i:02d}" for i in range(1, len(order) + 1) if i >= 27])
    )
    # Halloween vor den übrigen neuen Motiven.
    hall_set = set(halloween_ids)
    featured_ids = [i for i in featured_ids if i in hall_set] + [
        i for i in featured_ids if i not in hall_set
    ]
    _merge_event_tags(
        halloween_coloring=halloween_ids,
        featured_coloring=featured_ids,
        new_ids=changed,
        new_since_key="new_since_coloring",
        valid_ids={f"fee_clean_{i:02d}" for i in range(1, len(order) + 1)},
    )

    print(f"\nChanged IDs ({len(changed)}): {changed}")
    print(f"Total coloring pages: {len(order)}")
    print(f"Halloween coloring: {halloween_ids}")

    subprocess.check_call([sys.executable, str(ROOT / "scripts/generate_asset_manifest.py")])
    return 0


def _merge_event_tags(
    *,
    halloween_coloring: list[str] | None = None,
    featured_coloring: list[str] | None = None,
    halloween_puzzle: list[str] | None = None,
    featured_puzzle: list[str] | None = None,
    new_ids: list[str] | None = None,
    new_since_key: str | None = None,
    valid_ids: set[str] | None = None,
) -> None:
    from datetime import date, datetime, timedelta

    path = ROOT / "assets/event_tags.json"
    data: dict[str, object] = {}
    if path.exists():
        data = json.loads(path.read_text(encoding="utf-8"))
    if halloween_coloring is not None:
        data["halloween_coloring"] = halloween_coloring
        _sync_event_ids(data, coloring_ids=halloween_coloring)
    if featured_coloring is not None:
        data["featured_coloring"] = featured_coloring
    if halloween_puzzle is not None:
        data["halloween_puzzle"] = halloween_puzzle
        _sync_event_ids(data, puzzle_ids=halloween_puzzle)
    if featured_puzzle is not None:
        data["featured_puzzle"] = featured_puzzle

    # Neu-Badge-Daten: nur frisch syncte IDs bekommen „heute“.
    # Event-Motive (winter/halloween/…) nie unter Home-„Neu“.
    if new_since_key is not None:
        since_raw = data.get(new_since_key)
        since: dict[str, str] = {}
        if isinstance(since_raw, dict):
            since = {str(k): str(v) for k, v in since_raw.items()}
        today = date.today().isoformat()
        event_ids = _all_event_content_ids(
            data,
            coloring=new_since_key.endswith("coloring"),
        )
        for nid in new_ids or []:
            sid = str(nid)
            if sid in event_ids:
                since.pop(sid, None)
                continue
            since[sid] = today
        if valid_ids is not None:
            since = {k: v for k, v in since.items() if k in valid_ids}
        # Älter als Badge-Fenster (+ Puffer) aus JSON räumen.
        cutoff = date.today() - timedelta(days=14)
        pruned: dict[str, str] = {}
        for k, v in since.items():
            if k in event_ids:
                continue
            try:
                d = datetime.strptime(v[:10], "%Y-%m-%d").date()
            except ValueError:
                continue
            if d >= cutoff:
                pruned[k] = v[:10]
        data[new_since_key] = pruned

    path.write_text(
        json.dumps(data, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )


def _all_event_content_ids(data: dict[str, object], *, coloring: bool) -> set[str]:
    out: set[str] = set()
    events = data.get("events")
    if isinstance(events, list):
        key = "coloring_ids" if coloring else "puzzle_ids"
        for ev in events:
            if not isinstance(ev, dict):
                continue
            ids = ev.get(key)
            if isinstance(ids, list):
                out.update(str(x) for x in ids)
    legacy = data.get("halloween_coloring" if coloring else "halloween_puzzle")
    if isinstance(legacy, list):
        out.update(str(x) for x in legacy)
    return out


def _sync_event_ids(
    data: dict[str, object],
    *,
    coloring_ids: list[str] | None = None,
    puzzle_ids: list[str] | None = None,
) -> None:
    """Schreibt Halloween-IDs in das halloween-*-Event (nicht pauschal events[0])."""
    events = data.get("events")
    if not isinstance(events, list) or not events:
        return
    target = None
    for ev in events:
        if isinstance(ev, dict) and "halloween" in str(ev.get("id", "")).lower():
            target = ev
            break
    if target is None:
        # Kein Halloween-Event mehr — Legacy-Listen reichen.
        return
    if coloring_ids is not None:
        target["coloring_ids"] = list(coloring_ids)
    if puzzle_ids is not None:
        target["puzzle_ids"] = list(puzzle_ids)


if __name__ == "__main__":
    raise SystemExit(main())
