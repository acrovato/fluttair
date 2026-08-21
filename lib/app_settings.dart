import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// App-wide user preferences backed by SharedPreferences.
///
/// A [ChangeNotifier] so the root app can rebuild (e.g. for Dark mode) and the
/// map screen can react to unit/refresh/airspace changes when it returns from
/// the Settings page.
class AppSettings extends ChangeNotifier {
  static const _kDarkMode = 'dark_mode';
  static const _kDefaultMap = 'default_map_country';
  static const _kAirspaceBelowFl = 'airspace_below_fl';
  static const _kGpsRefreshRate = 'gps_refresh_rate';
  static const _kSpeedUnit = 'speed_unit';
  static const _kAltitudeUnit = 'altitude_unit';
  static const _kNotacToken = 'notac_token';

  /// Flight-level ceilings offered by the "Display airspace layers below FL"
  /// dropdown (matches the demo: 010..095 then 100).
  static final List<int> airspaceFlOptions = [
    for (int fl = 10; fl <= 95; fl += 5) fl,
    100,
  ];
  static const List<int> gpsRefreshRateOptions = [1, 5, 10, 20, 30, 60];
  static const List<String> speedUnitOptions = ['kts', 'km/h'];
  static const List<String> altitudeUnitOptions = ['ft', 'm'];

  bool _darkMode = false;
  String _defaultMapCountry = 'ALL';
  int _airspaceBelowFl = 100;
  int _gpsRefreshRate = 5;
  String _speedUnit = 'kts';
  String _altitudeUnit = 'ft';
  String _notacToken = '';

  bool get darkMode => _darkMode;
  String get defaultMapCountry => _defaultMapCountry;
  int get airspaceBelowFl => _airspaceBelowFl;
  int get gpsRefreshRate => _gpsRefreshRate;
  String get speedUnit => _speedUnit;
  String get altitudeUnit => _altitudeUnit;
  String get notacToken => _notacToken;

  ThemeMode get themeMode => _darkMode ? ThemeMode.dark : ThemeMode.light;

  bool get useKnots => _speedUnit == 'kts';
  bool get useFeet => _altitudeUnit == 'ft';

  /// Airspace ceiling filter expressed in feet (FL x 100).
  double get airspaceCeilingFeet => _airspaceBelowFl * 100.0;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _darkMode = prefs.getBool(_kDarkMode) ?? false;
    _defaultMapCountry = prefs.getString(_kDefaultMap) ?? 'ALL';
    _airspaceBelowFl = prefs.getInt(_kAirspaceBelowFl) ?? 100;
    _gpsRefreshRate = prefs.getInt(_kGpsRefreshRate) ?? 5;
    _speedUnit = prefs.getString(_kSpeedUnit) ?? 'kts';
    _altitudeUnit = prefs.getString(_kAltitudeUnit) ?? 'ft';
    _notacToken = prefs.getString(_kNotacToken) ?? '';
    notifyListeners();
  }

  Future<void> setDarkMode(bool value) async {
    _darkMode = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDarkMode, value);
  }

  Future<void> setDefaultMapCountry(String value) async {
    _defaultMapCountry = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDefaultMap, value);
  }

  Future<void> setAirspaceBelowFl(int value) async {
    _airspaceBelowFl = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kAirspaceBelowFl, value);
  }

  Future<void> setGpsRefreshRate(int value) async {
    _gpsRefreshRate = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kGpsRefreshRate, value);
  }

  Future<void> setSpeedUnit(String value) async {
    _speedUnit = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSpeedUnit, value);
  }

  Future<void> setAltitudeUnit(String value) async {
    _altitudeUnit = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kAltitudeUnit, value);
  }

  Future<void> setNotacToken(String value) async {
    _notacToken = value.trim();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kNotacToken, _notacToken);
  }
}
