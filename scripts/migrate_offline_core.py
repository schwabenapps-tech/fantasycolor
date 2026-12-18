#!/usr/bin/env python3
"""Offline-Core Migration: Stage Remote-Packs, trim Bundle, update event_tags.

Reads remote_packs/local_offline_manifest.json (seeded selection).

Usage:
  # 1) Staging-Ordner bauen (Kopien der auszulagernden Dateien)
  python3 scripts/migrate_offline_core.py stage

  # 2) Dry-run Uploads
  python3 scripts/migrate_offline_core.py upload --dry-run

  # 3) R2 Upload (braucht wrangler login)
  python3 scripts/migrate_offline_core.py upload

  # 4) Bundle auf Offline-Kern trimmen + event_tags + dimensions
  python3 scripts/migrate_offline_core.py trim
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "remote_packs" / "local_offline_manifest.json"
STAGING = ROOT / "remote_packs" / "_staging"
COLORING = ROOT / "assets" / "coloring_pages"
PUZZLE = ROOT / "assets" / "puzzle_images"
PRINT = ROOT / "assets" / "print_templates"
EVENT_TAGS = ROOT / "assets" / "event_tags.json"
UPLOAD = ROOT / "scripts" / "upload_r2_pack.py"
GEN_DIMS = ROOT / "scripts" / "generate_asset_manifest.py"

IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp"}


def load_manifest() -> dict:
    data = json.loads(MANIFEST.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise SystemExit(f"Invalid manifest: {MANIFEST}")
    return data


def find_image(folder: Path, stem: str) -> Path | None:
    for ext in IMAGE_EXTS:
        cand = folder / f"{stem}{ext}"
        if cand.is_file():
            return cand
    # Case-insensitive fallback
    lower = stem.lower()
    for path in folder.iterdir():
        if path.suffix.lower() in IMAGE_EXTS and path.stem.lower() == lower:
            return path
    return None


def copy_stems(stems: list[str], src_dir: Path, dest_dir: Path) -> int:
    dest_dir.mkdir(parents=True, exist_ok=True)
    n = 0
    missing: list[str] = []
    for stem in stems:
        src = find_image(src_dir, stem)
        if src is None:
            missing.append(stem)
            continue
        shutil.copy2(src, dest_dir / src.name)
        n += 1
    if missing:
        print(f"  warn: missing {len(missing)} in {src_dir.name}: {missing[:5]}...")
    return n


def cmd_stage(_: argparse.Namespace) -> int:
    m = load_manifest()
    if STAGING.exists():
        shutil.rmtree(STAGING)
    STAGING.mkdir(parents=True)

    keep_c, keep_p = local_keep_sets(m)

    # classics-extra (+ verwaiste Bundle-Dateien, die in keinem Event stecken)
    classic = STAGING / "classics-extra"
    classic_c = list(m["remote"]["classic_coloring"])
    classic_p = list(m["remote"]["classic_puzzle"])
    claimed_c = set(classic_c) | keep_c
    claimed_p = set(classic_p) | keep_p
    for e in m["remote"]["events"].values():
        claimed_c.update(e["coloring"])
        claimed_p.update(e["puzzle"])
    for path in COLORING.iterdir():
        if path.is_file() and path.suffix.lower() in IMAGE_EXTS and path.stem not in claimed_c:
            classic_c.append(path.stem)
            print(f"  + orphan coloring → classics-extra: {path.name}")
    for path in PUZZLE.iterdir():
        if path.is_file() and path.suffix.lower() in IMAGE_EXTS and path.stem not in claimed_p:
            classic_p.append(path.stem)
            print(f"  + orphan puzzle → classics-extra: {path.name}")

    n_c = copy_stems(classic_c, COLORING, classic / "coloring")
    n_p = copy_stems(classic_p, PUZZLE, classic / "puzzle")
    print(f"classics-extra: {n_c} coloring, {n_p} puzzle")

    # events
    for eid, remote in m["remote"]["events"].items():
        pack_dir = STAGING / f"{eid}-extra"
        n_c = copy_stems(remote["coloring"], COLORING, pack_dir / "coloring")
        n_p = copy_stems(remote["puzzle"], PUZZLE, pack_dir / "puzzle")
        print(f"{eid}-extra: {n_c} coloring, {n_p} puzzle")

    # print-templates
    print_dir = STAGING / "print-templates" / "print"
    print_dir.mkdir(parents=True)
    n_print = 0
    for path in sorted(PRINT.iterdir()):
        if path.is_file() and path.suffix.lower() in IMAGE_EXTS:
            shutil.copy2(path, print_dir / path.name)
            n_print += 1
    print(f"print-templates: {n_print} print")
    print(f"Staged under {STAGING}")
    return 0


def _upload(
    pack_id: str,
    title: str,
    source: Path,
    *,
    dry_run: bool,
    jobs: int,
    starts_at: str | None = None,
    ends_at: str | None = None,
) -> None:
    # source hat coloring|/puzzle|/print|/stickers/ — resolve_sections erkennt das.
    cmd = [
        sys.executable,
        str(UPLOAD),
        "--pack-id",
        pack_id,
        "--title",
        title,
        "--source",
        str(source),
        "--allow-bundle-overlap",
        "--cleanup-stale",
        "--jobs",
        str(jobs),
    ]
    if starts_at:
        cmd.extend(["--starts-at", starts_at])
    if ends_at:
        cmd.extend(["--ends-at", ends_at])
    if dry_run:
        cmd.append("--dry-run")
    print("+", " ".join(cmd))
    subprocess.run(cmd, check=True, cwd=ROOT)


def cmd_upload(args: argparse.Namespace) -> int:
    if not STAGING.is_dir():
        raise SystemExit("No staging — run: python3 scripts/migrate_offline_core.py stage")
    m = load_manifest()
    only = set(args.only or [])

    def want(pack_id: str) -> bool:
        return not only or pack_id in only

    if want("classics-extra"):
        _upload(
            "classics-extra",
            "Classics Extra",
            STAGING / "classics-extra",
            dry_run=args.dry_run,
            jobs=args.jobs,
        )

    for eid, remote in m["remote"]["events"].items():
        pack_id = f"{eid}-extra"
        if not want(pack_id):
            continue
        _upload(
            pack_id,
            f"{eid} Extra",
            STAGING / pack_id,
            dry_run=args.dry_run,
            jobs=args.jobs,
            starts_at=remote.get("starts_at"),
            ends_at=remote.get("ends_at"),
        )

    if want("print-templates"):
        _upload(
            "print-templates",
            "Print Templates",
            STAGING / "print-templates",
            dry_run=args.dry_run,
            jobs=args.jobs,
        )
    return 0


def local_keep_sets(m: dict) -> tuple[set[str], set[str]]:
    keep_c = set(m["local"]["classic_coloring"])
    keep_p = set(m["local"]["classic_puzzle"])
    for ev in m["local"]["events"].values():
        keep_c.update(ev["coloring"])
        keep_p.update(ev["puzzle"])
    # Advent forced (belt + suspenders)
    keep_c.update(m["local"].get("advent_forced_coloring") or [])
    keep_p.update(m["local"].get("advent_forced_puzzle") or [])
    return keep_c, keep_p


def cmd_trim(args: argparse.Namespace) -> int:
    m = load_manifest()
    keep_c, keep_p = local_keep_sets(m)

    removed_c = removed_p = removed_print = 0
    for path in list(COLORING.iterdir()):
        if not path.is_file() or path.suffix.lower() not in IMAGE_EXTS:
            continue
        if path.stem not in keep_c:
            if args.dry_run:
                print(f"  would remove coloring/{path.name}")
            else:
                path.unlink()
            removed_c += 1
    for path in list(PUZZLE.iterdir()):
        if not path.is_file() or path.suffix.lower() not in IMAGE_EXTS:
            continue
        if path.stem not in keep_p:
            if args.dry_run:
                print(f"  would remove puzzle/{path.name}")
            else:
                path.unlink()
            removed_p += 1
    for path in list(PRINT.iterdir()):
        if not path.is_file() or path.suffix.lower() not in IMAGE_EXTS:
            continue
        if args.dry_run:
            print(f"  would remove print/{path.name}")
        else:
            path.unlink()
        removed_print += 1

    print(
        f"Trim: removed {removed_c} coloring, {removed_p} puzzle, "
        f"{removed_print} print; keep {len(keep_c)} c / {len(keep_p)} p"
    )

    if args.dry_run:
        print("Dry run — event_tags / dimensions not rewritten.")
        return 0

    # event_tags: only local offline IDs in bundled events
    tags = json.loads(EVENT_TAGS.read_text(encoding="utf-8"))
    local_events = m["local"]["events"]
    for event in tags.get("events") or []:
        eid = event.get("id")
        if eid not in local_events:
            continue
        event["coloring_ids"] = list(local_events[eid]["coloring"])
        event["puzzle_ids"] = list(local_events[eid]["puzzle"])
    # halloween_* mirrors for compatibility
    if "halloween-2026" in local_events:
        tags["halloween_coloring"] = list(local_events["halloween-2026"]["coloring"])
        tags["halloween_puzzle"] = list(local_events["halloween-2026"]["puzzle"])
    # featured: keep only IDs that remain in bundle (remote extras use remote_ ids)
    keep_all = keep_c | keep_p
    for key in ("featured_coloring", "featured_puzzle"):
        if key in tags and isinstance(tags[key], list):
            tags[key] = [x for x in tags[key] if x in keep_all]
    EVENT_TAGS.write_text(
        json.dumps(tags, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(f"Updated {EVENT_TAGS.relative_to(ROOT)}")

    subprocess.run([sys.executable, str(GEN_DIMS)], check=True, cwd=ROOT)

    # Size report
    def folder_mb(p: Path) -> float:
        return sum(f.stat().st_size for f in p.rglob("*") if f.is_file()) / 1024 / 1024

    print(
        f"assets now: coloring {folder_mb(COLORING):.0f}MB, "
        f"puzzle {folder_mb(PUZZLE):.0f}MB, print {folder_mb(PRINT):.0f}MB"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_stage = sub.add_parser("stage", help="Copy remote-bound assets into staging")
    p_stage.set_defaults(func=cmd_stage)

    p_upload = sub.add_parser("upload", help="Upload staged packs to R2")
    p_upload.add_argument("--dry-run", action="store_true")
    p_upload.add_argument(
        "--only",
        action="append",
        default=[],
        help="Nur dieses Pack hochladen (mehrfach nutzbar), z.B. --only print-templates",
    )
    p_upload.add_argument(
        "--jobs",
        type=int,
        default=6,
        help="Parallele Wrangler-Uploads (default 6)",
    )
    p_upload.set_defaults(func=cmd_upload)

    p_trim = sub.add_parser("trim", help="Remove remote-bound assets from bundle")
    p_trim.add_argument("--dry-run", action="store_true")
    p_trim.set_defaults(func=cmd_trim)

    args = parser.parse_args()
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
