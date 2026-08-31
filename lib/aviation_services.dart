import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Weather (METAR/TAF) from notac.aero and NOTAMs/obstacles from flybrief.app.
///
/// notac.aero requires a bearer token (lb_ + 40 hex) supplied by the user in
/// Settings; it is stored in SharedPreferences and never committed. flybrief.app
/// serves per-country GeoJSON with no authentication.

/// Maps an ICAO region code (the app's country code) to the flybrief.app
/// country FOLDER name (capitalised; the file inside is the lowercased form).
/// Countries not covered by flybrief return null.
const Map<String, String> _flybriefSlugByIcaoRegion = {
  'LO': 'Austria',
  'EB': 'Belgium',
  'LQ': 'Bosnia',
  'LB': 'Bulgaria',
  'LD': 'Croatia',
  'LK': 'Czechia',
  'EK': 'Denmark',
  'EF': 'Finland',
  'LF': 'France',
  'ED': 'Germany',
  'LG': 'Greece',
  'LH': 'Hungary',
  'EI': 'Ireland',
  'LI': 'Italy',
  'EH': 'Netherlands',
  'LW': 'NorthMacedonia',
  'EN': 'Norway',
  'EP': 'Poland',
  'LP': 'Portugal',
  'LR': 'Romania',
  'LY': 'Serbia',
  'LZ': 'Slovakia',
  'LJ': 'Slovenia',
  'LE': 'Spain',
  'ES': 'Sweden',
  'LS': 'Switzerland',
  'LT': 'Turkey',
};

/// Same map keyed by lowercased country name, as a fallback when the ICAO
/// region code is not one of the two-letter prefixes above.
const Map<String, String> _flybriefSlugByCountryName = {
  'austria': 'Austria',
  'belgium': 'Belgium',
  'bosnia and herzegovina': 'Bosnia',
  'bulgaria': 'Bulgaria',
  'croatia': 'Croatia',
  'czech republic': 'Czechia',
  'czechia': 'Czechia',
  'denmark': 'Denmark',
  'finland': 'Finland',
  'france': 'France',
  'germany': 'Germany',
  'greece': 'Greece',
  'hungary': 'Hungary',
  'ireland': 'Ireland',
  'italy': 'Italy',
  'netherlands': 'Netherlands',
  'north macedonia': 'NorthMacedonia',
  'norway': 'Norway',
  'poland': 'Poland',
  'portugal': 'Portugal',
  'romania': 'Romania',
  'serbia': 'Serbia',
  'slovakia': 'Slovakia',
  'slovenia': 'Slovenia',
  'spain': 'Spain',
  'sweden': 'Sweden',
  'switzerland': 'Switzerland',
  'turkey': 'Turkey',
};

String? flybriefSlugFor({String? icaoRegion, String? countryName}) {
  final region = icaoRegion?.trim().toUpperCase();
  if (region != null && _flybriefSlugByIcaoRegion.containsKey(region)) {
    return _flybriefSlugByIcaoRegion[region];
  }
  final name = countryName?.trim().toLowerCase();
  if (name != null && _flybriefSlugByCountryName.containsKey(name)) {
    return _flybriefSlugByCountryName[name];
  }
  return null;
}

/// A decoded METAR observation.
class MetarReport {
  final String station;
  final String raw;
  final String? flightCategory;
  final int? ageMinutes;
  final DateTime? observedAt;
  final double? temperatureC;
  final double? dewpointC;
  final int? windDirDeg;
  final int? windKt;
  final int? gustKt;
  final double? altimeterHpa;
  final String? visibilityText;

  MetarReport({
    required this.station,
    required this.raw,
    this.flightCategory,
    this.ageMinutes,
    this.observedAt,
    this.temperatureC,
    this.dewpointC,
    this.windDirDeg,
    this.windKt,
    this.gustKt,
    this.altimeterHpa,
    this.visibilityText,
  });

  factory MetarReport.fromJson(Map<String, dynamic> j) {
    DateTime? parseTime(Object? v) =>
        v == null ? null : DateTime.tryParse(v.toString());
    num? asNum(Object? v) => v is num ? v : num.tryParse('${v ?? ''}');
    return MetarReport(
      station: (j['station'] ?? j['icaoId'] ?? '').toString(),
      raw: (j['raw'] ?? j['rawOb'] ?? '').toString(),
      flightCategory: (j['flight_category'] ?? j['fltCat'])?.toString(),
      ageMinutes: asNum(j['age_minutes'])?.round(),
      observedAt: parseTime(j['observed_at'] ?? j['reportTime']),
      temperatureC: asNum(j['temperature_c'] ?? j['temp'])?.toDouble(),
      dewpointC: asNum(j['dewpoint_c'] ?? j['dewp'])?.toDouble(),
      windDirDeg: asNum(j['wind_dir_deg'] ?? j['wdir'])?.round(),
      windKt: asNum(j['wind_kt'] ?? j['wspd'])?.round(),
      gustKt: asNum(j['gust_kt'] ?? j['wgst'])?.round(),
      altimeterHpa: asNum(j['altimeter_hpa'] ?? j['altim'])?.toDouble(),
      visibilityText: (j['visibility_text'] ?? j['visib'])?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
    'station': station,
    'raw': raw,
    'flight_category': flightCategory,
    'age_minutes': ageMinutes,
    'observed_at': observedAt?.toIso8601String(),
    'temperature_c': temperatureC,
    'dewpoint_c': dewpointC,
    'wind_dir_deg': windDirDeg,
    'wind_kt': windKt,
    'gust_kt': gustKt,
    'altimeter_hpa': altimeterHpa,
    'visibility_text': visibilityText,
  };
}

/// A TAF forecast (envelope decoded, body kept verbatim).
class TafReport {
  final String station;
  final String raw;
  final bool? isCurrent;
  final DateTime? issuedAt;

  TafReport({
    required this.station,
    required this.raw,
    this.isCurrent,
    this.issuedAt,
  });

  factory TafReport.fromJson(Map<String, dynamic> j) {
    return TafReport(
      station: (j['station'] ?? j['icaoId'] ?? '').toString(),
      raw: (j['raw'] ?? j['raw_taf'] ?? j['rawTAF'] ?? '').toString(),
      isCurrent: j['is_current'] is bool ? j['is_current'] as bool : null,
      issuedAt: DateTime.tryParse(
        (j['issued_at'] ?? j['issueTime'] ?? '').toString(),
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'station': station,
    'raw': raw,
    'is_current': isCurrent,
    'issued_at': issuedAt?.toIso8601String(),
  };
}

/// A single airport's weather bundle, cached to disk.
class AirportWeather {
  final String icao;
  final MetarReport? metar;
  final TafReport? taf;
  final DateTime fetchedAt;

  /// Where the data came from: 'notac.aero' or 'aviationweather.gov'.
  final String source;

  AirportWeather({
    required this.icao,
    required this.metar,
    required this.taf,
    required this.fetchedAt,
    required this.source,
  });

  Map<String, dynamic> toJson() => {
    'icao': icao,
    'metar': metar?.toJson(),
    'taf': taf?.toJson(),
    'fetched_at': fetchedAt.toIso8601String(),
    'source': source,
  };

  factory AirportWeather.fromJson(Map<String, dynamic> j) => AirportWeather(
    icao: (j['icao'] ?? '').toString(),
    metar: j['metar'] == null
        ? null
        : MetarReport.fromJson(Map<String, dynamic>.from(j['metar'])),
    taf: j['taf'] == null
        ? null
        : TafReport.fromJson(Map<String, dynamic>.from(j['taf'])),
    fetchedAt:
        DateTime.tryParse((j['fetched_at'] ?? '').toString()) ?? DateTime.now(),
    source: (j['source'] ?? 'notac.aero').toString(),
  );
}

class WeatherException implements Exception {
  final String message;
  WeatherException(this.message);
  @override
  String toString() => message;
}

/// Fetches METAR/TAF and caches the latest per station on disk.
///
/// Prefers notac.aero when a token is set; otherwise (or if notac fails) falls
/// back to aviationweather.gov's free, token-less JSON API so weather always
/// works.
class WeatherService {
  static const _base = 'https://notac.aero/api/v1';
  static const _awcBase = 'https://aviationweather.gov/api/data';
  static const _cacheFile = 'data/weather.json';

  Future<File> _file() async {
    final root = await getApplicationDocumentsDirectory();
    final file = File(p.join(root.path, _cacheFile));
    if (!await file.exists()) {
      await file.parent.create(recursive: true);
      await file.writeAsString('{}');
    }
    return file;
  }

  Future<Map<String, dynamic>> _readCache() async {
    final file = await _file();
    try {
      final decoded = json.decode(await file.readAsString());
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// Returns cached weather for [icao] without hitting the network.
  Future<AirportWeather?> cached(String icao) async {
    final cache = await _readCache();
    final entry = cache[icao.toUpperCase()];
    if (entry is Map) {
      return AirportWeather.fromJson(Map<String, dynamic>.from(entry));
    }
    return null;
  }

  /// Fetches fresh METAR + TAF for [icao], updates the cache and returns it.
  ///
  /// With a non-empty [token] it tries notac.aero first and falls back to
  /// aviationweather.gov if that fails; with no token it goes straight to
  /// aviationweather.gov.
  Future<AirportWeather> fetch(String icao, String token) async {
    final station = icao.toUpperCase();
    AirportWeather? bundle;

    if (token.trim().isNotEmpty) {
      try {
        bundle = await _fetchFromNotac(station, token.trim());
      } catch (error) {
        // Fall back to AWC, but keep the notac error if AWC also fails.
        try {
          bundle = await _fetchFromAwc(station);
        } catch (_) {
          rethrow;
        }
      }
    } else {
      bundle = await _fetchFromAwc(station);
    }

    final cache = await _readCache();
    cache[station] = bundle.toJson();
    await (await _file()).writeAsString(json.encode(cache));
    return bundle;
  }

  Future<AirportWeather> _fetchFromNotac(String station, String token) async {
    final headers = {
      'Authorization': 'Bearer $token',
      'Accept': 'application/json',
    };
    final metar = await _fetchNotacOne(
      '$_base/weather/metar/$station/',
      headers,
      (j) => MetarReport.fromJson(j),
    );
    final taf = await _fetchNotacOne(
      '$_base/weather/taf/$station/',
      headers,
      (j) => TafReport.fromJson(j),
    );
    return AirportWeather(
      icao: station,
      metar: metar,
      taf: taf,
      fetchedAt: DateTime.now(),
      source: 'notac.aero',
    );
  }

  Future<AirportWeather> _fetchFromAwc(String station) async {
    final metar = await _fetchAwcOne(
      '$_awcBase/metar?ids=$station&format=json',
      (j) => MetarReport.fromJson(j),
    );
    final taf = await _fetchAwcOne(
      '$_awcBase/taf?ids=$station&format=json',
      (j) => TafReport.fromJson(j),
    );
    return AirportWeather(
      icao: station,
      metar: metar,
      taf: taf,
      fetchedAt: DateTime.now(),
      source: 'aviationweather.gov',
    );
  }

  Future<T?> _fetchNotacOne<T>(
    String url,
    Map<String, String> headers,
    T Function(Map<String, dynamic>) parse,
  ) async {
    http.Response response;
    try {
      response = await http
          .get(Uri.parse(url), headers: headers)
          .timeout(const Duration(seconds: 25));
    } on TimeoutException {
      throw WeatherException('notac.aero timed out');
    } on SocketException {
      throw WeatherException(
        'Cannot reach notac.aero (offline or blocked on this network)',
      );
    }
    if (response.statusCode == 404) return null;
    if (response.statusCode == 401) {
      throw WeatherException('notac.aero token rejected (401). Check Settings.');
    }
    if (response.statusCode == 402) {
      throw WeatherException('notac.aero credits exhausted (402).');
    }
    if (response.statusCode == 429) {
      throw WeatherException('notac.aero rate limited (429). Try again soon.');
    }
    if (response.statusCode != 200) {
      throw WeatherException('notac.aero error ${response.statusCode}');
    }
    final decoded = json.decode(response.body);
    // Single-station endpoints may return an object or a {results:[...]} page.
    Map<String, dynamic>? row;
    if (decoded is Map<String, dynamic>) {
      if (decoded['results'] is List) {
        final list = decoded['results'] as List;
        if (list.isEmpty) return null;
        row = Map<String, dynamic>.from(list.first as Map);
      } else {
        row = decoded;
      }
    } else if (decoded is List && decoded.isNotEmpty) {
      row = Map<String, dynamic>.from(decoded.first as Map);
    }
    if (row == null) return null;
    return parse(row);
  }

  Future<T?> _fetchAwcOne<T>(
    String url,
    T Function(Map<String, dynamic>) parse,
  ) async {
    http.Response response;
    try {
      response = await http
          .get(Uri.parse(url), headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 25));
    } on TimeoutException {
      throw WeatherException('aviationweather.gov timed out');
    } on SocketException {
      throw WeatherException(
        'Cannot reach aviationweather.gov (offline or blocked)',
      );
    }
    if (response.statusCode != 200) {
      throw WeatherException('aviationweather.gov error ${response.statusCode}');
    }
    final body = response.body.trim();
    if (body.isEmpty) return null;
    final decoded = json.decode(body);
    if (decoded is! List || decoded.isEmpty) return null;
    return parse(Map<String, dynamic>.from(decoded.first as Map));
  }

  Future<void> clear() async {
    final file = await _file();
    await file.writeAsString('{}');
  }
}

/// A NOTAM parsed from flybrief.app GeoJSON.
class NotamItem {
  final String id;
  final String category;
  final String text;
  final String raw;
  final String lowerLimit;
  final String upperLimit;
  final DateTime? start;
  final DateTime? end;
  final bool active;
  final bool highPriority;
  final bool permanent;
  final LatLng? center;
  final List<String> locationCodes;

  NotamItem({
    required this.id,
    required this.category,
    required this.text,
    required this.raw,
    required this.lowerLimit,
    required this.upperLimit,
    required this.start,
    required this.end,
    required this.active,
    required this.highPriority,
    required this.permanent,
    required this.center,
    required this.locationCodes,
  });

  static final _aLineRe = RegExp(r'A\)\s*([A-Z0-9 ,]+?)\s*B\)');
  static final _icaoRe = RegExp(r'\b([A-Z]{4})\b');

  factory NotamItem.fromFeature(Map<String, dynamic> feature) {
    final props = Map<String, dynamic>.from(feature['properties'] ?? {});
    bool asBool(Object? v) => v.toString().toLowerCase() == 'true';
    final raw = (props['raw'] ?? '').toString();

    // Extract ICAO location codes from the A) line of the raw NOTAM.
    final codes = <String>{};
    final aMatch = _aLineRe.firstMatch(raw);
    if (aMatch != null) {
      for (final m in _icaoRe.allMatches(aMatch.group(1)!)) {
        codes.add(m.group(1)!);
      }
    }

    LatLng? center;
    final geom = feature['geometry'];
    if (geom is Map && geom['coordinates'] != null) {
      center = _centroid(geom['type']?.toString(), geom['coordinates']);
    }

    return NotamItem(
      id: (props['id'] ?? '').toString(),
      category: (props['category'] ?? 'other').toString(),
      text: (props['text'] ?? props['name'] ?? '').toString(),
      raw: raw,
      lowerLimit: (props['al'] ?? '').toString(),
      upperLimit: (props['ah'] ?? '').toString(),
      start: DateTime.tryParse((props['start'] ?? '').toString()),
      end: DateTime.tryParse((props['end'] ?? '').toString()),
      active: asBool(props['active_now']),
      highPriority: asBool(props['hp']),
      permanent: asBool(props['perm']),
      center: center,
      locationCodes: codes.toList(),
    );
  }

  bool matchesIcao(String icao) {
    final code = icao.toUpperCase();
    if (locationCodes.contains(code)) return true;
    return raw.toUpperCase().contains(code) ||
        text.toUpperCase().contains(code);
  }

  static LatLng? _centroid(String? type, Object? coords) {
    final pts = <List<double>>[];
    void collect(Object? c) {
      if (c is List) {
        if (c.length >= 2 && c[0] is num && c[1] is num) {
          pts.add([(c[0] as num).toDouble(), (c[1] as num).toDouble()]);
        } else {
          for (final e in c) {
            collect(e);
          }
        }
      }
    }

    collect(coords);
    if (pts.isEmpty) return null;
    final lon = pts.map((e) => e[0]).reduce((a, b) => a + b) / pts.length;
    final lat = pts.map((e) => e[1]).reduce((a, b) => a + b) / pts.length;
    return LatLng(lat, lon);
  }
}

/// An obstacle parsed from flybrief.app GeoJSON.
class ObstacleItem {
  final String kind;
  final String height;
  final String elevation;
  final String text;
  final LatLng? position;

  ObstacleItem({
    required this.kind,
    required this.height,
    required this.elevation,
    required this.text,
    required this.position,
  });

  factory ObstacleItem.fromFeature(Map<String, dynamic> feature) {
    final props = Map<String, dynamic>.from(feature['properties'] ?? {});
    LatLng? position;
    final geom = feature['geometry'];
    if (geom is Map && geom['type'] == 'Point' && geom['coordinates'] is List) {
      final c = geom['coordinates'] as List;
      if (c.length >= 2 && c[0] is num && c[1] is num) {
        position = LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble());
      }
    }
    return ObstacleItem(
      kind: (props['kind'] ?? '').toString(),
      height: (props['height'] ?? '').toString(),
      elevation: (props['elevation'] ?? '').toString(),
      text: (props['text'] ?? props['id'] ?? '').toString(),
      position: position,
    );
  }
}

class CountryBriefing {
  final String slug;
  final List<NotamItem> notams;
  final List<ObstacleItem> obstacles;
  final DateTime fetchedAt;

  CountryBriefing({
    required this.slug,
    required this.notams,
    required this.obstacles,
    required this.fetchedAt,
  });
}

class NotamException implements Exception {
  final String message;
  NotamException(this.message);
  @override
  String toString() => message;
}

/// Fetches per-country NOTAMs and obstacles from flybrief.app (GeoJSON, no
/// auth) and caches the raw GeoJSON on disk.
class NotamService {
  static const _base = 'https://flybrief.app/Airspace/EU';
  static const _cacheDir = 'data/notams';

  Future<Directory> _dir() async {
    final root = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(root.path, _cacheDir));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _cacheFileFor(String slug, String kind) async {
    final dir = await _dir();
    return File(p.join(dir.path, '${slug.toLowerCase()}_$kind.geojson'));
  }

  /// Returns the cached briefing for [slug] without hitting the network, or
  /// null if nothing is cached yet.
  Future<CountryBriefing?> cached(String slug) async {
    final notamFile = await _cacheFileFor(slug, 'notams');
    final obsFile = await _cacheFileFor(slug, 'obstacles');
    if (!await notamFile.exists()) return null;
    final notams = _parseNotams(await notamFile.readAsString());
    final obstacles = await obsFile.exists()
        ? _parseObstacles(await obsFile.readAsString())
        : <ObstacleItem>[];
    final stat = await notamFile.stat();
    return CountryBriefing(
      slug: slug,
      notams: notams,
      obstacles: obstacles,
      fetchedAt: stat.modified,
    );
  }

  /// Downloads NOTAMs + obstacles for [slug] from flybrief.app, caches them,
  /// and returns the parsed briefing. [slug] is the capitalised folder name;
  /// the files inside use the lowercased form.
  Future<CountryBriefing> fetch(String slug) async {
    final file = slug.toLowerCase();
    final notamBody = await _download('$_base/$slug/${file}_notams.geojson');
    await (await _cacheFileFor(slug, 'notams')).writeAsString(notamBody);

    var obstacles = <ObstacleItem>[];
    try {
      final obsBody = await _download(
        '$_base/$slug/${file}_obstacles.geojson',
      );
      await (await _cacheFileFor(slug, 'obstacles')).writeAsString(obsBody);
      obstacles = _parseObstacles(obsBody);
    } catch (_) {
      // Obstacles are optional; a missing file must not fail the briefing.
    }

    return CountryBriefing(
      slug: slug,
      notams: _parseNotams(notamBody),
      obstacles: obstacles,
      fetchedAt: DateTime.now(),
    );
  }

  Future<String> _download(String url) async {
    http.Response response;
    try {
      response = await http
          .get(Uri.parse(url), headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw NotamException('flybrief.app timed out');
    } on SocketException {
      throw NotamException(
        'Cannot reach flybrief.app (offline or blocked on this network)',
      );
    }
    if (response.statusCode == 404) {
      throw NotamException('No flybrief.app data for this country');
    }
    if (response.statusCode != 200) {
      throw NotamException('flybrief.app error ${response.statusCode}');
    }
    // flybrief serves application/octet-stream with no charset, so decode the
    // raw bytes as UTF-8 rather than letting http fall back to latin-1.
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  List<NotamItem> _parseNotams(String body) {
    final decoded = json.decode(body);
    final features = (decoded is Map ? decoded['features'] : null);
    if (features is! List) return [];
    return features
        .whereType<Map>()
        .map((f) => NotamItem.fromFeature(Map<String, dynamic>.from(f)))
        .toList();
  }

  List<ObstacleItem> _parseObstacles(String body) {
    final decoded = json.decode(body);
    final features = (decoded is Map ? decoded['features'] : null);
    if (features is! List) return [];
    return features
        .whereType<Map>()
        .map((f) => ObstacleItem.fromFeature(Map<String, dynamic>.from(f)))
        .toList();
  }

  Future<void> clear() async {
    final dir = await _dir();
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith('.geojson')) {
          await entity.delete();
        }
      }
    }
  }
}
