<div align="center">

# ✈️ Fluttair

### A free, offline-first VFR moving-map & flight companion for pilots

Plan, fly, and debrief — airspaces, airports, live weather, NOTAMs, obstacles, flight recording and replay, all in one lightweight Flutter app.

[![Platform](https://img.shields.io/badge/platform-Android%20%7C%20iOS-blue.svg)](https://flutter.dev)
[![Framework](https://img.shields.io/badge/Flutter-3.47-02569B.svg?logo=flutter)](https://flutter.dev)
[![Language](https://img.shields.io/badge/Dart-3.13%2B-0175C2.svg?logo=dart)](https://dart.dev)
[![License](https://img.shields.io/badge/license-GPL--3.0-green.svg)](LICENSE)
[![Data](https://img.shields.io/badge/charts-OpenFlightMaps-orange.svg)](https://www.openflightmaps.org/)

<img src="docs/screenshots/map_light_hero.png" width="260"> &nbsp; <img src="docs/screenshots/airport_detail.png" width="260"> &nbsp; <img src="docs/screenshots/flight_replay.png" width="260">

</div>

---

## Overview

**Fluttair** is a minimalist, free VFR navigation app for General Aviation pilots. It renders
[OpenFlightMaps](https://www.openflightmaps.org/) raster charts with live GPS tracking, overlays
airspaces / airports / navaids / obstacles, pulls METAR/TAF and NOTAMs on demand, and records your
flights so you can replay and debrief them afterwards.

Built with **Flutter**, so it runs on both Android and iOS from a single codebase. Aviation data is
**bundled and downloaded on demand** to keep the install small — raster charts are fetched per
country instead of shipping in the APK.

> ⚠️ **For situational awareness only.** Fluttair is not certified for navigation. Always fly with
> current official charts and briefings.

---

## ✨ Features

### 🗺️ Moving map
- OpenFlightMaps raster charts (`.mbtiles`) rendered offline with smooth zoom/pan
- Live GPS position with a heading-oriented aircraft symbol
- Toggleable overlays: **airspaces**, **airports**, **navaids**, **obstacles**
- Airspace floor filter — *“display airspace layers below FL”* to declutter low-level flying
- Live telemetry panel (altitude, ground speed, heading, accuracy, satellites)
- One-tap GPS follow, zoom, and re-center controls

### 🌦️ Weather & NOTAMs
- Tap any airport for a briefing sheet with **METAR + TAF**, colour-coded flight category (VFR/MVFR/IFR/LIFR)
- Weather from [notac.aero](https://notac.aero) with an automatic **[aviationweather.gov](https://aviationweather.gov) fallback** (works with no token)
- **NOTAMs & obstacles** per country from [flybrief.app](https://flybrief.app) — grouped into aerodrome-specific and FIR-wide
- Everything is cached on device and clearable from Settings

### 🛩️ Flight recording & replay
- One-tap **record** button captures your track (position, altitude, speed, time)
- Live **REC** banner with distance, elapsed time, point count, ground speed & altitude
- Smart **minimum-distance filter** keeps saved tracks clean of GPS jitter
- **Replay** any recording: animated aircraft along the track, progressive trail, moving GS/ALT readout, and a synced altitude-vs-distance profile
- Playback controls: play/pause, scrub, camera-follow, and 1× / 4× / 16× / 60× speed
- **Export to GPX** for use in other tools

### 🗂️ Database browser
- Per-country, tabbed browser: **Airports · Airspaces · Navaids**
- Instant search in each tab; tap a result to view details or jump to it on the map
- Airport rows open the same weather/NOTAM briefing sheet

### ⚙️ Settings & polish
- **Dark mode** across the whole app
- Units: speed (**kts / km/h**) and altitude (**ft / m**)
- Default map, GPS refresh rate, keep-screen-on
- One-tap clear for weather / NOTAM / recorded-flight data
- Unified **About** dialog with live data-set statistics

---

## 📸 Screenshots

### Map & navigation
| Moving map | Obstacles & airspaces | Dark mode |
|:---:|:---:|:---:|
| <img src="docs/screenshots/map_light_hero.png" width="230"> | <img src="docs/screenshots/map_obstacles.png" width="230"> | <img src="docs/screenshots/map_dark_overview.png" width="230"> |

### Weather, NOTAMs & the menu
| Airport briefing | Navigation drawer | Settings |
|:---:|:---:|:---:|
| <img src="docs/screenshots/airport_detail.png" width="230"> | <img src="docs/screenshots/drawer.png" width="230"> | <img src="docs/screenshots/settings_dark.png" width="230"> |

### Database browser
| Airports | Airspaces | Navaids |
|:---:|:---:|:---:|
| <img src="docs/screenshots/db_airports.png" width="230"> | <img src="docs/screenshots/db_airspaces.png" width="230"> | <img src="docs/screenshots/db_navaids.png" width="230"> |

### Flight recording & replay
| Recorded flights | Replay with altitude profile | About |
|:---:|:---:|:---:|
| <img src="docs/screenshots/flights_list.png" width="230"> | <img src="docs/screenshots/flight_replay.png" width="230"> | <img src="docs/screenshots/about.png" width="230"> |

---

## 🧩 Data sources

| Data | Source | Notes |
|------|--------|-------|
| Navigation DB (airports, airspaces, navaids) | [OpenFlightMaps](https://www.openflightmaps.org/) OFMX | Bundled SQLite (`world.db`) |
| Raster charts | [OpenFlightMaps](https://www.openflightmaps.org/) | Downloaded on demand per country (`.mbtiles`) |
| Weather (METAR/TAF) | [notac.aero](https://notac.aero) → [aviationweather.gov](https://aviationweather.gov) | Fallback needs no token |
| NOTAMs & obstacles | [flybrief.app](https://flybrief.app) | Per-country GeoJSON, no token |

---

## 🚀 Getting started

### Prerequisites
- [Flutter SDK](https://flutter.dev/docs/get-started/install) **3.47+** and Dart **3.13+**
- Android SDK (for Android builds) or Xcode (for iOS)
- A connected device or emulator

### Build & run
```bash
# 1. Clone
git clone https://github.com/wolverine2k/fluttair.git
cd fluttair

# 2. Fetch dependencies
flutter pub get

# 3. Run on a connected device / emulator
flutter run --release

# …or build a release APK
flutter build apk --release
# output: build/app/outputs/flutter-apk/app-release.apk
```

The bundled navigation database (`assets/database/world.db`) ships with the app. **Raster charts are
downloaded in-app** — open the drawer, pick a country, and tap *Download raster chart*.

### Project layout
```
lib/
├── main.dart              # App root, moving map, GPS, drawer, layers
├── app_settings.dart      # Persisted preferences (theme, units, refresh rate…)
├── settings_page.dart     # Full settings screen + shared About dialog
├── aviation_services.dart # Weather (notac/AWC) + NOTAM/obstacle (flybrief) services
├── database_screen.dart   # Per-country Airports/Airspaces/Navaids browser
├── flight_recorder.dart   # Track capture, persistence, GPX export
├── flights_screen.dart    # Recorded-flights list + replay detail
└── ofm_update_service.dart# OpenFlightMaps data/chart updates
```

---

## 🤝 Contributing

Issues and pull requests are welcome. This project builds on the original
[Fluttair](https://github.com/acrovato/fluttair) by Adrien Crovato — huge thanks for the
foundation and design.

## 📄 License

Released under the **GNU GPL v3**. See [LICENSE](LICENSE) for details.

<div align="center">
<sub>Fly safe. ✈️</sub>
</div>
