import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show rootBundle, SystemChrome, SystemUiMode, SystemUiOverlayStyle;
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
import 'app_settings.dart';
import 'aviation_services.dart';
import 'settings_page.dart';
import 'flight_recorder.dart';
import 'flights_screen.dart';

final AppSettings appSettings = AppSettings();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Opt into edge-to-edge (default on Android 15 / SDK 35) and make the
  // system bars transparent so Flutter draws behind them; SafeArea insets
  // keep content clear of the status/navigation bars.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    ),
  );
  await appSettings.load();
  runApp(const FluttairApp());
}

class FluttairApp extends StatelessWidget {
  const FluttairApp({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appSettings,
      builder: (context, _) {
        return MaterialApp(
          title: 'FluttAir',
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.blueAccent),
            useMaterial3: true,
          ),
          darkTheme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.blueAccent,
              brightness: Brightness.dark,
            ),
            useMaterial3: true,
          ),
          themeMode: appSettings.themeMode,
          home: const HomePage(),
        );
      },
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
  final WeatherService _weatherService = WeatherService();
  final NotamService _notamService = NotamService();
  final FlightRecorder _flightRecorder = FlightRecorder();
  List<LatLng> _activeTrack = const [];
  Timer? _recordingTicker;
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
  bool _showObstacles = false;
  bool _automaticUpdates = false;
  bool _updating = false;
  String _airfieldFilter = '';
  String? _updateStatus;

  // Obstacles for the currently selected country (from flybrief.app).
  List<ObstacleItem> _obstacles = const [];
  String? _obstacleSlug;
  bool _loadingObstacles = false;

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
    _recordingTicker?.cancel();
    // Persist an in-progress recording so it isn't lost when the app closes.
    if (_flightRecorder.isRecording) {
      unawaited(_flightRecorder.stop());
    }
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
      interval: appSettings.gpsRefreshRate * 1000,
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
    if (_flightRecorder.isRecording) {
      final kept = _flightRecorder.addPoint(
        latitude: latitude,
        longitude: longitude,
        altitudeMeters: location.altitude,
        speedMps: location.speed,
        time: DateTime.now(),
      );
      if (kept) {
        _activeTrack = _flightRecorder.active!.track
            .map((point) => point.latLng)
            .toList();
      }
    }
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
    final showObstacles = prefs.getBool('show_obstacles') ?? false;
    final showNavaids = prefs.getBool('show_navaids') ?? true;
    final showAirspace = prefs.getBool('show_airspace') ?? true;
    final gpsTracking = prefs.getBool('gps_tracking') ?? false;
    final selectedCountry =
        prefs.getString('selected_country_code') ??
        appSettings.defaultMapCountry;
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
      _showObstacles = showObstacles;
      _showNavaids = showNavaids;
      _showAirspace = showAirspace;
      _gpsTracking = gpsTracking;
      _selectedCountryCode = selectedCountry;
    });
    if (showObstacles) {
      unawaited(_loadObstaclesFor(selectedCountry));
    }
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

  Future<void> _setShowObstacles(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('show_obstacles', enabled);
    if (!mounted) return;
    setState(() => _showObstacles = enabled);
    if (enabled) unawaited(_loadObstaclesFor(_selectedCountryCode));
  }

  /// Loads obstacles for [countryCode] from flybrief.app (cache first, then
  /// network) so they can be drawn as markers.
  Future<void> _loadObstaclesFor(
    String countryCode, {
    String? countryName,
  }) async {
    final slug = flybriefSlugFor(
      icaoRegion: countryCode,
      countryName: countryName,
    );
    if (slug == null) {
      if (!mounted) return;
      setState(() {
        _obstacles = const [];
        _obstacleSlug = null;
      });
      return;
    }
    if (slug == _obstacleSlug && _obstacles.isNotEmpty) return;
    setState(() => _loadingObstacles = true);
    try {
      var briefing = await _notamService.cached(slug);
      briefing ??= await _notamService.fetch(slug);
      if (!mounted) return;
      setState(() {
        _obstacles = briefing!.obstacles;
        _obstacleSlug = slug;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _obstacles = const [];
        _obstacleSlug = null;
      });
    } finally {
      if (mounted) setState(() => _loadingObstacles = false);
    }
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
            appBar: AppBar(title: const Text('FluttAir')),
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
        // Edge-to-edge (Android 15 / SDK 35): keep bottom-anchored map overlays
        // clear of the system navigation/gesture bar.
        final bottomInset = MediaQuery.of(context).padding.bottom;
        final visibleAirports = data.airportsFor(_selectedCountryCode);
        final visibleNavaids = data.navaidsFor(_selectedCountryCode);
        final visibleAirspaces = data
            .airspacesFor(_selectedCountryCode)
            .where(
              (airspace) =>
                  airspace.floorFeet == null ||
                  airspace.floorFeet! < appSettings.airspaceCeilingFeet,
            )
            .toList();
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
            title: Text('FluttAir • AIRAC ${data.airac}'),
            actions: [
              IconButton(
                tooltip: 'Settings',
                icon: const Icon(Icons.settings),
                onPressed: () => _openSettings(data),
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
                    title: Text('FluttAir'),
                    subtitle: Text('OpenFlightMaps bundled regions'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.storage),
                    title: const Text('Database'),
                    subtitle: Text(
                      _selectedCountryCode == 'ALL'
                          ? 'Browse airports, airspaces & navaids'
                          : 'Browse $_selectedCountryCode airports, airspaces & navaids',
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      _openDatabase(data);
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.timeline),
                    title: const Text('Recorded flights'),
                    subtitle: Text(
                      _flightRecorder.isRecording
                          ? 'Recording now · ${_flightRecorder.activePointCount} points'
                          : 'View & export your recorded tracks',
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      _openFlights(data);
                    },
                  ),
                  const Divider(),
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
                        if (_showObstacles) {
                          unawaited(_loadObstaclesFor(value));
                        }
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
                    title: const Text('Obstacles'),
                    subtitle: Text(
                      _loadingObstacles
                          ? 'Loading obstacles...'
                          : _showObstacles
                          ? '${_obstacles.length} obstacles (flybrief.app)'
                          : 'Show towers, masts & turbines (flybrief.app)',
                    ),
                    value: _showObstacles,
                    onChanged: _setShowObstacles,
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
                    children: _airportSubmenuItems(civilAirports, data),
                  ),
                  ExpansionTile(
                    leading: const Icon(Icons.airplanemode_active),
                    title: const Text('Heliports'),
                    subtitle: Text('${heliports.length} HELI_CIVIL'),
                    children: _airportSubmenuItems(heliports, data),
                  ),
                  ExpansionTile(
                    leading: const Icon(Icons.public),
                    title: const Text('Others'),
                    subtitle: Text('${otherAirports.length} other aerodromes'),
                    children: _airportSubmenuItems(otherAirports, data),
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
                  if (_showObstacles)
                    MarkerLayer(
                      markers: _obstacles
                          .where((o) => o.position != null)
                          .map(_obstacleMarker)
                          .toList(),
                    ),
                  if (_showAirports)
                    MarkerLayer(
                      markers: visibleAirports
                          .map((airport) => _airportMarker(airport, data))
                          .toList(),
                    ),
                  if (_activeTrack.length >= 2)
                    PolylineLayer(
                      polylines: [
                        Polyline(
                          points: _activeTrack,
                          strokeWidth: 4,
                          color: Colors.red,
                        ),
                      ],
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
                bottom: 12 + bottomInset,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FloatingActionButton.small(
                      heroTag: 'record',
                      tooltip: _flightRecorder.isRecording
                          ? 'Stop recording flight'
                          : 'Record flight',
                      backgroundColor: _flightRecorder.isRecording
                          ? Colors.red
                          : null,
                      foregroundColor: _flightRecorder.isRecording
                          ? Colors.white
                          : null,
                      onPressed: _toggleRecording,
                      child: Icon(
                        _flightRecorder.isRecording
                            ? Icons.stop
                            : Icons.fiber_manual_record,
                      ),
                    ),
                    const SizedBox(height: 8),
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
                  bottom: 12 + bottomInset,
                  child: _TelemetryPanel(location: _currentGpsData!),
                ),
              if (_flightRecorder.isRecording)
                Positioned(
                  top: selectedMapPath == null ? 72 : 12,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Card(
                      color: Colors.red.shade700,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.fiber_manual_record,
                              color: Colors.white,
                              size: 16,
                            ),
                            const SizedBox(width: 8),
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'REC  '
                                  '${_flightRecorder.active!.distanceNm.toStringAsFixed(1)} nm  ·  '
                                  '${_formatRecordingDuration(_flightRecorder.active!.liveDuration)}  ·  '
                                  '${_flightRecorder.activePointCount} pts',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                Text(
                                  _recordingLiveStats(),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Formats an elapsed recording duration as H:MM:SS or M:SS.
  static String _formatRecordingDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    String two(int v) => v.toString().padLeft(2, '0');
    if (h > 0) return '$h:${two(m)}:${two(s)}';
    return '$m:${two(s)}';
  }

  /// Live ground-speed and altitude line for the REC banner, in the user's
  /// configured units.
  String _recordingLiveStats() {
    final data = _currentGpsData;
    final useKnots = appSettings.useKnots;
    final useFeet = appSettings.useFeet;

    String gs;
    final speed = data?.speed;
    if (speed == null) {
      gs = '--';
    } else if (useKnots) {
      gs = '${(speed * 1.94384).round()} kt';
    } else {
      gs = '${(speed * 3.6).round()} km/h';
    }

    String alt;
    final altitude = data?.altitude;
    if (altitude == null) {
      alt = '--';
    } else if (useFeet) {
      alt = '${(altitude * 3.28084).round()} ft';
    } else {
      alt = '${altitude.round()} m';
    }

    return 'GS $gs  ·  ALT $alt';
  }

  Marker _airportMarker(Airport airport, AppData data) {
    return Marker(
      point: airport.position,
      width: 36,
      height: 36,
      child: GestureDetector(
        onTap: () => _showAirportDetail(airport, data),
        child: Tooltip(
          message: '${airport.icao} ${airport.name}',
          child: const Icon(
            Icons.local_airport,
            color: Colors.indigo,
            size: 28,
          ),
        ),
      ),
    );
  }

  List<Widget> _airportSubmenuItems(List<Airport> airports, AppData data) {
    const limit = 100;
    return [
      ...airports
          .take(limit)
          .map((airport) => _airportDrawerTile(airport, data)),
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

  Widget _airportDrawerTile(Airport airport, AppData data) {
    return ListTile(
      dense: true,
      title: Text('${airport.icao}  ${airport.name}'),
      subtitle: Text(airport.type),
      trailing: const Icon(Icons.info_outline, size: 18),
      onTap: () {
        Navigator.pop(context);
        _showAirportDetail(airport, data);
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

  Marker _obstacleMarker(ObstacleItem obstacle) {
    return Marker(
      point: obstacle.position!,
      width: 30,
      height: 30,
      child: GestureDetector(
        onTap: () => _showObstacleDetail(obstacle),
        child: Tooltip(
          message: obstacle.kind.isEmpty ? 'Obstacle' : obstacle.kind,
          child: const Icon(
            Icons.warning_amber_rounded,
            color: Colors.orange,
            size: 24,
            shadows: [Shadow(color: Colors.black54, blurRadius: 2)],
          ),
        ),
      ),
    );
  }

  void _showObstacleDetail(ObstacleItem obstacle) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.warning_amber_rounded, color: Colors.orange),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    obstacle.kind.isEmpty ? 'Obstacle' : obstacle.kind,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const Divider(),
            if (obstacle.height.isNotEmpty)
              _obstacleRow(context, 'Height', obstacle.height),
            if (obstacle.elevation.isNotEmpty)
              _obstacleRow(context, 'Elevation', obstacle.elevation),
            if (obstacle.text.isNotEmpty && obstacle.text != obstacle.kind)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(obstacle.text),
              ),
            if (obstacle.position != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '${obstacle.position!.latitude.toStringAsFixed(4)}, '
                  '${obstacle.position!.longitude.toStringAsFixed(4)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _obstacleRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(label, style: Theme.of(context).textTheme.labelLarge),
          ),
          Expanded(child: Text(value)),
        ],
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

  Future<void> _openSettings(AppData data) async {
    final options = <MapCountryOption>[
      const MapCountryOption('ALL', 'All countries'),
      for (final country in data.countries)
        MapCountryOption(country.code, '${country.code} - ${country.name}'),
    ];
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => SettingsPage(
          settings: appSettings,
          mapOptions: options,
          weatherService: _weatherService,
          notamService: _notamService,
          aboutStats: _aboutStatsFor(data),
          onClearRecordedFlights: _flightRecorder.clear,
          onClearFlightData: () async {
            final prefs = await SharedPreferences.getInstance();
            await prefs.remove('map_center_latitude');
            await prefs.remove('map_center_longitude');
            await prefs.remove('map_zoom');
            await prefs.remove('selected_country_code');
          },
        ),
      ),
    );
    // Settings may have changed units, refresh rate, or the airspace filter.
    if (mounted) setState(() {});
  }

  Future<void> _openDatabase(AppData data, {String? countryCode}) async {
    final code = countryCode ?? _selectedCountryCode;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => DatabaseScreen(
          data: data,
          initialCountryCode: code,
          weatherService: _weatherService,
          notamService: _notamService,
          onShowOnMap: (position) {
            Navigator.of(context).popUntil((route) => route.isFirst);
            _moveMap(position, 10);
          },
        ),
      ),
    );
  }

  Future<void> _openFlights(AppData data) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => FlightsScreen(
          recorder: _flightRecorder,
          mapPathResolver: (near) => data.mapPathFor(_selectedCountryCode),
        ),
      ),
    );
  }

  Future<void> _toggleRecording() async {
    if (_flightRecorder.isRecording) {
      _recordingTicker?.cancel();
      _recordingTicker = null;
      final saved = await _flightRecorder.stop();
      if (!mounted) return;
      setState(() => _activeTrack = const []);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved == null
                ? 'Recording discarded (not enough track points)'
                : 'Flight saved: ${saved.distanceNm.toStringAsFixed(1)} nm, '
                      '${saved.track.length} points',
          ),
        ),
      );
    } else {
      // Ensure the GPS stream is running so points come in.
      if (!_gpsTracking) {
        await _fetchAndFocusGps();
      }
      _flightRecorder.start();
      // Refresh the live readout once a second even between GPS fixes.
      _recordingTicker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _flightRecorder.isRecording) setState(() {});
      });
      if (!mounted) return;
      setState(() => _activeTrack = const []);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Recording flight...')));
    }
  }

  void _showAirportDetail(Airport airport, AppData data) {
    final country = data.countries.firstWhere(
      (c) => c.code == airport.countryCode,
      orElse: () => Country(id: -1, code: airport.countryCode, name: ''),
    );
    final slug = flybriefSlugFor(
      icaoRegion: airport.countryCode,
      countryName: country.name,
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _AirportDetailSheet(
        airport: airport,
        countrySlug: slug,
        weatherService: _weatherService,
        notamService: _notamService,
        onCenter: () {
          Navigator.pop(context);
          _moveMap(airport.position, 10);
        },
      ),
    );
  }

  AboutStats _aboutStatsFor(AppData data) => AboutStats(
    airac: data.airac,
    countries: data.countries.length,
    airports: data.airports.length,
    navaids: data.navaids.length,
    airspaces: data.airspaces.length,
    rasterCharts: data.mapPathByCountry.length,
  );

  void _showSummary(BuildContext context, AppData data) {
    showFluttairAbout(context, _aboutStatsFor(data));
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
    final useFeet = appSettings.useFeet;
    final useKnots = appSettings.useKnots;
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
              value: _altitude(location.altitude, useFeet),
              suffix: useFeet ? 'ft' : 'm',
            ),
            _TelemetryValue(
              label: 'GS',
              value: _speed(location.speed, useKnots),
              suffix: useKnots ? 'kt' : 'km/h',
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

  static String _altitude(double? meters, bool useFeet) {
    if (meters == null) return '---';
    return useFeet
        ? (meters * 3.28084).round().toString()
        : meters.round().toString();
  }

  static String _speed(double? metersPerSecond, bool useKnots) {
    if (metersPerSecond == null) return '---';
    return useKnots
        ? (metersPerSecond * 1.94384).round().toString()
        : (metersPerSecond * 3.6).round().toString();
  }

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
  final double? floorFeet;

  Airspace({
    required this.countryCode,
    required this.name,
    required this.category,
    required this.points,
    required this.floorFeet,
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
      floorFeet: _limitToFeet(map['floor'], map['floorUnit']),
    );
  }

  /// Converts an airspace floor value + unit to feet. FL is x100; metres are
  /// converted; feet pass through. Returns null when unparseable.
  static double? _limitToFeet(Object? value, Object? unit) {
    final raw = value?.toString().trim() ?? '';
    if (raw.isEmpty) return null;
    final number = double.tryParse(raw);
    if (number == null) return null;
    switch ((unit ?? '').toString().toUpperCase()) {
      case 'FL':
        return number * 100.0;
      case 'M':
      case 'MTR':
      case 'METER':
        return number * 3.28084;
      default:
        return number; // FT or unknown → treat as feet
    }
  }
}

/// Bottom sheet showing METAR/TAF (notac.aero) and NOTAMs/obstacles
/// (flybrief.app) for a single airport. Loads cached data immediately and
/// fetches fresh data on demand.
class _AirportDetailSheet extends StatefulWidget {
  final Airport airport;
  final String? countrySlug;
  final WeatherService weatherService;
  final NotamService notamService;
  final VoidCallback onCenter;

  const _AirportDetailSheet({
    required this.airport,
    required this.countrySlug,
    required this.weatherService,
    required this.notamService,
    required this.onCenter,
  });

  @override
  State<_AirportDetailSheet> createState() => _AirportDetailSheetState();
}

class _AirportDetailSheetState extends State<_AirportDetailSheet> {
  AirportWeather? _weather;
  String? _weatherError;
  bool _weatherLoading = false;

  CountryBriefing? _briefing;
  String? _notamError;
  bool _notamLoading = false;

  @override
  void initState() {
    super.initState();
    _loadCached();
  }

  Future<void> _loadCached() async {
    final weather = await widget.weatherService.cached(widget.airport.icao);
    CountryBriefing? briefing;
    if (widget.countrySlug != null) {
      briefing = await widget.notamService.cached(widget.countrySlug!);
    }
    if (!mounted) return;
    setState(() {
      _weather = weather;
      _briefing = briefing;
    });
    // Auto-fetch on first open if nothing is cached yet.
    if (weather == null) _refreshWeather();
    if (briefing == null && widget.countrySlug != null) _refreshNotams();
  }

  Future<void> _refreshWeather() async {
    setState(() {
      _weatherLoading = true;
      _weatherError = null;
    });
    try {
      final weather = await widget.weatherService.fetch(
        widget.airport.icao,
        appSettings.notacToken,
      );
      if (!mounted) return;
      setState(() => _weather = weather);
    } catch (error) {
      if (!mounted) return;
      setState(() => _weatherError = error.toString());
    } finally {
      if (mounted) setState(() => _weatherLoading = false);
    }
  }

  Future<void> _refreshNotams() async {
    if (widget.countrySlug == null) return;
    setState(() {
      _notamLoading = true;
      _notamError = null;
    });
    try {
      final briefing = await widget.notamService.fetch(widget.countrySlug!);
      if (!mounted) return;
      setState(() => _briefing = briefing);
    } catch (error) {
      if (!mounted) return;
      setState(() => _notamError = error.toString());
    } finally {
      if (mounted) setState(() => _notamLoading = false);
    }
  }

  List<NotamItem> get _airportNotams {
    final briefing = _briefing;
    if (briefing == null) return const [];
    final matches = briefing.notams
        .where((n) => n.matchesIcao(widget.airport.icao))
        .toList();
    matches.sort((a, b) {
      if (a.highPriority != b.highPriority) return a.highPriority ? -1 : 1;
      return 0;
    });
    return matches;
  }

  /// NOTAMs for the country/FIR that are NOT specific to this airport. flybrief
  /// files most NOTAMs against the FIR code, so these still matter for a flight.
  List<NotamItem> get _countryNotams {
    final briefing = _briefing;
    if (briefing == null) return const [];
    final specific = _airportNotams.map((n) => n.id).toSet();
    final rest = briefing.notams
        .where((n) => n.active && !specific.contains(n.id))
        .toList();
    rest.sort((a, b) {
      if (a.highPriority != b.highPriority) return a.highPriority ? -1 : 1;
      return 0;
    });
    return rest;
  }

  @override
  Widget build(BuildContext context) {
    final airport = widget.airport;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, controller) {
        return ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${airport.icao}  ${airport.name}',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        airport.type,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Center on map',
                  icon: const Icon(Icons.my_location),
                  onPressed: widget.onCenter,
                ),
              ],
            ),
            const Divider(),
            _weatherSection(context),
            const SizedBox(height: 12),
            _notamSection(context),
          ],
        );
      },
    );
  }

  Widget _sectionHeader(
    String title, {
    VoidCallback? onRefresh,
    bool busy = false,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
        if (busy)
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else if (onRefresh != null)
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: onRefresh,
          ),
      ],
    );
  }

  Widget _weatherSection(BuildContext context) {
    final weather = _weather;
    final metar = weather?.metar;
    final taf = weather?.taf;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(
          'Weather',
          busy: _weatherLoading,
          onRefresh: _weatherLoading ? null : _refreshWeather,
        ),
        if (_weatherError != null)
          _errorText(_weatherError!)
        else if (metar == null && taf == null && !_weatherLoading)
          const Text('No weather available for this station.')
        else ...[
          if (metar != null) ...[
            Row(
              children: [
                _flightCategoryChip(metar.flightCategory),
                const SizedBox(width: 8),
                if (metar.ageMinutes != null)
                  Text(
                    '${metar.ageMinutes} min old',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
            const SizedBox(height: 4),
            _monospace(metar.raw),
          ],
          if (taf != null) ...[
            const SizedBox(height: 8),
            Text('TAF', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 4),
            _monospace(taf.raw),
          ],
          if (weather != null && (metar != null || taf != null)) ...[
            const SizedBox(height: 6),
            Text(
              'Source: ${weather.source}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ],
    );
  }

  Widget _notamSection(BuildContext context) {
    if (widget.countrySlug == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader('NOTAMs & obstacles'),
          const Text('No flybrief.app coverage for this country.'),
        ],
      );
    }
    final notams = _airportNotams;
    final countryNotams = _countryNotams;
    final obstacles = _briefing?.obstacles ?? const <ObstacleItem>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(
          'NOTAMs',
          busy: _notamLoading,
          onRefresh: _notamLoading ? null : _refreshNotams,
        ),
        if (_notamError != null)
          _errorText(_notamError!)
        else if (notams.isEmpty && countryNotams.isEmpty && !_notamLoading)
          Text('No active NOTAMs for ${widget.airport.icao}.')
        else ...[
          if (notams.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: Text(
                '${widget.airport.icao} specific',
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            ...notams.map(_notamCard),
          ],
          if (countryNotams.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 2),
              child: Text(
                'Country / FIR-wide (${countryNotams.length})',
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            ...countryNotams.map(_notamCard),
          ],
        ],
        const SizedBox(height: 12),
        Text(
          'Obstacles (country-wide): ${obstacles.length}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _notamCard(NotamItem notam) {
    final limits = [
      if (notam.lowerLimit.isNotEmpty) notam.lowerLimit,
      if (notam.upperLimit.isNotEmpty) notam.upperLimit,
    ].join(' – ');
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (notam.highPriority)
                  const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: Icon(
                      Icons.priority_high,
                      size: 16,
                      color: Colors.red,
                    ),
                  ),
                Expanded(
                  child: Text(
                    notam.id,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                if (limits.isNotEmpty)
                  Text(limits, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: 4),
            Text(notam.text),
          ],
        ),
      ),
    );
  }

  Widget _flightCategoryChip(String? category) {
    final cat = (category ?? '').toUpperCase();
    Color color;
    switch (cat) {
      case 'VFR':
        color = Colors.green;
        break;
      case 'MVFR':
        color = Colors.blue;
        break;
      case 'IFR':
        color = Colors.red;
        break;
      case 'LIFR':
        color = Colors.purple;
        break;
      default:
        color = Colors.grey;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        cat.isEmpty ? 'N/A' : cat,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _monospace(String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
      ),
      child: SelectableText(
        text,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
      ),
    );
  }

  Widget _errorText(String message) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        message,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}

/// Per-country database browser matching demo/db1.png: a screen titled with the
/// country name, three tabs (Airports / Airspaces / Navaids), each with a search
/// box and a tappable list. Airports open the weather/NOTAM detail sheet;
/// airspaces and navaids open a small info sheet with "Show on map".
class DatabaseScreen extends StatefulWidget {
  final AppData data;
  final String initialCountryCode;
  final WeatherService weatherService;
  final NotamService notamService;
  final void Function(LatLng position) onShowOnMap;

  const DatabaseScreen({
    super.key,
    required this.data,
    required this.initialCountryCode,
    required this.weatherService,
    required this.notamService,
    required this.onShowOnMap,
  });

  @override
  State<DatabaseScreen> createState() => _DatabaseScreenState();
}

class _DatabaseScreenState extends State<DatabaseScreen> {
  late String _countryCode;
  final _searchControllers = List.generate(3, (_) => TextEditingController());
  final _queries = List.filled(3, '');

  @override
  void initState() {
    super.initState();
    _countryCode = widget.initialCountryCode;
    for (var i = 0; i < _searchControllers.length; i++) {
      final index = i;
      _searchControllers[i].addListener(() {
        setState(() => _queries[index] = _searchControllers[index].text.trim());
      });
    }
  }

  @override
  void dispose() {
    for (final controller in _searchControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  String get _title {
    if (_countryCode == 'ALL') return 'All countries';
    final country = widget.data.countries.firstWhere(
      (c) => c.code == _countryCode,
      orElse: () => Country(id: -1, code: _countryCode, name: _countryCode),
    );
    return country.name.isEmpty ? _countryCode : country.name;
  }

  Future<void> _pickCountry() async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          maxChildSize: 0.95,
          builder: (context, controller) => ListView(
            controller: controller,
            children: [
              ListTile(
                title: const Text('All countries'),
                trailing: _countryCode == 'ALL'
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, 'ALL'),
              ),
              for (final country in widget.data.countries)
                ListTile(
                  title: Text('${country.code} - ${country.name}'),
                  trailing: country.code == _countryCode
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(context, country.code),
                ),
            ],
          ),
        );
      },
    );
    if (selected != null && selected != _countryCode) {
      setState(() => _countryCode = selected);
    }
  }

  void _showAirportDetail(Airport airport) {
    final country = widget.data.countries.firstWhere(
      (c) => c.code == airport.countryCode,
      orElse: () => Country(id: -1, code: airport.countryCode, name: ''),
    );
    final slug = flybriefSlugFor(
      icaoRegion: airport.countryCode,
      countryName: country.name,
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _AirportDetailSheet(
        airport: airport,
        countrySlug: slug,
        weatherService: widget.weatherService,
        notamService: widget.notamService,
        onCenter: () {
          Navigator.pop(context);
          widget.onShowOnMap(airport.position);
        },
      ),
    );
  }

  void _showSimpleDetail({
    required String title,
    required String subtitle,
    required List<Widget> rows,
    LatLng? position,
  }) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            if (subtitle.isNotEmpty)
              Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
            const Divider(),
            ...rows,
            if (position != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  icon: const Icon(Icons.map),
                  label: const Text('Show on map'),
                  onPressed: () {
                    Navigator.pop(context);
                    widget.onShowOnMap(position);
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(label, style: Theme.of(context).textTheme.labelLarge),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_title),
          actions: [
            IconButton(
              tooltip: 'Change country',
              icon: const Icon(Icons.public),
              onPressed: _pickCountry,
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Airports'),
              Tab(text: 'Airspaces'),
              Tab(text: 'Navaids'),
            ],
          ),
        ),
        body: TabBarView(
          children: [_airportsTab(), _airspacesTab(), _navaidsTab()],
        ),
      ),
    );
  }

  Widget _searchField(int index, String hint) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: TextField(
        controller: _searchControllers[index],
        decoration: InputDecoration(
          hintText: hint,
          prefixIcon: const Icon(Icons.search),
          suffixIcon: _queries[index].isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: _searchControllers[index].clear,
                ),
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _emptyHint(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(message, textAlign: TextAlign.center),
      ),
    );
  }

  Widget _airportsTab() {
    final query = _queries[0].toLowerCase();
    final airports = widget.data.airportsFor(_countryCode).where((a) {
      if (query.isEmpty) return true;
      return a.icao.toLowerCase().contains(query) ||
          a.name.toLowerCase().contains(query) ||
          a.type.toLowerCase().contains(query);
    }).toList()..sort((a, b) => a.icao.compareTo(b.icao));
    return Column(
      children: [
        _searchField(0, 'Search airports'),
        Expanded(
          child: airports.isEmpty
              ? _emptyHint('No airports found')
              : ListView.builder(
                  itemCount: airports.length,
                  itemBuilder: (context, i) {
                    final airport = airports[i];
                    return ListTile(
                      title: Text(
                        airport.icao,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      subtitle: Text(airport.name),
                      onTap: () => _showAirportDetail(airport),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _airspacesTab() {
    final query = _queries[1].toLowerCase();
    final airspaces = widget.data.airspacesFor(_countryCode).where((a) {
      if (query.isEmpty) return true;
      return a.name.toLowerCase().contains(query) ||
          a.category.toLowerCase().contains(query);
    }).toList()..sort((a, b) => a.name.compareTo(b.name));
    return Column(
      children: [
        _searchField(1, 'Search airspaces'),
        Expanded(
          child: airspaces.isEmpty
              ? _emptyHint('No airspaces found')
              : ListView.builder(
                  itemCount: airspaces.length,
                  itemBuilder: (context, i) {
                    final airspace = airspaces[i];
                    final floor = airspace.floorFeet == null
                        ? null
                        : '${airspace.floorFeet!.round()} ft';
                    return ListTile(
                      leading: Icon(Icons.layers, color: airspace.color),
                      title: Text(airspace.name),
                      subtitle: Text(
                        floor == null
                            ? airspace.category
                            : '${airspace.category} · floor $floor',
                      ),
                      onTap: () {
                        final center = airspace.points.isEmpty
                            ? null
                            : airspace.points.first;
                        _showSimpleDetail(
                          title: airspace.name,
                          subtitle: airspace.category,
                          rows: [
                            if (airspace.floorFeet != null)
                              _detailRow(
                                'Floor',
                                '${airspace.floorFeet!.round()} ft',
                              ),
                            _detailRow(
                              'Points',
                              airspace.points.length.toString(),
                            ),
                          ],
                          position: center,
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _navaidsTab() {
    final query = _queries[2].toLowerCase();
    final navaids = widget.data.navaidsFor(_countryCode).where((n) {
      if (query.isEmpty) return true;
      return n.callsign.toLowerCase().contains(query) ||
          n.name.toLowerCase().contains(query);
    }).toList()..sort((a, b) => a.callsign.compareTo(b.callsign));
    return Column(
      children: [
        _searchField(2, 'Search navaids'),
        Expanded(
          child: navaids.isEmpty
              ? _emptyHint('No navaids found')
              : ListView.builder(
                  itemCount: navaids.length,
                  itemBuilder: (context, i) {
                    final navaid = navaids[i];
                    return ListTile(
                      leading: const Icon(
                        Icons.assistant_photo,
                        color: Colors.deepPurple,
                      ),
                      title: Text(
                        navaid.callsign,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      subtitle: Text(navaid.name),
                      onTap: () => _showSimpleDetail(
                        title: navaid.callsign,
                        subtitle: navaid.name,
                        rows: [
                          _detailRow(
                            'Position',
                            '${navaid.position.latitude.toStringAsFixed(4)}, '
                                '${navaid.position.longitude.toStringAsFixed(4)}',
                          ),
                        ],
                        position: navaid.position,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
