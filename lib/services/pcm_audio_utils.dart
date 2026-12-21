import 'dart:convert';
import 'dart:typed_data';

class EncodedAudio {
  final String base64;
  final String mimeType;
  final int durationMs;

  const EncodedAudio({
    required this.base64,
    required this.mimeType,
    required this.durationMs,
  });
}

class ParsedPcm {
  final Int16List samples;
  final int sampleRate;
  final int durationMs;

  const ParsedPcm({
    required this.samples,
    required this.sampleRate,
    required this.durationMs,
  });
}

/// Pure-Dart WAV/PCM parsing, duration calculation, and downsampling utilities.
/// Used on native platforms (Android/iOS/desktop) and as a safe fallback on Web.
class PcmAudioUtils {
  static ParsedPcm parseWavOrPcm(Uint8List bytes, String mimeType) {
    int sampleRate = 24000;
    int numChannels = 1;
    int bitsPerSample = 16;
    int dataOffset = 0;
    int dataLength = bytes.length;

    final hasRiffHeader = bytes.length >= 44 &&
        bytes[0] == 0x52 && // R
        bytes[1] == 0x49 && // I
        bytes[2] == 0x46 && // F
        bytes[3] == 0x46 && // F
        bytes[8] == 0x57 && // W
        bytes[9] == 0x41 && // A
        bytes[10] == 0x56 && // V
        bytes[11] == 0x45; // E

    if (hasRiffHeader) {
      final bd = ByteData.sublistView(bytes);
      int offset = 12;
      while (offset + 8 <= bytes.length) {
        final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
        final chunkSize = bd.getUint32(offset + 4, Endian.little);
        if (id == 'fmt ' && offset + 24 <= bytes.length) {
          numChannels = bd.getUint16(offset + 10, Endian.little);
          if (numChannels <= 0) numChannels = 1;
          sampleRate = bd.getUint32(offset + 12, Endian.little);
          if (sampleRate <= 0) sampleRate = 24000;
          bitsPerSample = bd.getUint16(offset + 22, Endian.little);
          if (bitsPerSample <= 0) bitsPerSample = 16;
        } else if (id == 'data') {
          dataOffset = offset + 8;
          final remaining = bytes.length - dataOffset;
          dataLength = chunkSize < remaining ? chunkSize : remaining;
          break;
        }
        offset += 8 + chunkSize + (chunkSize.isOdd ? 1 : 0);
      }
    } else {
      final match = RegExp(r'rate=(\d+)', caseSensitive: false).firstMatch(mimeType);
      if (match != null) {
        sampleRate = int.tryParse(match.group(1)!) ?? 24000;
      }
    }

    final bytesPerSample = (bitsPerSample ~/ 8).clamp(1, 4);
    final totalSamples = dataLength ~/ bytesPerSample;
    final samplesPerChannel = totalSamples ~/ numChannels;
    final mono = Int16List(samplesPerChannel);
    final pcmView = ByteData.sublistView(bytes, dataOffset, dataOffset + dataLength);

    if (bitsPerSample == 16) {
      if (numChannels == 1) {
        for (int i = 0; i < samplesPerChannel; i++) {
          mono[i] = pcmView.getInt16(i * 2, Endian.little);
        }
      } else {
        for (int i = 0; i < samplesPerChannel; i++) {
          int sum = 0;
          for (int ch = 0; ch < numChannels; ch++) {
            sum += pcmView.getInt16((i * numChannels + ch) * 2, Endian.little);
          }
          mono[i] = (sum / numChannels).round();
        }
      }
    }

    final durationMs =
        sampleRate > 0 ? ((samplesPerChannel / sampleRate) * 1000).round() : 0;

    return ParsedPcm(
      samples: mono,
      sampleRate: sampleRate,
      durationMs: durationMs,
    );
  }

  /// Wraps mono 16-bit signed PCM samples in a valid 44-byte RIFF WAV header.
  static Uint8List buildWav(Int16List monoPcm, int sampleRate) {
    final dataSize = monoPcm.length * 2;
    final out = Uint8List(44 + dataSize);
    final bd = ByteData.sublistView(out);

    void writeAscii(int offset, String s) {
      for (int i = 0; i < s.length; i++) {
        out[offset + i] = s.codeUnitAt(i);
      }
    }

    writeAscii(0, 'RIFF');
    bd.setUint32(4, 36 + dataSize, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little); // PCM
    bd.setUint16(22, 1, Endian.little); // Mono
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, sampleRate * 2, Endian.little);
    bd.setUint16(32, 2, Endian.little);
    bd.setUint16(34, 16, Endian.little);
    writeAscii(36, 'data');
    bd.setUint32(40, dataSize, Endian.little);

    for (int i = 0; i < monoPcm.length; i++) {
      bd.setInt16(44 + i * 2, monoPcm[i], Endian.little);
    }
    return out;
  }

  /// Downsamples 24 kHz mono PCM -> 12 kHz mono WAV (~50% smaller) using
  /// 2-sample box-filter averaging so non-web Hosts produce compact, universal WAVs.
  static EncodedAudio downsampleToCompactWav(Uint8List rawBytes, String mimeType) {
    final parsed = parseWavOrPcm(rawBytes, mimeType);
    int outRate = parsed.sampleRate;
    Int16List outSamples = parsed.samples;

    if (parsed.sampleRate >= 22050 && parsed.samples.length >= 2) {
      final halfLen = parsed.samples.length ~/ 2;
      final down = Int16List(halfLen);
      for (int i = 0; i < halfLen; i++) {
        down[i] = ((parsed.samples[i * 2] + parsed.samples[i * 2 + 1]) ~/ 2);
      }
      outSamples = down;
      outRate = parsed.sampleRate ~/ 2;
    }

    final wavBytes = buildWav(outSamples, outRate);
    return EncodedAudio(
      base64: base64Encode(wavBytes),
      mimeType: 'audio/wav',
      durationMs: parsed.durationMs,
    );
  }
}
