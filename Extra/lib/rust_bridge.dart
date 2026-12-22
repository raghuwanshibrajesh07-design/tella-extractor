import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'models.dart';

typedef _ExtractNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _ExtractDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

String _invokeRustSync(String requestJson) {
  final lib = DynamicLibrary.open('librust_core.so');
  final extractFn =
      lib.lookupFunction<_ExtractNative, _ExtractDart>('extract_mentions_json');
  final freeFn =
      lib.lookupFunction<_FreeNative, _FreeDart>('free_rust_string');

  final reqPtr = requestJson.toNativeUtf8();
  Pointer<Utf8> resPtr = nullptr;
  try {
    resPtr = extractFn(reqPtr);
    if (resPtr == nullptr) {
      return jsonEncode({
        'ok': false,
        'error': 'Rust engine returned null pointer',
      });
    }
    return resPtr.toDartString();
  } finally {
    malloc.free(reqPtr);
    if (resPtr != nullptr) {
      freeFn(resPtr);
    }
  }
}

class RustSearchEngine {
  static Future<ExtractSummary> extract({
    required List<String> filePaths,
    required List<String> keywords,
    List<Map<String, String>> rawChapters = const [],
    int contextBefore = 1,
    int contextAfter = 1,
    bool dialogueOnly = false,
    bool wholeWord = false,
  }) async {
    final payload = jsonEncode({
      'file_paths': filePaths,
      'raw_chapters': rawChapters,
      'keywords': keywords,
      'context_before': contextBefore,
      'context_after': contextAfter,
      'dialogue_only': dialogueOnly,
      'whole_word': wholeWord,
    });

    try {
      final rawJson = await Isolate.run(() => _invokeRustSync(payload));
      final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
      return ExtractSummary.fromJson(decoded);
    } catch (e) {
      return ExtractSummary(
        ok: false,
        error: 'Native Rust library error: $e',
        elapsedMs: 0,
        chaptersScanned: 0,
        totalMatches: 0,
        totalScenes: 0,
        scenes: const [],
      );
    }
  }
}
