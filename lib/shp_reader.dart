import 'dart:convert';
import 'dart:typed_data';

enum GeomKind { point, line, polygon }

/// Một đối tượng thô đọc từ SHP (toạ độ x,y phẳng).
class RawFeature {
  RawFeature(this.kind, this.parts, this.attrs);
  final GeomKind kind;

  /// Mỗi phần là một dãy x0,y0,x1,y1,...
  final List<List<double>> parts;
  final Map<String, String> attrs;
  String layer = '';
}

class ShpReader {
  static List<RawFeature> read(Uint8List shp, Uint8List? dbf) {
    if (shp.length < 100) throw const FormatException('File SHP quá ngắn');
    final bd = ByteData.sublistView(shp);
    if (bd.getInt32(0, Endian.big) != 9994) {
      throw const FormatException('Không phải file SHP hợp lệ');
    }
    final declared = bd.getInt32(24, Endian.big) * 2;
    final end = declared.clamp(100, shp.length);
    final attrs = dbf == null ? <Map<String, String>>[] : DbfReader.read(dbf);

    final out = <RawFeature>[];
    var pos = 100;
    var idx = 0;
    while (pos + 12 <= end) {
      final contentLen = bd.getInt32(pos + 4, Endian.big) * 2;
      final start = pos + 8;
      pos = start + contentLen;
      if (contentLen < 4 || pos > shp.length) break;
      final a = idx < attrs.length ? attrs[idx] : <String, String>{};
      idx++;

      final type = bd.getInt32(start, Endian.little);
      final t = type > 20 ? type - 20 : (type > 10 ? type - 10 : type);
      switch (t) {
        case 1: // Point
          out.add(RawFeature(GeomKind.point, [
            [
              bd.getFloat64(start + 4, Endian.little),
              bd.getFloat64(start + 12, Endian.little)
            ]
          ], a));
          break;
        case 8: // MultiPoint
          final n = bd.getInt32(start + 36, Endian.little);
          final parts = <List<double>>[];
          for (var i = 0; i < n; i++) {
            final o = start + 40 + i * 16;
            parts.add([
              bd.getFloat64(o, Endian.little),
              bd.getFloat64(o + 8, Endian.little)
            ]);
          }
          if (parts.isNotEmpty) out.add(RawFeature(GeomKind.point, parts, a));
          break;
        case 3: // PolyLine
        case 5: // Polygon
          final nParts = bd.getInt32(start + 36, Endian.little);
          final nPts = bd.getInt32(start + 40, Endian.little);
          final partsOff = start + 44;
          final ptsOff = partsOff + 4 * nParts;
          final starts = <int>[
            for (var i = 0; i < nParts; i++)
              bd.getInt32(partsOff + 4 * i, Endian.little)
          ];
          final parts = <List<double>>[];
          for (var i = 0; i < nParts; i++) {
            final s = starts[i];
            final e = i + 1 < nParts ? starts[i + 1] : nPts;
            final arr = List<double>.filled((e - s) * 2, 0);
            for (var k = s; k < e; k++) {
              final o = ptsOff + k * 16;
              arr[(k - s) * 2] = bd.getFloat64(o, Endian.little);
              arr[(k - s) * 2 + 1] = bd.getFloat64(o + 8, Endian.little);
            }
            parts.add(arr);
          }
          if (parts.isNotEmpty) {
            out.add(RawFeature(
                t == 3 ? GeomKind.line : GeomKind.polygon, parts, a));
          }
          break;
        default:
          break; // Null shape / MultiPatch: bỏ qua
      }
    }
    return out;
  }

  /// Đọc nhanh bbox từ header: [xmin, ymin, xmax, ymax].
  static List<double> headerBox(Uint8List shp) {
    final bd = ByteData.sublistView(shp);
    return [
      bd.getFloat64(36, Endian.little),
      bd.getFloat64(44, Endian.little),
      bd.getFloat64(52, Endian.little),
      bd.getFloat64(60, Endian.little),
    ];
  }
}

class _Field {
  _Field(this.name, this.len);
  final String name;
  final int len;
}

class DbfReader {
  static List<Map<String, String>> read(Uint8List b) {
    if (b.length < 33) return [];
    final bd = ByteData.sublistView(b);
    final n = bd.getUint32(4, Endian.little);
    final headerLen = bd.getUint16(8, Endian.little);
    final recLen = bd.getUint16(10, Endian.little);

    final fields = <_Field>[];
    var p = 32;
    while (p + 32 <= headerLen && b[p] != 0x0D) {
      var e = p;
      while (e < p + 11 && b[e] != 0) {
        e++;
      }
      fields.add(_Field(latin1.decode(b.sublist(p, e)), b[p + 16]));
      p += 32;
    }

    final out = <Map<String, String>>[];
    for (var i = 0; i < n; i++) {
      final off = headerLen + i * recLen;
      if (off + recLen > b.length) break;
      var o = off + 1; // byte đầu là cờ xoá
      final m = <String, String>{};
      for (final f in fields) {
        m[f.name] = _decode(b.sublist(o, o + f.len));
        o += f.len;
      }
      out.add(m);
    }
    return out;
  }

  static String _decode(Uint8List raw) {
    var end = raw.length;
    while (end > 0 && (raw[end - 1] == 0x20 || raw[end - 1] == 0)) {
      end--;
    }
    final s = raw.sublist(0, end);
    try {
      return utf8.decode(s).trim();
    } on FormatException {
      // TCVN3 / Windows-1258 chưa hỗ trợ: hãy chuyển sang UTF-8 bằng QGIS.
      return latin1.decode(s).trim();
    }
  }
}
