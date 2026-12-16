import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'shp_reader.dart';

/// Đọc định dạng KML và KMZ (WGS84 kinh độ, vĩ độ).
class KmlReader {
  static List<RawFeature> read(Uint8List bytes, {bool isKmz = false}) {
    String xmlText = '';
    if (isKmz) {
      final arc = ZipDecoder().decodeBytes(bytes);
      // Ưu tiên tệp doc.kml, nếu không có thì lấy tệp .kml đầu tiên
      ArchiveFile? kmlFile;
      for (final f in arc) {
        if (f.isFile && f.name.toLowerCase().endsWith('.kml')) {
          kmlFile = f;
          if (f.name.toLowerCase().endsWith('doc.kml')) break;
        }
      }
      if (kmlFile != null) {
        xmlText = _decodeBytes(Uint8List.fromList(kmlFile.content as List<int>));
      }
    } else {
      xmlText = _decodeBytes(bytes);
    }

    if (xmlText.isEmpty) return [];

    final out = <RawFeature>[];
    final pmRegex = RegExp(r'<Placemark\b[^>]*>([\s\S]*?)</Placemark>', caseSensitive: false);

    for (final m in pmRegex.allMatches(xmlText)) {
      final block = m.group(1) ?? '';
      final attrs = _extractAttrs(block);

      // 1. Đọc Đa giác (Polygon)
      final polyRegex = RegExp(r'<Polygon\b[^>]*>([\s\S]*?)</Polygon>', caseSensitive: false);
      for (final pm in polyRegex.allMatches(block)) {
        final pBlock = pm.group(1) ?? '';
        final parts = <List<double>>[];

        final outerMatch = RegExp(
                r'<outerBoundaryIs\b[^>]*>[\s\S]*?<coordinates\b[^>]*>([\s\S]*?)</coordinates>',
                caseSensitive: false)
            .firstMatch(pBlock);
        if (outerMatch != null) {
          final ring = _parseCoords(outerMatch.group(1) ?? '');
          if (ring.length >= 6) parts.add(ring);
        }

        final innerRegex = RegExp(
            r'<innerBoundaryIs\b[^>]*>[\s\S]*?<coordinates\b[^>]*>([\s\S]*?)</coordinates>',
            caseSensitive: false);
        for (final im in innerRegex.allMatches(pBlock)) {
          final hole = _parseCoords(im.group(1) ?? '');
          if (hole.length >= 6) parts.add(hole);
        }

        if (parts.isNotEmpty) {
          final a = Map<String, String>.from(attrs)..['Loại'] = 'Polygon (KML)';
          out.add(RawFeature(GeomKind.polygon, parts, a));
        }
      }

      // 2. Đọc Đường (LineString)
      final lineRegex = RegExp(
          r'<LineString\b[^>]*>[\s\S]*?<coordinates\b[^>]*>([\s\S]*?)</coordinates>',
          caseSensitive: false);
      for (final lm in lineRegex.allMatches(block)) {
        final pts = _parseCoords(lm.group(1) ?? '');
        if (pts.length >= 4) {
          final a = Map<String, String>.from(attrs)..['Loại'] = 'LineString (KML)';
          out.add(RawFeature(GeomKind.line, [pts], a));
        }
      }

      // 3. Đọc Điểm (Point)
      final ptRegex = RegExp(
          r'<Point\b[^>]*>[\s\S]*?<coordinates\b[^>]*>([\s\S]*?)</coordinates>',
          caseSensitive: false);
      for (final ptm in ptRegex.allMatches(block)) {
        final pts = _parseCoords(ptm.group(1) ?? '');
        if (pts.length >= 2) {
          final a = Map<String, String>.from(attrs)..['Loại'] = 'Point (KML)';
          out.add(RawFeature(GeomKind.point, [[pts[0], pts[1]]], a));
        }
      }
    }

    return out;
  }

  static String _decodeBytes(Uint8List b) {
    try {
      return utf8.decode(b);
    } on FormatException {
      return latin1.decode(b);
    }
  }

  static List<double> _parseCoords(String raw) {
    final pts = <double>[];
    final tokens = raw.trim().split(RegExp(r'\s+'));
    for (final t in tokens) {
      if (t.isEmpty) continue;
      final parts = t.split(',');
      if (parts.length >= 2) {
        final lng = double.tryParse(parts[0]);
        final lat = double.tryParse(parts[1]);
        if (lng != null && lat != null) {
          pts.addAll([lng, lat]);
        }
      }
    }
    return pts;
  }

  static Map<String, String> _extractAttrs(String block) {
    final m = <String, String>{};
    final nameM = RegExp(r'<name\b[^>]*>([\s\S]*?)</name>', caseSensitive: false).firstMatch(block);
    if (nameM != null) {
      final v = _stripTags(nameM.group(1) ?? '');
      if (v.isNotEmpty) m['Tên'] = v;
    }

    // Trích xuất dữ liệu mở rộng (ExtendedData / SimpleData)
    final dataRegex = RegExp(
        r'<(?:Data|SimpleData)\b[^>]*name=["\x27]([^"\x27]+)["\x27][^>]*>([\s\S]*?)</(?:Data|SimpleData)>',
        caseSensitive: false);
    for (final dm in dataRegex.allMatches(block)) {
      final k = dm.group(1)?.trim() ?? '';
      var valRaw = dm.group(2) ?? '';
      final vTag = RegExp(r'<value\b[^>]*>([\s\S]*?)</value>', caseSensitive: false).firstMatch(valRaw);
      if (vTag != null) valRaw = vTag.group(1) ?? '';
      final v = _stripTags(valRaw);
      if (k.isNotEmpty && v.isNotEmpty) m[k] = v;
    }

    final descM = RegExp(r'<description\b[^>]*>([\s\S]*?)</description>', caseSensitive: false)
        .firstMatch(block);
    if (descM != null) {
      final v = _stripTags(descM.group(1) ?? '');
      if (v.isNotEmpty && v.length <= 500) m['Mô tả'] = v;
    }
    return m;
  }

  static String _stripTags(String s) => s
      .replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '')
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
