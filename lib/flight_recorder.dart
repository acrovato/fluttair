import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A single recorded GPS fix along a flight track.
class TrackPoint {
  final double latitude;
  final double longitude;
  final double? altitudeMeters;
  final double? speedMps;
  final DateTime time;

  TrackPoint({
    required this.latitude,
    required this.longitude,
    required this.altitudeMeters,
    required this.speedMps,
    required this.time,
  });

  LatLng get latLng => LatLng(latitude, longitude);

  Map<String, dynamic> toJson() => {
    'lat': latitude,
    'lng': longitude,
    'alt': altitudeMeters,
    'spd': speedMps,
    't': time.toUtc().toIso8601String(),
  };

  factory TrackPoint.fromJson(Map<String, dynamic> j) => TrackPoint(
    latitude: (j['lat'] as num).toDouble(),
    longitude: (j['lng'] as num).toDouble(),
    altitudeMeters: (j['alt'] as num?)?.toDouble(),
    speedMps: (j['spd'] as num?)?.toDouble(),
    time: DateTime.tryParse((j['t'] ?? '').toString())?.toUtc() ??
        DateTime.now().toUtc(),
  );
}

/// A recorded flight: an ordered list of track points plus metadata.
class FlightRecording {
  final String id;
  String name;
  final DateTime startedAt;
  DateTime? endedAt;
  final List<TrackPoint> track;

  FlightRecording({
    required this.id,
    required this.name,
    required this.startedAt,
    required this.endedAt,
    required this.track,
  });

  /// Great-circle distance across the whole track, in nautical miles.
  double get distanceNm {
    const distance = Distance();
    double meters = 0;
    for (var i = 0; i < track.length - 1; i++) {
      meters += distance.as(
        LengthUnit.Meter,
        track[i].latLng,
        track[i + 1].latLng,
      );
    }
    return meters / 1852.0;
  }

  Duration get duration {
    if (track.length < 2) {
      if (endedAt != null) return endedAt!.difference(startedAt);
      return Duration.zero;
    }
    return track.last.time.difference(track.first.time);
  }

  /// Elapsed time for a live readout: wall-clock since start while recording,
  /// otherwise the final track duration.
  Duration get liveDuration {
    if (endedAt == null) return DateTime.now().difference(startedAt);
    return duration;
  }

  double? get maxAltitudeMeters {
    final alts = track
        .map((t) => t.altitudeMeters)
        .whereType<double>()
        .toList();
    if (alts.isEmpty) return null;
    return alts.reduce((a, b) => a > b ? a : b);
  }

  LatLng? get firstPoint => track.isEmpty ? null : track.first.latLng;
  LatLng? get lastPoint => track.isEmpty ? null : track.last.latLng;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'started_at': startedAt.toUtc().toIso8601String(),
    'ended_at': endedAt?.toUtc().toIso8601String(),
    'track': track.map((t) => t.toJson()).toList(),
  };

  factory FlightRecording.fromJson(Map<String, dynamic> j) => FlightRecording(
    id: (j['id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    startedAt: DateTime.tryParse((j['started_at'] ?? '').toString())?.toUtc() ??
        DateTime.now().toUtc(),
    endedAt: j['ended_at'] == null
        ? null
        : DateTime.tryParse(j['ended_at'].toString())?.toUtc(),
    track: (j['track'] as List? ?? [])
        .whereType<Map>()
        .map((m) => TrackPoint.fromJson(Map<String, dynamic>.from(m)))
        .toList(),
  );

  /// Serialises this recording to a GPX 1.1 document (track segment).
  String toGpx() {
    final buffer = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<gpx version="1.1" creator="FluttAir" '
        'xmlns="http://www.topografix.com/GPX/1/1">',
      )
      ..writeln('  <metadata>')
      ..writeln('    <name>${_xml(name)}</name>')
      ..writeln('    <time>${startedAt.toUtc().toIso8601String()}</time>')
      ..writeln('  </metadata>')
      ..writeln('  <trk>')
      ..writeln('    <name>${_xml(name)}</name>')
      ..writeln('    <trkseg>');
    for (final point in track) {
      buffer.writeln(
        '      <trkpt lat="${point.latitude}" lon="${point.longitude}">',
      );
      if (point.altitudeMeters != null) {
        buffer.writeln(
          '        <ele>${point.altitudeMeters!.toStringAsFixed(1)}</ele>',
        );
      }
      buffer.writeln('        <time>${point.time.toUtc().toIso8601String()}</time>');
      buffer.writeln('      </trkpt>');
    }
    buffer
      ..writeln('    </trkseg>')
      ..writeln('  </trk>')
      ..writeln('</gpx>');
    return buffer.toString();
  }

  static String _xml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

/// Records flight tracks from GPS fixes and persists them on-device.
///
/// A single active recording accumulates points in memory and is flushed to
/// disk on stop; completed recordings live as JSON files under
/// documents/flights/.
class FlightRecorder {
  static const _dirName = 'flights';

  /// Minimum great-circle distance (metres) a new fix must be from the last
  /// recorded point to be kept. Filters out GPS jitter while stationary and
  /// keeps saved tracks clean on real flights.
  static const double minPointDistanceMeters = 15;

  static const Distance _distance = Distance();

  FlightRecording? _active;

  bool get isRecording => _active != null;
  FlightRecording? get active => _active;
  int get activePointCount => _active?.track.length ?? 0;

  Future<Directory> _dir() async {
    final root = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(root.path, _dirName));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Begins a new recording. Returns the created recording.
  FlightRecording start({String? name}) {
    final now = DateTime.now();
    final id = now.microsecondsSinceEpoch.toString();
    _active = FlightRecording(
      id: id,
      name: name ?? _defaultName(now),
      startedAt: now,
      endedAt: null,
      track: [],
    );
    return _active!;
  }

  /// Appends a GPS fix to the active recording, applying a minimum-distance
  /// filter so near-duplicate fixes are dropped. Returns true if the point was
  /// kept (so callers can refresh the drawn track), false if filtered or not
  /// recording.
  bool addPoint({
    required double latitude,
    required double longitude,
    double? altitudeMeters,
    double? speedMps,
    DateTime? time,
  }) {
    final active = _active;
    if (active == null) return false;
    if (active.track.isNotEmpty) {
      final last = active.track.last;
      final meters = _distance.as(
        LengthUnit.Meter,
        last.latLng,
        LatLng(latitude, longitude),
      );
      if (meters < minPointDistanceMeters) return false;
    }
    active.track.add(
      TrackPoint(
        latitude: latitude,
        longitude: longitude,
        altitudeMeters: altitudeMeters,
        speedMps: speedMps,
        time: (time ?? DateTime.now()).toUtc(),
      ),
    );
    return true;
  }

  /// Stops recording, persists the track to disk, and returns it. Recordings
  /// with fewer than 2 points are discarded (nothing to draw).
  Future<FlightRecording?> stop() async {
    final active = _active;
    _active = null;
    if (active == null) return null;
    active.endedAt = DateTime.now();
    if (active.track.length < 2) return null;
    await _save(active);
    return active;
  }

  /// Discards the active recording without saving.
  void cancel() {
    _active = null;
  }

  Future<void> _save(FlightRecording recording) async {
    final dir = await _dir();
    final file = File(p.join(dir.path, '${recording.id}.json'));
    await file.writeAsString(json.encode(recording.toJson()));
  }

  /// Renames a saved recording and rewrites its file.
  Future<void> rename(FlightRecording recording, String name) async {
    recording.name = name;
    await _save(recording);
  }

  /// Loads all saved recordings, newest first.
  Future<List<FlightRecording>> list() async {
    final dir = await _dir();
    final recordings = <FlightRecording>[];
    await for (final entity in dir.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final decoded = json.decode(await entity.readAsString());
        if (decoded is Map<String, dynamic>) {
          recordings.add(FlightRecording.fromJson(decoded));
        }
      } catch (_) {
        // Skip corrupt files.
      }
    }
    recordings.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return recordings;
  }

  Future<void> delete(String id) async {
    final dir = await _dir();
    final file = File(p.join(dir.path, '$id.json'));
    if (await file.exists()) await file.delete();
  }

  Future<void> clear() async {
    final dir = await _dir();
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.endsWith('.json')) {
        await entity.delete();
      }
    }
  }

  /// Writes [recording] as a .gpx file under documents/flights/ and returns
  /// its absolute path.
  Future<String> exportGpx(FlightRecording recording) async {
    final dir = await _dir();
    final safe = recording.name.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    final file = File(p.join(dir.path, '$safe-${recording.id}.gpx'));
    await file.writeAsString(recording.toGpx());
    return file.path;
  }

  static String _defaultName(DateTime when) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Flight ${when.year}-${two(when.month)}-${two(when.day)} '
        '${two(when.hour)}:${two(when.minute)}';
  }
}
