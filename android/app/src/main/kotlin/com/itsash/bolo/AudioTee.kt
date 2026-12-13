package com.itsash.bolo

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.util.concurrent.LinkedBlockingQueue
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Owns the microphone while "keep audio" is on (Android 13+). Records 16 kHz mono PCM into a WAV
 * file, pipes the same samples to [SpeechRecognizer] via EXTRA_AUDIO_SOURCE, and computes live
 * 24-band voice FFT spectrum + 8-dim vocal acoustic features for on-device FastICA diarization.
 */
class AudioTee(
    private val file: File,
    private val onFrame: ((level: Double, bands: DoubleArray, features: DoubleArray) -> Unit)? = null,
) {

    companion object {
        const val RATE = 16000
        const val FFT_SIZE = 512
        const val BAND_COUNT = 24
        const val FEATURE_COUNT = 8
        private const val HEADER = 44
        private const val CHUNK_BYTES = FFT_SIZE * 2 // 512 samples = 32 ms
        private const val FRAME_INTERVAL_MS = 38L
    }

    @Volatile private var feeder: PipeFeeder? = null
    @Volatile private var running = false
    @Volatile var paused = false
    private var record: AudioRecord? = null
    private var thread: Thread? = null
    private var bytes = 0L

    /** Loudest sample of the last chunk, 0..1. */
    @Volatile var level = 0.0
        private set

    private val hann = DoubleArray(FFT_SIZE) { i ->
        0.5 * (1.0 - cos(2.0 * PI * i / (FFT_SIZE - 1)))
    }
    private val bandEdges = IntArray(BAND_COUNT + 1).apply {
        val fMin = 80.0
        val fMax = 7600.0
        val ratio = fMax / fMin
        for (b in 0..BAND_COUNT) {
            val freq = fMin * ratio.pow(b.toDouble() / BAND_COUNT)
            val bin = (freq * FFT_SIZE / RATE).toInt().coerceIn(1, FFT_SIZE / 2)
            this[b] = if (b > 0 && bin <= this[b - 1]) (this[b - 1] + 1).coerceAtMost(FFT_SIZE / 2) else bin
        }
    }

    fun start(): Boolean {
        val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) return false
        val r = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(min, RATE),
            )
        } catch (_: Exception) {
            return false
        }
        if (r.state != AudioRecord.STATE_INITIALIZED) {
            r.release()
            return false
        }
        file.parentFile?.mkdirs()
        val out = try {
            FileOutputStream(file).also { it.write(ByteArray(HEADER)) }
        } catch (_: Exception) {
            r.release()
            return false
        }
        try {
            r.startRecording()
        } catch (_: Exception) {
            r.release()
            runCatching { out.close() }
            return false
        }
        if (r.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            r.release()
            runCatching { out.close() }
            return false
        }
        record = r
        running = true
        paused = false
        thread = Thread {
            val buf = ByteArray(CHUNK_BYTES)
            val pcm = DoubleArray(FFT_SIZE)
            val re = DoubleArray(FFT_SIZE)
            val im = DoubleArray(FFT_SIZE)
            val mag = DoubleArray(FFT_SIZE / 2)
            var lastEmit = 0L
            try {
                while (running) {
                    val n = r.read(buf, 0, buf.size)
                    if (n <= 0) {
                        if (n < 0) break else continue
                    }
                    if (paused) {
                        level = 0.0
                        val now = System.currentTimeMillis()
                        if (onFrame != null && now - lastEmit >= 120L) {
                            lastEmit = now
                            onFrame.invoke(0.0, DoubleArray(BAND_COUNT), DoubleArray(FEATURE_COUNT))
                        }
                        continue
                    }
                    out.write(buf, 0, n)
                    bytes += n
                    feeder?.offer(buf.copyOf(n))

                    val samples = minOf(n / 2, FFT_SIZE)
                    var peak = 0
                    var sumSq = 0.0
                    var zcr = 0
                    var prevSign = 0
                    for (i in 0 until samples) {
                        val s = ((buf[i * 2].toInt() and 0xFF) or (buf[i * 2 + 1].toInt() shl 8)).toShort().toInt()
                        val a = abs(s)
                        if (a > peak) peak = a
                        val norm = s / 32768.0
                        pcm[i] = norm
                        sumSq += norm * norm
                        val sign = if (s >= 0) 1 else -1
                        if (prevSign != 0 && sign != prevSign) zcr++
                        prevSign = sign
                    }
                    for (i in samples until FFT_SIZE) pcm[i] = 0.0

                    val rms = sqrt(sumSq / samples.coerceAtLeast(1))
                    val lv = ((peak / 32768.0) * 0.55 + (rms * 3.2).coerceAtMost(1.0) * 0.45).coerceIn(0.0, 1.0)
                    level = lv

                    val now = System.currentTimeMillis()
                    if (onFrame != null && now - lastEmit >= FRAME_INTERVAL_MS && samples >= FFT_SIZE / 2) {
                        lastEmit = now
                        for (i in 0 until FFT_SIZE) {
                            re[i] = pcm[i] * hann[i]
                            im[i] = 0.0
                        }
                        fftInPlace(re, im)
                        val half = FFT_SIZE / 2
                        var magSum = 0.0
                        var centroidNum = 0.0
                        for (k in 1 until half) {
                            val m = sqrt(re[k] * re[k] + im[k] * im[k]) / FFT_SIZE
                            mag[k] = m
                            magSum += m
                            centroidNum += m * (k.toDouble() * RATE / FFT_SIZE)
                        }
                        val bands = DoubleArray(BAND_COUNT)
                        for (b in 0 until BAND_COUNT) {
                            val sBin = bandEdges[b]
                            val eBin = bandEdges[b + 1].coerceAtLeast(sBin + 1).coerceAtMost(half)
                            var acc = 0.0
                            for (k in sBin until eBin) acc += mag[k]
                            val mean = acc / (eBin - sBin)
                            bands[b] = (ln(1.0 + mean * 220.0) / 3.8).coerceIn(0.0, 1.0)
                        }
                        val features = extractVocalFeatures(pcm, samples, rms, zcr, mag, magSum, centroidNum)
                        onFrame.invoke(lv, bands, features)
                    }
                }
            } catch (_: Exception) {
            } finally {
                runCatching { out.close() }
            }
        }.also { it.start() }
        return true
    }

    private fun extractVocalFeatures(
        pcm: DoubleArray,
        samples: Int,
        rms: Double,
        zcr: Int,
        mag: DoubleArray,
        magSum: Double,
        centroidNum: Double,
    ): DoubleArray {
        val f = DoubleArray(FEATURE_COUNT)
        if (rms < 0.008 || magSum <= 1e-9) return f

        // 0: Pitch F0 estimate via normalized autocorrelation (75 Hz .. 400 Hz -> lag 40 .. 213 at 16 kHz)
        var bestLag = 0
        var bestCorr = 0.0
        val minLag = 40
        val maxLag = minOf(213, samples - 1)
        var energy0 = 0.0
        for (i in 0 until samples) energy0 += pcm[i] * pcm[i]
        if (energy0 > 1e-8) {
            for (lag in minLag..maxLag) {
                var num = 0.0
                var e1 = 0.0
                var e2 = 0.0
                val limit = samples - lag
                var i = 0
                while (i < limit) {
                    val a = pcm[i]
                    val b = pcm[i + lag]
                    num += a * b
                    e1 += a * a
                    e2 += b * b
                    i += 2
                }
                val denom = sqrt(e1 * e2)
                if (denom > 1e-9) {
                    val corr = num / denom
                    if (corr > bestCorr) {
                        bestCorr = corr
                        bestLag = lag
                    }
                }
            }
        }
        val f0 = if (bestCorr > 0.32 && bestLag > 0) RATE.toDouble() / bestLag else 0.0
        f[0] = if (f0 > 0.0) ((f0 - 75.0) / 325.0).coerceIn(0.0, 1.0) else 0.0

        // 1: Spectral centroid normalized to Nyquist (8 kHz)
        val centroid = centroidNum / magSum
        f[1] = (centroid / 4500.0).coerceIn(0.0, 1.0)

        // 2: 85% Spectral rolloff
        val target = magSum * 0.85
        var cum = 0.0
        var rollBin = 1
        for (k in 1 until mag.size) {
            cum += mag[k]
            if (cum >= target) {
                rollBin = k
                break
            }
        }
        f[2] = ((rollBin.toDouble() * RATE / FFT_SIZE) / 6500.0).coerceIn(0.0, 1.0)

        // 3: Zero-crossing rate
        f[3] = ((zcr.toDouble() / samples) * 3.5).coerceIn(0.0, 1.0)

        // 4..7: 4 formant/spectral sub-band ratios (80-350, 350-1000, 1000-2800, 2800-7000 Hz)
        val eLow = bandEnergy(mag, 3, 11)
        val eMid1 = bandEnergy(mag, 11, 32)
        val eMid2 = bandEnergy(mag, 32, 90)
        val eHigh = bandEnergy(mag, 90, 224)
        val total = (eLow + eMid1 + eMid2 + eHigh).coerceAtLeast(1e-9)
        f[4] = (eLow / total).coerceIn(0.0, 1.0)
        f[5] = (eMid1 / total).coerceIn(0.0, 1.0)
        f[6] = (eMid2 / total).coerceIn(0.0, 1.0)
        f[7] = (eHigh / total).coerceIn(0.0, 1.0)
        return f
    }

    private fun bandEnergy(mag: DoubleArray, from: Int, to: Int): Double {
        var s = 0.0
        val end = to.coerceAtMost(mag.size)
        for (k in from until end) s += mag[k] * mag[k]
        return sqrt(s)
    }

    private fun fftInPlace(re: DoubleArray, im: DoubleArray) {
        val n = re.size
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while (j and bit != 0) {
                j = j xor bit
                bit = bit shr 1
            }
            j = j xor bit
            if (i < j) {
                val tr = re[i]; re[i] = re[j]; re[j] = tr
                val ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var len = 2
        while (len <= n) {
            val half = len shr 1
            val ang = -2.0 * PI / len
            val wLenR = cos(ang)
            val wLenI = sin(ang)
            var i = 0
            while (i < n) {
                var wr = 1.0
                var wi = 0.0
                for (k in 0 until half) {
                    val uR = re[i + k]
                    val uI = im[i + k]
                    val vR = re[i + k + half] * wr - im[i + k + half] * wi
                    val vI = re[i + k + half] * wi + im[i + k + half] * wr
                    re[i + k] = uR + vR
                    im[i + k] = uI + vI
                    re[i + k + half] = uR - vR
                    im[i + k + half] = uI - vI
                    val nWr = wr * wLenR - wi * wLenI
                    wi = wr * wLenI + wi * wLenR
                    wr = nWr
                }
                i += len
            }
            len = len shl 1
        }
    }

    /** Opens a new pipe for the next recognizer session and returns its read end. */
    fun newPipe(): ParcelFileDescriptor {
        val pair = ParcelFileDescriptor.createPipe()
        feeder?.close()
        feeder = PipeFeeder(pair[1])
        return pair[0]
    }

    fun closePipe() {
        feeder?.close()
        feeder = null
    }

    /** Stops recording and finishes the WAV header. Returns the duration in ms. */
    fun stop(): Long {
        running = false
        paused = false
        closePipe()
        runCatching { record?.stop() }
        thread?.join(1000)
        runCatching { record?.release() }
        record = null
        val data = bytes
        runCatching {
            RandomAccessFile(file, "rw").use { f -> f.write(wavHeader(data)) }
        }
        return data * 1000L / (RATE * 2)
    }

    fun discard() {
        stop()
        file.delete()
    }

    private fun wavHeader(data: Long): ByteArray {
        val h = java.nio.ByteBuffer.allocate(HEADER).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        h.put("RIFF".toByteArray()).putInt((36 + data).toInt())
        h.put("WAVE".toByteArray()).put("fmt ".toByteArray())
        h.putInt(16).putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
        h.put("data".toByteArray()).putInt(data.toInt())
        return h.array()
    }
}

/** Writes chunks to the recognizer's pipe on its own thread so a slow reader never stalls recording. */
class PipeFeeder(pfd: ParcelFileDescriptor) {
    private val out = ParcelFileDescriptor.AutoCloseOutputStream(pfd)
    private val queue = LinkedBlockingQueue<ByteArray>(400)
    @Volatile private var open = true

    private val thread = Thread {
        try {
            while (true) {
                val b = queue.take()
                if (b.isEmpty()) break
                out.write(b)
            }
        } catch (_: Exception) {
        } finally {
            runCatching { out.close() }
        }
    }.also { it.start() }

    fun offer(b: ByteArray) {
        if (open) queue.offer(b)
    }

    fun close() {
        open = false
        queue.clear()
        queue.offer(ByteArray(0))
        runCatching { out.close() }
    }
}
