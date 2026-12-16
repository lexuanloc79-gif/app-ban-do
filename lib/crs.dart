import 'package:proj4dart/proj4dart.dart' as p4;

/// Tuỳ chọn người dùng chọn khi mở file.
class ImportOptions {
  const ImportOptions({
    required this.geographic,
    this.lon0 = 105.0,
    this.k = 0.9999,
    this.swapXY = false,
  });

  /// true: toạ độ đã là kinh/vĩ độ (WGS84 hoặc VN-2000 địa lý).
  final bool geographic;
  final double lon0;
  final double k;

  /// Hoán đổi X/Y (nhiều file VN-2000 ghi X = hướng Bắc).
  final bool swapXY;
}

class CrsPreset {
  const CrsPreset(this.label, this.lon0, this.k);
  final String label;
  final double lon0;
  final double k;
}

const kVn2000Presets = <CrsPreset>[
  CrsPreset("Múi 3° - KTT 103°00'", 103.0, 0.9999),
  CrsPreset("Múi 3° - KTT 104°00'", 104.0, 0.9999),
  CrsPreset("Múi 3° - KTT 104°30'", 104.5, 0.9999),
  CrsPreset("Múi 3° - KTT 104°45'", 104.75, 0.9999),
  CrsPreset("Múi 3° - KTT 105°00' (vd: Hà Nội, Cần Thơ)", 105.0, 0.9999),
  CrsPreset("Múi 3° - KTT 105°30'", 105.5, 0.9999),
  CrsPreset("Múi 3° - KTT 105°45' (vd: TP.HCM, Hải Phòng)", 105.75, 0.9999),
  CrsPreset("Múi 3° - KTT 106°00'", 106.0, 0.9999),
  CrsPreset("Múi 3° - KTT 106°15'", 106.25, 0.9999),
  CrsPreset("Múi 3° - KTT 106°30'", 106.5, 0.9999),
  CrsPreset("Múi 3° - KTT 107°00' (vd: Huế)", 107.0, 0.9999),
  CrsPreset("Múi 3° - KTT 107°15'", 107.25, 0.9999),
  CrsPreset("Múi 3° - KTT 107°30'", 107.5, 0.9999),
  CrsPreset("Múi 3° - KTT 107°45' (vd: Đà Nẵng)", 107.75, 0.9999),
  CrsPreset("Múi 3° - KTT 108°00'", 108.0, 0.9999),
  CrsPreset("Múi 3° - KTT 108°15'", 108.25, 0.9999),
  CrsPreset("Múi 3° - KTT 108°30'", 108.5, 0.9999),
  CrsPreset("Múi 6° - KTT 105°00' (UTM 48N)", 105.0, 0.9996),
  CrsPreset("Múi 6° - KTT 111°00' (UTM 49N)", 111.0, 0.9996),
];

/// 7 tham số VN-2000 -> WGS84. Hãy đối chiếu với tham số do cơ quan đo đạc
/// địa phương cung cấp nếu cần độ chính xác cao.
const _towgs84 =
    '-191.90441429,-39.30318279,-111.45032835,-0.00928836,0.01975479,-0.00427372,0.252906278';

String vn2000Def(double lon0, double k) =>
    '+proj=tmerc +lat_0=0 +lon_0=$lon0 +k=$k +x_0=500000 +y_0=0 '
    '+ellps=WGS84 +towgs84=$_towgs84 +units=m +no_defs';

int _counter = 0;

class CoordTransformer {
  CoordTransformer(this.options) {
    if (!options.geographic) {
      _src = p4.Projection.add('VN2000_${_counter++}', vn2000Def(options.lon0, options.k));
      _dst = p4.Projection.get('EPSG:4326')!;
    }
  }

  final ImportOptions options;
  p4.Projection? _src;
  p4.Projection? _dst;

  /// Trả về (kinh độ, vĩ độ) WGS84.
  (double, double) toLngLat(double x, double y) {
    if (options.swapXY) {
      final t = x;
      x = y;
      y = t;
    }
    if (options.geographic) return (x, y);
    final r = _src!.transform(_dst!, p4.Point(x: x, y: y));
    return (r.x, r.y);
  }
}

/// Đoán tuỳ chọn từ bbox của SHP và nội dung .prj (nếu có).
ImportOptions guessOptions(List<double> box, String? prj) {
  final xmin = box[0], ymin = box[1], xmax = box[2], ymax = box[3];
  final looksGeo = xmin.abs() <= 180 &&
      xmax.abs() <= 180 &&
      ymin.abs() <= 90 &&
      ymax.abs() <= 90;
  var lon0 = 105.0;
  var k = 0.9999;
  if (prj != null) {
    final m = RegExp(r'central_meridian"?\s*,\s*([0-9.\-]+)', caseSensitive: false)
        .firstMatch(prj);
    final s = RegExp(r'scale_factor"?\s*,\s*([0-9.\-]+)', caseSensitive: false)
        .firstMatch(prj);
    if (m != null) lon0 = double.tryParse(m.group(1)!) ?? lon0;
    if (s != null) k = double.tryParse(s.group(1)!) ?? k;
  }
  // Hướng Bắc (~0,5-2,7 triệu) đứng ở X và hướng Đông (~0,2-0,8 triệu) ở Y => hoán đổi.
  final swap = !looksGeo && xmin > 1000000 && ymin < 1000000;
  return ImportOptions(geographic: looksGeo, lon0: lon0, k: k, swapXY: swap);
}
