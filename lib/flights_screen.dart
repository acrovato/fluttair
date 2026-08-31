import 'dart:async';
import 'dart:math' as math;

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

  // Replay state.
  Timer? _replayTimer;
  bool _replaying = false;
  double _replayT = 0; // elapsed "track seconds" from the first point
  double _replaySpeed = 4; // playback multiplier
  bool _followReplay = true;

  // Precomputed timeline: cumulative seconds and nautical miles per point.
  late List<double> _cumTimeSec;
  late List<double> _cumDistNm;
  late double _totalTimeSec;

  static const List<double> _speedSteps = [1, 4, 16, 60];
  static const Duration _tick = Duration(milliseconds: 60);

  FlightRecording get _r => widget.recording;

  List<LatLng> get _trackPoints => _r.track.map((t) => t.latLng).toList();

  bool get _replayEngaged => _replaying || _replayT > 0;

  @override
  void initState() {
    super.initState();
    _computeTimeline();
  }

  @override
  void dispose() {
    _replayTimer?.cancel();
    super.dispose();
  }

  void _computeTimeline() {
    final track = _r.track;
    final n = track.length;
    _cumTimeSec = List.filled(n, 0);
    _cumDistNm = List.filled(n, 0);
    if (n == 0) {
      _totalTimeSec = 0;
      return;
    }
    const distance = Distance();
    final t0 = track.first.time;
    final zeroTime =
        track.last.time.difference(t0).inMilliseconds.abs() < 1;
    for (var i = 0; i < n; i++) {
      final secs = zeroTime
          ? i.toDouble()
          : track[i].time.difference(t0).inMilliseconds / 1000.0;
      // Keep the timeline monotonically non-decreasing.
      _cumTimeSec[i] = (i > 0 && secs < _cumTimeSec[i - 1])
          ? _cumTimeSec[i - 1]
          : secs;
      if (i > 0) {
        _cumDistNm[i] = _cumDistNm[i - 1] +
            distance.as(
                  LengthUnit.Meter,
                  track[i - 1].latLng,
                  track[i].latLng,
                ) /
                1852.0;
      }
    }
    _totalTimeSec = _cumTimeSec.last;
    if (_totalTimeSec <= 0) _totalTimeSec = (n - 1).toDouble();
  }

  LatLng get _center {
    final points = _trackPoints;
    if (points.isEmpty) return const LatLng(50.85, 4.35);
    final lat =
        points.map((p) => p.latitude).reduce((a, b) => a + b) / points.length;
    final lng =
        points.map((p) => p.longitude).reduce((a, b) => a + b) / points.length;
    return LatLng(lat, lng);
  }

  /// Interpolates the aircraft state at replay time [t] (seconds).
  _ReplaySample _sampleAt(double t) {
    final track = _r.track;
    if (track.isEmpty) {
      return _ReplaySample(
        position: _center,
        altitudeM: null,
        speedMps: null,
        distanceNm: 0,
        headingRad: 0,
      );
    }
    if (t <= 0 || track.length == 1) return _sampleAtIndex(0, 1, 0);
    if (t >= _totalTimeSec) {
      return _sampleAtIndex(track.length - 1, track.length - 1, 0);
    }
    var i = 0;
    while (i < track.length - 1 && _cumTimeSec[i + 1] <= t) {
      i++;
    }
    final segDt = _cumTimeSec[i + 1] - _cumTimeSec[i];
    final f = segDt <= 0 ? 0.0 : (t - _cumTimeSec[i]) / segDt;
    return _sampleAtIndex(i, i + 1, f);
  }

  _ReplaySample _sampleAtIndex(int i, int j, double f) {
    final track = _r.track;
    final a = track[i];
    final b = track[j.clamp(0, track.length - 1)];
    double lerp(double x, double y) => x + (y - x) * f;
    final pos = LatLng(
      lerp(a.latitude, b.latitude),
      lerp(a.longitude, b.longitude),
    );
    double? alt;
    if (a.altitudeMeters != null && b.altitudeMeters != null) {
      alt = lerp(a.altitudeMeters!, b.altitudeMeters!);
    } else {
      alt = b.altitudeMeters ?? a.altitudeMeters;
    }
    double? spd;
    if (a.speedMps != null && b.speedMps != null) {
      spd = lerp(a.speedMps!, b.speedMps!);
    } else {
      spd = b.speedMps ?? a.speedMps;
    }
    final dist = lerp(_cumDistNm[i], _cumDistNm[j.clamp(0, track.length - 1)]);
    final heading = (i == j || a.latLng == b.latLng)
        ? _lastHeading(i)
        : _bearing(a.latLng, b.latLng);
    return _ReplaySample(
      position: pos,
      altitudeM: alt,
      speedMps: spd,
      distanceNm: dist,
      headingRad: heading,
    );
  }

  double _lastHeading(int i) {
    if (i <= 0 || _r.track.length < 2) return 0;
    return _bearing(_r.track[i - 1].latLng, _r.track[i].latLng);
  }

  static double _bearing(LatLng a, LatLng b) {
    final lat1 = a.latitude * math.pi / 180;
    final lat2 = b.latitude * math.pi / 180;
    final dLon = (b.longitude - a.longitude) * math.pi / 180;
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    return math.atan2(y, x);
  }

  List<LatLng> _flownPoints(double t) {
    final pts = <LatLng>[];
    for (var i = 0; i < _r.track.length; i++) {
      if (_cumTimeSec[i] <= t) {
        pts.add(_r.track[i].latLng);
      } else {
        break;
      }
    }
    pts.add(_sampleAt(t).position);
    return pts;
  }

  void _togglePlay() {
    if (_replaying) {
      _pause();
    } else {
      if (_replayT >= _totalTimeSec) _replayT = 0; // restart from the top
      setState(() => _replaying = true);
      _replayTimer = Timer.periodic(_tick, (_) {
        if (!mounted) return;
        final next = _replayT + _tick.inMilliseconds / 1000.0 * _replaySpeed;
        final ended = next >= _totalTimeSec;
        setState(() {
          _replayT = ended ? _totalTimeSec : next;
          if (ended) _replaying = false;
        });
        if (ended) {
          _replayTimer?.cancel();
          _replayTimer = null;
        } else if (_followReplay) {
          _mapController.move(
            _sampleAt(_replayT).position,
            _mapController.camera.zoom,
          );
        }
      });
    }
  }

  void _pause() {
    _replayTimer?.cancel();
    _replayTimer = null;
    if (mounted) setState(() => _replaying = false);
  }

  void _restart() {
    _pause();
    setState(() => _replayT = 0);
  }

  void _cycleSpeed() {
    final idx = _speedSteps.indexOf(_replaySpeed);
    setState(() {
      _replaySpeed = _speedSteps[(idx + 1) % _speedSteps.length];
    });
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
    final sample = _replayEngaged ? _sampleAt(_replayT) : null;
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
                : Stack(
                    children: [
                      FlutterMap(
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
                          // Full route: faint while replaying, solid otherwise.
                          PolylineLayer(
                            polylines: [
                              Polyline(
                                points: _trackPoints,
                                strokeWidth: _replayEngaged ? 3 : 4,
                                color: _replayEngaged
                                    ? Colors.red.withValues(alpha: 0.25)
                                    : Colors.red,
                              ),
                            ],
                          ),
                          if (_replayEngaged)
                            PolylineLayer(
                              polylines: [
                                Polyline(
                                  points: _flownPoints(_replayT),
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
                              if (sample != null)
                                Marker(
                                  point: sample.position,
                                  width: 44,
                                  height: 44,
                                  child: Transform.rotate(
                                    angle: sample.headingRad,
                                    child: const Icon(
                                      Icons.navigation,
                                      color: Colors.blue,
                                      size: 36,
                                      shadows: [
                                        Shadow(
                                          color: Colors.black87,
                                          blurRadius: 3,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                      if (sample != null)
                        Positioned(
                          left: 8,
                          top: 8,
                          child: Card(
                            color: Colors.black.withValues(alpha: 0.6),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              child: Text(
                                'GS ${_kt(sample.speedMps)}  ·  '
                                'ALT ${_ft(sample.altitudeM)}  ·  '
                                '${sample.distanceNm.toStringAsFixed(1)} nm',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontFeatures: [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
          if (_trackPoints.isNotEmpty) _replayControls(),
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
                        behaviors: sample != null
                            ? [
                                charts.RangeAnnotation([
                                  charts.LineAnnotationSegment(
                                    sample.distanceNm,
                                    charts.RangeAnnotationAxisType.domain,
                                    strokeWidthPx: 2,
                                    color:
                                        charts.MaterialPalette.red.shadeDefault,
                                  ),
                                ]),
                              ]
                            : const [],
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

  Widget _replayControls() {
    final fraction =
        _totalTimeSec > 0 ? (_replayT / _totalTimeSec).clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          IconButton(
            tooltip: _replaying ? 'Pause' : 'Play replay',
            icon: Icon(_replaying ? Icons.pause : Icons.play_arrow),
            onPressed: _togglePlay,
          ),
          IconButton(
            tooltip: 'Restart',
            icon: const Icon(Icons.replay),
            onPressed: _replayEngaged ? _restart : null,
          ),
          IconButton(
            tooltip: _followReplay ? 'Camera following' : 'Camera free',
            icon: Icon(
              _followReplay ? Icons.gps_fixed : Icons.gps_not_fixed,
            ),
            onPressed: () => setState(() => _followReplay = !_followReplay),
          ),
          Expanded(
            child: Slider(
              value: fraction.toDouble(),
              onChanged: (v) {
                setState(() => _replayT = v * _totalTimeSec);
                if (_followReplay) {
                  _mapController.move(
                    _sampleAt(_replayT).position,
                    _mapController.camera.zoom,
                  );
                }
              },
            ),
          ),
          TextButton(
            onPressed: _cycleSpeed,
            child: Text('${_replaySpeed.toStringAsFixed(0)}x'),
          ),
        ],
      ),
    );
  }

  static String _kt(double? mps) =>
      mps == null ? '--' : '${(mps * 1.94384).round()} kt';

  static String _ft(double? m) =>
      m == null ? '--' : '${(m * 3.28084).round()} ft';
}

/// Interpolated aircraft state at a moment during replay.
class _ReplaySample {
  final LatLng position;
  final double? altitudeM;
  final double? speedMps;
  final double distanceNm;
  final double headingRad;

  _ReplaySample({
    required this.position,
    required this.altitudeM,
    required this.speedMps,
    required this.distanceNm,
    required this.headingRad,
  });
}

class _AltSample {
  final double distanceNm;
  final int altitudeFt;
  _AltSample(this.distanceNm, this.altitudeFt);
}
