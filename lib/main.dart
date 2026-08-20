import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_mbtiles/flutter_map_mbtiles.dart';
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'ofm_assets.dart';
import 'ofm_update_service.dart';

void main() => runApp(const FluttairApp());

class FluttairApp extends StatelessWidget {
  const FluttairApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Fluttair',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blueAccent),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late Future<AppData> _data = AppData.load();
  final _mapController = MapController();
  String _selectedCountryCode = 'ALL';
  String? _selectedMapPath;
  bool _showAirspace = true;
  bool _showNavaids = true;
  bool _showAirports = true;
  bool _automaticUpdates = false;
  bool _updating = false;
  String? _updateStatus;

  @override
  void initState() {
    super.initState();
    _loadAutomaticUpdatePreference();
  }

  Future<void> _loadAutomaticUpdatePreference() async {
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool('automatic_ofm_updates') ?? false;
    if (!mounted) return;
    setState(() => _automaticUpdates = enabled);
    if (enabled) {
      unawaited(_runMapUpdate(manual: false));
    }
  }

  Future<void> _setAutomaticUpdates(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('automatic_ofm_updates', enabled);
    if (!mounted) return;
    setState(() => _automaticUpdates = enabled);
    if (enabled) {
      unawaited(_runMapUpdate(manual: false));
    }
  }

  Future<void> _runMapUpdate({required bool manual}) async {
    if (_updating) return;
    setState(() {
      _updating = true;
      _updateStatus = 'Checking OpenFlightMaps AIRAC data...';
    });
    try {
      final result = await OfmUpdateService.update(
        onStatus: (message) {
          if (mounted) setState(() => _updateStatus = message);
        },
      );
      if (!mounted) return;
      setState(() {
        _data = AppData.load();
        _selectedMapPath = null;
        _updating = false;
        _updateStatus = 'Updated to AIRAC ${result.airac}';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('OpenFlightMaps updated to AIRAC ${result.airac}'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _updating = false;
        _updateStatus = 'Update failed: $error';
      });
      if (manual) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('OpenFlightMaps update failed: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AppData>(
      future: _data,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Scaffold(
            appBar: AppBar(title: const Text('Fluttair')),
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Unable to load aviation data:\n${snapshot.error}'),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final data = snapshot.data!;
        final visibleAirports = data.airportsFor(_selectedCountryCode);
        final visibleNavaids = data.navaidsFor(_selectedCountryCode);
        final visibleAirspaces = data.airspacesFor(_selectedCountryCode);
        final selectedMapPath = _selectedMapPath ?? data.defaultMapPath;
        return Scaffold(
          appBar: AppBar(
            title: Text('Fluttair • AIRAC ${data.airac}'),
            actions: [
              IconButton(
                tooltip: 'Update OpenFlightMaps AIRAC data',
                icon: _updating
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync),
                onPressed: _updating ? null : () => _runMapUpdate(manual: true),
              ),
              IconButton(
                tooltip: 'Show data summary',
                icon: const Icon(Icons.info_outline),
                onPressed: () => _showSummary(context, data),
              ),
            ],
          ),
          drawer: Drawer(
            child: SafeArea(
              child: ListView(
                children: [
                  const ListTile(
                    title: Text('Fluttair'),
                    subtitle: Text('OpenFlightMaps bundled regions'),
                  ),
                  SwitchListTile(
                    title: const Text('Automatic map updates'),
                    subtitle: Text(
                      _updating
                          ? (_updateStatus ?? 'Updating in background...')
                          : 'Check for latest AIRAC after launch',
                    ),
                    value: _automaticUpdates,
                    onChanged: _setAutomaticUpdates,
                  ),
                  ListTile(
                    leading: _updating
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download),
                    title: const Text('Update AIRAC data now'),
                    subtitle: Text(
                      _updateStatus ?? 'Download latest OpenFlightMaps data',
                    ),
                    onTap: _updating ? null : () => _runMapUpdate(manual: true),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: DropdownButtonFormField<String>(
                      initialValue: _selectedCountryCode,
                      decoration: const InputDecoration(labelText: 'Country'),
                      items: [
                        const DropdownMenuItem(
                          value: 'ALL',
                          child: Text('All countries'),
                        ),
                        ...data.countries.map(
                          (country) => DropdownMenuItem(
                            value: country.code,
                            child: Text(
                              '${country.code} - ${country.name}'
                              '${data.mapAssetByCountry.containsKey(country.code) ? '' : ' (no raster chart)'}',
                            ),
                          ),
                        ),
                      ],
                      onChanged: (value) async {
                        if (value == null) return;
                        setState(() => _selectedCountryCode = value);
                        final mapPath = await data.mapPathFor(value);
                        if (mounted) setState(() => _selectedMapPath = mapPath);
                        final center = data.centerFor(value);
                        if (center != null) _mapController.move(center, 7);
                      },
                    ),
                  ),
                  SwitchListTile(
                    title: const Text('Airports'),
                    value: _showAirports,
                    onChanged: (value) => setState(() => _showAirports = value),
                  ),
                  SwitchListTile(
                    title: const Text('Navaids'),
                    value: _showNavaids,
                    onChanged: (value) => setState(() => _showNavaids = value),
                  ),
                  SwitchListTile(
                    title: const Text('Airspaces'),
                    value: _showAirspace,
                    onChanged: (value) => setState(() => _showAirspace = value),
                  ),
                  const Divider(),
                  ...visibleAirports
                      .take(50)
                      .map(
                        (airport) => ListTile(
                          dense: true,
                          title: Text('${airport.icao}  ${airport.name}'),
                          subtitle: Text(airport.type),
                          onTap: () {
                            Navigator.pop(context);
                            _mapController.move(airport.position, 10);
                          },
                        ),
                      ),
                ],
              ),
            ),
          ),
          body: Stack(
            children: [
              FlutterMap(
                mapController: _mapController,
                options: const MapOptions(
                  initialCenter: LatLng(50.85, 4.35),
                  initialZoom: 8,
                  minZoom: 6,
                  maxZoom: 11,
                ),
                children: [
                  TileLayer(
                    key: ValueKey(selectedMapPath),
                    urlTemplate: 'mbtiles://{z}/{x}/{y}',
                    tms: true,
                    tileProvider: MbTilesTileProvider.fromPath(
                      path: selectedMapPath,
                    ),
                  ),
                  if (_showAirspace)
                    PolygonLayer(
                      polygons: visibleAirspaces
                          .map(
                            (airspace) => Polygon(
                              points: airspace.points,
                              borderColor: airspace.color,
                              borderStrokeWidth: 2,
                              color: airspace.color.withValues(alpha: 0.12),
                            ),
                          )
                          .toList(),
                    ),
                  if (_showNavaids)
                    MarkerLayer(
                      markers: visibleNavaids.map(_navaidMarker).toList(),
                    ),
                  if (_showAirports)
                    MarkerLayer(
                      markers: visibleAirports.map(_airportMarker).toList(),
                    ),
                  RichAttributionWidget(
                    attributions: [
                      TextSourceAttribution('© OpenFlightMaps', onTap: () {}),
                    ],
                  ),
                ],
              ),
              Positioned(
                right: 12,
                bottom: 12,
                child: FloatingActionButton.small(
                  tooltip: 'Center on Belgium',
                  onPressed: () =>
                      _mapController.move(const LatLng(50.85, 4.35), 8),
                  child: const Icon(Icons.center_focus_strong),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Marker _airportMarker(Airport airport) {
    return Marker(
      point: airport.position,
      width: 36,
      height: 36,
      child: Tooltip(
        message: '${airport.icao} ${airport.name}',
        child: const Icon(Icons.local_airport, color: Colors.indigo, size: 28),
      ),
    );
  }

  Marker _navaidMarker(Navaid navaid) {
    return Marker(
      point: navaid.position,
      width: 28,
      height: 28,
      child: Tooltip(
        message: '${navaid.callsign} ${navaid.name}',
        child: const Icon(
          Icons.assistant_photo,
          color: Colors.deepPurple,
          size: 20,
        ),
      ),
    );
  }

  void _showSummary(BuildContext context, AppData data) {
    showAboutDialog(
      context: context,
      applicationName: 'Fluttair',
      applicationVersion: '0.1.0',
      children: [
        Text('AIRAC: ${data.airac}'),
        Text('Countries: ${data.countries.length}'),
        Text('Airports: ${data.airports.length}'),
        Text('Navaids: ${data.navaids.length}'),
        Text('Airspaces: ${data.airspaces.length}'),
        Text('Raster charts: ${data.mapAssetByCountry.length}'),
        const SizedBox(height: 12),
        const Text(
          'Bundled data: OpenFlightMaps OFMX for all published regions, plus all available normal-resolution MBTiles raster charts.',
        ),
      ],
    );
  }
}

class AppData {
  final int airac;
  final String defaultMapPath;
  final Map<String, String> mapAssetByCountry;
  final Map<String, String> _copiedMapPathByCountry = {};
  final List<Country> countries;
  final List<Airport> airports;
  final List<Navaid> navaids;
  final List<Airspace> airspaces;

  AppData({
    required this.airac,
    required this.defaultMapPath,
    required this.mapAssetByCountry,
    required this.countries,
    required this.airports,
    required this.navaids,
    required this.airspaces,
  });

  List<Airport> airportsFor(String countryCode) => countryCode == 'ALL'
      ? airports
      : airports
            .where((airport) => airport.countryCode == countryCode)
            .toList();

  List<Navaid> navaidsFor(String countryCode) => countryCode == 'ALL'
      ? navaids
      : navaids.where((navaid) => navaid.countryCode == countryCode).toList();

  List<Airspace> airspacesFor(String countryCode) => countryCode == 'ALL'
      ? airspaces
      : airspaces
            .where((airspace) => airspace.countryCode == countryCode)
            .toList();

  LatLng? centerFor(String countryCode) {
    final subset = airportsFor(countryCode);
    if (subset.isEmpty) return null;
    final lat =
        subset
            .map((airport) => airport.position.latitude)
            .reduce((a, b) => a + b) /
        subset.length;
    final lng =
        subset
            .map((airport) => airport.position.longitude)
            .reduce((a, b) => a + b) /
        subset.length;
    return LatLng(lat, lng);
  }

  Future<String> mapPathFor(String countryCode) async {
    final code = countryCode == 'ALL' ? 'EB' : countryCode;
    final root = await getApplicationDocumentsDirectory();
    final updatedMap = File(
      p.join(root.path, 'maps', 'ofm_${code.toLowerCase()}.mbtiles'),
    );
    if (await updatedMap.exists()) return updatedMap.path;
    final asset = mapAssetByCountry[code];
    if (asset == null) return defaultMapPath;
    final copied = _copiedMapPathByCountry[code];
    if (copied != null) return copied;
    final path = await _copyAssetToDocumentsIfMissing(
      asset,
      'maps/${p.basename(asset)}',
    );
    _copiedMapPathByCountry[code] = path;
    return path;
  }

  static Future<AppData> load() async {
    final dbPath = await _copyAssetToDocumentsIfMissing(
      'assets/database/world.db',
      'database/world.db',
    );
    final mapAssets = ofmRasterChartAssets;
    final defaultMapPath = await _defaultMapPath(mapAssets);
    final db = await openDatabase(dbPath, readOnly: true);
    try {
      final airacRows = await db.query('Airac', where: 'id = 0');
      final countryRows = await db.query('Countries', orderBy: 'code');
      final countries = countryRows.map(Country.fromMap).toList();
      final countryById = {
        for (final country in countries) country.id: country,
      };
      final airports = (await db.query('Airports', orderBy: 'icao'))
          .map((row) => Airport.fromMap(row, countryById))
          .where(
            (airport) =>
                airport.position.latitude != 0 ||
                airport.position.longitude != 0,
          )
          .toList();
      final navaids = (await db.query('Navaids', orderBy: 'callsign'))
          .map((row) => Navaid.fromMap(row, countryById))
          .where(
            (navaid) =>
                navaid.position.latitude != 0 || navaid.position.longitude != 0,
          )
          .toList();
      final airspaces = (await db.query('Airspaces'))
          .map((row) => Airspace.fromMap(row, countryById))
          .where((airspace) => airspace.points.length >= 3)
          .toList();
      return AppData(
        airac: airacRows.isEmpty ? 0 : airacRows.first['number'] as int,
        defaultMapPath: defaultMapPath,
        mapAssetByCountry: mapAssets,
        countries: countries,
        airports: airports,
        navaids: navaids,
        airspaces: airspaces,
      );
    } finally {
      await db.close();
    }
  }

  static Future<String> _copyAssetToDocumentsIfMissing(
    String asset,
    String relativePath,
  ) async {
    final root = await getApplicationDocumentsDirectory();
    final target = File(p.join(root.path, relativePath));
    await target.parent.create(recursive: true);
    if (await target.exists()) return target.path;
    final ByteData data = await rootBundle.load(asset);
    await target.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
    return target.path;
  }

  static Future<String> _defaultMapPath(Map<String, String> mapAssets) async {
    final root = await getApplicationDocumentsDirectory();
    final updated = File(p.join(root.path, 'maps', 'ofm_eb.mbtiles'));
    if (await updated.exists()) return updated.path;
    return _copyAssetToDocumentsIfMissing(
      mapAssets['EB'] ?? 'assets/maps/ofm_eb.mbtiles',
      'maps/ofm_eb.mbtiles',
    );
  }
}

class Country {
  final int id;
  final String code;
  final String name;

  Country({required this.id, required this.code, required this.name});

  factory Country.fromMap(Map<String, Object?> map) {
    return Country(
      id: map['id'] as int,
      code: (map['code'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
    );
  }
}

class Airport {
  final String countryCode;
  final String icao;
  final String name;
  final String type;
  final LatLng position;

  Airport({
    required this.countryCode,
    required this.icao,
    required this.name,
    required this.type,
    required this.position,
  });

  factory Airport.fromMap(
    Map<String, Object?> map,
    Map<int, Country> countries,
  ) {
    final country = countries[map['countryId'] as int?];
    return Airport(
      countryCode: country?.code ?? '',
      icao: (map['icao'] ?? '----').toString(),
      name: (map['name'] ?? '').toString(),
      type: (map['type'] ?? '').toString(),
      position: LatLng(
        (map['latitude'] as num?)?.toDouble() ?? 0,
        (map['longitude'] as num?)?.toDouble() ?? 0,
      ),
    );
  }
}

class Navaid {
  final String countryCode;
  final String callsign;
  final String name;
  final LatLng position;

  Navaid({
    required this.countryCode,
    required this.callsign,
    required this.name,
    required this.position,
  });

  factory Navaid.fromMap(
    Map<String, Object?> map,
    Map<int, Country> countries,
  ) {
    final country = countries[map['countryId'] as int?];
    return Navaid(
      countryCode: country?.code ?? '',
      callsign: (map['callsign'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      position: LatLng(
        (map['latitude'] as num?)?.toDouble() ?? 0,
        (map['longitude'] as num?)?.toDouble() ?? 0,
      ),
    );
  }
}

class Airspace {
  final String countryCode;
  final String name;
  final String category;
  final List<LatLng> points;

  Airspace({
    required this.countryCode,
    required this.name,
    required this.category,
    required this.points,
  });

  Color get color {
    switch (category) {
      case 'DANGER':
      case 'RESTRICTED':
      case 'PROHIBITED':
        return Colors.red;
      case 'CTR':
      case 'RMZ':
        return Colors.orange;
      default:
        return Colors.blue;
    }
  }

  factory Airspace.fromMap(
    Map<String, Object?> map,
    Map<int, Country> countries,
  ) {
    final country = countries[map['countryId'] as int?];
    final lats = (map['lat'] ?? '')
        .toString()
        .split(',')
        .where((v) => v.isNotEmpty)
        .toList();
    final lngs = (map['lng'] ?? '')
        .toString()
        .split(',')
        .where((v) => v.isNotEmpty)
        .toList();
    final points = <LatLng>[];
    for (var i = 0; i < lats.length && i < lngs.length; i++) {
      final lat = double.tryParse(lats[i]);
      final lng = double.tryParse(lngs[i]);
      if (lat != null && lng != null) points.add(LatLng(lat, lng));
    }
    return Airspace(
      countryCode: country?.code ?? '',
      name: (map['name'] ?? '').toString(),
      category: (map['category'] ?? '').toString(),
      points: points,
    );
  }
}
