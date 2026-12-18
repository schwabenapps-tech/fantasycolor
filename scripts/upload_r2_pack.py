#!/usr/bin/env python3
"""Upload a local image pack to Cloudflare R2 (fantasy-color-packs).

Always talks to the *remote* bucket (--remote). Local Miniflare storage is never used.

Skips images already present in the app bundle (coloring_source_map / puzzle_images)
so duplicates are never uploaded.

Expected source layout:

  my-pack/
    coloring/   # optional PNGs
    puzzle/     # optional PNGs
    print/      # optional PNGs (Druckvorlagen)
    stickers/   # optional PNGs (+ optional catalog.json)

Or flat sticker folder with --as-stickers:

  neue-stickers/
    catalog.json   # optional
    foo.png
    bar.png

Usage:

  python3 scripts/upload_r2_pack.py \\
    --pack-id halloween-2026 \\
    --title "Halloween 2026" \\
    --source ~/Desktop/.../ordner \\
    --as-coloring \\
    --starts-at 2026-09-15 \\
    --ends-at 2026-11-02

  python3 scripts/upload_r2_pack.py \\
    --pack-id fairy-stickers \\
    --title "Fairy Stickers" \\
    --source ~/Desktop/neue-stickers \\
    --as-stickers
"""

from __future__ import annotations

import argparse
import hashlib
import json
import mimetypes
import re
import subprocess
import sys
import tempfile
import threading
import unicodedata
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUCKET = "fantasy-color-packs"
CDN_BASE = "https://cdn.schwabenapps.com"
IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp"}
SOURCE_MAP = ROOT / "assets/coloring_source_map.json"
PUZZLE_DIR = ROOT / "assets/puzzle_images"
STICKER_DIR = ROOT / "assets/stickers"
_LOCAL_WRANGLER = ROOT / "node_modules" / ".bin" / "wrangler"
_print_lock = threading.Lock()


def normalize_name(name: str) -> str:
    """Match Source-Map and R2 keys across spaces/underscores/punctuation.

    NFKD + strip combining marks so NFC/NFD Umlaute (ö/ö) denselben Key ergeben.
    """
    stem = Path(name).name
    stem = re.sub(r"\.(png|jpg|jpeg|webp)$", "", stem, flags=re.IGNORECASE)
    stem = unicodedata.normalize("NFKD", stem)
    stem = "".join(c for c in stem if not unicodedata.combining(c))
    stem = stem.lower()
    # ChatGPT desktop names keep "10." / commas; assets use underscores only.
    stem = re.sub(r"[^a-z0-9]+", "_", stem)
    stem = re.sub(r"_+", "_", stem).strip("_")
    return stem


def file_md5(path: Path) -> str:
    h = hashlib.md5()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def load_bundle_content_hashes() -> tuple[set[str], set[str], set[str]]:
    """MD5 der Bundle-PNGs — fängt gleiche Bilder mit anderem Dateinamen."""
    coloring: set[str] = set()
    coloring_dir = ROOT / "assets/coloring_pages"
    if coloring_dir.is_dir():
        for path in coloring_dir.iterdir():
            if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
                coloring.add(file_md5(path))
    puzzle: set[str] = set()
    if PUZZLE_DIR.is_dir():
        for path in PUZZLE_DIR.iterdir():
            if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
                puzzle.add(file_md5(path))
    stickers: set[str] = set()
    if STICKER_DIR.is_dir():
        for path in STICKER_DIR.iterdir():
            if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
                stickers.add(file_md5(path))
    return coloring, puzzle, stickers


def wrangler_cmd() -> list[str]:
    """Lokales node_modules/wrangler bevorzugen — spart npx-Start pro Datei."""
    if _LOCAL_WRANGLER.is_file():
        return [str(_LOCAL_WRANGLER)]
    return ["npx", "--yes", "wrangler"]


def run_wrangler(args: list[str], *, quiet: bool = False) -> None:
    cmd = [*wrangler_cmd(), *args]
    if not quiet:
        with _print_lock:
            print("+", " ".join(cmd), flush=True)
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL if quiet else None)


def content_type_for(path: Path) -> str:
    guessed, _ = mimetypes.guess_type(str(path))
    if guessed:
        return guessed
    if path.suffix.lower() == ".png":
        return "image/png"
    return "application/octet-stream"


def put_object(key: str, local: Path, *, quiet: bool = False) -> None:
    run_wrangler(
        [
            "r2",
            "object",
            "put",
            f"{BUCKET}/{key}",
            f"--file={local}",
            f"--content-type={content_type_for(local)}",
            "--remote",
        ],
        quiet=quiet,
    )


def delete_object(key: str) -> None:
    run_wrangler(
        [
            "r2",
            "object",
            "delete",
            f"{BUCKET}/{key}",
            "--remote",
        ]
    )


def fetch_remote_manifest() -> dict:
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp) / "manifest.json"
        try:
            run_wrangler(
                [
                    "r2",
                    "object",
                    "get",
                    f"{BUCKET}/manifest.json",
                    f"--file={dest}",
                    "--remote",
                ]
            )
        except subprocess.CalledProcessError:
            print("No remote manifest yet — starting fresh.")
            return {"version": 1, "packs": []}
        data = json.loads(dest.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return {"version": 1, "packs": []}
        data.setdefault("version", 1)
        data.setdefault("packs", [])
        return data


def load_bundle_names() -> tuple[set[str], set[str]]:
    """Keys must match app dedup in coloring_pages_loader / RemotePackService.

    The app skips remote coloring when the stem matches:
      - assets/coloring_pages/*.png filename
      - coloring_source_map.json keys (fee_clean_N)
      - coloring_source_map.json values (original titles)
    Upload used to only check map *values*, so fee_clean_44.png etc. were
    uploaded, downloaded on device, then silently dropped in the gallery.
    """
    coloring: set[str] = set()
    coloring_dir = ROOT / "assets/coloring_pages"
    if coloring_dir.is_dir():
        for path in coloring_dir.iterdir():
            if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
                coloring.add(normalize_name(path.name))
    if SOURCE_MAP.is_file():
        data = json.loads(SOURCE_MAP.read_text(encoding="utf-8"))
        for key, value in data.items():
            coloring.add(normalize_name(str(key)))
            coloring.add(normalize_name(str(value)))
    puzzle: set[str] = set()
    if PUZZLE_DIR.is_dir():
        for path in PUZZLE_DIR.iterdir():
            if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
                puzzle.add(normalize_name(path.name))
    return coloring, puzzle


def collect_images(folder: Path) -> list[Path]:
    if not folder.is_dir():
        return []
    return [
        p
        for p in sorted(folder.iterdir())
        if p.is_file() and p.suffix.lower() in IMAGE_EXTS and not p.name.startswith(".")
    ]


def resolve_sections(
    source: Path,
    as_coloring: bool,
    as_stickers: bool,
    as_print: bool = False,
) -> dict[str, list[Path]]:
    sections: dict[str, list[Path]] = {
        "coloring": [],
        "puzzle": [],
        "print": [],
        "stickers": [],
    }
    coloring_dir = source / "coloring"
    puzzle_dir = source / "puzzle"
    print_dir = source / "print"
    stickers_dir = source / "stickers"

    if as_stickers:
        sections["stickers"] = collect_images(source)
        if not sections["stickers"] and stickers_dir.is_dir():
            sections["stickers"] = collect_images(stickers_dir)
        return sections

    if as_print:
        sections["print"] = collect_images(source)
        if not sections["print"] and print_dir.is_dir():
            sections["print"] = collect_images(print_dir)
        return sections

    if (
        coloring_dir.is_dir()
        or puzzle_dir.is_dir()
        or print_dir.is_dir()
        or stickers_dir.is_dir()
    ):
        sections["coloring"] = collect_images(coloring_dir)
        sections["puzzle"] = collect_images(puzzle_dir)
        sections["print"] = collect_images(print_dir)
        sections["stickers"] = collect_images(stickers_dir)
        return sections

    if as_coloring:
        sections["coloring"] = collect_images(source)
        return sections

    raise SystemExit(
        f"Expected {source}/coloring, puzzle/, print/, and/or stickers/, "
        "or pass --as-coloring / --as-stickers / --as-print for a flat folder."
    )


def sanitize_name(name: str) -> str:
    """ASCII-sichere CDN-Dateinamen (keine Spaces/Kommas/Umlaute in Keys)."""
    path = Path(name)
    ext = path.suffix.lower()
    if ext not in IMAGE_EXTS:
        ext = ".png"
    stem = normalize_name(path.name)
    if not stem:
        stem = "sticker"
    return f"{stem}{ext}"


def load_bundle_sticker_names() -> set[str]:
    names: set[str] = set()
    if STICKER_DIR.is_dir():
        for path in STICKER_DIR.iterdir():
            if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
                names.add(normalize_name(path.name))
    return names


def load_bundle_print_names() -> set[str]:
    names: set[str] = set()
    print_dir = ROOT / "assets/print_templates"
    if print_dir.is_dir():
        for path in print_dir.iterdir():
            if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
                names.add(normalize_name(path.name))
    return names


def load_bundle_print_hashes() -> set[str]:
    hashes: set[str] = set()
    print_dir = ROOT / "assets/print_templates"
    if print_dir.is_dir():
        for path in print_dir.iterdir():
            if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
                hashes.add(file_md5(path))
    return hashes


def filter_duplicates(
    sections: dict[str, list[Path]],
    *,
    allow_bundle_overlap: bool = False,
) -> tuple[dict[str, list[Path]], list[str]]:
    """Wenn [allow_bundle_overlap], Dateien trotz Bundle-Duplikat hochladen
    (Offline-Core-Migration: Bundle wird danach getrimmt)."""
    coloring_bundle, puzzle_bundle = load_bundle_names()
    sticker_bundle = load_bundle_sticker_names()
    print_bundle = load_bundle_print_names()
    coloring_hash, puzzle_hash, sticker_hash = load_bundle_content_hashes()
    print_hash = load_bundle_print_hashes()
    kept: dict[str, list[Path]] = {
        "coloring": [],
        "puzzle": [],
        "print": [],
        "stickers": [],
    }
    skipped: list[str] = []
    for section, files in sections.items():
        if section == "coloring":
            bundle, hashes = coloring_bundle, coloring_hash
        elif section == "puzzle":
            bundle, hashes = puzzle_bundle, puzzle_hash
        elif section == "print":
            bundle, hashes = print_bundle, print_hash
        elif section == "stickers":
            bundle, hashes = sticker_bundle, sticker_hash
        else:
            bundle, hashes = set(), set()
        for path in files:
            key = normalize_name(path.name)
            if not allow_bundle_overlap and key in bundle:
                skipped.append(f"{section}/{path.name}")
                print(f"  skipped duplicate: {section}/{path.name}")
                continue
            digest = file_md5(path)
            if not allow_bundle_overlap and digest in hashes:
                skipped.append(f"{section}/{path.name}")
                print(f"  skipped duplicate (same pixels): {section}/{path.name}")
                continue
            kept[section].append(path)
    return kept, skipped


def fetch_remote_sticker_catalog(pack_id: str) -> dict | None:
    """Bestehenden CDN-Sticker-Katalog laden (für inkrementelle Uploads)."""
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp) / "catalog.json"
        try:
            run_wrangler(
                [
                    "r2",
                    "object",
                    "get",
                    f"{BUCKET}/packs/{pack_id}/stickers/catalog.json",
                    f"--file={dest}",
                    "--remote",
                ]
            )
        except subprocess.CalledProcessError:
            return None
        try:
            data = json.loads(dest.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return None
        if isinstance(data, dict) and isinstance(data.get("stickers"), list):
            return data
        return None


def merge_remote_sticker_catalog(pack_id: str, new_catalog: dict) -> dict:
    """Alte CDN-Einträge behalten, neue IDs/Assets überschreiben bzw. anhängen."""
    existing = fetch_remote_sticker_catalog(pack_id)
    if not existing:
        return new_catalog
    by_id: dict[str, dict] = {}
    by_asset: dict[str, str] = {}
    for item in existing.get("stickers") or []:
        if not isinstance(item, dict):
            continue
        sid = str(item.get("id") or "")
        # Bestehende CDN-Namen unverändert lassen (alte Keys können Kommas haben).
        asset = Path(str(item.get("asset") or "")).name
        if not sid or not asset:
            continue
        entry = {"id": sid, "asset": asset}
        if item.get("coloringId"):
            entry["coloringId"] = str(item["coloringId"])
        if item.get("puzzleId"):
            entry["puzzleId"] = str(item["puzzleId"])
        by_id[sid] = entry
        by_asset[normalize_name(asset)] = sid
    for item in new_catalog.get("stickers") or []:
        if not isinstance(item, dict):
            continue
        sid = str(item.get("id") or "")
        asset = sanitize_name(str(item.get("asset") or ""))
        if not sid or not asset:
            continue
        # Gleiches Motiv (Dateiname-Key) → alten Eintrag ersetzen.
        old_id = by_asset.get(normalize_name(asset))
        if old_id and old_id != sid:
            by_id.pop(old_id, None)
        entry = {"id": sid, "asset": asset}
        if item.get("coloringId"):
            entry["coloringId"] = str(item["coloringId"])
        if item.get("puzzleId"):
            entry["puzzleId"] = str(item["puzzleId"])
        by_id[sid] = entry
        by_asset[normalize_name(asset)] = sid
    return {"stickers": list(by_id.values())}


def build_sticker_catalog(
    pack_id: str,
    sticker_files: list[Path],
    source: Path,
) -> dict:
    """Use source catalog.json if present; otherwise auto-generate ids."""
    candidates = [
        source / "catalog.json",
        source / "stickers" / "catalog.json",
    ]
    for cand in candidates:
        if cand.is_file():
            data = json.loads(cand.read_text(encoding="utf-8"))
            if isinstance(data, dict) and isinstance(data.get("stickers"), list):
                # Rewrite asset fields to sanitized filenames only.
                out = []
                name_set = {sanitize_name(p.name) for p in sticker_files}
                for item in data["stickers"]:
                    if not isinstance(item, dict):
                        continue
                    asset = str(item.get("asset") or "")
                    file_name = sanitize_name(Path(asset).name)
                    if file_name not in name_set:
                        # Allow matching unsanitized original names.
                        match = next(
                            (
                                sanitize_name(p.name)
                                for p in sticker_files
                                if normalize_name(p.name) == normalize_name(file_name)
                            ),
                            None,
                        )
                        if match is None:
                            continue
                        file_name = match
                    entry = {
                        "id": str(item.get("id") or f"remote_{pack_id}_{normalize_name(file_name)}"),
                        "asset": file_name,
                    }
                    if item.get("coloringId"):
                        entry["coloringId"] = str(item["coloringId"])
                    if item.get("puzzleId"):
                        entry["puzzleId"] = str(item["puzzleId"])
                    out.append(entry)
                if out:
                    return {"stickers": out}

    stickers = []
    for path in sticker_files:
        file_name = sanitize_name(path.name)
        stickers.append(
            {
                "id": f"remote_{pack_id}_{normalize_name(file_name)}",
                "asset": file_name,
            }
        )
    return {"stickers": stickers}


def upload_pack(
    pack_id: str,
    sections: dict[str, list[Path]],
    extra_files: list[tuple[str, Path]] | None = None,
    *,
    jobs: int = 1,
) -> list[str]:
    tasks: list[tuple[str, Path]] = []
    for section, files in sections.items():
        for path in files:
            key = f"packs/{pack_id}/{section}/{sanitize_name(path.name)}"
            tasks.append((key, path))
    for key, local in extra_files or []:
        tasks.append((key, local))

    uploaded: list[str] = []
    total = len(tasks)
    done = 0
    jobs = max(1, int(jobs))

    def _one(item: tuple[str, Path]) -> str:
        key, path = item
        put_object(key, path, quiet=jobs > 1)
        return key

    if jobs == 1:
        for item in tasks:
            key = _one(item)
            uploaded.append(key)
            done += 1
            print(f"  OK [{done}/{total}] {CDN_BASE}/{key}", flush=True)
        return uploaded

    print(f"Uploading {total} objects with {jobs} parallel wrangler jobs…", flush=True)
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        futures = {pool.submit(_one, t): t[0] for t in tasks}
        for fut in as_completed(futures):
            key = fut.result()
            uploaded.append(key)
            done += 1
            with _print_lock:
                print(f"  OK [{done}/{total}] {key}", flush=True)
    # Stable order for manifest
    order = {k: i for i, (k, _) in enumerate(tasks)}
    uploaded.sort(key=lambda k: order.get(k, 10_000))
    return uploaded


def build_pack_locks(
    pack_id: str,
    files: list[str],
    *,
    coloring_cost: int | None,
    coloring_event_cost: int | None,
    puzzle_cost: int | None,
    puzzle_event_cost: int | None,
    locks_file: Path | None,
    free_stems: set[str],
) -> list[dict]:
    """Sternen-Locks fürs Manifest — App erkennt Neu + Sperre/Frei ohne Store-Update."""
    locks: list[dict] = []
    overrides: dict[str, dict] = {}
    if locks_file is not None:
        raw = json.loads(locks_file.read_text(encoding="utf-8"))
        # Format A: { "coloring": { "foo.png": {"cost": 85, "event_cost": 35} } }
        # Format B: [ {"section":"coloring","file":"foo.png","cost":85} ]
        if isinstance(raw, list):
            for item in raw:
                if isinstance(item, dict) and item.get("file"):
                    key = f"{item.get('section', 'coloring')}:{normalize_name(str(item['file']))}"
                    overrides[key] = item
        elif isinstance(raw, dict):
            for section in ("coloring", "puzzle"):
                section_map = raw.get(section)
                if not isinstance(section_map, dict):
                    continue
                for name, spec in section_map.items():
                    key = f"{section}:{normalize_name(str(name))}"
                    if isinstance(spec, dict):
                        overrides[key] = {
                            "section": section,
                            "file": str(name),
                            **spec,
                        }
                    elif isinstance(spec, (int, float)):
                        overrides[key] = {
                            "section": section,
                            "file": str(name),
                            "cost": int(spec),
                        }

    for relative in files:
        parts = relative.split("/")
        if len(parts) < 4:
            continue
        section = parts[2]
        if section not in ("coloring", "puzzle"):
            continue
        file_name = parts[-1]
        stem = normalize_name(file_name)
        if stem in free_stems or normalize_name(Path(file_name).stem) in free_stems:
            locks.append(
                {
                    "section": section,
                    "file": file_name,
                    "cost": 0,
                }
            )
            continue
        key = f"{section}:{stem}"
        if key in overrides:
            spec = overrides[key]
            entry = {
                "section": section,
                "file": file_name,
                "cost": int(spec.get("cost") or 0),
            }
            if spec.get("event_cost") is not None:
                entry["event_cost"] = int(spec["event_cost"])
            locks.append(entry)
            continue
        if section == "coloring" and coloring_cost is not None:
            entry = {"section": section, "file": file_name, "cost": int(coloring_cost)}
            if coloring_event_cost is not None:
                entry["event_cost"] = int(coloring_event_cost)
            locks.append(entry)
        elif section == "puzzle" and puzzle_cost is not None:
            entry = {"section": section, "file": file_name, "cost": int(puzzle_cost)}
            if puzzle_event_cost is not None:
                entry["event_cost"] = int(puzzle_event_cost)
            locks.append(entry)
    return locks


def upsert_manifest(
    manifest: dict,
    pack_id: str,
    title: str,
    files: list[str],
    starts_at: str | None,
    ends_at: str | None,
    released_at: str | None = None,
    locks: list[dict] | None = None,
) -> dict:
    packs = list(manifest.get("packs") or [])
    # Drop empty packs and rebuild this pack.
    packs = [p for p in packs if p.get("id") != pack_id and p.get("files")]
    if files:
        entry: dict = {
            "id": pack_id,
            "version": 1,
            "title": title,
            "files": files,
        }
        existing_version = 0
        existing_locks = None
        for old in manifest.get("packs") or []:
            if old.get("id") == pack_id:
                existing_version = int(old.get("version") or 0)
                existing_locks = old.get("locks")
                break
        entry["version"] = existing_version + 1 if existing_version else 1
        if starts_at:
            entry["starts_at"] = starts_at
        if ends_at:
            entry["ends_at"] = ends_at
        if released_at:
            entry["released_at"] = released_at
        if locks is not None:
            entry["locks"] = locks
        elif existing_locks:
            entry["locks"] = existing_locks
        packs.append(entry)
    manifest["packs"] = packs
    manifest["version"] = int(manifest.get("version") or 0) + 1
    return manifest


def cleanup_pack_objects(pack_id: str, keep: set[str]) -> None:
    """Best-effort: remove known old halloween keys not in keep."""
    # Wrangler has no simple list in all versions — delete previous halloween files
    # from the last known manifest instead.
    manifest = fetch_remote_manifest()
    for pack in manifest.get("packs") or []:
        if pack.get("id") != pack_id:
            continue
        for key in pack.get("files") or []:
            if key not in keep:
                try:
                    delete_object(key)
                    print(f"  deleted stale: {key}")
                except subprocess.CalledProcessError:
                    print(f"  warn: could not delete {key}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack-id", required=True, help="Stable pack id, e.g. halloween-2026")
    parser.add_argument("--title", required=True, help="Display title for the pack")
    parser.add_argument(
        "--source",
        required=True,
        type=Path,
        help="Local folder with coloring/ and/or puzzle/, or flat images with --as-coloring",
    )
    parser.add_argument(
        "--as-coloring",
        action="store_true",
        help="Treat --source as a flat folder of coloring images",
    )
    parser.add_argument(
        "--as-stickers",
        action="store_true",
        help="Treat --source as a flat folder of sticker images (+ optional catalog.json)",
    )
    parser.add_argument(
        "--as-print",
        action="store_true",
        help="Treat --source as a flat folder of print-template images",
    )
    parser.add_argument(
        "--allow-bundle-overlap",
        action="store_true",
        help="Upload even if the same image is still in the app bundle "
        "(use during offline-core migration before trimming assets)",
    )
    parser.add_argument("--starts-at", default=None, help="Event start YYYY-MM-DD")
    parser.add_argument("--ends-at", default=None, help="Event end YYYY-MM-DD")
    parser.add_argument(
        "--released-at",
        default=None,
        help="Home/New badge start date YYYY-MM-DD (defaults to today). "
        "Event-Packs (starts/ends) erscheinen nie unter Home-Neu.",
    )
    parser.add_argument(
        "--coloring-cost",
        type=int,
        default=None,
        help="Default Stern-Preis für alle Ausmalbilder im Pack (nach Event: Normalpreis)",
    )
    parser.add_argument(
        "--coloring-event-cost",
        type=int,
        default=None,
        help="Günstigerer Stern-Preis während starts_at..ends_at",
    )
    parser.add_argument(
        "--puzzle-cost",
        type=int,
        default=None,
        help="Default Stern-Preis für alle Puzzles im Pack",
    )
    parser.add_argument(
        "--puzzle-event-cost",
        type=int,
        default=None,
        help="Günstigerer Puzzle-Preis während des Event-Fensters",
    )
    parser.add_argument(
        "--free",
        action="append",
        default=[],
        help="Stem/Dateiname der frei bleiben soll (mehrfach nutzbar)",
    )
    parser.add_argument(
        "--locks",
        type=Path,
        default=None,
        help="Optional locks.json mit per-Datei cost/event_cost",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="List files that would upload; do not call Wrangler",
    )
    parser.add_argument(
        "--cleanup-stale",
        action="store_true",
        help="Delete previous remote files for this pack that are no longer uploaded",
    )
    parser.add_argument(
        "--jobs",
        type=int,
        default=6,
        help="Parallel wrangler uploads (default 6). Use 1 for sequential.",
    )
    args = parser.parse_args()

    mode_flags = sum(
        1 for f in (args.as_coloring, args.as_stickers, args.as_print) if f
    )
    if mode_flags > 1:
        raise SystemExit("Use only one of --as-coloring / --as-stickers / --as-print")

    source = args.source.expanduser().resolve()
    if not source.is_dir():
        raise SystemExit(f"Source folder not found: {source}")

    raw_sections = resolve_sections(
        source,
        args.as_coloring,
        args.as_stickers,
        as_print=args.as_print,
    )
    sections, skipped = filter_duplicates(
        raw_sections,
        allow_bundle_overlap=args.allow_bundle_overlap,
    )
    planned: list[str] = []
    for section, files in sections.items():
        for path in files:
            planned.append(
                f"packs/{args.pack_id}/{section}/{sanitize_name(path.name)}"
            )

    sticker_catalog_key = None
    sticker_catalog_data = None
    if sections.get("stickers"):
        sticker_catalog_data = build_sticker_catalog(
            args.pack_id, sections["stickers"], source
        )
        sticker_catalog_key = f"packs/{args.pack_id}/stickers/catalog.json"
        planned.append(sticker_catalog_key)

    print(f"Pack: {args.pack_id} ({args.title})")
    print(f"Source: {source}")
    print(f"New files: {len(planned)}  skipped duplicates: {len(skipped)}")
    for key in planned:
        print(f"  → {CDN_BASE}/{key}")

    if args.dry_run:
        print("Dry run — nothing uploaded.")
        return 0

    if args.cleanup_stale:
        cleanup_pack_objects(args.pack_id, set(planned))

    if not planned and not skipped:
        raise SystemExit(f"No images found under {source}")

    files: list[str] = []
    with tempfile.TemporaryDirectory() as tmp:
        manifest = fetch_remote_manifest()
        existing_files: list[str] = []
        for pack in manifest.get("packs") or []:
            if pack.get("id") == args.pack_id:
                existing_files = list(pack.get("files") or [])
                break

        # Stickers: Katalog mit bestehendem CDN-Katalog mergen (inkrementell).
        if sticker_catalog_key and sticker_catalog_data is not None and not args.cleanup_stale:
            sticker_catalog_data = merge_remote_sticker_catalog(
                args.pack_id, sticker_catalog_data
            )

        extra: list[tuple[str, Path]] = []
        if sticker_catalog_key and sticker_catalog_data is not None:
            catalog_path = Path(tmp) / "catalog.json"
            catalog_path.write_text(
                json.dumps(sticker_catalog_data, indent=2, ensure_ascii=False) + "\n",
                encoding="utf-8",
            )
            extra.append((sticker_catalog_key, catalog_path))

        if planned:
            files = upload_pack(
                args.pack_id,
                sections,
                extra_files=extra,
                jobs=args.jobs,
            )

        # Ohne --cleanup-stale: bestehende Pack-Dateien behalten + neue dazu.
        if not args.cleanup_stale and existing_files:
            merged = list(dict.fromkeys([*existing_files, *files]))
            if sticker_catalog_key and sticker_catalog_key not in merged:
                merged.append(sticker_catalog_key)
            files = merged
            print(f"Merged with existing pack files → {len(files)} total")

        if args.cleanup_stale or not files:
            for pack in list(manifest.get("packs") or []):
                if pack.get("id") == args.pack_id:
                    for key in pack.get("files") or []:
                        if key not in files:
                            try:
                                delete_object(key)
                                print(f"  deleted stale: {key}")
                            except subprocess.CalledProcessError:
                                pass

        from datetime import date

        released_at = args.released_at or date.today().isoformat()
        locks_path = args.locks.expanduser().resolve() if args.locks else None
        if locks_path is not None and not locks_path.is_file():
            raise SystemExit(f"Locks file not found: {locks_path}")
        free_stems = {normalize_name(x) for x in (args.free or [])}
        want_locks = (
            args.coloring_cost is not None
            or args.puzzle_cost is not None
            or locks_path is not None
            or bool(free_stems)
        )
        locks = (
            build_pack_locks(
                args.pack_id,
                files,
                coloring_cost=args.coloring_cost,
                coloring_event_cost=args.coloring_event_cost,
                puzzle_cost=args.puzzle_cost,
                puzzle_event_cost=args.puzzle_event_cost,
                locks_file=locks_path,
                free_stems=free_stems,
            )
            if want_locks
            else None
        )
        if locks is not None:
            print(f"Locks: {len(locks)} entries")
        manifest = upsert_manifest(
            manifest,
            args.pack_id,
            args.title,
            files,
            args.starts_at,
            args.ends_at,
            released_at=released_at,
            locks=locks,
        )

        local_manifest = Path(tmp) / "manifest.json"
        local_manifest.write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
        put_object("manifest.json", local_manifest)

        print()
        print("Done.")
        print(f"Manifest: {CDN_BASE}/manifest.json")
        if files:
            pack = next(p for p in manifest["packs"] if p["id"] == args.pack_id)
            print(f"Pack version: {pack['version']}  files: {len(files)}")
        else:
            print("Pack not listed (all files were bundle duplicates).")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as exc:
        print(f"Wrangler failed with exit code {exc.returncode}", file=sys.stderr)
        raise SystemExit(exc.returncode)
