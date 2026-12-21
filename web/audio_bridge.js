// Unified Web Audio API + LAME MP3 Compression Bridge for LLMs in Fabula.
// Ensures identical studio-quality narrator audio playback across Chrome,
// Safari (macOS & iOS), Firefox, and Edge without browser SpeechSynthesis quirks.
(function (global) {
  'use strict';

  var audioCtx = null;
  var activeSource = null;
  var activeGain = null;
  var activePlayId = 0;
  var isMuted = false;
  var decodedCache = new Map();
  var MAX_CACHE_ENTRIES = 10;

  // Lazy-loaded Piper WASM backup state — NEVER imported unless all 3 Gemini
  // TTS models fail or hit their daily Free Tier quota.
  var piperModulePromise = null;
  var loadedPiperVoiceId = null;
  var PIPER_CDN_URL = 'https://cdn.jsdelivr.net/npm/@mintplex-labs/piper-tts-web@1.0.5/+esm';

  function getOrCreateContext() {
    if (!audioCtx) {
      var Ctx = global.AudioContext || global.webkitAudioContext;
      if (!Ctx) return null;
      audioCtx = new Ctx();
    }
    return audioCtx;
  }

  function uint8ToBase64(bytes) {
    var chunkSize = 0x8000;
    var parts = [];
    for (var i = 0; i < bytes.length; i += chunkSize) {
      var slice = bytes.subarray(i, Math.min(i + chunkSize, bytes.length));
      parts.push(String.fromCharCode.apply(null, slice));
    }
    return global.btoa(parts.join(''));
  }

  function base64ToUint8(b64) {
    var clean = b64.indexOf(',') >= 0 ? b64.split(',').pop() : b64;
    var binary = global.atob(clean);
    var len = binary.length;
    var bytes = new Uint8Array(len);
    for (var i = 0; i < len; i++) {
      bytes[i] = binary.charCodeAt(i);
    }
    return bytes;
  }

  function decodeAudioDataCompat(ctx, arrayBuffer) {
    return new Promise(function (resolve, reject) {
      try {
        var maybePromise = ctx.decodeAudioData(
          arrayBuffer,
          function (decoded) { resolve(decoded); },
          function (err) { reject(err || new Error('decodeAudioData failed')); }
        );
        if (maybePromise && typeof maybePromise.then === 'function') {
          maybePromise.then(resolve, reject);
        }
      } catch (e) {
        reject(e);
      }
    });
  }

  function parseWavOrPcm(bytes, mimeType) {
    var sampleRate = 24000;
    var numChannels = 1;
    var bitsPerSample = 16;
    var dataOffset = 0;
    var dataLength = bytes.length;

    // Check for RIFF...WAVE header
    if (
      bytes.length >= 44 &&
      bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46 &&
      bytes[8] === 0x57 && bytes[9] === 0x41 && bytes[10] === 0x56 && bytes[11] === 0x45
    ) {
      var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
      var offset = 12;
      while (offset + 8 <= bytes.length) {
        var id = String.fromCharCode(
          bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]
        );
        var chunkSize = view.getUint32(offset + 4, true);
        if (id === 'fmt ' && offset + 24 <= bytes.length) {
          numChannels = view.getUint16(offset + 10, true) || 1;
          sampleRate = view.getUint32(offset + 12, true) || 24000;
          bitsPerSample = view.getUint16(offset + 22, true) || 16;
        } else if (id === 'data') {
          dataOffset = offset + 8;
          dataLength = Math.min(chunkSize, bytes.length - dataOffset);
          break;
        }
        offset += 8 + chunkSize + (chunkSize % 2);
      }
    } else if (mimeType) {
      var rateMatch = /rate=(\d+)/i.exec(mimeType);
      if (rateMatch) {
        sampleRate = parseInt(rateMatch[1], 10) || 24000;
      }
    }

    var bytesPerSample = Math.max(1, Math.floor(bitsPerSample / 8));
    var totalSamples = Math.floor(dataLength / bytesPerSample);
    var samplesPerChannel = Math.floor(totalSamples / numChannels);
    var mono = new Int16Array(samplesPerChannel);
    var pcmView = new DataView(bytes.buffer, bytes.byteOffset + dataOffset, dataLength);

    if (numChannels === 1 && bitsPerSample === 16) {
      for (var i = 0; i < samplesPerChannel; i++) {
        mono[i] = pcmView.getInt16(i * 2, true);
      }
    } else if (bitsPerSample === 16) {
      for (var j = 0; j < samplesPerChannel; j++) {
        var sum = 0;
        for (var ch = 0; ch < numChannels; ch++) {
          sum += pcmView.getInt16((j * numChannels + ch) * 2, true);
        }
        mono[j] = Math.round(sum / numChannels);
      }
    }

    var durationMs = Math.round((samplesPerChannel / sampleRate) * 1000);
    return {
      pcm: mono,
      sampleRate: sampleRate,
      durationMs: durationMs
    };
  }

  function buildWavFromMonoPcm(pcm, sampleRate) {
    var dataSize = pcm.length * 2;
    var buffer = new ArrayBuffer(44 + dataSize);
    var view = new DataView(buffer);

    function writeStr(off, s) {
      for (var i = 0; i < s.length; i++) view.setUint8(off + i, s.charCodeAt(i));
    }

    writeStr(0, 'RIFF');
    view.setUint32(4, 36 + dataSize, true);
    writeStr(8, 'WAVE');
    writeStr(12, 'fmt ');
    view.setUint32(16, 16, true);
    view.setUint16(20, 1, true); // PCM
    view.setUint16(22, 1, true); // mono
    view.setUint32(24, sampleRate, true);
    view.setUint32(28, sampleRate * 2, true);
    view.setUint16(32, 2, true);
    view.setUint16(34, 16, true);
    writeStr(36, 'data');
    view.setUint32(40, dataSize, true);

    var out = new Int16Array(buffer, 44);
    out.set(pcm);
    return new Uint8Array(buffer);
  }

  function resampleMonoPcm(pcm, rateFactor) {
    if (!rateFactor || Math.abs(rateFactor - 1.0) < 0.005 || pcm.length < 2) {
      return pcm;
    }
    var clamped = Math.max(0.85, Math.min(1.15, rateFactor));
    var outLen = Math.max(1, Math.floor(pcm.length / clamped));
    var out = new Int16Array(outLen);
    var maxIdx = pcm.length - 1;
    for (var i = 0; i < outLen; i++) {
      var srcPos = i * clamped;
      var i0 = Math.floor(srcPos);
      var i1 = Math.min(i0 + 1, maxIdx);
      var frac = srcPos - i0;
      out[i] = Math.round(pcm[i0] + (pcm[i1] - pcm[i0]) * frac);
    }
    return out;
  }

  function encodeMonoPcmToMp3Result(pcm, sampleRate, bitrateKbps, rawByteLen) {
    var bitrate = bitrateKbps || 48;
    var durationMs = Math.round((pcm.length / sampleRate) * 1000);

    try {
      var lame = global.lamejs;
      if (lame && typeof lame.Mp3Encoder === 'function') {
        var encoder = new lame.Mp3Encoder(1, sampleRate, bitrate);
        var blockSize = 1152;
        var mp3Chunks = [];
        var totalLen = 0;

        for (var i = 0; i < pcm.length; i += blockSize) {
          var slice = pcm.subarray(i, Math.min(i + blockSize, pcm.length));
          var mp3buf = encoder.encodeBuffer(slice);
          if (mp3buf && mp3buf.length > 0) {
            mp3Chunks.push(mp3buf);
            totalLen += mp3buf.length;
          }
        }
        var flushed = encoder.flush();
        if (flushed && flushed.length > 0) {
          mp3Chunks.push(flushed);
          totalLen += flushed.length;
        }

        var merged = new Uint8Array(totalLen);
        var pos = 0;
        for (var c = 0; c < mp3Chunks.length; c++) {
          merged.set(mp3Chunks[c], pos);
          pos += mp3Chunks[c].length;
        }

        return JSON.stringify({
          base64: uint8ToBase64(merged),
          mimeType: 'audio/mpeg',
          durationMs: durationMs,
          rawBytes: rawByteLen,
          encodedBytes: merged.length
        });
      }
    } catch (err) {
      if (global.console && global.console.warn) {
        global.console.warn('[fabulaAudio] MP3 encode fallback to WAV:', err);
      }
    }

    var wavBytes = buildWavFromMonoPcm(pcm, sampleRate);
    return JSON.stringify({
      base64: uint8ToBase64(wavBytes),
      mimeType: 'audio/wav',
      durationMs: durationMs,
      rawBytes: rawByteLen,
      encodedBytes: wavBytes.length
    });
  }

  function encodePcmToMp3Base64(base64Input, mimeType, bitrateKbps) {
    var rawBytes = base64ToUint8(base64Input);
    var parsed = parseWavOrPcm(rawBytes, mimeType || '');
    return encodeMonoPcmToMp3Result(parsed.pcm, parsed.sampleRate, bitrateKbps, rawBytes.length);
  }

  async function synthesizeBackupPiperMp3(text, voiceId, playbackRate, bitrateKbps) {
    if (!text || !text.trim()) {
      throw new Error('Empty text for Piper backup TTS');
    }
    var targetVoice = voiceId || 'en_GB-alan-medium';

    if (!piperModulePromise) {
      piperModulePromise = import(PIPER_CDN_URL).catch(function (err) {
        piperModulePromise = null;
        throw err;
      });
    }
    var piperMod = await piperModulePromise;

    // Fix singleton voice-switch bug inside @mintplex-labs/piper-tts-web@1.0.5:
    // reset TtsSession._instance whenever the host picks a different narrator voice.
    if (loadedPiperVoiceId && loadedPiperVoiceId !== targetVoice && piperMod.TtsSession) {
      piperMod.TtsSession._instance = null;
    }

    var wavBlob = await piperMod.predict({
      text: text.trim(),
      voiceId: targetVoice
    });
    loadedPiperVoiceId = targetVoice;

    var arrayBuf = await wavBlob.arrayBuffer();
    var wavBytes = new Uint8Array(arrayBuf);
    var parsed = parseWavOrPcm(wavBytes, 'audio/wav');
    var shapedPcm = resampleMonoPcm(parsed.pcm, playbackRate || 1.0);
    return encodeMonoPcmToMp3Result(
      shapedPcm,
      parsed.sampleRate,
      bitrateKbps || 48,
      wavBytes.length
    );
  }

  function stopPlayback() {
    activePlayId++;
    if (activeSource) {
      try {
        activeSource.onended = null;
        activeSource.stop(0);
        activeSource.disconnect();
      } catch (_) {}
      activeSource = null;
    }
    if (activeGain) {
      try {
        activeGain.disconnect();
      } catch (_) {}
      activeGain = null;
    }
  }

  function unlockAudio() {
    try {
      var ctx = getOrCreateContext();
      if (!ctx) return false;
      if (ctx.state === 'suspended') {
        var p = ctx.resume();
        if (p && typeof p.catch === 'function') p.catch(function () {});
      }
      // Play a 1-sample silent buffer synchronously to satisfy iOS Safari / WebKit
      var silentBuffer = ctx.createBuffer(1, 1, 22050);
      var src = ctx.createBufferSource();
      src.buffer = silentBuffer;
      src.connect(ctx.destination);
      if (typeof src.start === 'function') {
        src.start(0);
      } else if (typeof src.noteOn === 'function') {
        src.noteOn(0);
      }
      return ctx.state === 'running';
    } catch (_) {
      return false;
    }
  }

  function isUnlocked() {
    return !!(audioCtx && audioCtx.state === 'running');
  }

  function setMuted(muted) {
    isMuted = !!muted;
    if (isMuted) {
      stopPlayback();
    }
  }

  async function playBase64(cacheKey, base64Data, mimeType, onEnded) {
    if (isMuted) return 'muted';
    if (!base64Data) return 'error';

    stopPlayback();
    var playId = activePlayId;

    var ctx = getOrCreateContext();
    if (!ctx) return 'error';

    try {
      if (ctx.state === 'suspended') {
        try {
          await Promise.race([
            ctx.resume(),
            new Promise(function (resolve) { setTimeout(resolve, 350); })
          ]);
        } catch (_) {}
      }

      var audioBuffer = cacheKey ? decodedCache.get(cacheKey) : null;
      if (!audioBuffer) {
        var bytes = base64ToUint8(base64Data);
        // Copy into a fresh ArrayBuffer because decodeAudioData detaches it
        var bufCopy = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
        audioBuffer = await decodeAudioDataCompat(ctx, bufCopy);
        if (cacheKey) {
          if (decodedCache.size >= MAX_CACHE_ENTRIES) {
            var oldestKey = decodedCache.keys().next().value;
            decodedCache.delete(oldestKey);
          }
          decodedCache.set(cacheKey, audioBuffer);
        }
      }

      if (playId !== activePlayId || isMuted) {
        return isMuted ? 'muted' : 'cancelled';
      }

      if (ctx.state !== 'running') {
        // Browser policy blocked autoplay until next direct user gesture
        return 'blocked';
      }

      var source = ctx.createBufferSource();
      var gain = ctx.createGain();
      gain.gain.value = 1.0;
      source.buffer = audioBuffer;
      source.connect(gain);
      gain.connect(ctx.destination);

      source.onended = function () {
        if (activeSource === source) {
          activeSource = null;
          activeGain = null;
        }
        if (typeof onEnded === 'function' && playId === activePlayId) {
          try { onEnded(); } catch (_) {}
        }
      };

      activeSource = source;
      activeGain = gain;
      source.start(0);
      return 'playing';
    } catch (err) {
      if (global.console && global.console.error) {
        global.console.error('[fabulaAudio] playBase64 error:', err);
      }
      return 'error';
    }
  }

  // Passive global gesture listener to unlock AudioContext on the earliest user touch/click
  if (global.document && typeof global.document.addEventListener === 'function') {
    var passiveUnlock = function () {
      unlockAudio();
      if (isUnlocked()) {
        global.document.removeEventListener('pointerdown', passiveUnlock, true);
        global.document.removeEventListener('touchstart', passiveUnlock, true);
        global.document.removeEventListener('keydown', passiveUnlock, true);
      }
    };
    global.document.addEventListener('pointerdown', passiveUnlock, true);
    global.document.addEventListener('touchstart', passiveUnlock, true);
    global.document.addEventListener('keydown', passiveUnlock, true);
  }

  global.fabulaAudio = {
    unlock: unlockAudio,
    isUnlocked: isUnlocked,
    setMuted: setMuted,
    stop: stopPlayback,
    playBase64: playBase64,
    encodePcmToMp3Base64: encodePcmToMp3Base64,
    synthesizeBackupPiperMp3: synthesizeBackupPiperMp3,
    _parseWavOrPcm: parseWavOrPcm,
    _resampleMonoPcm: resampleMonoPcm
  };
})(typeof window !== 'undefined' ? window : globalThis);
