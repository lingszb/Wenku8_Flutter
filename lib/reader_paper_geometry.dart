import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// Projects a curved sheet around the binding. Each strip has its own tangent
/// angle, so the free edge can show the back while the binding still faces up.
class ReaderPaperGeometry {
  ReaderPaperGeometry({
    required this.size,
    required this.gap,
    required double progress,
    required double touchY,
    double tilt = 0,
    this.single = false,
  }) {
    final turn = progress.clamp(0.0, 1.0);
    // A single leaf leaves the viewport as soon as the hinge tangent
    // passes 90 degrees. Spend the remaining travel approaching that point.
    final angle = (single ? turn * (1 - .28 * turn) : turn) * math.pi;
    final arcLift = turn == 0 || turn == 1 ? 0.0 : math.sin(angle);
    // Fade the cast shadow as the sheet exits the single-page viewport.
    lift = single ? arcLift * ((1 - turn) * 5).clamp(0.0, 1.0) : arcLift;
    final sweep = 1.75 * arcLift;
    final hingeAngle = angle - sweep / 2;
    final fold = sweep == 0
        ? (turn == 0 ? 1.0 : 0.0)
        : ((math.pi / 2 - hingeAngle) / sweep).clamp(0.0, 1.0);
    final grip = touchY.clamp(0.0, 1.0);
    final leanAmount = tilt.clamp(-1.0, 1.0);

    double normal(double u) => math.cos(hingeAngle + sweep * u);

    Offset project(double u, double v) {
      // Integrate the strip tangents along the arc while keeping the hinge
      // fixed. Using the midpoint form also has a stable flat-sheet limit.
      final halfArc = sweep * u / 2;
      final length = size.width * u;
      final chord = halfArc == 0
          ? length
          : length * math.sin(halfArc) / halfArc;
      final midAngle = hingeAngle + halfArc;
      final x = chord * math.cos(midAngle);
      final depth = chord * math.sin(midAngle);
      final scale = 1 + .16 * lift * depth / (size.width + gap);
      final row = grip + (v - grip) * scale;
      // Shear within each row while fixing the binding and the flat endpoints.
      // The mapping stays monotonic in x, so the fold still separates the
      // front and back everywhere along its height.
      final relativeX = x / size.width;
      final heightFromCenter = (row - .5).clamp(-.5, .5);
      final lean =
          1 +
          1.6 * lift * leanAmount * heightFromCenter * (1 - relativeX.abs());
      return Offset(x * lean, size.height * row);
    }

    front = ReaderPaperMesh._(size, 0, fold, project, normal);
    back = ReaderPaperMesh._(size, fold, 1, project, normal);
    sheet = front.indices.isEmpty
        ? back.outline
        : back.indices.isEmpty
        ? front.outline
        : Path.combine(PathOperation.union, front.outline, back.outline);
  }
  final bool single;
  final Size size;
  final double gap;
  late final double lift;
  late final ReaderPaperMesh front, back;
  late final Path sheet;
}

class ReaderPaperMesh {
  ReaderPaperMesh._(
    Size size,
    double start,
    double end,
    Offset Function(double u, double v) project,
    double Function(double u) normal,
  ) {
    // Share a fixed budget across both faces, including near the fold.
    final strips = size.isEmpty ? 0 : ((end - start) * 24).ceil();
    positions = Float32List((strips + 1) * 4);
    uv = Float32List(positions.length);
    normals = List<double>.filled((strips + 1) * 2, 0);
    indices = Uint16List(start == end || size.isEmpty ? 0 : strips * 6);
    outline = Path();
    if (indices.isEmpty) return;

    final bottom = <Offset>[];
    for (var i = 0; i <= strips; i++) {
      final u = i == strips ? end : start + (end - start) * i / strips;
      final top = project(u, 0);
      final foot = project(u, 1);
      bottom.add(foot);
      final k = i * 4;
      positions[k] = top.dx;
      positions[k + 1] = top.dy;
      positions[k + 2] = foot.dx;
      positions[k + 3] = foot.dy;
      uv[k] = uv[k + 2] = u * size.width;
      uv[k + 3] = size.height;
      normals[i * 2] = normals[i * 2 + 1] = normal(u);
      if (i == 0) {
        outline.moveTo(top.dx, top.dy);
      } else {
        outline.lineTo(top.dx, top.dy);
      }

      if (i == strips) continue;
      final vertex = i * 2;
      final j = i * 6;
      indices[j] = vertex;
      indices[j + 1] = vertex + 2;
      indices[j + 2] = vertex + 3;
      indices[j + 3] = vertex;
      indices[j + 4] = vertex + 3;
      indices[j + 5] = vertex + 1;
    }
    for (final point in bottom.reversed) {
      outline.lineTo(point.dx, point.dy);
    }
    outline.close();
  }

  late final Float32List positions, uv;
  late final List<double> normals;
  late final Uint16List indices;
  late final Path outline;
}
