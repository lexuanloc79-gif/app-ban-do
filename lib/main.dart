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
  LayerData(this.name, this.shp, this.dbf, {this.dxf = false, this.cad = false});
  final String name;
  final Uint8List shp;
  final Uint8List? dbf;
  final bool dxf;
  final bool cad;
}

List<double> layerBox(LayerData l) {
  if (!l.dxf && !l.cad) return ShpReader.headerBox(l.shp);
  var a = double.infinity, b = double.infinity, c = -double.infinity, d = -double.infinity;
  for (final f in (l.cad ? CadNative.read(l.shp) : DxfReader.read(l.shp))) {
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
    for (final f in (l.cad
        ? CadNative.read(l.shp)
        : (l.dxf ? DxfReader.read(l.shp) : ShpReader.read(l.shp, l.dbf)))) {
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
      allowedExtensions: ['shp', 'dbf', 'prj', 'cpg', 'shx', 'dxf', 'dwg', 'dgn', 'zip'],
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
        k.endsWith('.shp') || k.endsWith('.dxf') || k.endsWith('.dwg') || k.endsWith('.dgn'))) {
      final isDxf = key.endsWith('.dxf');
      final isCad = key.endsWith('.dwg') || key.endsWith('.dgn');
      final base = key.substring(0, key.length - 4);
      final shortName = base.split('/').last;
      layers.add(LayerData(shortName, files[key]!, (isDxf || isCad) ? null : files['$base.dbf'],
          dxf: isDxf, cad: isCad));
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
