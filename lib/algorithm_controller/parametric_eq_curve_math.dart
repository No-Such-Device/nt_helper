import 'dart:math' as math;
import 'dart:typed_data';

/// Internal reference sample rate used when evaluating EQ Parametric display
/// curves. This is an explicit internal reference rate only, not a detected
/// hardware runtime sample rate.
const double kParametricEqReferenceSampleRateHz = 48000.0;

/// Number of log-spaced points evaluated across the display frequency grid,
/// matching the supplied reference curve routine (`kNumCurvePoints = 64`).
const int kParametricEqCurvePointCount = 64;

/// Lower and upper frequency bounds of the display sweep (Hz).
const double kParametricEqMinFrequencyHz = 10.0;
const double kParametricEqMaxFrequencyHz = 22000.0;
const double kParametricEqNyquistMarginHz = 50.0;

/// Device raw-parameter ranges documented in `docs/algorithms/eqpa.json`.
const double kParametricEqRawFrequencyMax = 16383.0;
const double kParametricEqRawQMax = 127.0;
const double kParametricEqQMin = 0.1;
const double kParametricEqQRatio = 180.0;

/// Separate NT OLED pixel-per-dB multiplier (`28 / 12 px/dB`). Returned curve
/// samples are strictly in raw dB and never pre-multiplied by this factor.
const double kParametricEqNtOledPixelsPerDb = 28.0 / 12.0;

/// Magnitude floor (`-240 dB`) applied only when a valid filter transfer
/// evaluates to exact zero or underflows below float32 dynamic range, keeping
/// legitimate deep stopband cuts finite without altering any response above
/// `-240 dB`.
const double kParametricEqMinMagnitude = 1e-12;

// Float32 representation of sqrt(2) matching `1.414213562373095f`.
const double _kRt2F32 = 1.4142135381698608;
const double _kInvLn10 = 1.0 / math.ln10;

/// Filter types exposed by Disting NT `EQ Parametric` (`eqpa`).
enum ParametricEqFilterType {
  lowPass1st(0),
  highPass1st(1),
  lowPass2nd(2),
  highPass2nd(3),
  lowShelf(4),
  highShelf(5),
  peak(6);

  const ParametricEqFilterType(this.rawValue);

  final int rawValue;

  bool get usesGain => this == lowShelf || this == highShelf || this == peak;

  bool get usesQ => this == lowPass2nd || this == highPass2nd || this == peak;

  static ParametricEqFilterType? fromRawValue(int value) {
    return switch (value) {
      0 => lowPass1st,
      1 => highPass1st,
      2 => lowPass2nd,
      3 => highPass2nd,
      4 => lowShelf,
      5 => highShelf,
      6 => peak,
      _ => null,
    };
  }
}

/// Float32-rounded direct-form biquad coefficients (`a0 = 1`).
final class ParametricEqBiquadCoeffs {
  const ParametricEqBiquadCoeffs({
    required this.b0,
    required this.b1,
    required this.b2,
    required this.a1,
    required this.a2,
  });

  final double b0;
  final double b1;
  final double b2;
  final double a1;
  final double a2;

  bool get isFinite =>
      b0.isFinite && b1.isFinite && b2.isFinite && a1.isFinite && a2.isFinite;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ParametricEqBiquadCoeffs &&
            other.b0 == b0 &&
            other.b1 == b1 &&
            other.b2 == b2 &&
            other.a1 == a1 &&
            other.a2 == a2;
  }

  @override
  int get hashCode => Object.hash(b0, b1, b2, a1, a2);

  @override
  String toString() =>
      'ParametricEqBiquadCoeffs(b0: $b0, b1: $b1, b2: $b2, a1: $a1, a2: $a2)';
}

/// Raw band settings passed from the bundled `eqpa` controller snapshot.
final class ParametricEqRawBand {
  const ParametricEqRawBand({
    required this.enabled,
    required this.filterTypeRaw,
    required this.frequencyRaw,
    required this.frequencyMin,
    required this.frequencyMax,
    this.qRaw,
    this.qMin,
    this.qMax,
    this.gainDb,
  });

  final bool enabled;
  final int filterTypeRaw;
  final double frequencyRaw;
  final double frequencyMin;
  final double frequencyMax;
  final double? qRaw;
  final double? qMin;
  final double? qMax;
  final double? gainDb;
}

/// Combined composite and per-band frequency response evaluation in raw dB.
///
/// [bandCurvesDb] has one entry per input band in order: active bands contain
/// their 64-point raw dB curve, while disabled bands are `null`.
final class ParametricEqCurveEvaluation {
  const ParametricEqCurveEvaluation({
    required this.compositeDb,
    required this.bandCurvesDb,
  });

  final List<double> compositeDb;
  final List<List<double>?> bandCurvesDb;
}

/// Physical band settings for direct evaluation and analytic verification.
final class ParametricEqPhysicalBand {
  const ParametricEqPhysicalBand({
    required this.enabled,
    required this.type,
    required this.frequencyHz,
    this.q,
    this.gainDb,
  });

  final bool enabled;
  final ParametricEqFilterType type;
  final double frequencyHz;
  final double? q;
  final double? gainDb;
}

/// Maps normalized `[0, 1]` Frequency sweep to physical Hz (`10..22000 Hz` log).
double? parametricEqFrequencyHzFromNormalized(double normalized) {
  if (!normalized.isFinite || normalized < 0.0 || normalized > 1.0) {
    return null;
  }
  final hz =
      kParametricEqMinFrequencyHz *
      math.pow(
        kParametricEqMaxFrequencyHz / kParametricEqMinFrequencyHz,
        normalized,
      );
  return hz.isFinite && hz > 0.0 ? hz.toDouble() : null;
}

/// Maps raw Frequency parameter value (`0..16383`) to physical Hz.
double? parametricEqFrequencyHzFromRaw(
  double raw, {
  double min = 0.0,
  double max = kParametricEqRawFrequencyMax,
}) {
  if (!raw.isFinite || !min.isFinite || !max.isFinite || max <= min) {
    return null;
  }
  if (raw < min || raw > max) return null;
  return parametricEqFrequencyHzFromNormalized((raw - min) / (max - min));
}

/// Maps normalized `[0, 1]` Q sweep to physical Q (`0.1 * 180^t` -> `0.1..18.0`).
double? parametricEqQFromNormalized(double normalized) {
  if (!normalized.isFinite || normalized < 0.0 || normalized > 1.0) {
    return null;
  }
  final q = kParametricEqQMin * math.pow(kParametricEqQRatio, normalized);
  return q.isFinite && q > 0.0 ? q.toDouble() : null;
}

/// Maps raw Q parameter value (`0..127`) to physical Q.
double? parametricEqQFromRaw(
  double raw, {
  double min = 0.0,
  double max = kParametricEqRawQMax,
}) {
  if (!raw.isFinite || !min.isFinite || !max.isFinite || max <= min) {
    return null;
  }
  if (raw < min || raw > max) return null;
  return parametricEqQFromNormalized((raw - min) / (max - min));
}

/// Converts gain in dB to positive linear voltage ratio `10^(db / 20)`.
double? parametricEqLinearGainFromDb(double gainDb) {
  if (!gainDb.isFinite) return null;
  final linear = math.pow(10.0, gainDb / 20.0).toDouble();
  return linear.isFinite && linear > 0.0 ? linear : null;
}

/// Float32 Dart port of the Parametric EQ curve routines supplied by Os.
final class ParametricEqCurveMath {
  ParametricEqCurveMath();

  final Float32List _f32Buf = Float32List(1);

  @pragma('vm:prefer-inline')
  double _f32(double x) {
    _f32Buf[0] = x;
    return _f32Buf[0];
  }

  @pragma('vm:prefer-inline')
  double _tanf(double x) => _f32(math.tan(x));

  @pragma('vm:prefer-inline')
  double _sqrtf(double x) => _f32(math.sqrt(x));

  @pragma('vm:prefer-inline')
  double _logf(double x) => _f32(math.log(x));

  @pragma('vm:prefer-inline')
  double _expf(double x) => _f32(math.exp(x));

  @pragma('vm:prefer-inline')
  double _log10f(double x) => _f32(math.log(x) * _kInvLn10);

  @pragma('vm:prefer-inline')
  ({double r, double i}) _c32Polar1(double theta) =>
      (r: _f32(math.cos(theta)), i: _f32(math.sin(theta)));

  @pragma('vm:prefer-inline')
  ({double r, double i}) _c32Mul(
    ({double r, double i}) a,
    ({double r, double i}) b,
  ) => (
    r: _f32(_f32(a.r * b.r) - _f32(a.i * b.i)),
    i: _f32(_f32(a.r * b.i) + _f32(a.i * b.r)),
  );

  @pragma('vm:prefer-inline')
  ({double r, double i}) _c32Scale(double s, ({double r, double i}) a) =>
      (r: _f32(s * a.r), i: _f32(s * a.i));

  @pragma('vm:prefer-inline')
  ({double r, double i}) _c32Add(
    ({double r, double i}) a,
    ({double r, double i}) b,
  ) => (r: _f32(a.r + b.r), i: _f32(a.i + b.i));

  @pragma('vm:prefer-inline')
  ({double r, double i}) _c32AddReal(({double r, double i}) a, double s) =>
      (r: _f32(a.r + s), i: a.i);

  // Scaled complex float32 division (Smith's algorithm matching libc++
  // std::complex<float> operator/ without FMA).
  ({double r, double i})? _c32Div(
    ({double r, double i}) num,
    ({double r, double i}) den,
  ) {
    final a = num.r;
    final b = num.i;
    final c = den.r;
    final d = den.i;
    if (c == 0.0 && d == 0.0) return null;
    if (c.abs() >= d.abs()) {
      final ratio = _f32(d / c);
      final denom = _f32(c + _f32(d * ratio));
      if (!denom.isFinite || denom == 0.0) return null;
      return (
        r: _f32(_f32(a + _f32(b * ratio)) / denom),
        i: _f32(_f32(b - _f32(a * ratio)) / denom),
      );
    }
    final ratio = _f32(c / d);
    final denom = _f32(d + _f32(c * ratio));
    if (!denom.isFinite || denom == 0.0) return null;
    return (
      r: _f32(_f32(_f32(a * ratio) + b) / denom),
      i: _f32(_f32(_f32(b * ratio) - a) / denom),
    );
  }

  double _c32Abs(({double r, double i}) z) {
    final ax = z.r.abs();
    final ay = z.i.abs();
    if (!ax.isFinite || !ay.isFinite) return double.nan;
    if (ax == 0.0 && ay == 0.0) return 0.0;
    final hi = ax >= ay ? ax : ay;
    final lo = ax >= ay ? ay : ax;
    final ratio = lo / hi;
    return _f32(hi * math.sqrt(1.0 + ratio * ratio));
  }

  /// Validates [sampleRateHz] so the display grid `10 Hz .. fmax` is strictly
  /// positive and strictly below Nyquist.
  static bool isValidSampleRate(double sampleRateHz) {
    if (!sampleRateHz.isFinite) return false;
    final halfMinusMargin = sampleRateHz * 0.5 - kParametricEqNyquistMarginHz;
    return halfMinusMargin > kParametricEqMinFrequencyHz;
  }

  /// Computes the upper frequency limit `min(22000, fs/2 - 50)` in float32.
  double gridMaxFrequencyHz(double sampleRateHz) {
    final fs = _f32(sampleRateHz);
    final nyqBound = _f32(_f32(fs * 0.5) - kParametricEqNyquistMarginHz);
    return nyqBound < kParametricEqMaxFrequencyHz
        ? nyqBound
        : kParametricEqMaxFrequencyHz;
  }

  /// Computes the 64-point (or [pointCount]) log-spaced evaluation frequencies
  /// in Hz corresponding to Os's `fscale * exp(fmult * i)` angular grid.
  List<double>? sampleGridFrequenciesHz({
    double sampleRateHz = kParametricEqReferenceSampleRateHz,
    int pointCount = kParametricEqCurvePointCount,
  }) {
    if (!isValidSampleRate(sampleRateHz) || pointCount < 2) return null;
    final fs = _f32(sampleRateHz);
    final fscale = _f32(kParametricEqMinFrequencyHz * 2.0 * math.pi / fs);
    final fmax = gridMaxFrequencyHz(sampleRateHz);
    final fmult = _f32(
      _logf(_f32(fmax / kParametricEqMinFrequencyHz)) /
          _f32((pointCount - 1).toDouble()),
    );
    final freqs = List<double>.filled(pointCount, 0.0);
    for (var i = 0; i < pointCount; i++) {
      final omega = _f32(fscale * _expf(_f32(fmult * _f32(i.toDouble()))));
      freqs[i] = omega * fs / (2.0 * math.pi);
    }
    return freqs;
  }

  /// Computes biquad coefficients for a single filter [type] using float32
  /// arithmetic matching Os's supplied routines (with the documented reciprocal
  /// adaptation on negative low-shelf).
  ///
  /// For [ParametricEqFilterType.peak], [gainDb] uses signed dB (`>= 0` selects
  /// `peak = true` with linear magnitude `10^(gainDb/20)`; `< 0` selects
  /// `peak = false` with positive linear magnitude `10^(|gainDb|/20)`).
  ///
  /// Returns `null` if any required input is invalid or produces non-finite
  /// coefficients.
  ParametricEqBiquadCoeffs? calculateCoeffs({
    required ParametricEqFilterType type,
    required double frequencyHz,
    double? q,
    double? gainDb,
    double sampleRateHz = kParametricEqReferenceSampleRateHz,
  }) {
    if (!isValidSampleRate(sampleRateHz)) return null;
    if (!frequencyHz.isFinite ||
        frequencyHz <= 0.0 ||
        frequencyHz >= sampleRateHz * 0.5) {
      return null;
    }

    final f32f = _f32(frequencyHz);
    final f32fs = _f32(sampleRateHz);
    // Exact double promotion of `M_PI / machineState.sampleRate` then cast to
    // float32 argument of `tanf`, matching Os's source expression.
    final omegaPrewarp = _f32(f32f * (math.pi / f32fs));
    if (!omegaPrewarp.isFinite ||
        omegaPrewarp <= 0.0 ||
        omegaPrewarp >= math.pi * 0.5) {
      return null;
    }
    final K = _tanf(omegaPrewarp);
    if (!K.isFinite || K <= 0.0) return null;

    ParametricEqBiquadCoeffs coeffs;
    switch (type) {
      case ParametricEqFilterType.lowPass1st:
        final kp1 = _f32(K + 1.0);
        final a1 = _f32(_f32(K - 1.0) / kp1);
        final b0 = _f32(K / kp1);
        coeffs = ParametricEqBiquadCoeffs(
          b0: b0,
          b1: b0,
          b2: 0.0,
          a1: a1,
          a2: 0.0,
        );

      case ParametricEqFilterType.highPass1st:
        final kp1 = _f32(K + 1.0);
        final a1 = _f32(_f32(K - 1.0) / kp1);
        final b0 = _f32(1.0 / kp1);
        coeffs = ParametricEqBiquadCoeffs(
          b0: b0,
          b1: _f32(-b0),
          b2: 0.0,
          a1: a1,
          a2: 0.0,
        );

      case ParametricEqFilterType.lowPass2nd:
        if (q == null || !q.isFinite || q <= 0.0) return null;
        final q32 = _f32(q);
        if (q32 <= 0.0 || !q32.isFinite) return null;
        final k2 = _f32(K * K);
        final k2q = _f32(k2 * q32);
        final d = _f32(_f32(k2q + K) + q32);
        if (!d.isFinite || d == 0.0) return null;
        final b0 = _f32(k2q / d);
        final b1 = _f32(2.0 * b0);
        final a1 = _f32(_f32(_f32(2.0 * q32) * _f32(k2 - 1.0)) / d);
        final a2 = _f32(_f32(_f32(k2q - K) + q32) / d);
        coeffs = ParametricEqBiquadCoeffs(
          b0: b0,
          b1: b1,
          b2: b0,
          a1: a1,
          a2: a2,
        );

      case ParametricEqFilterType.highPass2nd:
        if (q == null || !q.isFinite || q <= 0.0) return null;
        final q32 = _f32(q);
        if (q32 <= 0.0 || !q32.isFinite) return null;
        final k2 = _f32(K * K);
        final k2q = _f32(k2 * q32);
        final d = _f32(_f32(k2q + K) + q32);
        if (!d.isFinite || d == 0.0) return null;
        final b0 = _f32(q32 / d);
        final b1 = _f32(-2.0 * b0);
        final a1 = _f32(_f32(_f32(2.0 * q32) * _f32(k2 - 1.0)) / d);
        final a2 = _f32(_f32(_f32(k2q - K) + q32) / d);
        coeffs = ParametricEqBiquadCoeffs(
          b0: b0,
          b1: b1,
          b2: b0,
          a1: a1,
          a2: a2,
        );

      case ParametricEqFilterType.lowShelf:
        if (gainDb == null || !gainDb.isFinite) return null;
        final gainLin = parametricEqLinearGainFromDb(gainDb);
        if (gainLin == null) return null;
        final v = _f32(gainLin);
        if (!v.isFinite || v <= 0.0) return null;
        final k2 = _f32(K * K);
        final rt2K = _f32(_kRt2F32 * K);
        final rt2SvK = _f32(_f32(_kRt2F32 * _sqrtf(v)) * K);
        if (v >= 1.0) {
          final d = _f32(_f32(1.0 + rt2K) + k2);
          final vk2 = _f32(v * k2);
          final b0 = _f32(_f32(_f32(1.0 + rt2SvK) + vk2) / d);
          final b1 = _f32(_f32(2.0 * _f32(vk2 - 1.0)) / d);
          final b2 = _f32(_f32(_f32(1.0 - rt2SvK) + vk2) / d);
          final a1 = _f32(_f32(2.0 * _f32(k2 - 1.0)) / d);
          final a2 = _f32(_f32(_f32(1.0 - rt2K) + k2) / d);
          coeffs = ParametricEqBiquadCoeffs(
            b0: b0,
            b1: b1,
            b2: b2,
            a1: a1,
            a2: a2,
          );
        } else {
          // The cut uses the reciprocal of the boost at reciprocal gain.
          // The outer numerator coefficients therefore share the rt2K term.
          final d = _f32(_f32(v + rt2SvK) + k2);
          if (!d.isFinite || d == 0.0) return null;
          final b0 = _f32(_f32(v * _f32(_f32(1.0 + rt2K) + k2)) / d);
          final b1 = _f32(_f32(_f32(2.0 * v) * _f32(k2 - 1.0)) / d);
          final b2 = _f32(_f32(v * _f32(_f32(1.0 - rt2K) + k2)) / d);
          final a1 = _f32(_f32(2.0 * _f32(k2 - v)) / d);
          final a2 = _f32(_f32(_f32(v - rt2SvK) + k2) / d);
          coeffs = ParametricEqBiquadCoeffs(
            b0: b0,
            b1: b1,
            b2: b2,
            a1: a1,
            a2: a2,
          );
        }

      case ParametricEqFilterType.highShelf:
        if (gainDb == null || !gainDb.isFinite) return null;
        final gainLin = parametricEqLinearGainFromDb(gainDb);
        if (gainLin == null) return null;
        final v = _f32(gainLin);
        if (!v.isFinite || v <= 0.0) return null;
        final k2 = _f32(K * K);
        final rt2K = _f32(_kRt2F32 * K);
        final rt2SvK = _f32(_f32(_kRt2F32 * _sqrtf(v)) * K);
        if (v >= 1.0) {
          final d = _f32(_f32(1.0 + rt2K) + k2);
          final b0 = _f32(_f32(_f32(v + rt2SvK) + k2) / d);
          final b1 = _f32(_f32(2.0 * _f32(k2 - v)) / d);
          final b2 = _f32(_f32(_f32(v - rt2SvK) + k2) / d);
          final a1 = _f32(_f32(2.0 * _f32(k2 - 1.0)) / d);
          final a2 = _f32(_f32(_f32(1.0 - rt2K) + k2) / d);
          coeffs = ParametricEqBiquadCoeffs(
            b0: b0,
            b1: b1,
            b2: b2,
            a1: a1,
            a2: a2,
          );
        } else {
          final vk2 = _f32(v * k2);
          final d = _f32(_f32(1.0 + rt2SvK) + vk2);
          if (!d.isFinite || d == 0.0) return null;
          final b0 = _f32(_f32(v * _f32(_f32(1.0 + rt2K) + k2)) / d);
          final b1 = _f32(_f32(_f32(2.0 * v) * _f32(k2 - 1.0)) / d);
          final b2 = _f32(_f32(v * _f32(_f32(1.0 - rt2K) + k2)) / d);
          final a1 = _f32(_f32(2.0 * _f32(vk2 - 1.0)) / d);
          final a2 = _f32(_f32(_f32(1.0 - rt2SvK) + vk2) / d);
          coeffs = ParametricEqBiquadCoeffs(
            b0: b0,
            b1: b1,
            b2: b2,
            a1: a1,
            a2: a2,
          );
        }

      case ParametricEqFilterType.peak:
        if (q == null || !q.isFinite || q <= 0.0) return null;
        if (gainDb == null || !gainDb.isFinite) return null;
        final isPeak = gainDb >= 0.0;
        // Positive magnitude convention: cut (`peak == false`) passes
        // `gain = 10^(|gainDb| / 20) > 1`.
        final gainLin = parametricEqLinearGainFromDb(gainDb.abs());
        if (gainLin == null) return null;
        final q32 = _f32(q);
        final g32 = _f32(gainLin);
        if (!q32.isFinite || q32 <= 0.0 || !g32.isFinite || g32 <= 0.0) {
          return null;
        }
        final k2 = _f32(K * K);
        final kByQ = _f32(K / q32);
        final kv0ByQ = _f32(_f32(K * g32) / q32);
        if (isPeak) {
          final denom = _f32(1.0 / _f32(_f32(1.0 + kByQ) + k2));
          final b0 = _f32(_f32(_f32(1.0 + kv0ByQ) + k2) * denom);
          final b1 = _f32(_f32(2.0 * _f32(k2 - 1.0)) * denom);
          final b2 = _f32(_f32(_f32(1.0 - kv0ByQ) + k2) * denom);
          final a2 = _f32(_f32(_f32(1.0 - kByQ) + k2) * denom);
          coeffs = ParametricEqBiquadCoeffs(
            b0: b0,
            b1: b1,
            b2: b2,
            a1: b1,
            a2: a2,
          );
        } else {
          final denom = _f32(1.0 / _f32(_f32(1.0 + kv0ByQ) + k2));
          final b0 = _f32(_f32(_f32(1.0 + kByQ) + k2) * denom);
          final b1 = _f32(_f32(2.0 * _f32(k2 - 1.0)) * denom);
          final b2 = _f32(_f32(_f32(1.0 - kByQ) + k2) * denom);
          final a2 = _f32(_f32(_f32(1.0 - kv0ByQ) + k2) * denom);
          coeffs = ParametricEqBiquadCoeffs(
            b0: b0,
            b1: b1,
            b2: b2,
            a1: b1,
            a2: a2,
          );
        }
    }

    return coeffs.isFinite ? coeffs : null;
  }

  /// Evaluates a single biquad's frequency response across the log grid in raw
  /// dB (without the NT OLED `28/12` pixel multiplier), following Os's
  /// `calculateCurve` calculation order in float32.
  ///
  /// Returns `null` if [coeffs] or [sampleRateHz] are invalid, or if evaluation
  /// hits a unit-circle pole / non-finite response.
  List<double>? evaluateCoeffsCurveDb(
    ParametricEqBiquadCoeffs coeffs, {
    double sampleRateHz = kParametricEqReferenceSampleRateHz,
    int pointCount = kParametricEqCurvePointCount,
  }) {
    if (!coeffs.isFinite ||
        !isValidSampleRate(sampleRateHz) ||
        pointCount < 2) {
      return null;
    }

    final fs = _f32(sampleRateHz);
    final fscale = _f32(kParametricEqMinFrequencyHz * 2.0 * math.pi / fs);
    final fmax = gridMaxFrequencyHz(sampleRateHz);
    final fmult = _f32(
      _logf(_f32(fmax / kParametricEqMinFrequencyHz)) /
          _f32((pointCount - 1).toDouble()),
    );
    if (!fscale.isFinite || !fmult.isFinite || fmult <= 0.0) return null;

    final out = List<double>.filled(pointCount, 0.0);
    for (var i = 0; i < pointCount; i++) {
      final f = _f32(fscale * _expf(_f32(fmult * _f32(i.toDouble()))));
      final z = _c32Polar1(f);
      final z2 = _c32Mul(z, z);
      final num = _c32AddReal(
        _c32Add(_c32Scale(coeffs.b0, z2), _c32Scale(coeffs.b1, z)),
        coeffs.b2,
      );
      final den = _c32AddReal(_c32Add(z2, _c32Scale(coeffs.a1, z)), coeffs.a2);
      final h = _c32Div(num, den);
      if (h == null || !h.r.isFinite || !h.i.isFinite) return null;
      final rawMag = _c32Abs(h);
      if (!rawMag.isFinite) return null;
      final mag = rawMag < kParametricEqMinMagnitude
          ? kParametricEqMinMagnitude
          : rawMag;
      final db = _f32(_log10f(mag) * 20.0);
      if (!db.isFinite) return null;
      out[i] = db;
    }
    return out;
  }

  /// Evaluates a single physical band in raw dB across the display grid.
  ///
  /// - Disabled bands return exact `0.0 dB` across all points.
  /// - Gain-bearing bands at exact `0.0 dB` return exact `0.0 dB` after
  ///   validating active band inputs (`frequencyHz` and, for Peak, `q`).
  /// - Pass filters ignore unused `gainDb` (and 1st-order pass filters ignore
  ///   both `q` and `gainDb`).
  List<double>? evaluatePhysicalBandCurveDb(
    ParametricEqPhysicalBand band, {
    double sampleRateHz = kParametricEqReferenceSampleRateHz,
    int pointCount = kParametricEqCurvePointCount,
  }) {
    if (!isValidSampleRate(sampleRateHz) || pointCount < 2) return null;
    if (!band.enabled) {
      return List<double>.filled(pointCount, 0.0);
    }

    if (band.type.usesGain && band.gainDb == 0.0) {
      // Validate active parameters even at 0 dB identity so invalid enabled
      // bands fail closed instead of looking flat.
      if (!band.frequencyHz.isFinite ||
          band.frequencyHz <= 0.0 ||
          band.frequencyHz >= sampleRateHz * 0.5) {
        return null;
      }
      if (band.type.usesQ &&
          (band.q == null || !band.q!.isFinite || band.q! <= 0.0)) {
        return null;
      }
      return List<double>.filled(pointCount, 0.0);
    }

    final coeffs = calculateCoeffs(
      type: band.type,
      frequencyHz: band.frequencyHz,
      q: band.type.usesQ ? band.q : null,
      gainDb: band.type.usesGain ? band.gainDb : null,
      sampleRateHz: sampleRateHz,
    );
    if (coeffs == null) return null;
    return evaluateCoeffsCurveDb(
      coeffs,
      sampleRateHz: sampleRateHz,
      pointCount: pointCount,
    );
  }

  /// Evaluates each enabled physical band and their summed composite curve in
  /// raw dB in a single pass. Disabled bands produce `null` entries in
  /// [ParametricEqCurveEvaluation.bandCurvesDb]. Fails closed (`null`) if any
  /// enabled band is invalid or yields a non-finite sample.
  ParametricEqCurveEvaluation? evaluatePhysicalCurvesDb(
    Iterable<ParametricEqPhysicalBand> bands, {
    double sampleRateHz = kParametricEqReferenceSampleRateHz,
    int pointCount = kParametricEqCurvePointCount,
  }) {
    if (!isValidSampleRate(sampleRateHz) || pointCount < 2) return null;
    final total = List<double>.filled(pointCount, 0.0);
    final perBand = <List<double>?>[];
    for (final band in bands) {
      if (!band.enabled) {
        perBand.add(null);
        continue;
      }
      final bandDb = evaluatePhysicalBandCurveDb(
        band,
        sampleRateHz: sampleRateHz,
        pointCount: pointCount,
      );
      if (bandDb == null) return null;
      perBand.add(bandDb);
      for (var i = 0; i < pointCount; i++) {
        final sum = total[i] + bandDb[i];
        if (!sum.isFinite) return null;
        total[i] = sum;
      }
    }
    return ParametricEqCurveEvaluation(
      compositeDb: total,
      bandCurvesDb: perBand,
    );
  }

  /// Evaluates and sums all enabled physical bands in dB. Fails closed (`null`)
  /// if any enabled band is invalid or yields a non-finite sample.
  List<double>? evaluatePhysicalCompositeCurveDb(
    Iterable<ParametricEqPhysicalBand> bands, {
    double sampleRateHz = kParametricEqReferenceSampleRateHz,
    int pointCount = kParametricEqCurvePointCount,
  }) {
    return evaluatePhysicalCurvesDb(
      bands,
      sampleRateHz: sampleRateHz,
      pointCount: pointCount,
    )?.compositeDb;
  }

  /// Converts raw band descriptors to validated physical bands and evaluates
  /// both individual active band curves and their composite sum in raw dB.
  ///
  /// Returns `null` (fail closed) if any enabled band has an unknown filter
  /// type, missing/out-of-range active parameter, or non-finite result.
  ParametricEqCurveEvaluation? evaluateRawCurvesDb(
    Iterable<ParametricEqRawBand> bands, {
    double sampleRateHz = kParametricEqReferenceSampleRateHz,
    int pointCount = kParametricEqCurvePointCount,
  }) {
    if (!isValidSampleRate(sampleRateHz) || pointCount < 2) return null;
    final physicalBands = <ParametricEqPhysicalBand>[];
    for (final raw in bands) {
      if (!raw.enabled) {
        physicalBands.add(
          const ParametricEqPhysicalBand(
            enabled: false,
            type: ParametricEqFilterType.lowPass1st,
            frequencyHz: 1000.0,
          ),
        );
        continue;
      }
      final type = ParametricEqFilterType.fromRawValue(raw.filterTypeRaw);
      if (type == null) return null;

      final frequencyHz = parametricEqFrequencyHzFromRaw(
        raw.frequencyRaw,
        min: raw.frequencyMin,
        max: raw.frequencyMax,
      );
      if (frequencyHz == null) return null;

      double? q;
      if (type.usesQ) {
        final qRaw = raw.qRaw;
        final qMin = raw.qMin;
        final qMax = raw.qMax;
        if (qRaw == null || qMin == null || qMax == null) return null;
        q = parametricEqQFromRaw(qRaw, min: qMin, max: qMax);
        if (q == null) return null;
      }

      double? gainDb;
      if (type.usesGain) {
        gainDb = raw.gainDb;
        if (gainDb == null || !gainDb.isFinite) return null;
      }

      physicalBands.add(
        ParametricEqPhysicalBand(
          enabled: true,
          type: type,
          frequencyHz: frequencyHz,
          q: q,
          gainDb: gainDb,
        ),
      );
    }

    return evaluatePhysicalCurvesDb(
      physicalBands,
      sampleRateHz: sampleRateHz,
      pointCount: pointCount,
    );
  }

  /// Converts a raw band descriptor to a validated physical band (for enabled
  /// bands) and evaluates the composite curve in raw dB across all bands.
  ///
  /// Returns `null` (fail closed) if any enabled band has an unknown filter
  /// type, missing/out-of-range active parameter, or non-finite result.
  List<double>? evaluateRawCompositeCurveDb(
    Iterable<ParametricEqRawBand> bands, {
    double sampleRateHz = kParametricEqReferenceSampleRateHz,
    int pointCount = kParametricEqCurvePointCount,
  }) {
    return evaluateRawCurvesDb(
      bands,
      sampleRateHz: sampleRateHz,
      pointCount: pointCount,
    )?.compositeDb;
  }
}
