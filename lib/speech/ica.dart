import 'dart:math' as math;
import 'dart:typed_data';

/// Result of a symmetric FastICA decomposition `S = unmixing * (X - mean)`.
class FastIcaResult {
  const FastIcaResult({
    required this.sources,
    required this.unmixing,
    required this.mean,
    required this.kurtosis,
    required this.converged,
    required this.iterations,
  });

  /// Recovered independent components `[components][samples]`.
  final List<Float64List> sources;

  /// Full unmixing matrix `W * V` of shape `[components][channels]`.
  final List<Float64List> unmixing;

  /// Per-channel mean subtracted during centering `[channels]`.
  final Float64List mean;

  /// Absolute excess kurtosis of each recovered component (non-Gaussianity score).
  final Float64List kurtosis;

  final bool converged;
  final int iterations;

  /// Projects a single observation vector `x` (`length == mean.length`) into ICA space.
  Float64List project(List<double> x) {
    final k = unmixing.length;
    final m = mean.length;
    final out = Float64List(k);
    for (var i = 0; i < k; i++) {
      final row = unmixing[i];
      var s = 0.0;
      for (var j = 0; j < m && j < x.length; j++) {
        s += row[j] * (x[j] - mean[j]);
      }
      out[i] = s;
    }
    return out;
  }
}

/// Pure-Dart Symmetric FastICA (Hyvarinen & Oja) with Jacobi eigendecomposition whitening
/// and `logcosh` (`g(u) = tanh(u)`) negentropy contrast for super-Gaussian speech signals.
class FastIca {
  const FastIca._();

  static FastIcaResult decompose(
    List<Float64List> observations, {
    int? components,
    int maxIterations = 120,
    double tolerance = 1e-5,
  }) {
    final m = observations.length;
    if (m == 0) {
      return FastIcaResult(
        sources: const [],
        unmixing: const [],
        mean: Float64List(0),
        kurtosis: Float64List(0),
        converged: true,
        iterations: 0,
      );
    }
    final n = observations.first.length;
    final k = (components ?? m).clamp(1, m);
    if (n < 2) {
      return FastIcaResult(
        sources: [for (var i = 0; i < k; i++) Float64List.fromList(observations[i])],
        unmixing: [
          for (var i = 0; i < k; i++)
            Float64List(m)..[i] = 1.0,
        ],
        mean: Float64List(m),
        kurtosis: Float64List(k),
        converged: true,
        iterations: 0,
      );
    }

    // 1. Center observations: Xc = X - mean
    final mean = Float64List(m);
    final xc = List<Float64List>.generate(m, (_) => Float64List(n));
    for (var i = 0; i < m; i++) {
      final row = observations[i];
      var sum = 0.0;
      for (var t = 0; t < n; t++) {
        sum += row[t];
      }
      final mu = sum / n;
      mean[i] = mu;
      final dst = xc[i];
      for (var t = 0; t < n; t++) {
        dst[t] = row[t] - mu;
      }
    }

    // 2. Sample covariance C = (1 / N) * Xc * Xc^T
    final cov = List<Float64List>.generate(m, (_) => Float64List(m));
    final invN = 1.0 / n;
    for (var i = 0; i < m; i++) {
      final ri = xc[i];
      for (var j = i; j < m; j++) {
        final rj = xc[j];
        var dot = 0.0;
        for (var t = 0; t < n; t++) {
          dot += ri[t] * rj[t];
        }
        final v = dot * invN;
        cov[i][j] = v;
        cov[j][i] = v;
      }
    }

    // 3. Eigendecomposition C = E * diag(lambda) * E^T via Cyclic Jacobi
    final eig = _jacobiEigen(cov);
    final order = List<int>.generate(m, (i) => i)..sort((a, b) => eig.values[b].compareTo(eig.values[a]));

    // 4. Whitening matrix V = Lambda_k^(-1/2) * E_k^T (with Tikhonov floor)
    const eps = 1e-6;
    final whitening = List<Float64List>.generate(k, (_) => Float64List(m));
    for (var i = 0; i < k; i++) {
      final idx = order[i];
      final scale = 1.0 / math.sqrt(math.max(eig.values[idx], eps));
      for (var j = 0; j < m; j++) {
        whitening[i][j] = eig.vectors[j][idx] * scale;
      }
    }

    // Whitened data Z = V * Xc, shape [k][n]
    final z = _matMul(whitening, xc);

    // 5. Deterministic orthogonal initialization for W [k][k]
    var w = List<Float64List>.generate(k, (i) {
      final row = Float64List(k);
      for (var j = 0; j < k; j++) {
        row[j] = math.cos((i + 1) * (j + 1) * 0.73 + 0.19 * i);
      }
      return row;
    });
    w = _symmetricDecorrelate(w);

    // 6. Symmetric FastICA fixed-point iterations using g(u) = tanh(u)
    var converged = false;
    var iter = 0;
    final u = List<Float64List>.generate(k, (_) => Float64List(n));
    for (; iter < maxIterations; iter++) {
      // U = W * Z
      for (var i = 0; i < k; i++) {
        final wi = w[i];
        final ui = u[i];
        for (var t = 0; t < n; t++) {
          var s = 0.0;
          for (var j = 0; j < k; j++) {
            s += wi[j] * z[j][t];
          }
          ui[t] = s;
        }
      }

      final wNext = List<Float64List>.generate(k, (_) => Float64List(k));
      for (var i = 0; i < k; i++) {
        final ui = u[i];
        final wi = w[i];
        final dst = wNext[i];
        var gpMean = 0.0;
        for (var t = 0; t < n; t++) {
          final g = _tanh(ui[t]);
          final gp = 1.0 - g * g;
          gpMean += gp;
          for (var j = 0; j < k; j++) {
            dst[j] += g * z[j][t];
          }
        }
        gpMean *= invN;
        for (var j = 0; j < k; j++) {
          dst[j] = dst[j] * invN - gpMean * wi[j];
        }
      }

      final wOrtho = _symmetricDecorrelate(wNext);
      var maxDelta = 0.0;
      for (var i = 0; i < k; i++) {
        var dot = 0.0;
        for (var j = 0; j < k; j++) {
          dot += wOrtho[i][j] * w[i][j];
        }
        final delta = (1.0 - dot.abs()).abs();
        if (delta > maxDelta) maxDelta = delta;
      }
      w = wOrtho;
      if (maxDelta < tolerance) {
        converged = true;
        iter++;
        break;
      }
    }

    // 7. Compute total unmixing matrix W_total = W * V and independent sources S = W * Z
    final unmixing = _matMul(w, whitening);
    final rawSources = _matMul(w, z);

    // Compute excess kurtosis and orient components deterministically
    final kurt = Float64List(k);
    for (var i = 0; i < k; i++) {
      final s = rawSources[i];
      var m2 = 0.0;
      var m4 = 0.0;
      for (var t = 0; t < n; t++) {
        final v2 = s[t] * s[t];
        m2 += v2;
        m4 += v2 * v2;
      }
      m2 *= invN;
      m4 *= invN;
      kurt[i] = m2 > 1e-12 ? ((m4 / (m2 * m2)) - 3.0).abs() : 0.0;
    }

    // Sort components by descending non-Gaussianity (excess kurtosis)
    final compOrder = List<int>.generate(k, (i) => i)..sort((a, b) => kurt[b].compareTo(kurt[a]));
    final sources = [for (final i in compOrder) rawSources[i]];
    final sortedUnmixing = [for (final i in compOrder) unmixing[i]];
    final sortedKurt = Float64List.fromList([for (final i in compOrder) kurt[i]]);

    return FastIcaResult(
      sources: sources,
      unmixing: sortedUnmixing,
      mean: mean,
      kurtosis: sortedKurt,
      converged: converged,
      iterations: iter,
    );
  }

  static double _tanh(double x) {
    if (x > 18.0) return 1.0;
    if (x < -18.0) return -1.0;
    final e2 = math.exp(2.0 * x);
    return (e2 - 1.0) / (e2 + 1.0);
  }

  static List<Float64List> _matMul(List<Float64List> a, List<Float64List> b) {
    final rows = a.length;
    final inner = b.length;
    final cols = inner == 0 ? 0 : b.first.length;
    final out = List<Float64List>.generate(rows, (_) => Float64List(cols));
    for (var i = 0; i < rows; i++) {
      final ai = a[i];
      final oi = out[i];
      for (var p = 0; p < inner; p++) {
        final aip = ai[p];
        if (aip == 0.0) continue;
        final bp = b[p];
        for (var j = 0; j < cols; j++) {
          oi[j] += aip * bp[j];
        }
      }
    }
    return out;
  }

  /// Computes `(W * W^T)^(-1/2) * W` via symmetric Jacobi eigendecomposition.
  static List<Float64List> _symmetricDecorrelate(List<Float64List> w) {
    final k = w.length;
    final wwt = List<Float64List>.generate(k, (_) => Float64List(k));
    for (var i = 0; i < k; i++) {
      for (var j = i; j < k; j++) {
        var dot = 0.0;
        for (var c = 0; c < k; c++) {
          dot += w[i][c] * w[j][c];
        }
        wwt[i][j] = dot;
        wwt[j][i] = dot;
      }
    }
    final eig = _jacobiEigen(wwt);
    const eps = 1e-10;
    final invSqrt = List<Float64List>.generate(k, (_) => Float64List(k));
    for (var i = 0; i < k; i++) {
      for (var j = 0; j < k; j++) {
        var s = 0.0;
        for (var r = 0; r < k; r++) {
          final d = 1.0 / math.sqrt(math.max(eig.values[r], eps));
          s += eig.vectors[i][r] * d * eig.vectors[j][r];
        }
        invSqrt[i][j] = s;
      }
    }
    return _matMul(invSqrt, w);
  }

  /// Exact symmetric matrix eigendecomposition using Cyclic Jacobi rotations.
  static ({Float64List values, List<Float64List> vectors}) _jacobiEigen(List<Float64List> matrix) {
    final n = matrix.length;
    final a = [for (final row in matrix) Float64List.fromList(row)];
    final v = List<Float64List>.generate(n, (i) => Float64List(n)..[i] = 1.0);

    final maxSweeps = n * n * 20;
    for (var sweep = 0; sweep < maxSweeps; sweep++) {
      var p = 0;
      var q = 1;
      var maxOff = 0.0;
      for (var i = 0; i < n; i++) {
        for (var j = i + 1; j < n; j++) {
          final vOff = a[i][j].abs();
          if (vOff > maxOff) {
            maxOff = vOff;
            p = i;
            q = j;
          }
        }
      }
      if (maxOff < 1e-12) break;

      final app = a[p][p];
      final aqq = a[q][q];
      final apq = a[p][q];
      final tau = (aqq - app) / (2.0 * apq);
      final t = tau >= 0 ? 1.0 / (tau + math.sqrt(1.0 + tau * tau)) : -1.0 / (-tau + math.sqrt(1.0 + tau * tau));
      final c = 1.0 / math.sqrt(1.0 + t * t);
      final s = t * c;

      a[p][p] = app - t * apq;
      a[q][q] = aqq + t * apq;
      a[p][q] = 0.0;
      a[q][p] = 0.0;

      for (var r = 0; r < n; r++) {
        if (r == p || r == q) continue;
        final arp = a[r][p];
        final arq = a[r][q];
        a[r][p] = c * arp - s * arq;
        a[p][r] = a[r][p];
        a[r][q] = s * arp + c * arq;
        a[q][r] = a[r][q];
      }
      for (var r = 0; r < n; r++) {
        final vrp = v[r][p];
        final vrq = v[r][q];
        v[r][p] = c * vrp - s * vrq;
        v[r][q] = s * vrp + c * vrq;
      }
    }

    final vals = Float64List(n);
    for (var i = 0; i < n; i++) {
      vals[i] = a[i][i];
    }
    return (values: vals, vectors: v);
  }
}

/// Raw utterance captured during dictation before/during FastICA speaker separation.
class RawUtterance {
  const RawUtterance({
    required this.text,
    required this.startMs,
    required this.endMs,
    this.frames = const [],
    this.meanLevel = 0.0,
  });

  final String text;
  final int startMs;
  final int endMs;

  /// Voiced 8-dim vocal feature frames from [AudioTee] (`[f0, centroid, rolloff, zcr, low, mid1, mid2, high]`).
  final List<List<double>> frames;
  final double meanLevel;

  Map<String, Object?> toMap() => {
    'text': text,
    'startMs': startMs,
    'endMs': endMs,
    'frames': frames,
    'meanLevel': meanLevel,
  };

  factory RawUtterance.fromMap(Map<String, Object?> m) => RawUtterance(
    text: (m['text'] as String?) ?? '',
    startMs: (m['startMs'] as num?)?.toInt() ?? 0,
    endMs: (m['endMs'] as num?)?.toInt() ?? 0,
    frames: [
      for (final f in (m['frames'] as List?) ?? const [])
        [for (final v in f as List) (v as num).toDouble()],
    ],
    meanLevel: (m['meanLevel'] as num?)?.toDouble() ?? 0.0,
  );
}

/// Output of ICA-based multi-speaker separation across a conversation.
class IcaSeparationResult {
  const IcaSeparationResult({
    required this.speakerIds,
    required this.speakerCount,
    required this.confidence,
    required this.icaApplied,
    required this.projections,
  });

  /// Assigned speaker index (`0`, `1`, ...) for each input utterance.
  final List<int> speakerIds;
  final int speakerCount;
  final double confidence;
  final bool icaApplied;

  /// Unmixed ICA coordinate vectors per utterance.
  final List<List<double>> projections;
}

/// Separates utterances into distinct speakers using [FastIca] on vocal acoustic feature streams
/// (pitch F0, spectral centroid, rolloff, ZCR, and 4 vocal formant bands), with cadence fallback
/// when raw PCM audio is unavailable.
class SpeakerSeparator {
  const SpeakerSeparator._();

  /// Runs FastICA separation.
  /// - [targetSpeakers] == `0` auto-detects 1..3 speakers.
  /// - [targetSpeakers] >= `2` separates into up to [targetSpeakers] speakers.
  static IcaSeparationResult separate(List<RawUtterance> utterances, {int targetSpeakers = 0}) {
    final n = utterances.length;
    if (n == 0) {
      return const IcaSeparationResult(
        speakerIds: [],
        speakerCount: 0,
        confidence: 1.0,
        icaApplied: false,
        projections: [],
      );
    }
    if (n == 1) {
      return const IcaSeparationResult(
        speakerIds: [0],
        speakerCount: 1,
        confidence: 1.0,
        icaApplied: false,
        projections: [
          [0.0],
        ],
      );
    }

    // Collect acoustic feature frames across voiced utterances
    final voicedFrames = <List<double>>[];
    final perUttFrames = <List<List<double>>>[];
    var voicedUtterances = 0;
    for (final u in utterances) {
      final valid = [
        for (final f in u.frames)
          if (f.length >= 8 && _vecEnergy(f) > 1e-4) f.sublist(0, 8),
      ];
      if (valid.isNotEmpty) voicedUtterances++;
      perUttFrames.add(valid);
      voicedFrames.addAll(valid);
    }

    final hasAcoustic = voicedUtterances >= 2 && voicedFrames.length >= 6;
    final desiredMax = targetSpeakers > 0 ? targetSpeakers.clamp(1, math.min(4, n)).toInt() : math.min(3, n);

    List<Float64List> uttVectors;
    bool icaApplied = false;

    if (hasAcoustic) {
      const dim = 8;
      // Weight vocal identity features (pitch F0 + F1/F2 formants + spectral centroid)
      const weights = [1.8, 1.35, 1.0, 0.75, 1.25, 1.35, 1.45, 0.9];
      final obs = List<Float64List>.generate(dim, (_) => Float64List(voicedFrames.length));
      for (var t = 0; t < voicedFrames.length; t++) {
        final fr = voicedFrames[t];
        for (var d = 0; d < dim; d++) {
          obs[d][t] = fr[d] * weights[d];
        }
      }

      final icaDims = math.min(dim, math.max(2, desiredMax + 1));
      final ica = FastIca.decompose(obs, components: icaDims);
      icaApplied = true;

      // Project each utterance's acoustic frames through the ICA unmixing matrix
      final globalMean = Float64List(icaDims);
      var countWithFrames = 0;
      final rawProj = List<Float64List?>.filled(n, null);
      for (var i = 0; i < n; i++) {
        final frs = perUttFrames[i];
        if (frs.isEmpty) continue;
        final acc = Float64List(icaDims);
        for (final fr in frs) {
          final weighted = [for (var d = 0; d < dim; d++) fr[d] * weights[d]];
          final p = ica.project(weighted);
          for (var c = 0; c < icaDims; c++) {
            acc[c] += p[c];
          }
        }
        final inv = 1.0 / frs.length;
        for (var c = 0; c < icaDims; c++) {
          acc[c] *= inv;
          globalMean[c] += acc[c];
        }
        rawProj[i] = acc;
        countWithFrames++;
      }
      if (countWithFrames > 0) {
        for (var c = 0; c < icaDims; c++) {
          globalMean[c] /= countWithFrames;
        }
      }
      uttVectors = [
        for (var i = 0; i < n; i++) rawProj[i] ?? Float64List.fromList(globalMean),
      ];
    } else {
      // Text-only fallback: extract vocal loudness + conversational turn cadence features and apply FastICA
      const dim = 4;
      final obs = List<Float64List>.generate(dim, (_) => Float64List(n));
      for (var i = 0; i < n; i++) {
        final u = utterances[i];
        final durSec = math.max(0.3, (u.endMs - u.startMs) / 1000.0);
        final words = u.text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
        final rate = (words / durSec).clamp(0.0, 6.0) / 6.0;
        final pauseMs = i == 0 ? 0 : math.max(0, u.startMs - utterances[i - 1].endMs);
        final pauseNorm = (pauseMs / 2500.0).clamp(0.0, 1.0);
        final prevQ = i > 0 && utterances[i - 1].text.trim().endsWith('?') ? 1.0 : 0.0;
        obs[0][i] = u.meanLevel;
        obs[1][i] = rate;
        obs[2][i] = pauseNorm;
        obs[3][i] = prevQ;
      }
      if (n >= 3) {
        final ica = FastIca.decompose(obs, components: math.min(2, dim));
        icaApplied = true;
        uttVectors = [
          for (var i = 0; i < n; i++)
            Float64List.fromList([for (var c = 0; c < ica.sources.length; c++) ica.sources[c][i]]),
        ];
      } else {
        uttVectors = [
          for (var i = 0; i < n; i++)
            Float64List.fromList([obs[0][i], obs[1][i], obs[2][i], obs[3][i]]),
        ];
      }
    }

    if (targetSpeakers == 1) {
      return IcaSeparationResult(
        speakerIds: List<int>.filled(n, 0),
        speakerCount: 1,
        confidence: 1.0,
        icaApplied: icaApplied,
        projections: [for (final v in uttVectors) v.toList()],
      );
    }

    // Choose optimal speaker count K
    int chosenK;
    List<int> labels;
    double score;

    if (targetSpeakers >= 2) {
      chosenK = math.min(targetSpeakers, n);
      final res = _clusterWithTurnPrior(uttVectors, utterances, chosenK, hasAcoustic: hasAcoustic);
      labels = res.labels;
      score = res.silhouette;
    } else {
      // Auto mode: evaluate K = 2 (and K = 3 for longer multi-speaker conversations)
      final r2 = _clusterWithTurnPrior(uttVectors, utterances, 2, hasAcoustic: hasAcoustic);
      final separated2 = _isGenuinelyMultiSpeaker(uttVectors, utterances, r2.labels, r2.silhouette, hasAcoustic);
      if (!separated2) {
        chosenK = 1;
        labels = List<int>.filled(n, 0);
        score = 1.0 - r2.silhouette.clamp(0.0, 0.5);
      } else {
        chosenK = 2;
        labels = r2.labels;
        score = r2.silhouette;
        if (n >= 6 && hasAcoustic) {
          final r3 = _clusterWithTurnPrior(uttVectors, utterances, 3, hasAcoustic: true);
          if (r3.silhouette > r2.silhouette + 0.08 && _distinctCount(r3.labels) == 3) {
            chosenK = 3;
            labels = r3.labels;
            score = r3.silhouette;
          }
        }
      }
    }

    // Relabel chronologically so the first person to speak is always Speaker 1 (id 0)
    final relabeled = _relabelChronologically(labels);
    final uniqueSpeakers = _distinctCount(relabeled);
    final confidence = uniqueSpeakers <= 1 ? 0.92 : (0.5 + score * 0.5).clamp(0.45, 0.99);

    return IcaSeparationResult(
      speakerIds: relabeled,
      speakerCount: uniqueSpeakers,
      confidence: confidence,
      icaApplied: icaApplied,
      projections: [for (final v in uttVectors) v.toList()],
    );
  }

  /// Isolate-safe entry point taking JSON-like maps.
  static IcaSeparationResult separateFromMaps(List<Map<String, Object?>> rawMaps, int targetSpeakers) {
    return separate([for (final m in rawMaps) RawUtterance.fromMap(m)], targetSpeakers: targetSpeakers);
  }

  static bool _isGenuinelyMultiSpeaker(
    List<Float64List> vecs,
    List<RawUtterance> utts,
    List<int> labels,
    double silhouette,
    bool hasAcoustic,
  ) {
    if (_distinctCount(labels) < 2) return false;
    final c0 = _centroid(vecs, labels, 0);
    final c1 = _centroid(vecs, labels, 1);
    final dist = _euclidean(c0, c1);
    if (hasAcoustic) {
      // Strong separation in ICA vocal space
      return silhouette >= 0.24 && dist >= 0.72;
    }
    // Text-only fallback: require clear pause/Q&A/loudness shift
    var hasConversationalTurn = false;
    for (var i = 1; i < utts.length; i++) {
      final gap = utts[i].startMs - utts[i - 1].endMs;
      if (gap >= 1100 || utts[i - 1].text.trim().endsWith('?')) {
        hasConversationalTurn = true;
        break;
      }
    }
    return hasConversationalTurn && silhouette >= 0.26 && dist >= 0.45;
  }

  static ({List<int> labels, double silhouette}) _clusterWithTurnPrior(
    List<Float64List> vecs,
    List<RawUtterance> utts,
    int k, {
    required bool hasAcoustic,
  }) {
    final n = vecs.length;
    if (n <= k) {
      return (labels: List<int>.generate(n, (i) => i), silhouette: 0.5);
    }

    // Deterministic farthest-first (K-means++ style) seeding for reproducible separation
    final centroids = <Float64List>[];
    var bestA = 0;
    var bestB = 1;
    var maxPair = -1.0;
    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j < n; j++) {
        final d = _euclidean(vecs[i], vecs[j]);
        if (d > maxPair) {
          maxPair = d;
          bestA = i;
          bestB = j;
        }
      }
    }
    centroids.add(Float64List.fromList(vecs[bestA]));
    if (k >= 2) centroids.add(Float64List.fromList(vecs[bestB]));
    while (centroids.length < k) {
      var farthest = 0;
      var bestMinD = -1.0;
      for (var i = 0; i < n; i++) {
        var minD = double.infinity;
        for (final c in centroids) {
          final d = _euclidean(vecs[i], c);
          if (d < minD) minD = d;
        }
        if (minD > bestMinD) {
          bestMinD = minD;
          farthest = i;
        }
      }
      centroids.add(Float64List.fromList(vecs[farthest]));
    }

    final labels = List<int>.filled(n, 0);
    for (var iter = 0; iter < 30; iter++) {
      var changed = false;
      for (var i = 0; i < n; i++) {
        var bestC = 0;
        var bestCost = double.infinity;
        final gapMs = i == 0 ? 0 : math.max(0, utts[i].startMs - utts[i - 1].endMs);
        final prevQuestion = i > 0 && utts[i - 1].text.trim().endsWith('?');
        for (var c = 0; c < k; c++) {
          var cost = _euclidean(vecs[i], centroids[c]);
          // Subtle temporal turn prior (never overrides strong acoustic ICA separation)
          if (i > 0) {
            final sameAsPrev = c == labels[i - 1];
            if (gapMs < 420 && !prevQuestion && sameAsPrev) {
              cost -= hasAcoustic ? 0.14 : 0.22;
            } else if ((gapMs > 1200 || prevQuestion) && !sameAsPrev) {
              cost -= hasAcoustic ? 0.10 : 0.28;
            }
          }
          if (cost < bestCost) {
            bestCost = cost;
            bestC = c;
          }
        }
        if (labels[i] != bestC) {
          labels[i] = bestC;
          changed = true;
        }
      }
      for (var c = 0; c < k; c++) {
        final next = _centroid(vecs, labels, c);
        if (next.isNotEmpty) centroids[c] = next;
      }
      if (!changed) break;
    }

    // If text-only Q&A mode collapsed to 1 label even though K>=2 was requested, alternate on major turns
    if (_distinctCount(labels) < 2 && k >= 2 && !hasAcoustic) {
      var cur = 0;
      labels[0] = 0;
      for (var i = 1; i < n; i++) {
        final gap = utts[i].startMs - utts[i - 1].endMs;
        if (gap >= 850 || utts[i - 1].text.trim().endsWith('?') || i == n ~/ 2) {
          cur = (cur + 1) % k;
        }
        labels[i] = cur;
      }
    }

    return (labels: labels, silhouette: _silhouetteScore(vecs, labels, k));
  }

  static double _silhouetteScore(List<Float64List> vecs, List<int> labels, int k) {
    final n = vecs.length;
    if (n < 2 || _distinctCount(labels) < 2) return 0.0;
    var total = 0.0;
    for (var i = 0; i < n; i++) {
      final ci = labels[i];
      var aSum = 0.0;
      var aCount = 0;
      final bSums = List<double>.filled(k, 0.0);
      final bCounts = List<int>.filled(k, 0);
      for (var j = 0; j < n; j++) {
        if (i == j) continue;
        final d = _euclidean(vecs[i], vecs[j]);
        if (labels[j] == ci) {
          aSum += d;
          aCount++;
        } else {
          final cj = labels[j];
          bSums[cj] += d;
          bCounts[cj]++;
        }
      }
      final a = aCount > 0 ? aSum / aCount : 0.0;
      var b = double.infinity;
      for (var c = 0; c < k; c++) {
        if (c == ci || bCounts[c] == 0) continue;
        final mean = bSums[c] / bCounts[c];
        if (mean < b) b = mean;
      }
      if (!b.isFinite) continue;
      final denom = math.max(a, b);
      total += denom > 1e-9 ? (b - a) / denom : 0.0;
    }
    return (total / n).clamp(-1.0, 1.0);
  }

  static Float64List _centroid(List<Float64List> vecs, List<int> labels, int cluster) {
    if (vecs.isEmpty) return Float64List(0);
    final dim = vecs.first.length;
    final acc = Float64List(dim);
    var count = 0;
    for (var i = 0; i < vecs.length; i++) {
      if (labels[i] != cluster) continue;
      for (var d = 0; d < dim; d++) {
        acc[d] += vecs[i][d];
      }
      count++;
    }
    if (count == 0) return Float64List(0);
    for (var d = 0; d < dim; d++) {
      acc[d] /= count;
    }
    return acc;
  }

  static double _euclidean(Float64List a, Float64List b) {
    final len = math.min(a.length, b.length);
    var sum = 0.0;
    for (var i = 0; i < len; i++) {
      final d = a[i] - b[i];
      sum += d * d;
    }
    return math.sqrt(sum);
  }

  static double _vecEnergy(List<double> v) {
    var s = 0.0;
    for (final x in v) {
      s += x * x;
    }
    return s;
  }

  static int _distinctCount(List<int> items) => items.toSet().length;

  static List<int> _relabelChronologically(List<int> labels) {
    final map = <int, int>{};
    var next = 0;
    return [
      for (final l in labels) map.putIfAbsent(l, () => next++),
    ];
  }
}
