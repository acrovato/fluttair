#!/usr/bin/env python3
"""Build Fluttair's world.db from one or more OpenFlightMaps OFMX snapshots."""

from __future__ import annotations

import argparse
import re
import sqlite3
import xml.etree.ElementTree as ET
from pathlib import Path


def text(element: ET.Element | None, name: str, default: str = "") -> str:
    if element is None:
        return default
    child = element.find(name)
    if child is None or child.text is None:
        return default
    return child.text.strip()


def to_int(value: str, default: int = 0) -> int:
    try:
        return int(float(value))
    except (TypeError, ValueError):
        return default


def coord(value: str) -> float:
    value = (value or "").strip()
    if not value:
        return 0.0
    hemi = value[-1].upper()
    sign = -1 if hemi in {"S", "W"} else 1
    number = value[:-1] if hemi in {"N", "S", "E", "W"} else value
    return sign * float(number)


def child_uid_code(element: ET.Element | None, uid_name: str) -> str:
    if element is None:
        return ""
    return text(element.find(uid_name), "codeId")


def uid_key(element: ET.Element | None) -> str:
    if element is None:
        return ""
    return element.attrib.get("mid") or text(element, "codeId")


def airport_type(code_type: str, name: str) -> str:
    code_type = (code_type or "").upper()
    name = (name or "").upper()
    if code_type == "HP":
        return "HELI_CIVIL"
    if "MIL" in name:
        return "AD_MIL"
    if code_type == "AD":
        return "AF_CIVIL"
    return code_type or "AD"


def map_airspace_category(code_type: str) -> str:
    code_type = (code_type or "").upper()
    return {
        "PROTECT": "RESTRICTED",
        "D": "DANGER",
        "R": "RESTRICTED",
        "P": "PROHIBITED",
        "CTR": "CTR",
        "TMA": "D",
        "CBA": "RESTRICTED",
        "TRA": "RESTRICTED",
        "TSA": "RESTRICTED",
        "GLIDING": "GLIDING",
        "RMZ": "RMZ",
    }.get(code_type, code_type or "D")


def airspace_floor_ref(code: str) -> str:
    return "STD" if (code or "").upper() == "STD" else "MSL"


def airspace_unit(unit: str) -> str:
    return "FL" if (unit or "").upper() == "FL" else "ft"


def normalize_surface(value: str) -> str:
    value = (value or "").upper()
    return {
        "ASPHALT": "ASPH",
        "ASPH": "ASPH",
        "CONCRETE": "CONC",
        "CONC": "CONC",
        "GRASS": "GRAS",
        "GRAS": "GRAS",
        "GRAVEL": "GRVL",
        "GRVL": "GRVL",
        "SAND": "SAND",
        "SNOW": "SNOW",
        "WATER": "WATE",
        "WATE": "WATE",
        "SOIL": "SOIL",
    }.get(value, value[:4] if value else "")


def parse_range(remark: str) -> tuple[str, str]:
    match = re.search(r"DOC:\s*([0-9]+(?:\.[0-9]+)?)\s*NM", remark or "", re.I)
    return (match.group(1), "nm") if match else ("", "")


def create_schema(conn: sqlite3.Connection) -> None:
    conn.executescript(
        """
        DROP TABLE IF EXISTS Airac;
        DROP TABLE IF EXISTS Countries;
        DROP TABLE IF EXISTS Airports;
        DROP TABLE IF EXISTS Runways;
        DROP TABLE IF EXISTS Frequencies;
        DROP TABLE IF EXISTS Airspaces;
        DROP TABLE IF EXISTS Navaids;

        CREATE TABLE Airac (id INTEGER PRIMARY KEY, number INTEGER);
        CREATE TABLE Countries (id INTEGER PRIMARY KEY, name TEXT, code TEXT);
        CREATE TABLE Airports (
          id INTEGER PRIMARY KEY, icao TEXT, name TEXT, type TEXT, country TEXT,
          countryId INTEGER, latitude REAL, longitude REAL, elevation INTEGER,
          elevationUnit TEXT
        );
        CREATE TABLE Runways (
          id INTEGER PRIMARY KEY, airportId INTEGER, name TEXT, surface TEXT,
          length INTEGER, lengthUnit TEXT, width INTEGER, widthUnit TEXT
        );
        CREATE TABLE Frequencies (
          id INTEGER PRIMARY KEY, airportId INTEGER, callsign TEXT,
          frequency TEXT, category TEXT, type TEXT
        );
        CREATE TABLE Airspaces (
          id INTEGER PRIMARY KEY, countryId INTEGER, name TEXT, category TEXT,
          ceiling TEXT, ceilingUnit TEXT, ceilingRef TEXT, floor TEXT,
          floorUnit TEXT, floorRef TEXT, lat TEXT, lng TEXT
        );
        CREATE TABLE Navaids (
          id INTEGER PRIMARY KEY, countryId INTEGER, name TEXT, type TEXT,
          callsign TEXT, latitude REAL, longitude REAL, elevation INTEGER,
          elevationUnit TEXT, frequency TEXT, channel TEXT, range TEXT,
          rangeUnit TEXT
        );
        """
    )


class ImportState:
    def __init__(self, conn: sqlite3.Connection) -> None:
        self.conn = conn
        self.airport_id = 1
        self.runway_id = 1
        self.frequency_id = 1
        self.airspace_id = 1
        self.navaid_id = 1


def import_ofmx(root: ET.Element, state: ImportState, country_id: int, code: str, name: str) -> None:
    conn = state.conn
    conn.execute("INSERT INTO Countries(id, name, code) VALUES(?, ?, ?)", (country_id, name, code))

    airport_id_by_icao: dict[str, int] = {}
    for ahp in root.findall("Ahp"):
        uid = ahp.find("AhpUid")
        icao = text(ahp, "codeIcao") or text(uid, "codeId")
        if not icao:
            continue
        airport_id = state.airport_id
        state.airport_id += 1
        airport_id_by_icao[icao] = airport_id
        airport_name = text(ahp, "txtName") or icao
        conn.execute(
            """
            INSERT INTO Airports(id, icao, name, type, country, countryId,
              latitude, longitude, elevation, elevationUnit)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                airport_id,
                icao,
                airport_name,
                airport_type(text(ahp, "codeType"), airport_name),
                name,
                country_id,
                coord(text(ahp, "geoLat")),
                coord(text(ahp, "geoLong")),
                to_int(text(ahp, "valElev")),
                text(ahp, "uomDistVer", "ft"),
            ),
        )

    for rwy in root.findall("Rwy"):
        uid = rwy.find("RwyUid")
        conn.execute(
            """
            INSERT INTO Runways(id, airportId, name, surface, length, lengthUnit,
              width, widthUnit) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                state.runway_id,
                airport_id_by_icao.get(child_uid_code(uid, "AhpUid"), 0),
                text(uid, "txtDesig"),
                normalize_surface(text(rwy, "codeComposition")),
                to_int(text(rwy, "valLen")),
                text(rwy, "uomDimRwy", "m"),
                to_int(text(rwy, "valWid")),
                text(rwy, "uomDimRwy", "m"),
            ),
        )
        state.runway_id += 1

    for fqy in root.findall("Fqy"):
        fq_uid = fqy.find("FqyUid")
        uni = fq_uid.find("./SerUid/UniUid") if fq_uid is not None else None
        cdl = fqy.find("Cdl")
        conn.execute(
            """
            INSERT INTO Frequencies(id, airportId, callsign, frequency, category,
              type) VALUES (?, ?, ?, ?, ?, ?)
            """,
            (
                state.frequency_id,
                0,
                text(cdl, "txtCallSign") or text(uni, "txtName"),
                text(fq_uid, "valFreqTrans"),
                "COM",
                text(uni, "codeType") or text(fqy, "codeType"),
            ),
        )
        state.frequency_id += 1

    ase_by_uid: dict[str, ET.Element] = {
        uid_key(ase.find("AseUid")): ase for ase in root.findall("Ase")
    }
    for abd in root.findall("Abd"):
        ase_uid = abd.find("./AbdUid/AseUid")
        ase = ase_by_uid.get(uid_key(ase_uid))
        points = abd.findall("Avx")
        if ase is None or not points:
            continue
        conn.execute(
            """
            INSERT INTO Airspaces(id, countryId, name, category, ceiling,
              ceilingUnit, ceilingRef, floor, floorUnit, floorRef, lat, lng)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                state.airspace_id,
                country_id,
                text(ase, "txtName") or text(ase_uid, "codeId"),
                map_airspace_category(text(ase_uid, "codeType")),
                text(ase, "valDistVerUpper", "0"),
                airspace_unit(text(ase, "uomDistVerUpper")),
                airspace_floor_ref(text(ase, "codeDistVerUpper")),
                text(ase, "valDistVerLower", "0"),
                airspace_unit(text(ase, "uomDistVerLower")),
                airspace_floor_ref(text(ase, "codeDistVerLower")),
                ",".join(str(coord(text(point, "geoLat"))) for point in points),
                ",".join(str(coord(text(point, "geoLong"))) for point in points),
            ),
        )
        state.airspace_id += 1

    for tag in ("Vor", "Dme", "Tcn", "Ndb"):
        for nav in root.findall(tag):
            uid = nav.find(f"{tag}Uid")
            range_value, range_unit = parse_range(text(nav, "txtRmk"))
            conn.execute(
                """
                INSERT INTO Navaids(id, countryId, name, type, callsign,
                  latitude, longitude, elevation, elevationUnit, frequency,
                  channel, range, rangeUnit)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    state.navaid_id,
                    country_id,
                    text(nav, "txtName") or text(uid, "codeId"),
                    text(nav, "codeType") or tag.upper(),
                    text(uid, "codeId"),
                    coord(text(uid, "geoLat")),
                    coord(text(uid, "geoLong")),
                    to_int(text(nav, "valElev")),
                    text(nav, "uomDistVer", "ft"),
                    text(nav, "valFreq") or text(nav, "valGhostFreq"),
                    text(nav, "codeChannel"),
                    range_value,
                    range_unit,
                ),
            )
            state.navaid_id += 1


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--airac", type=int, default=2608)
    parser.add_argument(
        "--source",
        action="append",
        required=True,
        metavar="CODE:NAME:OFMX_PATH",
        help="country/region source, e.g. EB:Belgium:/tmp/ofmx_eb.ofmx",
    )
    args = parser.parse_args()

    args.output.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(args.output)
    create_schema(conn)
    conn.execute("INSERT INTO Airac(id, number) VALUES(0, ?)", (args.airac,))
    state = ImportState(conn)

    for country_id, source in enumerate(args.source, start=1):
        code, name, path = source.split(":", 2)
        root = ET.parse(path).getroot()
        import_ofmx(root, state, country_id, code, name)

    conn.commit()
    conn.close()


if __name__ == "__main__":
    main()
