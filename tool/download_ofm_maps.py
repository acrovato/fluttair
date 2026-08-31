#!/usr/bin/env python3
"""Download normal-resolution OpenFlightMaps MBTiles for available regions."""

from __future__ import annotations

import argparse
import re
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

REGIONS = [
    ("EB", "EBBU"),
    ("ED", "ED"),
    ("EF", "EFIN"),
    ("EH", "EHAA"),
    ("EK", "EKDK"),
    ("EP", "EPWW"),
    ("ES", "ESAA"),
    ("FA", "FA"),
    ("FY", "FYWH"),
    ("LD", "LDZO"),
    ("LF", "LF"),
    ("LG", "LGGG"),
    ("LH", "LHCC"),
    ("LI", "LI"),
    ("LJ", "LJLA"),
    ("LK", "LKAA"),
    ("LM", "LMMM"),
    ("LO", "LOVV"),
    ("LR", "LRBB"),
    ("LS", "LSAS"),
    ("LZ", "LZBB"),
]


def get(url: str, timeout: int = 180) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=timeout) as response:
        return response.read()


def publication_xml(region: str, airac: int, cache_dir: Path) -> ET.Element | None:
    path = cache_dir / f"{region}_{airac}.xml"
    if not path.exists() or path.stat().st_size == 0:
        url = f"https://snapshots.openflightmaps.org/publicationServices/{region}_{airac}.xml"
        data = get(url, timeout=60)
        if not data.lstrip().startswith((b"<", b"\xef\xbb\xbf<")):
            return None
        path.write_bytes(data)
    return ET.fromstring(path.read_text(encoding="utf-8-sig"))


def mbtiles_url(root: ET.Element) -> str | None:
    for variant in root.findall(".//variant"):
        url = variant.attrib.get("URL") or ""
        if url.endswith("_256.mbtiles") and "@2x" not in url:
            return url
    return None


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--cache", type=Path, default=Path("/tmp/fluttair-ofm/all"))
    parser.add_argument("--airac", type=int, default=2608)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    args.cache.mkdir(parents=True, exist_ok=True)

    downloaded = []
    skipped = []
    for code, region in REGIONS:
        try:
            root = publication_xml(region, args.airac, args.cache)
            if root is None:
                skipped.append((code, "publication XML unavailable"))
                continue
            url = mbtiles_url(root)
            if url is None:
                skipped.append((code, "normal-resolution MBTiles unavailable"))
                continue
            target = args.output / f"ofm_{code.lower()}.mbtiles"
            if target.exists() and target.stat().st_size > 0:
                downloaded.append((code, target.stat().st_size, "cached"))
                continue
            print(f"Downloading {code}: {url}", flush=True)
            target.write_bytes(get(url, timeout=600))
            downloaded.append((code, target.stat().st_size, "downloaded"))
        except Exception as exc:  # noqa: BLE001 - report and continue all regions.
            skipped.append((code, f"{type(exc).__name__}: {exc}"))

    print("Downloaded/cached maps:")
    for code, size, status in downloaded:
        print(f"  {code}: {size} bytes ({status})")
    print("Skipped maps:")
    for code, reason in skipped:
        print(f"  {code}: {reason}")


if __name__ == "__main__":
    main()
