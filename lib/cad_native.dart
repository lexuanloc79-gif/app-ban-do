import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'dxf_reader.dart';
import 'shp_reader.dart';

typedef _ReadC = Int32 Function(Pointer<Uint8>, Size, Pointer<Void>, Pointer<Pointer<Void>>);
typedef _ReadD = int Function(Pointer<Uint8>, int, Pointer<Void>, Pointer<Pointer<Void>>);
typedef _ExplodeC = Int32 Function(Pointer<Void>, Uint32, Pointer<Pointer<Void>>);
typedef _ExplodeD = int Function(Pointer<Void>, int, Pointer<Pointer<Void>>);
typedef _JsonC = Int32 Function(Pointer<Void>, Int32, Pointer<Pointer<Utf8>>);
typedef _JsonD = int Function(Pointer<Void>, int, Pointer<Pointer<Utf8>>);
typedef _FreeDocC = Int32 Function(Pointer<Void>);
typedef _FreeDocD = int Function(Pointer<Void>);
typedef _FreeStrC = Void Function(Pointer<Utf8>);
typedef _FreeStrD = void Function(Pointer<Utf8>);
typedef _ErrC = Pointer<Utf8> Function();
typedef _ErrD = Pointer<Utf8> Function();

/// Đọc DWG / DGN v7 / DGN v8 (và DXF) bằng thư viện native "cadkit"
/// (Rust, giấy phép MIT hoặc Apache-2.0, không dùng SDK trả phí).
/// Thư viện libcadkit_capi.so được build sẵn trong workflow GitHub Actions.
class CadNative {
  static DynamicLibrary _open() {
    try {
      if (Platform.isAndroid || Platform.isLinux) {
        return DynamicLibrary.open('libcadkit_capi.so');
      }
      if (Platform.isMacOS) return DynamicLibrary.open('libcadkit_capi.dylib');
      if (Platform.isWindows) return DynamicLibrary.open('cadkit_capi.dll');
    } catch (_) {}
    throw const FormatException(
        'Chưa có thư viện đọc DWG/DGN (libcadkit_capi.so) trên thiết bị này. '
        'Hãy build APK bằng workflow GitHub Actions đi kèm.');
  }

  /// Trả về chuỗi JSON của tài liệu (đã bung INSERT nếu được).
  static String _readJson(Uint8List bytes) {
    final lib = _open();
    final read = lib.lookupFunction<_ReadC, _ReadD>('cadkit_read_bytes');
    final explode = lib.lookupFunction<_ExplodeC, _ExplodeD>('cadkit_document_explode_inserts');
    final toJson = lib.lookupFunction<_JsonC, _JsonD>('cadkit_document_to_json');
    final freeDoc = lib.lookupFunction<_FreeDocC, _FreeDocD>('cadkit_document_free');
    final freeStr = lib.lookupFunction<_FreeStrC, _FreeStrD>('cadkit_string_free');
    final lastErr = lib.lookupFunction<_ErrC, _ErrD>('cadkit_last_error_message');

    final buf = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    final outDoc = malloc<Pointer<Void>>();
    final outDoc2 = malloc<Pointer<Void>>();
    final outJson = malloc<Pointer<Utf8>>();
    Pointer<Void> doc = nullptr;
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      outDoc.value = nullptr;
      var st = read(buf, bytes.length, nullptr, outDoc);
      if (st != 0) {
        throw FormatException('Không đọc được file CAD: ${lastErr().toDartString()}');
      }
      doc = outDoc.value;

      // Bung các INSERT (block) để thấy nội dung bên trong; nếu lỗi thì dùng bản gốc.
      outDoc2.value = nullptr;
      st = explode(doc, 3, outDoc2);
      if (st == 0 && outDoc2.value != nullptr) {
        freeDoc(doc);
        doc = outDoc2.value;
      }

      outJson.value = nullptr;
      st = toJson(doc, 0, outJson);
      if (st != 0 || outJson.value == nullptr) {
        throw FormatException('Không chuyển được dữ liệu CAD: ${lastErr().toDartString()}');
      }
      final s = outJson.value.toDartString();
      freeStr(outJson.value);
      return s;
    } finally {
      if (doc != nullptr) freeDoc(doc);
      malloc.free(buf);
      malloc.free(outDoc);
      malloc.free(outDoc2);
      malloc.free(outJson);
    }
  }

  static List<RawFeature> read(Uint8List bytes) {
    final doc = jsonDecode(_readJson(bytes)) as Map<String, dynamic>;
    final models = (doc['models'] as List?) ?? const [];
    final out = <RawFeature>[];
    final texts = <TextLabel>[];
    var used = false;
    for (final m in models) {
      final model = m as Map<String, dynamic>;
      if (model['kind'] != 'model') continue; // bỏ layout (paper space)
      used = true;
      _walk((model['entities'] as List?) ?? const [], out, texts);
    }
    if (!used && models.isNotEmpty) {
      _walk(((models.first as Map<String, dynamic>)['entities'] as List?) ?? const [], out, texts);
    }
    DxfReader.attachLabels(out, texts);
    return out;
  }

  // ---------- chuyển thực thể JSON -> RawFeature ----------

  static double _d(Object? v) => v is num ? v.toDouble() : 0.0;

  static List<double> _p(Object? p) {
    final m = p as Map<String, dynamic>;
    return [_d(m['x']), _d(m['y'])];
  }

  static void _walk(List entities, List<RawFeature> out, List<TextLabel> texts) {
    for (final e in entities) {
      final ent = e as Map<String, dynamic>;
      if (ent['visible'] == false) continue;
      final k = ent['kind'] as Map<String, dynamic>;
      final type = k['type'] as String? ?? '';
      switch (type) {
        case 'line':
          final a = _p(k['start']), b = _p(k['end']);
          out.add(RawFeature(GeomKind.line, [[a[0], a[1], b[0], b[1]]], _attrs(ent, 'LINE')));
          break;
        case 'polyline':
          _polyline(ent, k, out);
          break;
        case 'circle':
          final c = _p(k['center']);
          final r = _d(k['radius']);
          if (r > 0) {
            final pts = <double>[];
            for (var i = 0; i <= 48; i++) {
              final a = 2 * math.pi * i / 48;
              pts.addAll([c[0] + r * math.cos(a), c[1] + r * math.sin(a)]);
            }
            out.add(RawFeature(GeomKind.line, [pts], _attrs(ent, 'CIRCLE')));
          }
          break;
        case 'arc':
          final c = _p(k['center']);
          final r = _d(k['radius']);
          var a1 = _d(k['start_angle']);
          var a2 = _d(k['end_angle']); // radian, ngược chiều kim đồng hồ
          if (r > 0) {
            if (a2 <= a1) a2 += 2 * math.pi;
            final steps = math.max(2, ((a2 - a1) * 180 / math.pi / 5).ceil());
            final pts = <double>[];
            for (var i = 0; i <= steps; i++) {
              final a = a1 + (a2 - a1) * i / steps;
              pts.addAll([c[0] + r * math.cos(a), c[1] + r * math.sin(a)]);
            }
            out.add(RawFeature(GeomKind.line, [pts], _attrs(ent, 'ARC')));
          }
          break;
        case 'ellipse':
          final c = _p(k['center']);
          final mj = _p(k['major_axis']);
          final ratio = _d(k['ratio']);
          final t1 = _d(k['start_param']);
          var t2 = _d(k['end_param']);
          if (t2 <= t1) t2 += 2 * math.pi;
          final steps = math.max(8, ((t2 - t1) * 180 / math.pi / 5).ceil());
          final pts = <double>[];
          for (var i = 0; i <= steps; i++) {
            final t = t1 + (t2 - t1) * i / steps;
            pts.addAll([
              c[0] + mj[0] * math.cos(t) - mj[1] * ratio * math.sin(t),
              c[1] + mj[1] * math.cos(t) + mj[0] * ratio * math.sin(t),
            ]);
          }
          out.add(RawFeature(GeomKind.line, [pts], _attrs(ent, 'ELLIPSE')));
          break;
        case 'spline':
          var src = (k['fit_points'] as List?) ?? const [];
          if (src.isEmpty) src = (k['control_points'] as List?) ?? const [];
          final pts = <double>[];
          for (final q in src) {
            pts.addAll(_p(q));
          }
          if (pts.length >= 4) out.add(RawFeature(GeomKind.line, [pts], _attrs(ent, 'SPLINE')));
          break;
        case 'point':
          out.add(RawFeature(GeomKind.point, [_p(k['position'])], _attrs(ent, 'POINT')));
          break;
        case 'insert':
          final a = _attrs(ent, 'INSERT');
          if (k['block'] != null) a['Block'] = '${k['block']}';
          out.add(RawFeature(GeomKind.point, [_p(k['position'])], a));
          break;
        case 'face':
          final pts = <double>[];
          for (final q in (k['points'] as List?) ?? const []) {
            pts.addAll(_p(q));
          }
          if (pts.length >= 6) {
            pts.addAll([pts[0], pts[1]]);
            out.add(RawFeature(GeomKind.line, [pts], _attrs(ent, '3DFACE')));
          }
          break;
        case 'text':
        case 'm_text':
          final pos = _p(k['position']);
          final t = ('${k['plain'] ?? k['value'] ?? ''}').trim();
          if (t.isNotEmpty) texts.add(TextLabel(pos[0], pos[1], t));
          break;
        case 'group':
          _walk((k['children'] as List?) ?? const [], out, texts);
          break;
        default:
          break; // hatch, dimension, mesh, viewport, unknown...: bỏ qua
      }
    }
  }

  static void _polyline(Map<String, dynamic> ent, Map<String, dynamic> k, List<RawFeature> out) {
    final vs = (k['vertices'] as List?) ?? const [];
    if (vs.length < 2) return;
    final pos = <List<double>>[];
    final bul = <double>[];
    for (final v in vs) {
      final m = v as Map<String, dynamic>;
      pos.add(_p(m['position']));
      bul.add(_d(m['bulge']));
    }
    final closed = k['closed'] == true;
    final pts = <double>[];
    final n = pos.length;
    final segs = closed ? n : n - 1;
    for (var i = 0; i < segs; i++) {
      final a = pos[i], b = pos[(i + 1) % n];
      pts.addAll(a);
      final bg = bul[i];
      if (bg.abs() > 1e-9) {
        // Cung bulge: góc ở tâm = 4*atan(bulge)
        final theta = 4 * math.atan(bg);
        final dx = b[0] - a[0], dy = b[1] - a[1];
        final chord = math.sqrt(dx * dx + dy * dy);
        if (chord > 0) {
          final r = chord / (2 * math.sin(theta.abs() / 2));
          final mx = (a[0] + b[0]) / 2, my = (a[1] + b[1]) / 2;
          final h = r * math.cos(theta.abs() / 2);
          final sign = bg > 0 ? 1.0 : -1.0;
          final cx = mx - sign * h * dy / chord;
          final cy = my + sign * h * dx / chord;
          final a0 = math.atan2(a[1] - cy, a[0] - cx);
          final steps = math.max(2, (theta.abs() * 180 / math.pi / 5).ceil());
          for (var s = 1; s < steps; s++) {
            final ang = a0 + theta * s / steps;
            pts.addAll([cx + r * math.cos(ang), cy + r * math.sin(ang)]);
          }
        }
      }
    }
    if (closed) {
      pts.addAll([pos[0][0], pos[0][1]]);
    } else {
      pts.addAll(pos.last);
    }
    if (closed && n >= 3) {
      out.add(RawFeature(GeomKind.polygon, [pts], _attrs(ent, 'POLYLINE')));
    } else {
      out.add(RawFeature(GeomKind.line, [pts], _attrs(ent, 'POLYLINE')));
    }
  }

  static Map<String, String> _attrs(Map<String, dynamic> ent, String type) {
    final m = <String, String>{'Loại': type};
    final layer = ent['layer'];
    if (layer != null) m['Layer'] = '$layer';
    final props = ent['props'];
    if (props is Map && props['dgn.level_id'] != null) m['Level (DGN)'] = '${props['dgn.level_id']}';
    final at = ent['attributes'];
    if (at is List) {
      for (final a in at) {
        if (a is Map && a['tag'] != null) m['${a['tag']}'] = '${a['value'] ?? ''}';
      }
    }
    return m;
  }
}
