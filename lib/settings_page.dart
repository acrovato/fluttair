import 'package:flutter/material.dart';

import 'app_settings.dart';
import 'aviation_services.dart';

/// Option shown in the "Default map" picker.
class MapCountryOption {
  final String code;
  final String label;
  const MapCountryOption(this.code, this.label);
}

/// Loaded-data statistics shown in the shared About dialog.
class AboutStats {
  final int airac;
  final int countries;
  final int airports;
  final int navaids;
  final int airspaces;
  final int rasterCharts;

  const AboutStats({
    required this.airac,
    required this.countries,
    required this.airports,
    required this.navaids,
    required this.airspaces,
    required this.rasterCharts,
  });
}

/// Single source of truth for the About dialog, shared by the map screen's
/// info button and the Settings page's About row.
void showFluttairAbout(BuildContext context, AboutStats stats) {
  showAboutDialog(
    context: context,
    applicationName: 'FluttAir',
    applicationVersion: '0.1.2',
    children: [
      const Text('FluttAir is a free VFR navigation app.'),
      const SizedBox(height: 12),
      Text('AIRAC: ${stats.airac}'),
      Text('Countries: ${stats.countries}'),
      Text('Airports: ${stats.airports}'),
      Text('Navaids: ${stats.navaids}'),
      Text('Airspaces: ${stats.airspaces}'),
      Text('Downloaded raster charts: ${stats.rasterCharts}'),
      const SizedBox(height: 12),
      const Text(
        'Navigation data: OpenFlightMaps OFMX (bundled).\n'
        'Weather (METAR/TAF): notac.aero, with aviationweather.gov fallback.\n'
        'NOTAMs & obstacles: flybrief.app.\n\n'
        'Raster charts are downloaded on demand per country.',
      ),
    ],
  );
}

/// Full-screen Settings page laid out to match demo/settings1.png:
/// General / Map / User data / About, plus a notac.aero weather token field.
class SettingsPage extends StatefulWidget {
  final AppSettings settings;
  final List<MapCountryOption> mapOptions;
  final WeatherService weatherService;
  final NotamService notamService;
  final AboutStats aboutStats;
  final Future<void> Function() onClearFlightData;
  final Future<void> Function()? onClearRecordedFlights;

  const SettingsPage({
    super.key,
    required this.settings,
    required this.mapOptions,
    required this.weatherService,
    required this.notamService,
    required this.aboutStats,
    required this.onClearFlightData,
    this.onClearRecordedFlights,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppSettings get _s => widget.settings;

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 16, top: 20, bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  String _labelForMap(String code) {
    for (final option in widget.mapOptions) {
      if (option.code == code) return option.label;
    }
    return code == 'ALL' ? 'All countries' : code;
  }

  Future<void> _pickDefaultMap() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) {
        return SimpleDialog(
          title: const Text('Set default map'),
          children: [
            for (final option in widget.mapOptions)
              ListTile(
                title: Text(option.label),
                trailing: option.code == _s.defaultMapCountry
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, option.code),
              ),
          ],
        );
      },
    );
    if (selected != null) await _s.setDefaultMapCountry(selected);
  }

  Future<T?> _pickFromList<T>({
    required String title,
    required List<T> options,
    required T current,
    required String Function(T) label,
  }) {
    return showDialog<T>(
      context: context,
      builder: (context) {
        return SimpleDialog(
          title: Text(title),
          children: [
            for (final option in options)
              ListTile(
                title: Text(label(option)),
                trailing: option == current ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(context, option),
              ),
          ],
        );
      },
    );
  }

  Widget _dropdownTile<T>({
    required String title,
    required T value,
    required String display,
    required VoidCallback onTap,
  }) {
    return ListTile(
      title: Text(title),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(display, style: Theme.of(context).textTheme.titleMedium),
          const Icon(Icons.arrow_drop_down),
        ],
      ),
      onTap: onTap,
    );
  }

  Future<void> _confirmClear({
    required String type,
    required String description,
    required Future<void> Function() action,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Clear $type data?'),
        content: Text(description),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await action();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${_capitalize(type)} data cleared')),
    );
  }

  String _capitalize(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  Future<void> _editNotacToken() async {
    final controller = TextEditingController(text: _s.notacToken);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('notac.aero weather token'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Required to load METAR/TAF from notac.aero. Format: lb_ '
              'followed by 40 hex characters. Stored on this device only.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Bearer token',
                hintText: 'lb_...',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result != null) {
      await _s.setNotacToken(result);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: AnimatedBuilder(
        animation: _s,
        builder: (context, _) {
          final tokenSet = _s.notacToken.isNotEmpty;
          return ListView(
            children: [
              _sectionTitle('General'),
              SwitchListTile(
                title: const Text('Dark mode'),
                value: _s.darkMode,
                onChanged: _s.setDarkMode,
              ),

              _sectionTitle('Map'),
              ListTile(
                title: const Text('Default map'),
                subtitle: Text(_labelForMap(_s.defaultMapCountry)),
                onTap: _pickDefaultMap,
              ),
              _dropdownTile(
                title: 'Display airspace layers below FL',
                value: _s.airspaceBelowFl,
                display: _s.airspaceBelowFl.toString().padLeft(3, '0'),
                onTap: () async {
                  final v = await _pickFromList<int>(
                    title: 'Display airspace layers below FL',
                    options: AppSettings.airspaceFlOptions,
                    current: _s.airspaceBelowFl,
                    label: (fl) => fl.toString().padLeft(3, '0'),
                  );
                  if (v != null) await _s.setAirspaceBelowFl(v);
                },
              ),
              _dropdownTile(
                title: 'Position refresh rate (second)',
                value: _s.gpsRefreshRate,
                display: _s.gpsRefreshRate.toString(),
                onTap: () async {
                  final v = await _pickFromList<int>(
                    title: 'Position refresh rate (second)',
                    options: AppSettings.gpsRefreshRateOptions,
                    current: _s.gpsRefreshRate,
                    label: (r) => r.toString(),
                  );
                  if (v != null) await _s.setGpsRefreshRate(v);
                },
              ),
              _dropdownTile(
                title: 'Speed unit',
                value: _s.speedUnit,
                display: _s.speedUnit,
                onTap: () async {
                  final v = await _pickFromList<String>(
                    title: 'Speed unit',
                    options: AppSettings.speedUnitOptions,
                    current: _s.speedUnit,
                    label: (u) => u,
                  );
                  if (v != null) await _s.setSpeedUnit(v);
                },
              ),
              _dropdownTile(
                title: 'Altitude unit',
                value: _s.altitudeUnit,
                display: _s.altitudeUnit,
                onTap: () async {
                  final v = await _pickFromList<String>(
                    title: 'Altitude unit',
                    options: AppSettings.altitudeUnitOptions,
                    current: _s.altitudeUnit,
                    label: (u) => u,
                  );
                  if (v != null) await _s.setAltitudeUnit(v);
                },
              ),

              _sectionTitle('Weather & NOTAM'),
              ListTile(
                leading: Icon(
                  tokenSet ? Icons.key : Icons.key_off,
                  color: tokenSet
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.error,
                ),
                title: const Text('notac.aero weather token'),
                subtitle: Text(
                  tokenSet
                      ? 'Token set — METAR/TAF from notac.aero'
                      : 'Optional — without it, weather falls back to '
                            'aviationweather.gov (no token needed)',
                ),
                onTap: _editNotacToken,
              ),
              const ListTile(
                leading: Icon(Icons.public),
                title: Text('NOTAMs & obstacles'),
                subtitle: Text(
                  'flybrief.app per-country data — no token needed. '
                  'Tap an airport on the map to view.',
                ),
              ),

              _sectionTitle('User data'),
              ListTile(
                title: const Text('Clear flight data'),
                onTap: () => _confirmClear(
                  type: 'flight',
                  description:
                      'This removes your saved map position and country '
                      'selection from this device.',
                  action: widget.onClearFlightData,
                ),
              ),
              ListTile(
                title: const Text('Clear weather data'),
                onTap: () => _confirmClear(
                  type: 'weather',
                  description:
                      'This removes all cached METAR/TAF data from this device.',
                  action: widget.weatherService.clear,
                ),
              ),
              ListTile(
                title: const Text('Clear NOTAM data'),
                onTap: () => _confirmClear(
                  type: 'NOTAM',
                  description:
                      'This removes all cached NOTAM and obstacle data from '
                      'this device.',
                  action: widget.notamService.clear,
                ),
              ),
              if (widget.onClearRecordedFlights != null)
                ListTile(
                  title: const Text('Clear recorded flights'),
                  onTap: () => _confirmClear(
                    type: 'recorded flight',
                    description:
                        'This permanently deletes all recorded flight tracks '
                        'from this device.',
                    action: widget.onClearRecordedFlights!,
                  ),
                ),

              _sectionTitle('About'),
              ListTile(
                title: const Text('FluttAir'),
                onTap: () => showFluttairAbout(context, widget.aboutStats),
              ),
              const SizedBox(height: 24),
            ],
          );
        },
      ),
    );
  }
}
