import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'cad_native.dart';
import 'crs.dart';
import 'dxf_reader.dart';
import 'geo.dart';
import 'kml_reader.dart';
import 'shp_reader.dart';

void main() => runApp(const MapViewerApp());

class MapViewerApp extends StatelessWidget {
  const MapViewerApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Bản đồ thửa đất',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
        home: const MapPage(),
      );
}

enum BaseMapStyle { hybrid, satellite, street }

class LayerData {
  LayerData(this.name, this.shp, this.dbf,
      {this.dxf = false, this.cad = false, this.kml = false, this.kmz = false});
  final String name;
  final Uint8List shp;
  final Uint8List? dbf;
  final bool dxf;
  final bool cad;
  final bool kml;
  final bool kmz;
}

List<double> layerBox(LayerData l) {
  if (!l.dxf && !l.cad && !l.kml && !l.kmz) return ShpReader.headerBox(l.shp);
  var a = double.infinity, b = double.infinity, c = -double.infinity, d = -double.infinity;
  final feats = (l.kml || l.kmz)
      ? KmlReader.read(l.shp, isKmz: l.kmz)
      : (l.cad ? CadNative.read(l.shp) : DxfReader.read(l.shp));
  for (final f in feats) {
    for (final p in f.parts) {
      for (var i = 0; i + 1 < p.length; i += 2) {
        if (p[i] < a) a = p[i];
        if (p[i] > c) c = p[i];
        if (p[i + 1] < b) b = p[i + 1];
        if (p[i + 1] > d) d = p[i + 1];
      }
    }
  }
  return [a, b, c, d];
}

class LoadJob {
  LoadJob(this.layers, this.options);
  final List<LayerData> layers;
  final ImportOptions options;
}

List<RawFeature> runLoadJob(LoadJob job) {
  final tr = CoordTransformer(job.options);
  final out = <RawFeature>[];
  for (final l in job.layers) {
    final feats = (l.kml || l.kmz)
        ? KmlReader.read(l.shp, isKmz: l.kmz)
        : (l.cad
            ? CadNative.read(l.shp)
            : (l.dxf ? DxfReader.read(l.shp) : ShpReader.read(l.shp, l.dbf)));
    for (final f in feats) {
      final np = <List<double>>[];
      for (final p in f.parts) {
        final q = List<double>.filled(p.length, 0);
        for (var i = 0; i + 1 < p.length; i += 2) {
          final (lng, lat) = tr.toLngLat(p[i], p[i + 1]);
          q[i] = lng;
          q[i + 1] = lat;
        }
        np.add(q);
      }
      out.add(RawFeature(f.kind, np, f.attrs)..layer = l.name);
    }
  }
  return out;
}

class MapPage extends StatefulWidget {
  const MapPage({super.key});

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  static const _maxShown = 1500;

  final MapController _mapCtrl = MapController();
  BaseMapStyle _mapStyle = BaseMapStyle.hybrid;
  LatLng? _myPos;
  bool _loading = false;
  double _zoom = 5.5;
  double _opacity = 0.25;

  List<Feature> _all = [];
  List<Feature> _visible = [];
  int _inView = 0;
  Feature? _selected;
  String _title = '';

  List<Polygon> _polygons = [];
  List<Polyline> _polylines = [];
  List<Marker> _markers = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLocation(move: false));
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _ensureLocation({bool move = true}) async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      if (move) _snack('Hãy bật GPS/dịch vụ vị trí của điện thoại.');
      return;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm != LocationPermission.whileInUse && perm != LocationPermission.always) {
      if (move) _snack('Chưa được cấp quyền vị trí. Hãy cấp quyền trong Cài đặt.');
      return;
    }
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      );
      final ll = LatLng(pos.latitude, pos.longitude);
      if (mounted) {
        setState(() => _myPos = ll);
        _buildShapes();
        if (move) {
          _mapCtrl.move(ll, 17);
          _refresh();
        }
      }
    } catch (e) {
      if (move) _snack('Không lấy được vị trí: $e');
    }
  }
  Future<void> _pickAndOpen() async {
    final res = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      withData: true,
      type: FileType.custom,
      allowedExtensions: ['shp', 'dbf', 'prj', 'cpg', 'shx', 'dxf', 'dwg', 'dgn', 'kml', 'kmz', 'zip'],
    );
    if (res == null || res.files.isEmpty) return;

    final files = <String, Uint8List>{};
    for (final f in res.files) {
      final bytes = f.bytes;
      if (bytes == null) continue;
      final name = f.name.toLowerCase();
      if (name.endsWith('.zip')) {
        try {
          final arc = ZipDecoder().decodeBytes(bytes);
          for (final e in arc) {
            if (e.isFile) {
              files[e.name.toLowerCase()] = Uint8List.fromList(e.content as List<int>);
            }
          }
        } catch (_) {
          _snack('Không giải nén được file zip.');
        }
      } else {
        files[name] = bytes;
      }
    }

    final layers = <LayerData>[];
    String? prjText;
        for (final key in files.keys.where((k) =>
        k.endsWith('.shp') ||
        k.endsWith('.dxf') ||
        k.endsWith('.dwg') ||
        k.endsWith('.dgn') ||
        k.endsWith('.kml') ||
        k.endsWith('.kmz'))) {
      final isDxf = key.endsWith('.dxf');
      final isCad = key.endsWith('.dwg') || key.endsWith('.dgn');
      final isKml = key.endsWith('.kml');
      final isKmz = key.endsWith('.kmz');
      final base = key.substring(0, key.length - 4);
      final shortName = base.split('/').last;
      final needDbf = !isDxf && !isCad && !isKml && !isKmz;
      layers.add(LayerData(shortName, files[key]!, needDbf ? files['$base.dbf'] : null,
          dxf: isDxf, cad: isCad, kml: isKml, kmz: isKmz));
      final prj = files['$base.prj'];
      if (prjText == null && prj != null) prjText = String.fromCharCodes(prj);
    }

    if (layers.isEmpty) {
      _snack('Chưa có file bản đồ. Hãy chọn .shp, .dxf, .dwg, .dgn hoặc file .zip.');
      return;
    }

    ImportOptions guess;
    try {
      guess = guessOptions(await compute(layerBox, layers.first), prjText);
    } catch (_) {
      guess = const ImportOptions(geographic: false);
    }
    if (!mounted) return;
    final opts = await _askCrs(guess);
    if (opts == null) return;

    setState(() => _loading = true);
    try {
      final raws = await compute(runLoadJob, LoadJob(layers, opts));
      final feats = <Feature>[];
      var i = 0;
      for (final r in raws) {
        feats.add(Feature(i++, r));
      }
      if (feats.isEmpty) {
        _snack('File không có đối tượng nào.');
        return;
      }
      final bad = feats.any((f) =>
          !f.minLat.isFinite ||
          f.minLat < 0 || f.maxLat > 30 || f.minLng < 100 || f.maxLng > 115);
      _all = feats;
      _selected = null;
      _title = layers.map((l) => l.name).join(', ');
      _fitAll();
      _refresh();
      if (bad) {
        _snack('Cảnh báo: có toạ độ nằm ngoài Việt Nam. Hãy kiểm tra lại múi chiếu / hoán đổi X-Y.');
      } else {
        _snack('Đã mở ${feats.length} đối tượng.');
      }
    } catch (e) {
      _snack('Lỗi đọc file: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<ImportOptions?> _askCrs(ImportOptions guess) {
    var geographic = guess.geographic;
    var idx = kVn2000Presets.indexWhere((p) => p.lon0 == guess.lon0 && p.k == guess.k);
    if (idx < 0) idx = 4;
    var swap = guess.swapXY;

    return showDialog<ImportOptions>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Hệ toạ độ của file'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              RadioListTile<bool>(
                value: true,
                groupValue: geographic,
                onChanged: (v) => setS(() => geographic = v!),
                title: const Text('Kinh/vĩ độ (WGS84)'),
                dense: true,
              ),
              RadioListTile<bool>(
                value: false,
                groupValue: geographic,
                onChanged: (v) => setS(() => geographic = v!),
                title: const Text('VN-2000 (toạ độ phẳng, mét)'),
                dense: true,
              ),
              if (!geographic) ...[
                DropdownButton<int>(
                  isExpanded: true,
                  value: idx,
                  items: [
                    for (var i = 0; i < kVn2000Presets.length; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Text(kVn2000Presets[i].label,
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => setS(() => idx = v!),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    'Chọn đúng kinh tuyến trục theo tỉnh/thành của bản đồ.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
              CheckboxListTile(
                value: swap,
                onChanged: (v) => setS(() => swap = v ?? false),
                title: const Text('Hoán đổi X ↔ Y'),
                subtitle: const Text('Bật nếu bản đồ bị lệch/nằm sai chỗ'),
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Huỷ')),
            FilledButton(
              onPressed: () => Navigator.pop(
                ctx,
                ImportOptions(
                  geographic: geographic,
                  lon0: kVn2000Presets[idx].lon0,
                  k: kVn2000Presets[idx].k,
                  swapXY: swap,
                ),
              ),
              child: const Text('Mở'),
            ),
          ],
        ),
      ),
    );
  }

  void _fitAll() {
    if (_all.isEmpty) return;
    var minLat = 90.0, maxLat = -90.0, minLng = 180.0, maxLng = -180.0;
    for (final f in _all) {
      if (f.minLat < minLat) minLat = f.minLat;
      if (f.maxLat > maxLat) maxLat = f.maxLat;
      if (f.minLng < minLng) minLng = f.minLng;
      if (f.maxLng > maxLng) maxLng = f.maxLng;
    }
    if (maxLat - minLat < 1e-7 && maxLng - minLng < 1e-7) {
      _mapCtrl.move(LatLng(minLat, minLng), 18);
    } else {
      _mapCtrl.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds(LatLng(minLat, minLng), LatLng(maxLat, maxLng)),
          padding: const EdgeInsets.all(60),
        ),
      );
    }
    Future.delayed(const Duration(milliseconds: 200), _refresh);
  }

  void _refresh() {
    if (!mounted) return;
    _zoom = _mapCtrl.camera.zoom;
    if (_all.isEmpty) return;
    final b = _mapCtrl.camera.visibleBounds;
    final vis = <Feature>[];
    var count = 0;
    for (final f in _all) {
      if (f.intersects(b)) {
        count++;
        if (vis.length < _maxShown) vis.add(f);
      }
    }
    _visible = vis;
    _inView = count;
    _buildShapes();
  }
  void _buildShapes() {
    final polys = <Polygon>[];
    final lines = <Polyline>[];
    final marks = <Marker>[];

    for (final f in _visible) {
      final sel = f.id == _selected?.id;
      final stroke = sel ? Colors.redAccent : Colors.yellowAccent.shade700;
      final fillA = (((sel ? (_opacity < 0.35 ? 0.35 : _opacity) : _opacity)) * 255).round();
      final fill = (sel ? Colors.red : Colors.orange).withAlpha(fillA);

      switch (f.kind) {
        case GeomKind.polygon:
          for (final poly in f.polygons) {
            polys.add(Polygon(
              points: poly[0],
              holePointsList: poly.length > 1 ? poly.sublist(1) : null,
              borderColor: stroke,
              borderStrokeWidth: sel ? 4 : 2,
              color: fill,
            ));
          }
          break;
        case GeomKind.line:
          for (final part in f.parts) {
            lines.add(Polyline(
              points: part,
              color: sel ? Colors.redAccent : Colors.cyanAccent,
              strokeWidth: sel ? 5 : 3,
            ));
          }
          break;
        case GeomKind.point:
          for (final part in f.parts) {
            for (final q in part) {
              marks.add(Marker(
                point: q,
                width: 36,
                height: 36,
                child: GestureDetector(
                  onTap: () => _select(f, q),
                  child: Icon(
                    Icons.location_on,
                    color: sel ? Colors.red : Colors.lightBlueAccent,
                    size: 32,
                  ),
                ),
              ));
            }
          }
          break;
      }
    }

    if (_myPos != null) {
      marks.add(Marker(
        point: _myPos!,
        width: 24,
        height: 24,
        child: Container(
          decoration: BoxDecoration(
            color: Colors.blue,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 3),
            boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black45)],
          ),
        ),
      ));
    }

    if (!mounted) return;
    setState(() {
      _polygons = polys;
      _polylines = lines;
      _markers = marks;
    });
  }

  void _onMapTap(TapPosition tapPosition, LatLng p) {
    final tol = 22 * metersPerPixel(p.latitude, _zoom);
    Feature? best;
    for (final f in _visible) {
      if (!f.hit(p, tol)) continue;
      if (best == null) {
        best = f;
        continue;
      }
      int rank(Feature x) => x.kind == GeomKind.point ? 0 : (x.kind == GeomKind.line ? 1 : 2);
      final rb = rank(best), rf = rank(f);
      if (rf < rb || (rf == rb && f.bboxArea < best.bboxArea)) best = f;
    }
    if (best != null) _select(best, p);
  }

  Future<void> _select(Feature f, LatLng tap) async {
    setState(() => _selected = f);
    _buildShapes();
    final dest = f.centroid();
    final kindLabel = switch (f.kind) {
      GeomKind.polygon => 'Thửa đất / vùng',
      GeomKind.line => 'Tuyến / đường',
      GeomKind.point => 'Điểm',
    };

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.5,
        minChildSize: 0.25,
        maxChildSize: 0.92,
        builder: (ctx, sc) => ListView(
          controller: sc,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            Text(kindLabel, style: Theme.of(ctx).textTheme.titleLarge),
            Text('Lớp: ${f.layer}  •  Toạ độ: ${_fmt(dest)}',
                style: Theme.of(ctx).textTheme.bodySmall),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                onPressed: () => _openGoogleMaps(dest),
                icon: const Icon(Icons.directions),
                label: const Text('Chỉ đường'),
              ),
              OutlinedButton.icon(
                onPressed: () => _openOtherApp(dest),
                icon: const Icon(Icons.map_outlined),
                label: const Text('Ứng dụng khác'),
              ),
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _fmt(dest)));
                  _snack('Đã sao chép toạ độ.');
                },
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('Sao chép toạ độ'),
              ),
            ]),
            const Divider(height: 28),
            if (f.attrs.isEmpty)
              const Text('Không có thông tin thuộc tính.')
            else
              for (final e in f.attrs.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(
                      width: 130,
                      child: Text(e.key,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    Expanded(
                      child: SelectableText(e.value.isEmpty ? '—' : e.value),
                    ),
                  ]),
                ),
          ],
        ),
      ),
    );
    if (mounted) {
      setState(() => _selected = null);
      _buildShapes();
    }
  }

  String _fmt(LatLng p) =>
      '${p.latitude.toStringAsFixed(6)}, ${p.longitude.toStringAsFixed(6)}';

  Future<void> _openGoogleMaps(LatLng d) async {
    final uri = Uri.parse(
        'https://google.com{d.latitude},${d.longitude}&travelmode=driving');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _snack('Không mở được Google Maps.');
    }
  }

  Future<void> _openOtherApp(LatLng d) async {
    final uri = Platform.isIOS
        ? Uri.parse('http://apple.com{d.latitude},${d.longitude}&dirflg=d')
        : Uri.parse('geo:${d.latitude},${d.longitude}?q=${d.latitude},${d.longitude}');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _snack('Không tìm thấy ứng dụng bản đồ phù hợp.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(children: [
        FlutterMap(
          mapController: _mapCtrl,
          options: MapOptions(
            initialCenter: const LatLng(16.0, 106.0),
            initialZoom: 5.5,
            maxZoom: 20,
            onTap: _onMapTap,
            onPositionChanged: (pos, hasGesture) {
              _zoom = pos.zoom;
            },
            onMapEvent: (evt) {
              if (evt is MapEventMoveEnd || evt is MapEventFlingAnimationEnd) {
                _refresh();
              }
            },
          ),
          children: [
            if (_mapStyle == BaseMapStyle.satellite || _mapStyle == BaseMapStyle.hybrid)
              TileLayer(
                urlTemplate:
                    'https://arcgisonline.com{z}/{y}/{x}',
                userAgentPackageName: 'vn.mapviewer.app',
                maxNativeZoom: 19,
                maxZoom: 20,
              ),
            if (_mapStyle == BaseMapStyle.hybrid)
              TileLayer(
                urlTemplate:
                    'https://arcgisonline.com{z}/{y}/{x}',
                userAgentPackageName: 'vn.mapviewer.app',
                maxNativeZoom: 19,
                maxZoom: 20,
              ),
            if (_mapStyle == BaseMapStyle.street)
              TileLayer(
                urlTemplate: 'https://openstreetmap.org{z}/{x}/{y}.png',
                userAgentPackageName: 'vn.mapviewer.app',
                maxNativeZoom: 19,
                maxZoom: 20,
              ),
            PolygonLayer(polygons: _polygons),
            PolylineLayer(polylines: _polylines),
            MarkerLayer(markers: _markers),
          ],
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Expanded(
                      child: Text(
                        _all.isEmpty
                            ? 'Chưa mở file bản đồ'
                            : '$_title • ${_all.length} đối tượng',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Mở file SHP / DXF / DWG / DGN / ZIP',
                      icon: const Icon(Icons.folder_open),
                      onPressed: _loading ? null : _pickAndOpen,
                    ),
                    PopupMenuButton<BaseMapStyle>(
                      tooltip: 'Kiểu nền',
                      icon: const Icon(Icons.layers),
                      onSelected: (v) => setState(() => _mapStyle = v),
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                            value: BaseMapStyle.hybrid, child: Text('Vệ tinh + nhãn')),
                        PopupMenuItem(
                            value: BaseMapStyle.satellite, child: Text('Vệ tinh')),
                        PopupMenuItem(
                            value: BaseMapStyle.street, child: Text('Bản đồ đường')),
                      ],
                    ),
                    IconButton(
                      tooltip: 'Phóng toàn bộ',
                      icon: const Icon(Icons.zoom_out_map),
                                            onPressed: _fitAll,
                    ),
                  ]),
                  Row(children: [
                    const Text('Độ mờ', style: TextStyle(fontSize: 12)),
                    Expanded(
                      child: Slider(
                        value: _opacity,
                        onChanged: (v) {
                          setState(() => _opacity = v);
                          _buildShapes();
                        },
                      ),
                    ),
                  ]),
                  if (_inView > _maxShown)
                    Text(
                      'Đang hiện $_maxShown/$_inView đối tượng — hãy phóng to để xem đủ.',
                      style: const TextStyle(fontSize: 12, color: Colors.deepOrange),
                    ),
                ]),
              ),
            ),
          ),
        ),
        if (_loading) const Center(child: CircularProgressIndicator()),
      ]),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _ensureLocation(move: true),
        tooltip: 'Vị trí của tôi',
        child: const Icon(Icons.my_location),
      ),
    );
  }
}

