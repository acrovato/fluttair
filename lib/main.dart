import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_mbtiles/flutter_map_mbtiles.dart';
import 'package:location/location.dart';
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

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
  static const double _defaultZoom = 8;
  static const double _minZoom = 6;
  static const double _maxZoom = 11;
  static const LatLng _defaultCenter = LatLng(50.85, 4.35);

  late Future<AppData> _data;
  final _mapController = MapController();
  final _airfieldFilterController = TextEditingController();
  final Location _location = Location();
  StreamSubscription<LocationData>? _locationSubscription;
  Timer? _mapViewSaveDebounce;
  String _selectedCountryCode = 'ALL';
  String? _selectedMapPath;
  LatLng _currentMapCenter = _defaultCenter;
  LatLng? _currentGpsPosition;
  LocationData? _currentGpsData;
  double? _currentGpsHeading;
  double _currentZoom = _defaultZoom;
  bool _gpsTracking = false;
  bool _fetchingGps = false;
  bool _keepScreenOn = false;
  bool _showAirspace = true;
  bool _showNavaids = true;
  bool _showAirports = true;
  bool _automaticUpdates = false;
  bool _updating = false;
  String _airfieldFilter = '';
  String? _updateStatus;

  @override
  void initState() {
    super.initState();
    _airfieldFilterController.addListener(_onAirfieldFilterChanged);
    _data = _loadInitialState();
  }

  @override
  void dispose() {
    _saveMapViewNow();
    _mapViewSaveDebounce?.cancel();
    _airfieldFilterController.dispose();
    _locationSubscription?.cancel();
    super.dispose();
  }

  void _onAirfieldFilterChanged() {
    setState(() => _airfieldFilter = _airfieldFilterController.text.trim());
  }

  Future<AppData> _loadInitialState() async {
    await _loadPreferences();
    return AppData.load();
  }

  Future<bool> _ensureLocationReady() async {
    var serviceEnabled = await _location.serviceEnabled();
    if (!serviceEnabled) {
      serviceEnabled = await _location.requestService();
      if (!serviceEnabled) return false;
    }

    var permission = await _location.hasPermission();
    if (permission == PermissionStatus.denied) {
      permission = await _location.requestPermission();
    }
    if (permission != PermissionStatus.granted &&
        permission != PermissionStatus.grantedLimited) {
      return false;
    }

    await _location.changeSettings(
      accuracy: LocationAccuracy.navigation,
      interval: 1000,
      distanceFilter: 1,
    );
    return true;
  }

  Future<void> _fetchAndFocusGps() async {
    if (_fetchingGps) return;
    setState(() => _fetchingGps = true);
    try {
      final ready = await _ensureLocationReady();
      if (!ready) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Location permission/service unavailable'),
            ),
          );
        }
        return;
      }
      final location = await _location.getLocation();
      _applyLocation(location, focus: true);
      await _startGpsTracking();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to get GPS position: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _fetchingGps = false);
    }
  }

  Future<void> _startGpsTracking() async {
    final ready = await _ensureLocationReady();
    if (!ready || !mounted) return;
    await _locationSubscription?.cancel();
    _locationSubscription = _location.onLocationChanged.listen((location) {
      _applyLocation(location, focus: _gpsTracking);
    });
    setState(() => _gpsTracking = true);
  }

  void _applyLocation(LocationData location, {required bool focus}) {
    final latitude = location.latitude;
    final longitude = location.longitude;
    final position = LatLng(latitude, longitude);
    if (!mounted) return;
    setState(() {
      _currentGpsPosition = position;
      _currentGpsData = location;
      _currentGpsHeading = location.heading;
      _gpsTracking = true;
    });
    if (focus) _moveMap(position, _currentZoom);
  }

  void _zoomBy(double delta) {
    final nextZoom = (_currentZoom + delta)
        .clamp(_minZoom, _maxZoom)
        .toDouble();
    setState(() => _currentZoom = nextZoom);
    _moveMap(_currentGpsPosition ?? _currentMapCenter, nextZoom);
  }

  void _moveMap(LatLng center, double zoom) {
    _currentMapCenter = center;
    _currentZoom = zoom.clamp(_minZoom, _maxZoom).toDouble();
    _mapController.move(center, _currentZoom);
    unawaited(_saveMapViewNow());
  }

  void _onMapPositionChanged(MapCamera camera) {
    _currentMapCenter = camera.center;
    _currentZoom = camera.zoom;
    _mapViewSaveDebounce?.cancel();
    _mapViewSaveDebounce = Timer(
      const Duration(milliseconds: 500),
      _saveMapViewNow,
    );
  }

  Future<void> _saveMapViewNow() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('map_center_latitude', _currentMapCenter.latitude);
    await prefs.setDouble('map_center_longitude', _currentMapCenter.longitude);
    await prefs.setDouble('map_zoom', _currentZoom);
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final automaticUpdates = prefs.getBool('automatic_ofm_updates') ?? false;
    final keepScreenOn = prefs.getBool('keep_screen_on') ?? false;
    final showAirports = prefs.getBool('show_airports') ?? true;
    final showNavaids = prefs.getBool('show_navaids') ?? true;
    final showAirspace = prefs.getBool('show_airspace') ?? true;
    final gpsTracking = prefs.getBool('gps_tracking') ?? false;
    final selectedCountry = prefs.getString('selected_country_code') ?? 'ALL';
    final savedLatitude = prefs.getDouble('map_center_latitude');
    final savedLongitude = prefs.getDouble('map_center_longitude');
    final savedZoom = prefs.getDouble('map_zoom');
    await WakelockPlus.toggle(enable: keepScreenOn);
    if (savedLatitude != null && savedLongitude != null) {
      _currentMapCenter = LatLng(savedLatitude, savedLongitude);
    }
    if (savedZoom != null) {
      _currentZoom = savedZoom.clamp(_minZoom, _maxZoom).toDouble();
    }
    setState(() {
      _automaticUpdates = automaticUpdates;
      _keepScreenOn = keepScreenOn;
      _showAirports = showAirports;
      _showNavaids = showNavaids;
      _showAirspace = showAirspace;
      _gpsTracking = gpsTracking;
      _selectedCountryCode = selectedCountry;
    });
    if (automaticUpdates) {
      unawaited(_runMapUpdate(manual: false));
    }
    if (gpsTracking) {
      unawaited(_startGpsTracking());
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

  Future<void> _setKeepScreenOn(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('keep_screen_on', enabled);
    await WakelockPlus.toggle(enable: enabled);
    if (!mounted) return;
    setState(() => _keepScreenOn = enabled);
  }

  Future<void> _setShowAirports(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('show_airports', enabled);
    if (!mounted) return;
    setState(() => _showAirports = enabled);
  }

  Future<void> _setShowNavaids(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('show_navaids', enabled);
    if (!mounted) return;
    setState(() => _showNavaids = enabled);
  }

  Future<void> _setShowAirspace(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('show_airspace', enabled);
    if (!mounted) return;
    setState(() => _showAirspace = enabled);
  }

  Future<void> _setGpsTracking(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('gps_tracking', enabled);
    if (enabled) {
      await _fetchAndFocusGps();
    } else {
      await _locationSubscription?.cancel();
      if (!mounted) return;
      setState(() {
        _locationSubscription = null;
        _gpsTracking = false;
      });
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

  Future<void> _downloadSelectedRasterMap() async {
    if (_updating) return;
    if (_selectedCountryCode == 'ALL') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Select a country before downloading a raster chart'),
        ),
      );
      return;
    }
    setState(() {
      _updating = true;
      _updateStatus = 'Downloading $_selectedCountryCode raster chart...';
    });
    try {
      final result = await OfmUpdateService.downloadRasterChart(
        _selectedCountryCode,
        onStatus: (message) {
          if (mounted) setState(() => _updateStatus = message);
        },
      );
      if (!mounted) return;
      setState(() {
        _data = AppData.load();
        _selectedMapPath = result.mapPath;
        _updating = false;
        _updateStatus = 'Downloaded $_selectedCountryCode raster chart';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Downloaded $_selectedCountryCode raster chart'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _updating = false;
        _updateStatus = 'Map download failed: $error';
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Map download failed: $error')));
    }
  }

  List<Airport> _filterAirports(List<Airport> airports) {
    final query = _airfieldFilter.toLowerCase();
    if (query.isEmpty) return airports;
    return airports.where((airport) {
      return airport.icao.toLowerCase().contains(query) ||
          airport.name.toLowerCase().contains(query) ||
          airport.type.toLowerCase().contains(query) ||
          airport.countryCode.toLowerCase().contains(query);
    }).toList();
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
        final filteredAirports = _filterAirports(visibleAirports);
        final civilAirports = filteredAirports
            .where((airport) => airport.type == 'AF_CIVIL')
            .toList();
        final heliports = filteredAirports
            .where((airport) => airport.type == 'HELI_CIVIL')
            .toList();
        final otherAirports = filteredAirports
            .where(
              (airport) =>
                  airport.type != 'AF_CIVIL' && airport.type != 'HELI_CIVIL',
            )
            .toList();
        final selectedMapPath =
            _selectedMapPath ?? data.mapPathFor(_selectedCountryCode);
        return Scaffold(
          appBar: AppBar(
            title: Text('Fluttair • AIRAC ${data.airac}'),
            actions: [
              Builder(
                builder: (context) => IconButton(
                  tooltip: 'Settings',
                  icon: const Icon(Icons.settings),
                  onPressed: () => Scaffold.of(context).openDrawer(),
                ),
              ),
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
                      key: ValueKey(_selectedCountryCode),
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
                              '${data.hasRasterFor(country.code) ? '' : ' (download map)'}',
                            ),
                          ),
                        ),
                      ],
                      onChanged: (value) async {
                        if (value == null) return;
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setString('selected_country_code', value);
                        setState(() {
                          _selectedCountryCode = value;
                          _selectedMapPath = data.mapPathFor(value);
                        });
                        final center = data.centerFor(value);
                        if (center != null) _moveMap(center, 7);
                      },
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.map),
                    title: Text(
                      _selectedCountryCode == 'ALL'
                          ? 'Download a country raster chart'
                          : data.hasRasterFor(_selectedCountryCode)
                          ? 'Update $_selectedCountryCode raster chart'
                          : 'Download $_selectedCountryCode raster chart',
                    ),
                    subtitle: const Text(
                      'Raster charts are stored on device, not bundled in the APK',
                    ),
                    onTap: _updating ? null : _downloadSelectedRasterMap,
                  ),
                  SwitchListTile(
                    title: const Text('Airports'),
                    value: _showAirports,
                    onChanged: _setShowAirports,
                  ),
                  SwitchListTile(
                    title: const Text('Navaids'),
                    value: _showNavaids,
                    onChanged: _setShowNavaids,
                  ),
                  SwitchListTile(
                    title: const Text('Airspaces'),
                    value: _showAirspace,
                    onChanged: _setShowAirspace,
                  ),
                  SwitchListTile(
                    title: const Text('GPS tracking'),
                    subtitle: Text(
                      _currentGpsPosition == null
                          ? 'Fetch GPS to show the yellow plane tracker'
                          : 'Yellow plane stays focused as GPS changes',
                    ),
                    value: _gpsTracking,
                    onChanged: _setGpsTracking,
                  ),
                  SwitchListTile(
                    title: const Text('Keep screen on'),
                    subtitle: const Text(
                      'Prevent the display from sleeping while flying',
                    ),
                    value: _keepScreenOn,
                    onChanged: _setKeepScreenOn,
                  ),
                  if (_currentGpsData != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: _TelemetryPanel(location: _currentGpsData!),
                    ),
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: TextField(
                      controller: _airfieldFilterController,
                      decoration: InputDecoration(
                        labelText: 'Filter airfields',
                        hintText: 'ICAO, name, type, or country',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _airfieldFilter.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear airfield filter',
                                icon: const Icon(Icons.clear),
                                onPressed: _airfieldFilterController.clear,
                              ),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  ExpansionTile(
                    leading: const Icon(Icons.local_airport),
                    title: const Text('Civil airfields'),
                    subtitle: Text('${civilAirports.length} AF_CIVIL'),
                    children: _airportSubmenuItems(civilAirports),
                  ),
                  ExpansionTile(
                    leading: const Icon(Icons.airplanemode_active),
                    title: const Text('Heliports'),
                    subtitle: Text('${heliports.length} HELI_CIVIL'),
                    children: _airportSubmenuItems(heliports),
                  ),
                  ExpansionTile(
                    leading: const Icon(Icons.public),
                    title: const Text('Others'),
                    subtitle: Text('${otherAirports.length} other aerodromes'),
                    children: _airportSubmenuItems(otherAirports),
                  ),
                ],
              ),
            ),
          ),
          body: Stack(
            children: [
              FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: _currentMapCenter,
                  initialZoom: _currentZoom,
                  minZoom: _minZoom,
                  maxZoom: _maxZoom,
                  onPositionChanged: (camera, _) =>
                      _onMapPositionChanged(camera),
                ),
                children: [
                  if (selectedMapPath != null)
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
                  if (_currentGpsPosition != null)
                    MarkerLayer(markers: [_gpsMarker(_currentGpsPosition!)]),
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FloatingActionButton.small(
                      heroTag: 'gps',
                      tooltip: 'Fetch and focus GPS position',
                      onPressed: _fetchingGps ? null : _fetchAndFocusGps,
                      child: _fetchingGps
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.my_location),
                    ),
                    const SizedBox(height: 8),
                    FloatingActionButton.small(
                      heroTag: 'zoom-in',
                      tooltip: 'Zoom in around GPS position',
                      onPressed: () => _zoomBy(1),
                      child: const Icon(Icons.add),
                    ),
                    const SizedBox(height: 8),
                    FloatingActionButton.small(
                      heroTag: 'zoom-out',
                      tooltip: 'Zoom out around GPS position',
                      onPressed: () => _zoomBy(-1),
                      child: const Icon(Icons.remove),
                    ),
                    const SizedBox(height: 8),
                    FloatingActionButton.small(
                      heroTag: 'center-default',
                      tooltip: _currentGpsPosition == null
                          ? 'Center on Belgium'
                          : 'Center on GPS position',
                      onPressed: () {
                        final target = _currentGpsPosition ?? _currentMapCenter;
                        _moveMap(target, _currentZoom);
                      },
                      child: const Icon(Icons.center_focus_strong),
                    ),
                  ],
                ),
              ),
              if (selectedMapPath == null)
                Positioned(
                  left: 12,
                  right: 12,
                  top: 12,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        _selectedCountryCode == 'ALL'
                            ? 'No raster chart selected. Choose a country and download its map from the drawer.'
                            : 'No raster chart downloaded for $_selectedCountryCode. Use the drawer to download it.',
                      ),
                    ),
                  ),
                ),
              if (_currentGpsData != null)
                Positioned(
                  left: 12,
                  right: 88,
                  bottom: 12,
                  child: _TelemetryPanel(location: _currentGpsData!),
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

  List<Widget> _airportSubmenuItems(List<Airport> airports) {
    const limit = 100;
    return [
      ...airports.take(limit).map(_airportDrawerTile),
      if (airports.length > limit)
        ListTile(
          dense: true,
          title: Text('Showing first $limit of ${airports.length}'),
          subtitle: const Text(
            'Select a smaller country filter to narrow this list',
          ),
        ),
    ];
  }

  Widget _airportDrawerTile(Airport airport) {
    return ListTile(
      dense: true,
      title: Text('${airport.icao}  ${airport.name}'),
      subtitle: Text(airport.type),
      onTap: () {
        Navigator.pop(context);
        _moveMap(airport.position, 10);
      },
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

  Marker _gpsMarker(LatLng position) {
    final heading = (_currentGpsHeading ?? 0) * math.pi / 180.0;
    return Marker(
      point: position,
      width: 56,
      height: 56,
      child: Tooltip(
        message: 'Current GPS position',
        child: Transform.rotate(
          angle: heading,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.yellow.withValues(alpha: 0.25),
            ),
            child: const Icon(
              Icons.airplanemode_active,
              color: Colors.yellow,
              size: 42,
              shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
            ),
          ),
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
        Text('Downloaded raster charts: ${data.mapPathByCountry.length}'),
        const SizedBox(height: 12),
        const Text(
          'Bundled data: OpenFlightMaps OFMX navigation data. Raster charts are downloaded on demand per country.',
        ),
      ],
    );
  }
}

class AppData {
  final int airac;
  final Map<String, String> mapPathByCountry;
  final List<Country> countries;
  final List<Airport> airports;
  final List<Navaid> navaids;
  final List<Airspace> airspaces;

  AppData({
    required this.airac,
    required this.mapPathByCountry,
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

  bool hasRasterFor(String countryCode) => mapPathFor(countryCode) != null;

  String? mapPathFor(String countryCode) {
    final code = countryCode == 'ALL' ? 'EB' : countryCode;
    return mapPathByCountry[code];
  }

  static Future<AppData> load() async {
    final dbPath = await _copyAssetToDocumentsIfMissing(
      'assets/database/world.db',
      'database/world.db',
    );
    final mapPaths = await _downloadedMapPaths();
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
        mapPathByCountry: mapPaths,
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

  static Future<Map<String, String>> _downloadedMapPaths() async {
    final root = await getApplicationDocumentsDirectory();
    final mapsDir = Directory(p.join(root.path, 'maps'));
    if (!await mapsDir.exists()) return {};
    final paths = <String, String>{};
    await for (final entity in mapsDir.list()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('ofm_') || !name.endsWith('.mbtiles')) continue;
      paths[name.substring(4, 6).toUpperCase()] = entity.path;
    }
    return paths;
  }
}

class _TelemetryPanel extends StatelessWidget {
  final LocationData location;

  const _TelemetryPanel({required this.location});

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.92),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 16,
          runSpacing: 8,
          children: [
            _TelemetryValue(
              label: 'ALT',
              value: _metersToFeet(location.altitude),
              suffix: 'ft',
            ),
            _TelemetryValue(
              label: 'GS',
              value: _metersPerSecondToKnots(location.speed),
              suffix: 'kt',
            ),
            _TelemetryValue(
              label: 'HDG',
              value: _degrees(location.heading),
              suffix: '°',
            ),
            _TelemetryValue(
              label: 'ACC',
              value: _meters(location.accuracy),
              suffix: 'm',
            ),
            if (location.verticalAccuracy != null)
              _TelemetryValue(
                label: 'VACC',
                value: _meters(location.verticalAccuracy),
                suffix: 'm',
              ),
            if (location.satelliteNumber != null)
              _TelemetryValue(
                label: 'SAT',
                value: location.satelliteNumber.toString(),
              ),
            if (location.provider != null)
              _TelemetryValue(label: 'SRC', value: location.provider!),
          ],
        ),
      ),
    );
  }

  static String _metersToFeet(double? meters) =>
      meters == null ? '---' : (meters * 3.28084).round().toString();

  static String _metersPerSecondToKnots(double? metersPerSecond) =>
      metersPerSecond == null
      ? '---'
      : (metersPerSecond * 1.94384).round().toString();

  static String _degrees(double? degrees) =>
      degrees == null ? '---' : degrees.round().toString().padLeft(3, '0');

  static String _meters(double? meters) =>
      meters == null ? '---' : meters.round().toString();
}

class _TelemetryValue extends StatelessWidget {
  final String label;
  final String value;
  final String? suffix;

  const _TelemetryValue({
    required this.label,
    required this.value,
    this.suffix,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelSmall),
        Text(
          suffix == null ? value : '$value $suffix',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ],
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
