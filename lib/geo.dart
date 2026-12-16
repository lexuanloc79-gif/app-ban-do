import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'shp_reader.dart';

bool pointInRing(LatLng p, List<LatLng> r) {
  var inside = false;
  for (var i = 0, j = r.length - 1; i < r.length; j = i++) {
    final yi = r[i].latitude, yj = r[j].latitude;
    if ((yi > p.latitude) != (yj > p.latitude)) {
      final xi = r[i].longitude, xj = r[j].longitude;
      final x = (xj - xi) * (p.latitude - yi) / (yj - yi) + xi;
      if (p.longitude < x) inside = !inside;
    }
  }
  return inside;
}

double signedArea(List<LatLng> r) {
  var s = 0.0;
  for (var i = 0, j = r.length - 1; i < r.length; j = i++) {
    s += r[j].longitude * r[i].latitude - r[i].longitude * r[j].latitude;
  }
  return s / 2;
}

double _dxy(LatLng a, LatLng b, [double? cosLat]) {
  final c = cosLat ?? math.cos(a.latitude * math.pi / 180);
  final dx = (b.longitude - a.longitude) * 111320 * c;
  final dy = (b.latitude - a.latitude) * 110574;
  return math.sqrt(dx * dx + dy * dy);
}

double distToSegment(LatLng p, LatLng a, LatLng b) {
  final c = math.cos(p.latitude * math.pi / 180);
  double ax = (a.longitude - p.longitude) * 111320 * c;
  double ay = (a.latitude - p.latitude) * 110574;
  double bx = (b.longitude - p.longitude) * 111320 * c;
  double by = (b.latitude - p.latitude) * 110574;
  final dx = bx - ax, dy = by - ay;
  final len2 = dx * dx + dy * dy;
  var t = len2 == 0 ? 0.0 : (-(ax * dx + ay * dy) / len2);
  t = t.clamp(0.0, 1.0);
  final px = ax + t * dx, py = ay + t * dy;
  return math.sqrt(px * px + py * py);
}

double metersPerPixel(double lat, double zoom) =>
    156543.03392 * math.cos(lat * math.pi / 180) / math.pow(2, zoom);

class Feature {
  Feature(this.id, RawFeature raw)
      : kind = raw.kind,
        layer = raw.layer,
        attrs = raw.attrs,
        parts = [
          for (final p in raw.parts)
            [
              for (var i = 0; i + 1 < p.length; i += 2) LatLng(p[i + 1], p[i])
            ]
        ] {
    for (final part in parts) {
      for (final q in part) {
        if (q.latitude < minLat) minLat = q.latitude;
        if (q.latitude > maxLat) maxLat = q.latitude;
        if (q.longitude < minLng) minLng = q.longitude;
        if (q.longitude > maxLng) maxLng = q.longitude;
      }
    }
    if (kind == GeomKind.polygon) _group();
  }

  final int id;
  final GeomKind kind;
  final String layer;
  final Map<String, String> attrs;
  final List<List<LatLng>> parts;

  double minLat = 90, maxLat = -90, minLng = 180, maxLng = -180;
  final List<List<List<LatLng>>> polygons = [];

  void _group() {
    double? firstSign;
    for (final ring in parts) {
      if (ring.length < 3) continue;
      final sign = signedArea(ring) < 0 ? -1.0 : 1.0;
      if (firstSign == null || polygons.isEmpty) {
        firstSign = sign;
        polygons.add([ring]);
      } else if (sign != firstSign) {
        polygons.last.add(ring);
      } else {
        polygons.add([ring]);
      }
    }
  }

  double get bboxArea => (maxLat - minLat) * (maxLng - minLng);

  bool intersects(LatLngBounds b) =>
      maxLat >= b.south &&
      minLat <= b.north &&
      maxLng >= b.west &&
      minLng <= b.east;

  bool hit(LatLng p, double tolM) {
    final marginDeg = tolM / 111000 * 1.5;
    if (p.latitude < minLat - marginDeg ||
        p.latitude > maxLat + marginDeg ||
        p.longitude < minLng - marginDeg ||
        p.longitude > maxLng + marginDeg) {
      return false;
    }
    switch (kind) {
      case GeomKind.polygon:
        for (final poly in polygons) {
          if (!pointInRing(p, poly[0])) continue;
          var inHole = false;
          for (var i = 1; i < poly.length; i++) {
            if (pointInRing(p, poly[i])) {
              inHole = true;
              break;
            }
          }
          if (!inHole) return true;
        }
        return false;
      case GeomKind.line:
        for (final part in parts) {
          for (var i = 0; i + 1 < part.length; i++) {
            if (distToSegment(p, part[i], part[i + 1]) <= tolM) return true;
          }
        }
        return false;
      case GeomKind.point:
        for (final part in parts) {
          for (final q in part) {
            if (_dxy(p, q) <= tolM) return true;
          }
        }
        return false;
    }
  }

  LatLng centroid() {
    switch (kind) {
      case GeomKind.point:
        return parts.first.first;
      case GeomKind.line:
        var best = parts.first;
        for (final p in parts) {
          if (p.length > best.length) best = p;
        }
        return best[best.length ~/ 2];
      case GeomKind.polygon:
        if (polygons.isEmpty) return LatLng((minLat + maxLat) / 2, (minLng + maxLng) / 2);
        var ring = polygons.first[0];
        var area = signedArea(ring).abs();
        for (final poly in polygons) {
          final a = signedArea(poly[0]).abs();
          if (a > area) {
            area = a;
            ring = poly[0];
          }
        }
        final c = _ringCentroid(ring);
        if (pointInRing(c, ring)) return c;
        return _scanlineMid(ring, c.latitude) ?? ring.first;
    }
  }

  static LatLng _ringCentroid(List<LatLng> r) {
    var a = 0.0, cx = 0.0, cy = 0.0;
    for (var i = 0, j = r.length - 1; i < r.length; j = i++) {
      final f = r[j].longitude * r[i].latitude - r[i].longitude * r[j].latitude;
      a += f;
      cx += (r[j].longitude + r[i].longitude) * f;
      cy += (r[j].latitude + r[i].latitude) * f;
    }
    if (a.abs() < 1e-18) return r.first;
    a *= 0.5;
    return LatLng(cy / (6 * a), cx / (6 * a));
  }

  static LatLng? _scanlineMid(List<LatLng> r, double lat) {
    final xs = <double>[];
    for (var i = 0, j = r.length - 1; i < r.length; j = i++) {
      final yi = r[i].latitude, yj = r[j].latitude;
      if ((yi > lat) != (yj > lat)) {
        xs.add((r[j].longitude - r[i].longitude) * (lat - yi) / (yj - yi) + r[i].longitude);
      }
    }
    xs.sort();
    double bestW = -1, mid = 0;
    for (var i = 0; i + 1 < xs.length; i += 2) {
      final w = xs[i + 1] - xs[i];
      if (w > bestW) {
        bestW = w;
        mid = (xs[i] + xs[i + 1]) / 2;
      }
    }
    return bestW < 0 ? null : LatLng(lat, mid);
  }
}
