import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, rootBundle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:xml/xml.dart' as xml;

typedef StatusCallback = void Function(String message);

class _DownloadGuard {
  static const _channel = MethodChannel('eu.kiwi.fluttair/download_service');

  static Future<void> run(String title, Future<void> Function() action) async {
    final wasWakelockEnabled = await WakelockPlus.enabled;
    await WakelockPlus.enable();
    try {
      await _invokeService('start', {'title': title});
      await action();
    } finally {
      await _invokeService('stop');
      await WakelockPlus.toggle(enable: wasWakelockEnabled);
    }
  }

  static Future<void> _invokeService(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Non-Android targets/tests have no foreground-service implementation.
    }
  }
}

class OfmRegion {
  final String code;
  final String name;
  final String region;

  const OfmRegion(this.code, this.name, this.region);
}

class OfmUpdateResult {
  final int airac;
  final int importedRegions;
  final int rasterCharts;
  final bool alreadyCurrent;

  const OfmUpdateResult({
    required this.airac,
    required this.importedRegions,
    required this.rasterCharts,
    required this.alreadyCurrent,
  });
}

class RasterChartDownloadResult {
  final String countryCode;
  final int airac;
  final String mapPath;

  const RasterChartDownloadResult({
    required this.countryCode,
    required this.airac,
    required this.mapPath,
  });
}

class OfmUpdateService {
  static const regions = [
    OfmRegion('EB', 'Belgium', 'EBBU'),
    OfmRegion('ED', 'Germany', 'ED'),
    OfmRegion('EF', 'Finland', 'EFIN'),
    OfmRegion('EH', 'Netherlands', 'EHAA'),
    OfmRegion('EK', 'Denmark', 'EKDK'),
    OfmRegion('EP', 'Poland', 'EPWW'),
    OfmRegion('ES', 'Sweden', 'ESAA'),
    OfmRegion('FA', 'South Africa', 'FA'),
    OfmRegion('FY', 'Namibia', 'FYWH'),
    OfmRegion('LD', 'Croatia', 'LDZO'),
    OfmRegion('LF', 'France', 'LF'),
    OfmRegion('LG', 'Greece', 'LGGG'),
    OfmRegion('LH', 'Hungary', 'LHCC'),
    OfmRegion('LI', 'Italy', 'LI'),
    OfmRegion('LJ', 'Slovenia', 'LJLA'),
    OfmRegion('LK', 'Czech Republic', 'LKAA'),
    OfmRegion('LM', 'Malta', 'LMMM'),
    OfmRegion('LO', 'Austria', 'LOVV'),
    OfmRegion('LR', 'Romania', 'LRBB'),
    OfmRegion('LS', 'Switzerland', 'LSAS'),
    OfmRegion('LZ', 'Slovakia', 'LZBB'),
  ];

  static Future<OfmUpdateResult> update({StatusCallback? onStatus}) async {
    final root = await getApplicationDocumentsDirectory();
    final dataDir = Directory(p.join(root.path, 'ofm-update-cache'));
    await dataDir.create(recursive: true);
    final dbPath = p.join(root.path, 'database', 'world.db');
    final current = await _currentStoredAirac(dbPath);
    final startAirac = _currentAirac();
    final latest = <_RegionPublication>[];

    onStatus?.call('Discovering latest available AIRAC...');
    for (final region in regions) {
      final publication = await _latestPublication(region, startAirac, 8);
      if (publication != null) {
        latest.add(publication);
      }
    }
    if (latest.isEmpty) {
      throw StateError('No OpenFlightMaps publication XML found');
    }
    final latestAirac = latest
        .map((pub) => pub.airac)
        .reduce((a, b) => a > b ? a : b);

    if (current >= latestAirac) {
      onStatus?.call('AIRAC $current is already current');
      return OfmUpdateResult(
        airac: current,
        importedRegions: 0,
        rasterCharts: await _downloadedRasterChartCount(root),
        alreadyCurrent: true,
      );
    }

    final tmpDb = p.join(root.path, 'database', 'world.db.tmp');
    await Directory(p.dirname(tmpDb)).create(recursive: true);
    final db = await openDatabase(tmpDb);
    final importer = _OfmxImporter(db);
    await importer.createSchema(latestAirac);

    var countryId = 1;
    var rasterCharts = 0;
    for (final publication in latest) {
      final code = publication.region.code;
      onStatus?.call('Downloading $code AIRAC ${publication.airac}...');
      final ofmxUrl = _ofmxUrl(publication.document);
      if (ofmxUrl != null) {
        final zipBytes = await _get(
          ofmxUrl,
          timeout: const Duration(minutes: 10),
        );
        final ofmxBytes = _extractLargestOfmx(zipBytes);
        if (ofmxBytes != null) {
          final document = xml.XmlDocument.parse(utf8.decode(ofmxBytes));
          await importer.import(
            document.rootElement,
            countryId,
            code,
            publication.region.name,
          );
          countryId += 1;
        }
      }

      final mbtilesUrl = _mbtilesUrl(publication.document);
      if (mbtilesUrl != null) {
        final target = File(
          p.join(root.path, 'maps', 'ofm_${code.toLowerCase()}.mbtiles'),
        );
        await target.parent.create(recursive: true);
        final tmp = File('${target.path}.tmp');
        // Keep the APK and first-run footprint small: automatic AIRAC refreshes
        // only update raster charts the user has already downloaded. New chart
        // downloads are user-selected from the drawer.
        if (await target.exists() && publication.airac > current) {
          onStatus?.call('Downloading $code raster chart...');
          await _downloadToFile(
            mbtilesUrl,
            tmp,
            timeout: const Duration(minutes: 20),
          );
          if (await target.exists()) await target.delete();
          await tmp.rename(target.path);
          rasterCharts += 1;
        }
      }
    }

    await db.close();
    final finalDb = File(dbPath);
    if (await finalDb.exists()) await finalDb.delete();
    await File(tmpDb).rename(dbPath);
    onStatus?.call('Loaded AIRAC $latestAirac');
    return OfmUpdateResult(
      airac: latestAirac,
      importedRegions: countryId - 1,
      rasterCharts: rasterCharts,
      alreadyCurrent: false,
    );
  }

  static Future<RasterChartDownloadResult> downloadRasterChart(
    String countryCode, {
    StatusCallback? onStatus,
  }) async {
    final region = regions
        .where((region) => region.code == countryCode)
        .firstOrNull;
    if (region == null) {
      throw StateError('Unknown OpenFlightMaps country code: $countryCode');
    }
    final root = await getApplicationDocumentsDirectory();
    final target = File(
      p.join(root.path, 'maps', 'ofm_${countryCode.toLowerCase()}.mbtiles'),
    );
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp');

    onStatus?.call('Discovering latest $countryCode raster chart...');
    Object? lastError;
    for (final airac in _candidateAiracs(_currentAirac(), 8)) {
      final urls = <String>[];
      try {
        final publication = await _latestPublication(region, airac, 0);
        final publishedUrl = publication == null
            ? null
            : _mbtilesUrl(publication.document);
        if (publishedUrl != null) urls.add(publishedUrl);
      } on Object catch (error) {
        lastError = error;
      }

      final directUrl = _directMbtilesUrl(region, airac);
      if (!urls.contains(directUrl)) urls.add(directUrl);

      for (final url in urls) {
        try {
          onStatus?.call(
            'Downloading $countryCode AIRAC $airac raster chart...',
          );
          await _downloadToFile(url, tmp, timeout: const Duration(minutes: 20));
          if (await target.exists()) await target.delete();
          await tmp.rename(target.path);
          return RasterChartDownloadResult(
            countryCode: countryCode,
            airac: airac,
            mapPath: target.path,
          );
        } on Object catch (error) {
          lastError = error;
        }
      }
    }

    throw StateError(
      'No downloadable OpenFlightMaps raster chart found for $countryCode: $lastError',
    );
  }

  static Future<int> _downloadedRasterChartCount(Directory root) async {
    final maps = Directory(p.join(root.path, 'maps'));
    if (!await maps.exists()) return 0;
    return maps
        .list()
        .where(
          (entity) =>
              entity is File &&
              p.basename(entity.path).startsWith('ofm_') &&
              entity.path.endsWith('.mbtiles'),
        )
        .length;
  }

  static Future<int> _currentStoredAirac(String dbPath) async {
    final dbFile = File(dbPath);
    if (!await dbFile.exists()) {
      await _copyBundledDb(dbPath);
    }
    try {
      final db = await openDatabase(dbPath, readOnly: true);
      try {
        final rows = await db.query('Airac', where: 'id = 0');
        return rows.isEmpty ? 0 : (rows.first['number'] as int? ?? 0);
      } finally {
        await db.close();
      }
    } catch (_) {
      return 0;
    }
  }

  static Future<void> _copyBundledDb(String dbPath) async {
    final target = File(dbPath);
    await target.parent.create(recursive: true);
    final data = await rootBundle.load('assets/database/world.db');
    await target.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
  }

  static Future<_RegionPublication?> _latestPublication(
    OfmRegion region,
    int startAirac,
    int lookback,
  ) async {
    Object? lastError;
    for (final airac in _candidateAiracs(startAirac, lookback)) {
      final url = Uri.https(
        'snapshots.openflightmaps.org',
        '/publicationServices/${region.region}_$airac.xml',
      );
      try {
        final bytes = await _get(
          url.toString(),
          timeout: const Duration(seconds: 45),
        );
        if (_isXml(bytes)) {
          return _RegionPublication(
            region: region,
            airac: airac,
            document: xml.XmlDocument.parse(utf8.decode(bytes)),
          );
        }
        final preview = utf8.decode(
          bytes.take(120).toList(),
          allowMalformed: true,
        );
        lastError = 'non-XML response for $url: $preview';
      } on http.ClientException catch (error) {
        lastError = error;
        // Try older AIRAC.
      } on TimeoutException catch (error) {
        lastError = error;
        // Try older AIRAC.
      } on SocketException {
        rethrow;
      }
    }
    if (lastError != null) {
      throw StateError(
        'No OpenFlightMaps publication found for ${region.code}: $lastError',
      );
    }
    return null;
  }

  static List<int> _candidateAiracs(int start, int lookback) {
    final today = DateTime.now();
    final candidates = <int>[];
    for (var daysBack = 0; daysBack <= lookback * 28; daysBack += 28) {
      final value = _currentAirac(today.subtract(Duration(days: daysBack)));
      if (value <= start && !candidates.contains(value)) candidates.add(value);
    }
    if (!candidates.contains(start)) candidates.insert(0, start);
    return candidates;
  }

  static int _currentAirac([DateTime? date]) {
    final now = date ?? DateTime.now();
    var cycle = DateTime(2003, 1, 23);
    var counter = 0;
    var lastYearCount = 0;
    var year = now.year;
    while (cycle.isBefore(now)) {
      if (cycle.year == now.year - 1) lastYearCount += 1;
      if (cycle.year == now.year) counter += 1;
      cycle = cycle.add(const Duration(days: 28));
    }
    if (counter == 0) {
      year -= 1;
      counter = lastYearCount;
    }
    return int.parse(year.toString().substring(2)) * 100 + counter;
  }

  static bool _isXml(Uint8List bytes) {
    final trimmed = String.fromCharCodes(bytes.take(8)).trimLeft();
    return trimmed.startsWith('<') || trimmed.startsWith('\ufeff<');
  }

  static String? _ofmxUrl(xml.XmlDocument document) {
    for (final element in document.findAllElements('download')) {
      final url = element.getAttribute('URL') ?? '';
      if (url.toLowerCase().contains('/ofmx/') ||
          url.toLowerCase().contains('ofmx_')) {
        return url.replaceFirst('http://', 'https://');
      }
    }
    return null;
  }

  static String? _mbtilesUrl(xml.XmlDocument document) {
    for (final element in document.findAllElements('variant')) {
      final url = element.getAttribute('URL') ?? '';
      if (url.endsWith('_256.mbtiles') && !url.contains('@2x')) {
        return url.replaceFirst('http://', 'https://');
      }
    }
    return null;
  }

  static String _directMbtilesUrl(OfmRegion region, int airac) {
    final regionCode = region.region.toLowerCase();
    return 'https://snapshots.openflightmaps.org/live/$airac/tiles/$regionCode/noninteractive/epsg3857/${regionCode}_256.mbtiles';
  }

  static Uint8List? _extractLargestOfmx(Uint8List zipBytes) {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    ArchiveFile? best;
    for (final file in archive.files) {
      final lower = file.name.toLowerCase();
      final looksLikeOfmx =
          lower.endsWith('.ofmx') || p.basename(lower).startsWith('ofmx_');
      if (!file.isFile || !looksLikeOfmx) continue;
      if (best == null || file.size > best.size) best = file;
    }
    return best?.readBytes();
  }

  static Future<Uint8List> _get(String url, {required Duration timeout}) async {
    final response = await http
        .get(Uri.parse(url), headers: _httpHeaders)
        .timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw http.ClientException(
        'HTTP ${response.statusCode} for $url',
        Uri.parse(url),
      );
    }
    return response.bodyBytes;
  }

  static Future<void> _downloadToFile(
    String url,
    File target, {
    required Duration timeout,
  }) async {
    await _DownloadGuard.run(
      'Downloading ${p.basename(target.path)}',
      () async {
        await _downloadToFileGuarded(url, target, timeout: timeout);
      },
    );
  }

  static Future<void> _downloadToFileGuarded(
    String url,
    File target, {
    required Duration timeout,
  }) async {
    final contentLength = await _contentLength(url, timeout: timeout);
    if (contentLength != null && contentLength > _rangeDownloadThresholdBytes) {
      await _downloadRangesToFile(
        url,
        target,
        contentLength: contentLength,
        timeout: timeout,
      );
      return;
    }
    await _downloadSingleStreamToFile(url, target, timeout: timeout);
  }

  static Future<int?> _contentLength(
    String url, {
    required Duration timeout,
  }) async {
    final client = http.Client();
    try {
      final request = http.Request('HEAD', Uri.parse(url));
      request.headers.addAll(_httpHeaders);
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final acceptsRanges =
          response.headers['accept-ranges']?.toLowerCase().contains('bytes') ??
          false;
      if (!acceptsRanges) return null;
      return int.tryParse(response.headers['content-length'] ?? '');
    } finally {
      client.close();
    }
  }

  static Future<void> _downloadRangesToFile(
    String url,
    File target, {
    required int contentLength,
    required Duration timeout,
  }) async {
    final partsDir = Directory('${target.path}.parts');
    await partsDir.create(recursive: true);
    final chunks = <_DownloadChunk>[];
    for (var start = 0; start < contentLength; start += _chunkSizeBytes) {
      final end = (start + _chunkSizeBytes - 1).clamp(0, contentLength - 1);
      chunks.add(
        _DownloadChunk(
          index: chunks.length,
          start: start,
          end: end,
          file: File(p.join(partsDir.path, 'part-${chunks.length}')),
        ),
      );
    }

    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        final index = nextIndex;
        nextIndex += 1;
        if (index >= chunks.length) return;
        await _downloadChunk(url, chunks[index], timeout: timeout);
      }
    }

    await Future.wait([
      for (var i = 0; i < _parallelDownloads && i < chunks.length; i++)
        worker(),
    ]);

    final tmp = File('${target.path}.tmp');
    if (await tmp.exists()) await tmp.delete();
    final sink = tmp.openWrite();
    try {
      for (final chunk in chunks) {
        final bytes = await chunk.file.readAsBytes();
        if (bytes.length != chunk.length) {
          throw StateError(
            'Incomplete chunk ${chunk.index}: ${bytes.length}/${chunk.length}',
          );
        }
        sink.add(bytes);
      }
      await sink.flush();
      await sink.close();
      if (await tmp.length() != contentLength) {
        throw StateError(
          'Incomplete download: ${await tmp.length()}/$contentLength bytes',
        );
      }
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      await partsDir.delete(recursive: true);
    } catch (_) {
      await sink.close();
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
  }

  static Future<void> _downloadChunk(
    String url,
    _DownloadChunk chunk, {
    required Duration timeout,
  }) async {
    if (await chunk.file.exists() &&
        await chunk.file.length() == chunk.length) {
      return;
    }
    await _retry(() async {
      final client = http.Client();
      IOSink? sink;
      try {
        final request = http.Request('GET', Uri.parse(url));
        request.headers.addAll(_httpHeaders);
        request.headers['Range'] = 'bytes=${chunk.start}-${chunk.end}';
        final response = await client.send(request).timeout(timeout);
        if (response.statusCode != HttpStatus.partialContent) {
          throw http.ClientException(
            'HTTP ${response.statusCode} for range ${chunk.start}-${chunk.end}',
            Uri.parse(url),
          );
        }
        final tmp = File('${chunk.file.path}.tmp');
        if (await tmp.exists()) await tmp.delete();
        sink = tmp.openWrite();
        await for (final bytes in response.stream.timeout(timeout)) {
          sink.add(bytes);
        }
        await sink.flush();
        await sink.close();
        sink = null;
        if (await tmp.length() != chunk.length) {
          throw StateError(
            'Incomplete chunk ${chunk.index}: ${await tmp.length()}/${chunk.length}',
          );
        }
        if (await chunk.file.exists()) await chunk.file.delete();
        await tmp.rename(chunk.file.path);
      } finally {
        await sink?.close();
        client.close();
      }
    });
  }

  static Future<void> _downloadSingleStreamToFile(
    String url,
    File target, {
    required Duration timeout,
  }) async {
    final client = http.Client();
    IOSink? sink;
    try {
      final request = http.Request('GET', Uri.parse(url));
      request.headers.addAll(_httpHeaders);
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw http.ClientException(
          'HTTP ${response.statusCode} for $url',
          Uri.parse(url),
        );
      }
      await target.parent.create(recursive: true);
      if (await target.exists()) await target.delete();
      sink = target.openWrite();
      await for (final chunk in response.stream.timeout(timeout)) {
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;
    } catch (_) {
      await sink?.close();
      if (await target.exists()) await target.delete();
      rethrow;
    } finally {
      client.close();
    }
  }

  static Future<void> _retry(Future<void> Function() action) async {
    Object? lastError;
    for (var attempt = 0; attempt < _retryAttempts; attempt++) {
      try {
        await action();
        return;
      } on Object catch (error) {
        lastError = error;
        if (attempt < _retryAttempts - 1) {
          await Future<void>.delayed(Duration(seconds: 1 << attempt));
        }
      }
    }
    throw lastError ?? StateError('download failed');
  }

  static const _httpHeaders = {
    'User-Agent': 'Mozilla/5.0 (Android; Fluttair) AppleWebKit/537.36',
    'Accept': 'application/xml,text/xml,application/octet-stream,*/*',
  };
  static const _chunkSizeBytes = 8 * 1024 * 1024;
  static const _parallelDownloads = 4;
  static const _rangeDownloadThresholdBytes = 16 * 1024 * 1024;
  static const _retryAttempts = 3;
}

class _DownloadChunk {
  final int index;
  final int start;
  final int end;
  final File file;

  const _DownloadChunk({
    required this.index,
    required this.start,
    required this.end,
    required this.file,
  });

  int get length => end - start + 1;
}

class _RegionPublication {
  final OfmRegion region;
  final int airac;
  final xml.XmlDocument document;

  const _RegionPublication({
    required this.region,
    required this.airac,
    required this.document,
  });
}

class _ImportState {
  int airportId = 1;
  int runwayId = 1;
  int frequencyId = 1;
  int airspaceId = 1;
  int navaidId = 1;
}

class _OfmxImporter {
  final Database db;
  final _ImportState state = _ImportState();

  _OfmxImporter(this.db);

  Future<void> createSchema(int airac) async {
    await db.execute('DROP TABLE IF EXISTS Airac');
    await db.execute('DROP TABLE IF EXISTS Countries');
    await db.execute('DROP TABLE IF EXISTS Airports');
    await db.execute('DROP TABLE IF EXISTS Runways');
    await db.execute('DROP TABLE IF EXISTS Frequencies');
    await db.execute('DROP TABLE IF EXISTS Airspaces');
    await db.execute('DROP TABLE IF EXISTS Navaids');
    await db.execute(
      'CREATE TABLE Airac (id INTEGER PRIMARY KEY, number INTEGER)',
    );
    await db.execute(
      'CREATE TABLE Countries (id INTEGER PRIMARY KEY, name TEXT, code TEXT)',
    );
    await db.execute('''CREATE TABLE Airports (
      id INTEGER PRIMARY KEY, icao TEXT, name TEXT, type TEXT, country TEXT,
      countryId INTEGER, latitude REAL, longitude REAL, elevation INTEGER,
      elevationUnit TEXT)''');
    await db.execute('''CREATE TABLE Runways (
      id INTEGER PRIMARY KEY, airportId INTEGER, name TEXT, surface TEXT,
      length INTEGER, lengthUnit TEXT, width INTEGER, widthUnit TEXT)''');
    await db.execute('''CREATE TABLE Frequencies (
      id INTEGER PRIMARY KEY, airportId INTEGER, callsign TEXT,
      frequency TEXT, category TEXT, type TEXT)''');
    await db.execute('''CREATE TABLE Airspaces (
      id INTEGER PRIMARY KEY, countryId INTEGER, name TEXT, category TEXT,
      ceiling TEXT, ceilingUnit TEXT, ceilingRef TEXT, floor TEXT,
      floorUnit TEXT, floorRef TEXT, lat TEXT, lng TEXT)''');
    await db.execute('''CREATE TABLE Navaids (
      id INTEGER PRIMARY KEY, countryId INTEGER, name TEXT, type TEXT,
      callsign TEXT, latitude REAL, longitude REAL, elevation INTEGER,
      elevationUnit TEXT, frequency TEXT, channel TEXT, range TEXT,
      rangeUnit TEXT)''');
    await db.insert('Airac', {'id': 0, 'number': airac});
  }

  Future<void> import(
    xml.XmlElement root,
    int countryId,
    String code,
    String name,
  ) async {
    await db.transaction((txn) async {
      final batch = txn.batch();
      batch.insert('Countries', {'id': countryId, 'name': name, 'code': code});
      final airportIdByIcao = <String, int>{};

      for (final ahp in root.findElements('Ahp')) {
        final uid = _child(ahp, 'AhpUid');
        final icao = _text(ahp, 'codeIcao').ifEmpty(_text(uid, 'codeId'));
        if (icao.isEmpty) continue;
        final airportId = state.airportId++;
        airportIdByIcao[icao] = airportId;
        final airportName = _text(ahp, 'txtName').ifEmpty(icao);
        batch.insert('Airports', {
          'id': airportId,
          'icao': icao,
          'name': airportName,
          'type': _airportType(_text(ahp, 'codeType'), airportName),
          'country': name,
          'countryId': countryId,
          'latitude': _coord(_text(ahp, 'geoLat')),
          'longitude': _coord(_text(ahp, 'geoLong')),
          'elevation': _toInt(_text(ahp, 'valElev')),
          'elevationUnit': _text(ahp, 'uomDistVer').ifEmpty('ft'),
        });
      }

      for (final rwy in root.findElements('Rwy')) {
        final uid = _child(rwy, 'RwyUid');
        batch.insert('Runways', {
          'id': state.runwayId++,
          'airportId': airportIdByIcao[_childUidCode(uid, 'AhpUid')] ?? 0,
          'name': _text(uid, 'txtDesig'),
          'surface': _normalizeSurface(_text(rwy, 'codeComposition')),
          'length': _toInt(_text(rwy, 'valLen')),
          'lengthUnit': _text(rwy, 'uomDimRwy').ifEmpty('m'),
          'width': _toInt(_text(rwy, 'valWid')),
          'widthUnit': _text(rwy, 'uomDimRwy').ifEmpty('m'),
        });
      }

      for (final fqy in root.findElements('Fqy')) {
        final fqUid = _child(fqy, 'FqyUid');
        final uni = _child(_child(fqUid, 'SerUid'), 'UniUid');
        final cdl = _child(fqy, 'Cdl');
        batch.insert('Frequencies', {
          'id': state.frequencyId++,
          'airportId': 0,
          'callsign': _text(cdl, 'txtCallSign').ifEmpty(_text(uni, 'txtName')),
          'frequency': _text(fqUid, 'valFreqTrans'),
          'category': 'COM',
          'type': _text(uni, 'codeType').ifEmpty(_text(fqy, 'codeType')),
        });
      }

      final aseByUid = {
        for (final ase in root.findElements('Ase'))
          _uidKey(_child(ase, 'AseUid')): ase,
      };
      for (final abd in root.findElements('Abd')) {
        final aseUid = _child(_child(abd, 'AbdUid'), 'AseUid');
        final ase = aseByUid[_uidKey(aseUid)];
        final points = abd.findElements('Avx').toList();
        if (ase == null || points.isEmpty) continue;
        batch.insert('Airspaces', {
          'id': state.airspaceId++,
          'countryId': countryId,
          'name': _text(ase, 'txtName').ifEmpty(_text(aseUid, 'codeId')),
          'category': _mapAirspaceCategory(_text(aseUid, 'codeType')),
          'ceiling': _text(ase, 'valDistVerUpper').ifEmpty('0'),
          'ceilingUnit': _airspaceUnit(_text(ase, 'uomDistVerUpper')),
          'ceilingRef': _airspaceFloorRef(_text(ase, 'codeDistVerUpper')),
          'floor': _text(ase, 'valDistVerLower').ifEmpty('0'),
          'floorUnit': _airspaceUnit(_text(ase, 'uomDistVerLower')),
          'floorRef': _airspaceFloorRef(_text(ase, 'codeDistVerLower')),
          'lat': points
              .map((point) => _coord(_text(point, 'geoLat')))
              .join(','),
          'lng': points
              .map((point) => _coord(_text(point, 'geoLong')))
              .join(','),
        });
      }

      for (final tag in ['Vor', 'Dme', 'Tcn', 'Ndb']) {
        for (final nav in root.findElements(tag)) {
          final uid = _child(nav, '${tag}Uid');
          final range = _parseRange(_text(nav, 'txtRmk'));
          batch.insert('Navaids', {
            'id': state.navaidId++,
            'countryId': countryId,
            'name': _text(nav, 'txtName').ifEmpty(_text(uid, 'codeId')),
            'type': _text(nav, 'codeType').ifEmpty(tag.toUpperCase()),
            'callsign': _text(uid, 'codeId'),
            'latitude': _coord(_text(uid, 'geoLat')),
            'longitude': _coord(_text(uid, 'geoLong')),
            'elevation': _toInt(_text(nav, 'valElev')),
            'elevationUnit': _text(nav, 'uomDistVer').ifEmpty('ft'),
            'frequency': _text(
              nav,
              'valFreq',
            ).ifEmpty(_text(nav, 'valGhostFreq')),
            'channel': _text(nav, 'codeChannel'),
            'range': range.$1,
            'rangeUnit': range.$2,
          });
        }
      }
      await batch.commit(noResult: true);
    });
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

xml.XmlElement? _child(xml.XmlElement? element, String name) =>
    element?.getElement(name);

String _text(xml.XmlElement? element, String name, [String fallback = '']) =>
    element?.getElement(name)?.innerText.trim() ?? fallback;

String _childUidCode(xml.XmlElement? element, String uidName) =>
    _text(_child(element, uidName), 'codeId');

String _uidKey(xml.XmlElement? element) =>
    element?.getAttribute('mid') ?? _text(element, 'codeId');

int _toInt(String value) =>
    int.tryParse(double.tryParse(value)?.toStringAsFixed(0) ?? '') ?? 0;

double _coord(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return 0;
  final hemi = trimmed.substring(trimmed.length - 1).toUpperCase();
  final sign = (hemi == 'S' || hemi == 'W') ? -1 : 1;
  final number = ['N', 'S', 'E', 'W'].contains(hemi)
      ? trimmed.substring(0, trimmed.length - 1)
      : trimmed;
  return sign * (double.tryParse(number) ?? 0);
}

String _airportType(String codeType, String name) {
  final upperCode = codeType.toUpperCase();
  final upperName = name.toUpperCase();
  if (upperCode == 'HP') return 'HELI_CIVIL';
  if (upperName.contains('MIL')) return 'AD_MIL';
  if (upperCode == 'AD') return 'AF_CIVIL';
  return upperCode.isEmpty ? 'AD' : upperCode;
}

String _normalizeSurface(String value) {
  final upper = value.toUpperCase();
  return {
        'ASPHALT': 'ASPH',
        'ASPH': 'ASPH',
        'CONCRETE': 'CONC',
        'CONC': 'CONC',
        'GRASS': 'GRAS',
        'GRAS': 'GRAS',
        'GRAVEL': 'GRVL',
        'GRVL': 'GRVL',
        'SAND': 'SAND',
        'SNOW': 'SNOW',
        'WATER': 'WATE',
        'WATE': 'WATE',
        'SOIL': 'SOIL',
      }[upper] ??
      (upper.length > 4 ? upper.substring(0, 4) : upper);
}

String _airspaceFloorRef(String code) =>
    code.toUpperCase() == 'STD' ? 'STD' : 'MSL';

String _airspaceUnit(String unit) => unit.toUpperCase() == 'FL' ? 'FL' : 'ft';

String _mapAirspaceCategory(String codeType) {
  final upper = codeType.toUpperCase();
  return {
        'PROTECT': 'RESTRICTED',
        'D': 'DANGER',
        'R': 'RESTRICTED',
        'P': 'PROHIBITED',
        'CTR': 'CTR',
        'TMA': 'D',
        'CBA': 'RESTRICTED',
        'TRA': 'RESTRICTED',
        'TSA': 'RESTRICTED',
        'GLIDING': 'GLIDING',
        'RMZ': 'RMZ',
      }[upper] ??
      (upper.isEmpty ? 'D' : upper);
}

(String, String) _parseRange(String remark) {
  final match = RegExp(
    r'DOC:\s*([0-9]+(?:\.[0-9]+)?)\s*NM',
    caseSensitive: false,
  ).firstMatch(remark);
  return match == null ? ('', '') : (match.group(1)!, 'nm');
}
