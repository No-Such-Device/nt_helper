import 'package:nt_helper/algorithm_controller/parametric_eq_curve_math.dart';

String formatParametricEqQReadout(
  int raw, {
  required int minimum,
  required int maximum,
}) {
  final q = parametricEqQFromRaw(
    raw.toDouble(),
    min: minimum.toDouble(),
    max: maximum.toDouble(),
  );
  return q?.toStringAsPrecision(3) ?? '—';
}
