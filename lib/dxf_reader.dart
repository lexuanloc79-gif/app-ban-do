import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'shp_reader.dart';

class _P {
  _P(this.code, this.val);
  final int code;
  final String val;
}

class _Ent {
  _Ent(this.type);
  final String type;
  final List<_P> p = [];
}

class TextLabel {
  TextLabel(this.x, this.y, this.text);
  final double x, y;
  final String text;
}

/// Đọc DXF dạng văn bản (ASCII DXF) bằng Dart thuần.
/// Hỗ trợ: LINE, LWPOLYLINE, POLYLINE/VERTEX, CIRCLE, ARC, POINT, INSERT,
/// TEXT/MTEXT (gắn làm "Nhãn" vào thửa đất chứa nó).
/// Chưa hỗ trợ: cung bulge, SPLINE, ELLIPSE, HATCH, nội dung block, DXF nhị phân.
class DxfReader {
  static List<RawFeature> read(Uint8List bytes) {
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      text = latin1.decode(bytes);
    }
    final lines = text.split('\n');

    // 1) Tách các thực thể trong section ENTITIES.
    final ents = <_Ent>[];
    var inEntities = false;
    var expectName = false;
    _Ent? cur;
    for (var i = 0; i + 1 < lines.length; i += 2) {
      final code = int.tryParse(lines[i].trim());
      if (code == null) continue;
      final val = lines[i + 1].replaceAll('\r', '').trim();
      if (code == 0) {
        if (val == 'SECTION') {
          expectName = true;
          cur = null;
        } else if (val == 'ENDSEC') {
          if (inEntities) break;
          cur = null;
        } else if (inEntities) {
          cur = _Ent(val);
          ents.add(cur);
        }
        continue;
      }
      if (expectName && code == 2) {
        inEntities = val == 'ENTITIES';
        expectName = false;
        continue;
      }
      cur?.p.add(_P(code, val));
    }

    // 2) Chuyển thực thể thành đối tượng.
    final out = <RawFeature>[];
    final texts = <TextLabel>[];
    _Ent? oldPoly;
    var oldVerts = <double>[];

    void flushOld() {
      final e = oldPoly;
      if (e != null && oldVerts.length >= 4) {
        final closed = (((_int(e, 70)) ?? 0) & 1) == 1;
        _addPoly(out, e, 'POLYLINE', List<double>.from(oldVerts), closed);
      }
      oldPoly = null;
      oldVerts = <double>[];
    }

    for (final e in ents) {
      switch (e.type) {
        case 'POLYLINE':
          flushOld();
          oldPoly = e;
          break;
        case 'VERTEX':
          if (oldPoly != null) {
            final x = _num(e, 10), y = _num(e, 20);
            if (x != null && y != null) oldVerts.addAll([x, y]);
          }
          break;
        case 'SEQEND':
          flushOld();
          break;
        case 'LINE':
          final x1 = _num(e, 10), y1 = _num(e, 20), x2 = _num(e, 11), y2 = _num(e, 21);
          if (x1 != null && y1 != null && x2 != null && y2 != null) {
            out.add(RawFeature(GeomKind.line, [[x1, y1, x2, y2]], _attrs(e, 'LINE')));
          }
          break;
        case 'LWPOLYLINE':
          final xy = <double>[];
          double? px;
          for (final q in e.p) {
            if (q.code == 10) {
              px = double.tryParse(q.val);
            } else if (q.code == 20 && px != null) {
              final y = double.tryParse(q.val);
              if (y != null) xy.addAll([px, y]);
              px = null;
            }
          }
          final closed = (((_int(e, 70)) ?? 0) & 1) == 1;
          _addPoly(out, e, 'LWPOLYLINE', xy, closed);
          break;
        case 'CIRCLE':
          final cx = _num(e, 10), cy = _num(e, 20), r = _num(e, 40);
          if (cx != null && cy != null && r != null && r > 0) {
            final pts = <double>[];
            for (var i = 0; i <= 48; i++) {
              final a = 2 * math.pi * i / 48;
              pts.addAll([cx + r * math.cos(a), cy + r * math.sin(a)]);
            }
            out.add(RawFeature(GeomKind.line, [pts], _attrs(e, 'CIRCLE')));
          }
          break;
        case 'ARC':
          final cx = _num(e, 10), cy = _num(e, 20), r = _num(e, 40);
          final a1 = _num(e, 50), a2raw = _num(e, 51);
          if (cx != null && cy != null && r != null && a1 != null && a2raw != null && r > 0) {
            var a2 = a2raw;
            if (a2 <= a1) a2 += 360;
            final steps = math.max(2, ((a2 - a1) / 5).ceil());
            final pts = <double>[];
            for (var i = 0; i <= steps; i++) {
              final a = (a1 + (a2 - a1) * i / steps) * math.pi / 180;
              pts.addAll([cx + r * math.cos(a), cy + r * math.sin(a)]);
            }
            out.add(RawFeature(GeomKind.line, [pts], _attrs(e, 'ARC')));
          }
          break;
        case 'POINT':
          final x = _num(e, 10), y = _num(e, 20);
          if (x != null && y != null) {
            out.add(RawFeature(GeomKind.point, [[x, y]], _attrs(e, 'POINT')));
          }
          break;
        case 'INSERT':
          final x = _num(e, 10), y = _num(e, 20);
          if (x != null && y != null) {
            final a = _attrs(e, 'INSERT');
            final name = _str(e, 2);
            if (name != null) a['Block'] = name;
            out.add(RawFeature(GeomKind.point, [[x, y]], a));
          }
          break;
        case 'TEXT':
        case 'MTEXT':
          final x = _num(e, 10), y = _num(e, 20);
          final t = _clean(_str(e, 1) ?? '');
          if (x != null && y != null && t.isNotEmpty) texts.add(TextLabel(x, y, t));
          break;
        default:
          break;
      }
    }
    flushOld();

    attachLabels(out, texts);
    return out;
  }

  static void _addPoly(List<RawFeature> out, _Ent e, String type, List<double> xy, bool closed) {
    if (xy.length < 4) return;
    if (closed && xy.length >= 6) {
      final ring = List<double>.from(xy);
      if (ring[0] != ring[ring.length - 2] || ring[1] != ring[ring.length - 1]) {
        ring.addAll([ring[0], ring[1]]);
      }
      out.add(RawFeature(GeomKind.polygon, [ring], _attrs(e, type)));
    } else {
      out.add(RawFeature(GeomKind.line, [xy], _attrs(e, type)));
    }
  }

  /// Gắn nội dung TEXT/MTEXT vào thửa (đa giác nhỏ nhất) chứa điểm chèn.
  static void attachLabels(List<RawFeature> out, List<TextLabel> texts) {
    if (texts.isEmpty) return;
    final polys = out.where((f) => f.kind == GeomKind.polygon).toList();
    if (polys.isEmpty || texts.length * polys.length > 50000000) return;
    final box = <List<double>>[];
    for (final f in polys) {
      final r = f.parts[0];
      var a = double.infinity, b = a, c = -a, d = c;
      for (var i = 0; i + 1 < r.length; i += 2) {
        if (r[i] < a) a = r[i];
        if (r[i] > c) c = r[i];
        if (r[i + 1] < b) b = r[i + 1];
        if (r[i + 1] > d) d = r[i + 1];
      }
      box.add([a, b, c, d, (c - a) * (d - b)]);
    }
    for (final t in texts) {
      var best = -1;
      var bestA = double.infinity;
      for (var k = 0; k < polys.length; k++) {
        final bx = box[k];
        if (t.x < bx[0] || t.x > bx[2] || t.y < bx[1] || t.y > bx[3]) continue;
        if (bx[4] >= bestA) continue;
        if (_inRing(t.x, t.y, polys[k].parts[0])) {
          best = k;
          bestA = bx[4];
        }
      }
      if (best >= 0) {
        final a = polys[best].attrs;
        a['Nhãn'] = a.containsKey('Nhãn') ? '${a['Nhãn']} / ${t.text}' : t.text;
      }
    }
  }

  static bool _inRing(double x, double y, List<double> r) {
    var inside = false;
    final n = r.length ~/ 2;
    for (var i = 0, j = n - 1; i < n; j = i++) {
      final xi = r[2 * i], yi = r[2 * i + 1], xj = r[2 * j], yj = r[2 * j + 1];
      if ((yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) {
        inside = !inside;
      }
    }
    return inside;
  }

  static String _clean(String s) => s
      .replaceAll(r'\P', ' ')
      .replaceAll(RegExp(r'\\[A-Za-z][^;\\]*;'), '')
      .replaceAll(RegExp(r'[{}]'), '')
      .trim();

  static String? _str(_Ent e, int code) {
    for (final q in e.p) {
      if (q.code == code) return q.val;
    }
    return null;
  }

  static double? _num(_Ent e, int code) {
    final s = _str(e, code);
    return s == null ? null : double.tryParse(s);
  }

  static int? _int(_Ent e, int code) {
    final s = _str(e, code);
    return s == null ? null : int.tryParse(s);
  }

  static Map<String, String> _attrs(_Ent e, String type) {
    final m = <String, String>{'Loại': type};
    final layer = _str(e, 8);
    if (layer != null) m['Layer'] = layer;
    final color = _str(e, 62);
    if (color != null) m['Màu (ACI)'] = color;
    final handle = _str(e, 5);
    if (handle != null) m['Handle'] = handle;
    return m;
  }
}
