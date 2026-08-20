#!/usr/bin/env python3
"""Download the latest available OpenFlightMaps data and rebuild app assets.

This script is the one-command refresh path for Fluttair's bundled aviation
content. It discovers the latest available AIRAC publication XML for each OFM
region, downloads the OFMX snapshot and normal-resolution MBTiles when
published, rebuilds assets/database/world.db, and generates lib/ofm_assets.dart
so the app knows which raster charts are bundled.
"""

from __future__ import annotations

import argparse
import datetime as dt
import importlib.util
import shutil
import sqlite3
import urllib.error
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
import xml.etree.ElementTree as ET

REGIONS = [
    ("EB", "Belgium", "EBBU"),
    ("ED", "Germany", "ED"),
    ("EF", "Finland", "EFIN"),
    ("EH", "Netherlands", "EHAA"),
    ("EK", "Denmark", "EKDK"),
    ("EP", "Poland", "EPWW"),
    ("ES", "Sweden", "ESAA"),
    ("FA", "South Africa", "FA"),
    ("FY", "Namibia", "FYWH"),
    ("LD", "Croatia", "LDZO"),
    ("LF", "France", "LF"),
    ("LG", "Greece", "LGGG"),
    ("LH", "Hungary", "LHCC"),
    ("LI", "Italy", "LI"),
    ("LJ", "Slovenia", "LJLA"),
    ("LK", "Czech Republic", "LKAA"),
    ("LM", "Malta", "LMMM"),
    ("LO", "Austria", "LOVV"),
    ("LR", "Romania", "LRBB"),
    ("LS", "Switzerland", "LSAS"),
    ("LZ", "Slovakia", "LZBB"),
]


@dataclass(frozen=True)
class RegionAsset:
    code: str
    name: str
    region: str
    airac: int
    publication_xml: Path
    ofmx_path: Path | None
    mbtiles_asset: Path | None


def current_airac(today: dt.date | None = None) -> int:
    """Match OFM's JS current AIRAC calculation."""
    today = today or dt.date.today()
    cycle = dt.date(2003, 1, 23)
    counter = 0
    last_year_count = 0
    year = today.year
    while cycle < today:
        if cycle.year == today.year - 1:
            last_year_count += 1
        if cycle.year == today.year:
            counter += 1
        cycle += dt.timedelta(days=28)
    if counter == 0:
        year -= 1
        counter = last_year_count
    return int(str(year)[2:]) * 100 + counter


def candidate_airacs(start: int, lookback: int) -> list[int]:
    # AIRAC identifiers are YYNN; the easiest robust way is to regenerate recent
    # cycles from dates rather than manually handling year boundaries.
    today = dt.date.today()
    candidates: list[int] = []
    for days_back in range(0, lookback * 28 + 1, 28):
        value = current_airac(today - dt.timedelta(days=days_back))
        if value not in candidates and value <= start:
            candidates.append(value)
    if start not in candidates:
        candidates.insert(0, start)
    return candidates


def get(url: str, timeout: int = 180) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=timeout) as response:
        return response.read()


def is_xml(data: bytes) -> bool:
    return data.lstrip().startswith((b"<", b"\xef\xbb\xbf<"))


def fetch_publication(region: str, airac: int, cache_dir: Path) -> Path | None:
    path = cache_dir / "publications" / f"{region}_{airac}.xml"
    if path.exists() and path.stat().st_size > 0:
        if is_xml(path.read_bytes()[:128]):
            return path
        return None
    url = f"https://snapshots.openflightmaps.org/publicationServices/{region}_{airac}.xml"
    try:
        data = get(url, timeout=60)
    except urllib.error.HTTPError:
        return None
    if not is_xml(data):
        return None
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


def latest_publication(region: str, start_airac: int, lookback: int, cache_dir: Path) -> tuple[int, Path] | None:
    for airac in candidate_airacs(start_airac, lookback):
        publication = fetch_publication(region, airac, cache_dir)
        if publication is not None:
            return airac, publication
    return None


def find_download_url(root: ET.Element, kind: str) -> str | None:
    if kind == "ofmx":
        for download in root.findall(".//download"):
            url = download.attrib.get("URL") or ""
            if "/ofmx/" in url.lower() or "ofmx_" in url.lower():
                return url
        return None
    if kind == "mbtiles":
        for variant in root.findall(".//variant"):
            url = variant.attrib.get("URL") or ""
            if url.endswith("_256.mbtiles") and "@2x" not in url:
                return url
        return None
    raise ValueError(kind)


def extract_ofmx(zip_path: Path, output_dir: Path) -> Path | None:
    shutil.rmtree(output_dir, ignore_errors=True)
    output_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(zip_path) as archive:
        archive.extractall(output_dir)
    candidates = list(output_dir.rglob("*.ofmx"))
    if not candidates:
        candidates = [
            path
            for path in output_dir.rglob("*")
            if path.is_file() and path.name.startswith("ofmx_") and path.suffix == ""
        ]
    return max(candidates, key=lambda path: path.stat().st_size) if candidates else None


def load_importer(repo: Path):
    module_path = repo / "tool" / "ofmx_to_world_db.py"
    spec = importlib.util.spec_from_file_location("ofmx_to_world_db", module_path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load {module_path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def generate_dart_assets(repo: Path, map_assets: dict[str, Path]) -> None:
    lines = [
        "// Generated by tool/update_ofm_assets.py; do not edit by hand.",
        "const Map<String, String> ofmRasterChartAssets = {",
    ]
    for code in sorted(map_assets):
        rel = map_assets[code].relative_to(repo).as_posix()
        lines.append(f"  '{code}': '{rel}',")
    lines.append("};")
    lines.append("")
    (repo / "lib" / "ofm_assets.dart").write_text("\n".join(lines))


def rebuild_world_db(repo: Path, assets: list[RegionAsset], airac: int) -> None:
    importer = load_importer(repo)
    db_path = repo / "assets" / "database" / "world.db"
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(db_path)
    importer.create_schema(conn)
    conn.execute("INSERT INTO Airac(id, number) VALUES(0, ?)", (airac,))
    state = importer.ImportState(conn)
    country_id = 1
    for asset in assets:
        if asset.ofmx_path is None:
            continue
        root = ET.parse(asset.ofmx_path).getroot()
        importer.import_ofmx(root, state, country_id, asset.code, asset.name)
        country_id += 1
    conn.commit()
    conn.close()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--cache", type=Path, default=Path("/tmp/fluttair-ofm/latest"))
    parser.add_argument("--airac", default="latest", help="AIRAC id or 'latest' (default)")
    parser.add_argument("--lookback", type=int, default=8, help="AIRAC cycles to scan backwards")
    parser.add_argument("--force", action="store_true", help="re-download existing files")
    parser.add_argument("--dry-run", action="store_true", help="discover only; do not write assets")
    args = parser.parse_args()

    repo = args.repo.resolve()
    cache = args.cache.resolve()
    cache.mkdir(parents=True, exist_ok=True)
    start_airac = current_airac() if args.airac == "latest" else int(args.airac)
    app_airac = 0
    region_assets: list[RegionAsset] = []
    raster_assets: dict[str, Path] = {}

    for code, name, region in REGIONS:
        latest = latest_publication(region, start_airac, args.lookback, cache)
        if latest is None:
            print(f"{code}: no publication XML found")
            continue
        airac, publication = latest
        app_airac = max(app_airac, airac)
        root = ET.parse(publication).getroot()
        ofmx_url = find_download_url(root, "ofmx")
        mbtiles_url = find_download_url(root, "mbtiles")
        ofmx_path = None
        mbtiles_asset = None

        print(f"{code}: AIRAC {airac}")
        if not args.dry_run and ofmx_url:
            zip_path = cache / "ofmx" / f"{code.lower()}_{airac}.zip"
            zip_path.parent.mkdir(parents=True, exist_ok=True)
            if args.force or not zip_path.exists() or zip_path.stat().st_size == 0:
                print(f"  downloading OFMX {ofmx_url}")
                zip_path.write_bytes(get(ofmx_url, timeout=600))
            ofmx_path = extract_ofmx(zip_path, cache / "ofmx" / f"{code.lower()}_{airac}")
        elif ofmx_url:
            print(f"  OFMX {ofmx_url}")
        else:
            print("  no OFMX download found")

        if not args.dry_run and mbtiles_url:
            mbtiles_asset = repo / "assets" / "maps" / f"ofm_{code.lower()}.mbtiles"
            mbtiles_asset.parent.mkdir(parents=True, exist_ok=True)
            if args.force or not mbtiles_asset.exists() or mbtiles_asset.stat().st_size == 0:
                print(f"  downloading MBTiles {mbtiles_url}")
                mbtiles_asset.write_bytes(get(mbtiles_url, timeout=900))
            raster_assets[code] = mbtiles_asset
        elif mbtiles_url:
            print(f"  MBTiles {mbtiles_url}")
        else:
            print("  no normal-resolution MBTiles found")

        region_assets.append(RegionAsset(code, name, region, airac, publication, ofmx_path, mbtiles_asset))

    if args.dry_run:
        return

    rebuild_world_db(repo, region_assets, app_airac)
    # Include existing maps that may have been downloaded by an earlier run.
    for path in (repo / "assets" / "maps").glob("ofm_*.mbtiles"):
        raster_assets[path.stem.removeprefix("ofm_").upper()] = path
    generate_dart_assets(repo, raster_assets)
    print(f"Updated AIRAC {app_airac}")
    print(f"Imported regions: {sum(1 for asset in region_assets if asset.ofmx_path)}")
    print(f"Raster charts: {len(raster_assets)}")


if __name__ == "__main__":
    main()
