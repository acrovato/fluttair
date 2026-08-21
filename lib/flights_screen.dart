import 'package:community_charts_flutter/community_charts_flutter.dart'
    as charts;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_mbtiles/flutter_map_mbtiles.dart';
import 'package:latlong2/latlong.dart';

import 'flight_recorder.dart';

/// Screen listing saved flight recordings.
class FlightsScreen extends StatefulWidget {
  final FlightRecorder recorder;

  /// Resolves the mbtiles raster path to show under a recording's track, given
  /// the track's first point (may return null when no chart is downloaded).
  final String? Function(LatLng? near) mapPathResolver;

  const FlightsScreen({
    super.key,
    required this.recorder,
    required this.mapPathResolver,
  });

  @override
  State<FlightsScreen> createState() => _FlightsScreenState();
}

class _FlightsScreenState extends State<FlightsScreen> {
  late Future<List<FlightRecording>> _future;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _future = widget.recorder.list();
  }

  Future<void> _refresh() async {
    setState(_reload);
    await _future;
  }

  Future<void> _delete(FlightRecording recording) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete recording?'),
        content: Text('Delete "${recording.name}"? This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.recorder.delete(recording.id);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Recorded flights')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: FutureBuilder<List<FlightRecording>>(
          future: _future,
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final recordings = snapshot.data!;
            if (recordings.isEmpty) {
              return ListView(
                children: const [
                  SizedBox(height: 120),
                  Icon(Icons.timeline, size: 64, color: Colors.grey),
                  SizedBox(height: 16),
                  Center(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 32),
                      child: Text(
                        'No recorded flights yet.\n\n'
                        'Tap the record button on the map to capture your GPS '
                        'track, then stop to save it here.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ],
              );
            }
            return ListView.builder(
              itemCount: recordings.length,
              itemBuilder: (context, i) {
                final recording = recordings[i];
                return Card(
                  margin: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: ListTile(
                    leading: const Icon(Icons.flight),
                    title: Text(recording.name),
                    subtitle: Text(
                      '${recording.distanceNm.toStringAsFixed(1)} nm · '
                      '${_formatDuration(recording.duration)} · '
                      '${recording.track.length} pts',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _delete(recording),
                    ),
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (context) => FlightDetailScreen(
                            recording: recording,
                            recorder: widget.recorder,
                            mapPath: widget.mapPathResolver(
                              recording.firstPoint,
                            ),
                          ),
                        ),
                      );
                      await _refresh();
                    },
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

String _formatDuration(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  if (h > 0) return '${h}h ${m}m';
  return '${m}m';
}

/// Detail view for a single recording: track on the map plus an altitude
/// profile and a GPX export action.
class FlightDetailScreen extends StatefulWidget {
  final FlightRecording recording;
  final FlightRecorder recorder;
  final String? mapPath;

  const FlightDetailScreen({
    super.key,
    required this.recording,
    required this.recorder,
    required this.mapPath,
  });

  @override
  State<FlightDetailScreen> createState() => _FlightDetailScreenState();
}

class _FlightDetailScreenState extends State<FlightDetailScreen> {
  final _mapController = MapController();

  FlightRecording get _r => widget.recording;

  List<LatLng> get _trackPoints => _r.track.map((t) => t.latLng).toList();

  LatLng get _center {
    final points = _trackPoints;
    if (points.isEmpty) return const LatLng(50.85, 4.35);
    final lat =
        points.map((p) => p.latitude).reduce((a, b) => a + b) / points.length;
    final lng =
        points.map((p) => p.longitude).reduce((a, b) => a + b) / points.length;
    return LatLng(lat, lng);
  }

  Future<void> _exportGpx() async {
    try {
      final path = await widget.recorder.exportGpx(_r);
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('GPX exported'),
          content: SelectableText('Saved to:\n$path'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('GPX export failed: $error')));
    }
  }

  Future<void> _rename() async {
    final controller = TextEditingController(text: _r.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename flight'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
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
    if (name != null && name.isNotEmpty) {
      await widget.recorder.rename(_r, name);
      if (mounted) setState(() {});
    }
  }

  List<charts.Series<_AltSample, double>> _altitudeSeries() {
    const distance = Distance();
    final samples = <_AltSample>[];
    double cumulativeNm = 0;
    for (var i = 0; i < _r.track.length; i++) {
      if (i > 0) {
        cumulativeNm +=
            distance.as(
              LengthUnit.Meter,
              _r.track[i - 1].latLng,
              _r.track[i].latLng,
            ) /
            1852.0;
      }
      final altM = _r.track[i].altitudeMeters;
      if (altM == null) continue;
      samples.add(_AltSample(cumulativeNm, (altM * 3.28084).round()));
    }
    return [
      charts.Series<_AltSample, double>(
        id: 'altitude',
        domainFn: (s, _) => s.distanceNm,
        measureFn: (s, _) => s.altitudeFt,
        colorFn: (_, i) => charts.MaterialPalette.blue.shadeDefault,
        data: samples,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final hasAltitude = _r.track.any((t) => t.altitudeMeters != null);
    final maxAlt = _r.maxAltitudeMeters;
    return Scaffold(
      appBar: AppBar(
        title: Text(_r.name),
        actions: [
          IconButton(
            tooltip: 'Rename',
            icon: const Icon(Icons.edit),
            onPressed: _rename,
          ),
          IconButton(
            tooltip: 'Export GPX',
            icon: const Icon(Icons.ios_share),
            onPressed: _exportGpx,
          ),
        ],
      ),
      body: Column(
        children: [
          ListTile(
            title: Text(
              '${_r.distanceNm.toStringAsFixed(1)} nm · '
              '${_formatDuration(_r.duration)}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(
              'Points: ${_r.track.length}'
              '${maxAlt != null ? ' · Max alt: ${(maxAlt * 3.28084).round()} ft' : ''}',
            ),
          ),
          Expanded(
            flex: 3,
            child: _trackPoints.isEmpty
                ? const Center(child: Text('No track points'))
                : FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: _center,
                      initialZoom: 9,
                      minZoom: 4,
                      maxZoom: 12,
                    ),
                    children: [
                      if (widget.mapPath != null)
                        TileLayer(
                          key: ValueKey(widget.mapPath),
                          urlTemplate: 'mbtiles://{z}/{x}/{y}',
                          tms: true,
                          tileProvider: MbTilesTileProvider.fromPath(
                            path: widget.mapPath!,
                          ),
                        ),
                      PolylineLayer(
                        polylines: [
                          Polyline(
                            points: _trackPoints,
                            strokeWidth: 4,
                            color: Colors.red,
                          ),
                        ],
                      ),
                      MarkerLayer(
                        markers: [
                          if (_r.firstPoint != null)
                            Marker(
                              point: _r.firstPoint!,
                              width: 28,
                              height: 28,
                              child: const Icon(
                                Icons.flight_takeoff,
                                color: Colors.green,
                              ),
                            ),
                          if (_r.lastPoint != null)
                            Marker(
                              point: _r.lastPoint!,
                              width: 28,
                              height: 28,
                              child: const Icon(
                                Icons.flight_land,
                                color: Colors.red,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
          ),
          if (hasAltitude)
            Expanded(
              flex: 2,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Altitude (ft) vs distance (nm)',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    Expanded(
                      child: charts.LineChart(
                        _altitudeSeries(),
                        animate: false,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No altitude data recorded for this flight.'),
            ),
        ],
      ),
    );
  }
}

class _AltSample {
  final double distanceNm;
  final int altitudeFt;
  _AltSample(this.distanceNm, this.altitudeFt);
}
