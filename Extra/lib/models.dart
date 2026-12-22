class SceneMention {
  final String id;
  final String arc;
  final String chapter;
  final String fileName;
  final List<String> paragraphs;
  final List<int> matchedIndices;
  final int matchCount;
  final List<String> matchedTerms;

  const SceneMention({
    required this.id,
    required this.arc,
    required this.chapter,
    required this.fileName,
    required this.paragraphs,
    required this.matchedIndices,
    required this.matchCount,
    required this.matchedTerms,
  });

  factory SceneMention.fromJson(Map<String, dynamic> json) {
    return SceneMention(
      id: (json['id'] ?? '').toString(),
      arc: (json['arc'] ?? 'Archive').toString(),
      chapter: (json['chapter'] ?? 'Untitled').toString(),
      fileName: (json['file_name'] ?? '').toString(),
      paragraphs: (json['paragraphs'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      matchedIndices: (json['matched_indices'] as List<dynamic>? ?? [])
          .map((e) => (e as num).toInt())
          .toList(),
      matchCount: (json['match_count'] as num?)?.toInt() ?? 1,
      matchedTerms: (json['matched_terms'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'arc': arc,
        'chapter': chapter,
        'file_name': fileName,
        'paragraphs': paragraphs,
        'matched_indices': matchedIndices,
        'match_count': matchCount,
        'matched_terms': matchedTerms,
      };

  String get uniqueKey => '$arc|$chapter|${paragraphs.join().hashCode}';
}

class ExtractSummary {
  final bool ok;
  final String? error;
  final double elapsedMs;
  final int chaptersScanned;
  final int totalMatches;
  final int totalScenes;
  final List<SceneMention> scenes;

  const ExtractSummary({
    required this.ok,
    this.error,
    required this.elapsedMs,
    required this.chaptersScanned,
    required this.totalMatches,
    required this.totalScenes,
    required this.scenes,
  });

  factory ExtractSummary.fromJson(Map<String, dynamic> json) {
    final list = (json['scenes'] as List<dynamic>? ?? [])
        .map((e) => SceneMention.fromJson(e as Map<String, dynamic>))
        .toList();
    return ExtractSummary(
      ok: json['ok'] == true,
      error: json['error']?.toString(),
      elapsedMs: (json['elapsed_ms'] as num?)?.toDouble() ?? 0.0,
      chaptersScanned: (json['chapters_scanned'] as num?)?.toInt() ?? 0,
      totalMatches: (json['total_matches'] as num?)?.toInt() ?? 0,
      totalScenes: (json['total_scenes'] as num?)?.toInt() ?? list.length,
      scenes: list,
    );
  }
}

class LibraryFile {
  final String path;
  final String name;
  final int bytes;

  const LibraryFile({
    required this.path,
    required this.name,
    required this.bytes,
  });

  String get sizeLabel {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  String get extLabel {
    final idx = name.lastIndexOf('.');
    if (idx == -1) return 'FILE';
    return name.substring(idx + 1).toUpperCase();
  }
}
