import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'rust_bridge.dart';
import 'sample_data.dart';
import 'theme_controller.dart';
import 'widgets/scene_card.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: Color(0xFF09090B),
    systemNavigationBarIconBrightness: Brightness.light,
  ));

  final themeController = AppThemeController();
  await themeController.load();

  runApp(TellaApp(themeController: themeController));
}

class TellaApp extends StatelessWidget {
  final AppThemeController themeController;

  const TellaApp({super.key, required this.themeController});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: themeController,
      builder: (context, _) {
        return MaterialApp(
          title: 'Tella',
          debugShowCheckedModeBanner: false,
          theme: themeController.buildThemeData(),
          home: TellaHomeShell(themeController: themeController),
        );
      },
    );
  }
}

class TellaHomeShell extends StatefulWidget {
  final AppThemeController themeController;

  const TellaHomeShell({super.key, required this.themeController});

  @override
  State<TellaHomeShell> createState() => _TellaHomeShellState();
}

class _TellaHomeShellState extends State<TellaHomeShell> {
  static const _kSavedScenesKey = 'tella_saved_scenes_v1';

  final TextEditingController _searchController =
      TextEditingController(text: 'Satella');
  final PageController _deckController = PageController(viewportFraction: 0.92);
  final ScrollController _feedScrollController = ScrollController();

  int _tabIndex = 0; // 0: Extract, 1: Library, 2: Saved, 3: Settings
  bool _deckMode = false;
  bool _dialogueOnly = false;
  bool _wholeWord = false;
  bool _isScanning = false;
  bool _usingSample = true;

  final List<LibraryFile> _libraryFiles = [];
  List<SceneMention> _results = [];
  final Map<String, SceneMention> _savedScenes = {};

  double _lastElapsedMs = 0;
  int _lastChaptersScanned = 0;
  int _lastTotalMatches = 0;
  String? _selectedArcFilter;
  int _deckPage = 0;

  @override
  void initState() {
    super.initState();
    _loadSavedScenes();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runExtraction();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _deckController.dispose();
    _feedScrollController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedScenes() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kSavedScenesKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      setState(() {
        for (final item in list) {
          final sc = SceneMention.fromJson(item as Map<String, dynamic>);
          _savedScenes[sc.uniqueKey] = sc;
        }
      });
    } catch (_) {}
  }

  Future<void> _persistSavedScenes() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded =
        jsonEncode(_savedScenes.values.map((e) => e.toJson()).toList());
    await prefs.setString(_kSavedScenesKey, encoded);
  }

  List<String> get _activeKeywords {
    return _searchController.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  List<String> get _availableArcs {
    final set = <String>{};
    for (final r in _results) {
      set.add(r.arc);
    }
    return set.toList();
  }

  List<SceneMention> get _filteredResults {
    if (_selectedArcFilter == null) return _results;
    return _results.where((r) => r.arc == _selectedArcFilter).toList();
  }

  Future<void> _runExtraction() async {
    final keywords = _activeKeywords;
    if (keywords.isEmpty) {
      setState(() {
        _results = [];
        _lastTotalMatches = 0;
        _selectedArcFilter = null;
      });
      return;
    }

    setState(() => _isScanning = true);

    final radius = widget.themeController.contextRadius;
    final summary = await RustSearchEngine.extract(
      filePaths: _usingSample ? [] : _libraryFiles.map((e) => e.path).toList(),
      rawChapters: _usingSample ? reZeroShowcaseChapters : const [],
      keywords: keywords,
      contextBefore: radius,
      contextAfter: radius,
      dialogueOnly: _dialogueOnly,
      wholeWord: _wholeWord,
    );

    if (!mounted) return;
    setState(() {
      _isScanning = false;
      _results = summary.scenes;
      _lastElapsedMs = summary.elapsedMs;
      _lastChaptersScanned = summary.chaptersScanned;
      _lastTotalMatches = summary.totalMatches;
      _selectedArcFilter = null;
      _deckPage = 0;
    });

    if (summary.error != null && summary.error!.isNotEmpty) {
      _showToast(summary.error!);
    }
  }

  Future<void> _pickNovelFiles() async {
    HapticFeedback.lightImpact();
    final picked = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.any,
    );
    if (picked == null || picked.files.isEmpty) return;

    int added = 0;
    int skipped = 0;
    for (final pf in picked.files) {
      final path = pf.path;
      if (path == null) continue;
      final lower = pf.name.toLowerCase();
      final supported = lower.endsWith('.epub') ||
          lower.endsWith('.txt') ||
          lower.endsWith('.html') ||
          lower.endsWith('.htm');
      if (!supported) {
        skipped++;
        continue;
      }
      if (_libraryFiles.any((f) => f.path == path)) continue;
      _libraryFiles.add(LibraryFile(
        path: path,
        name: pf.name,
        bytes: pf.size,
      ));
      added++;
    }

    if (added > 0) {
      setState(() {
        _usingSample = false;
        _tabIndex = 0;
      });
      _showToast('Loaded $added ${added == 1 ? 'file' : 'files'} into Rust engine');
      await _runExtraction();
    } else if (skipped > 0) {
      _showToast('Only .epub, .txt, and .html files are supported');
    }
  }

  void _togglePin(SceneMention scene) {
    final key = scene.uniqueKey;
    setState(() {
      if (_savedScenes.containsKey(key)) {
        _savedScenes.remove(key);
        _showToast('Removed from Saved');
      } else {
        _savedScenes[key] = scene;
        _showToast('Pinned to Saved');
      }
    });
    _persistSavedScenes();
  }

  void _dismissScene(SceneMention scene) {
    setState(() {
      _results.removeWhere((s) => s.id == scene.id);
    });
  }

  void _copySingleScene(SceneMention scene) {
    final buf = StringBuffer()
      ..writeln('[${scene.arc}] ${scene.chapter}')
      ..writeln()
      ..writeln(scene.paragraphs.join('\n\n'));
    Clipboard.setData(ClipboardData(text: buf.toString().trim()));
    _showToast('Scene copied to clipboard');
  }

  String _formatScenesPlainText(List<SceneMention> list) {
    final buf = StringBuffer();
    buf.writeln('TELLA EXTRACTOR — "${_searchController.text.trim()}"');
    buf.writeln('Total Scenes: ${list.length}');
    buf.writeln('=' * 44);
    buf.writeln();
    for (final sc in list) {
      buf.writeln('=== ${sc.arc} // ${sc.chapter} ===');
      buf.writeln();
      for (final p in sc.paragraphs) {
        buf.writeln(p);
        buf.writeln();
      }
      buf.writeln('-' * 36);
      buf.writeln();
    }
    return buf.toString();
  }

  String _formatScenesDocHtml(List<SceneMention> list) {
    String esc(String s) => s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');

    final buf = StringBuffer()
      ..writeln('<!DOCTYPE html><html><head><meta charset="utf-8">')
      ..writeln('<style>body{font-family:Georgia,serif;line-height:1.6;max-width:740px;margin:24px auto;color:#111;}')
      ..writeln('h2{color:#4c1d95;border-bottom:1px solid #ddd;padding-bottom:4px;margin-top:28px;}')
      ..writeln('.hit{background:#f3e8ff;padding:6px 10px;border-left:3px solid #7c3aed;}</style></head><body>')
      ..writeln('<h1>Tella Extraction: ${esc(_searchController.text.trim())}</h1>');

    for (final sc in list) {
      buf.writeln('<h2>${esc(sc.arc)} — ${esc(sc.chapter)}</h2>');
      for (int i = 0; i < sc.paragraphs.length; i++) {
        final isHit = sc.matchedIndices.contains(i);
        if (isHit) {
          buf.writeln('<p class="hit">${esc(sc.paragraphs[i])}</p>');
        } else {
          buf.writeln('<p>${esc(sc.paragraphs[i])}</p>');
        }
      }
    }
    buf.writeln('</body></html>');
    return buf.toString();
  }

  Future<void> _exportFile(List<SceneMention> list, {required bool asDoc}) async {
    if (list.isEmpty) {
      _showToast('Nothing to export yet');
      return;
    }
    final dir = await getTemporaryDirectory();
    final safeName = _searchController.text
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9]+'), '_')
        .toLowerCase();
    final stem = safeName.isEmpty ? 'tella_extract' : 'tella_$safeName';
    final ext = asDoc ? 'doc' : 'txt';
    final file = File('${dir.path}/$stem.$ext');
    final content =
        asDoc ? _formatScenesDocHtml(list) : _formatScenesPlainText(list);
    await file.writeAsString(content);
    await Share.shareXFiles(
      [XFile(file.path)],
      subject: 'Tella Export — ${_searchController.text.trim()}',
    );
  }

  void _openExportSheet(List<SceneMention> list) {
    HapticFeedback.selectionClick();
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF131319),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        final accent = Theme.of(ctx).colorScheme.primary;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: withAlphaF(Colors.white, 0.18),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Export ${list.length} ${list.length == 1 ? 'Scene' : 'Scenes'}',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Formatted with Arc headers, Chapter names, and full 3-paragraph context.',
                  style: TextStyle(
                    fontSize: 13,
                    color: withAlphaF(Colors.white, 0.55),
                  ),
                ),
                const SizedBox(height: 18),
                _SheetActionTile(
                  icon: Icons.copy_all_rounded,
                  accent: accent,
                  title: 'Copy All for Google Docs',
                  subtitle: 'Clean plain text ready to paste straight into Docs',
                  onTap: () {
                    Navigator.pop(ctx);
                    Clipboard.setData(
                      ClipboardData(text: _formatScenesPlainText(list)),
                    );
                    _showToast('Copied ${list.length} scenes to clipboard');
                  },
                ),
                const SizedBox(height: 10),
                _SheetActionTile(
                  icon: Icons.description_outlined,
                  accent: accent,
                  title: 'Share as .DOC (Styled)',
                  subtitle: 'Preserves bold chapter headers & shaded match blocks',
                  onTap: () {
                    Navigator.pop(ctx);
                    _exportFile(list, asDoc: true);
                  },
                ),
                const SizedBox(height: 10),
                _SheetActionTile(
                  icon: Icons.text_snippet_outlined,
                  accent: accent,
                  title: 'Share as .TXT',
                  subtitle: 'Lightweight universal text archive',
                  onTap: () {
                    Navigator.pop(ctx);
                    _exportFile(list, asDoc: false);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: const TextStyle(
            color: Color(0xFFF4F4F6),
            fontWeight: FontWeight.w500,
          ),
        ),
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF1E1E26),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: withAlphaF(Colors.white, 0.10)),
        ),
        duration: const Duration(milliseconds: 2200),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tc = widget.themeController;
    final hasBg = tc.hasCustomImage;

    return Scaffold(
      extendBody: true,
      backgroundColor: const Color(0xFF09090B),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (hasBg) ...[
            Image.file(
              File(tc.customImagePath!),
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
            ),
            if (tc.imageBlur > 0.2)
              BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: tc.imageBlur,
                  sigmaY: tc.imageBlur,
                ),
                child: const SizedBox.expand(),
              ),
            Container(
              color: withAlphaF(const Color(0xFF07070A), tc.imageDim),
            ),
          ],
          SafeArea(
            bottom: false,
            child: IndexedStack(
              index: _tabIndex,
              children: [
                _buildExtractTab(hasBg),
                _buildLibraryTab(hasBg),
                _buildSavedTab(hasBg),
                _buildSettingsTab(hasBg),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: _buildFloatingNavBar(hasBg),
    );
  }

  Widget _buildFloatingNavBar(bool hasBg) {
    final accent = Theme.of(context).colorScheme.primary;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Container(
              height: 64,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: withAlphaF(const Color(0xFF121218), hasBg ? 0.80 : 0.90),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: withAlphaF(Colors.white, 0.09),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _NavItem(
                    icon: Icons.manage_search_rounded,
                    label: 'Extract',
                    active: _tabIndex == 0,
                    accent: accent,
                    onTap: () => _switchTab(0),
                  ),
                  _NavItem(
                    icon: Icons.library_books_outlined,
                    label: 'Library',
                    badge: _libraryFiles.isEmpty ? null : '${_libraryFiles.length}',
                    active: _tabIndex == 1,
                    accent: accent,
                    onTap: () => _switchTab(1),
                  ),
                  _NavItem(
                    icon: Icons.bookmark_outline_rounded,
                    label: 'Saved',
                    badge: _savedScenes.isEmpty ? null : '${_savedScenes.length}',
                    active: _tabIndex == 2,
                    accent: accent,
                    onTap: () => _switchTab(2),
                  ),
                  _NavItem(
                    icon: Icons.tune_rounded,
                    label: 'Settings',
                    active: _tabIndex == 3,
                    accent: accent,
                    onTap: () => _switchTab(3),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _switchTab(int index) {
    if (_tabIndex == index) return;
    HapticFeedback.selectionClick();
    setState(() => _tabIndex = index);
  }

  Widget _buildExtractTab(bool hasBg) {
    final accent = Theme.of(context).colorScheme.primary;
    final list = _filteredResults;
    final arcs = _availableArcs;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    'TELLA',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.8,
                      color: Color(0xFFF6F6F9),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: withAlphaF(accent, 0.14),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _usingSample ? 'SAMPLE' : 'RUST CORE',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                        color: accent,
                      ),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: _deckMode ? 'Switch to Feed' : 'Switch to Deck',
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      setState(() => _deckMode = !_deckMode);
                    },
                    icon: Icon(
                      _deckMode
                          ? Icons.view_agenda_outlined
                          : Icons.view_carousel_outlined,
                      size: 21,
                      color: withAlphaF(Colors.white, 0.8),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Export Results',
                    onPressed: () => _openExportSheet(list),
                    icon: Icon(
                      Icons.ios_share_rounded,
                      size: 20,
                      color: withAlphaF(Colors.white, 0.8),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                decoration: BoxDecoration(
                  color: hasBg
                      ? withAlphaF(const Color(0xFF111117), 0.82)
                      : const Color(0xFF14141A),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: withAlphaF(Colors.white, 0.09)),
                ),
                child: Row(
                  children: [
                    const SizedBox(width: 14),
                    Icon(
                      Icons.search_rounded,
                      size: 20,
                      color: withAlphaF(Colors.white, 0.45),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _searchController,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _runExtraction(),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFFF4F4F6),
                        ),
                        decoration: InputDecoration(
                          hintText: 'Search e.g. Satella, Witch of Envy',
                          hintStyle: TextStyle(
                            color: withAlphaF(Colors.white, 0.35),
                            fontSize: 14.5,
                          ),
                          border: InputBorder.none,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: FilledButton(
                        onPressed: _isScanning
                            ? null
                            : () {
                                HapticFeedback.lightImpact();
                                FocusScope.of(context).unfocus();
                                _runExtraction();
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: const Color(0xFF09090B),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          minimumSize: const Size(0, 38),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: _isScanning
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFF09090B),
                                ),
                              )
                            : const Text(
                                'Find',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                child: Row(
                  children: [
                    _QuickToggleChip(
                      label: 'Satella Preset',
                      active: false,
                      accent: accent,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        _searchController.text =
                            'Satella, Witch of Envy, Shadow Garden';
                        _runExtraction();
                      },
                    ),
                    const SizedBox(width: 8),
                    _QuickToggleChip(
                      label: 'Dialogue Only',
                      active: _dialogueOnly,
                      accent: accent,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _dialogueOnly = !_dialogueOnly);
                        _runExtraction();
                      },
                    ),
                    const SizedBox(width: 8),
                    _QuickToggleChip(
                      label: 'Whole Word',
                      active: _wholeWord,
                      accent: accent,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _wholeWord = !_wholeWord);
                        _runExtraction();
                      },
                    ),
                    if (arcs.length > 1) ...[
                      const SizedBox(width: 12),
                      _QuickToggleChip(
                        label: 'All Arcs',
                        active: _selectedArcFilter == null,
                        accent: accent,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _selectedArcFilter = null);
                        },
                      ),
                      ...arcs.map(
                        (a) => Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: _QuickToggleChip(
                            label: a,
                            active: _selectedArcFilter == a,
                            accent: accent,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _selectedArcFilter = a);
                            },
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Text(
                    '${list.length} scenes • $_lastTotalMatches mentions',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: withAlphaF(Colors.white, 0.72),
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    Icons.bolt_rounded,
                    size: 14,
                    color: accent,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    '$_lastChaptersScanned ch • ${_lastElapsedMs.toStringAsFixed(1)} ms',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: withAlphaF(Colors.white, 0.48),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: list.isEmpty
              ? _buildEmptyResults()
              : _deckMode
                  ? _buildDeckView(list, hasBg)
                  : _buildFeedView(list, hasBg),
        ),
      ],
    );
  }

  Widget _buildFeedView(List<SceneMention> list, bool hasBg) {
    final accent = Theme.of(context).colorScheme.primary;
    return ListView.separated(
      controller: _feedScrollController,
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 108),
      itemCount: list.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final scene = list[index];
        final pinned = _savedScenes.containsKey(scene.uniqueKey);
        return Dismissible(
          key: ValueKey(scene.id),
          background: Container(
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.only(left: 22),
            decoration: BoxDecoration(
              color: withAlphaF(accent, 0.16),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Icon(Icons.bookmark_rounded, color: accent),
          ),
          secondaryBackground: Container(
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 22),
            decoration: BoxDecoration(
              color: withAlphaF(const Color(0xFFEF4444), 0.18),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Icon(Icons.delete_outline_rounded,
                color: Color(0xFFFCA5A5)),
          ),
          confirmDismiss: (direction) async {
            if (direction == DismissDirection.startToEnd) {
              HapticFeedback.mediumImpact();
              _togglePin(scene);
              return false;
            }
            HapticFeedback.lightImpact();
            return true;
          },
          onDismissed: (_) => _dismissScene(scene),
          child: SceneCard(
            scene: scene,
            highlightTerms: _activeKeywords,
            isPinned: pinned,
            translucentSurface: hasBg,
            fontScale: widget.themeController.fontScale,
            onTogglePin: () => _togglePin(scene),
            onCopy: () => _copySingleScene(scene),
            onDismiss: () => _dismissScene(scene),
          ),
        );
      },
    );
  }

  Widget _buildDeckView(List<SceneMention> list, bool hasBg) {
    final accent = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
          child: Row(
            children: [
              Text(
                'Card ${(_deckPage + 1).clamp(1, list.length)} of ${list.length}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: withAlphaF(Colors.white, 0.55),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: list.isEmpty ? 0 : (_deckPage + 1) / list.length,
                    minHeight: 3.5,
                    backgroundColor: withAlphaF(Colors.white, 0.08),
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: PageView.builder(
            controller: _deckController,
            physics: const BouncingScrollPhysics(),
            itemCount: list.length,
            onPageChanged: (p) {
              HapticFeedback.selectionClick();
              setState(() => _deckPage = p);
            },
            itemBuilder: (context, index) {
              final scene = list[index];
              final pinned = _savedScenes.containsKey(scene.uniqueKey);
              return Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 108),
                child: SceneCard(
                  scene: scene,
                  highlightTerms: _activeKeywords,
                  isPinned: pinned,
                  translucentSurface: hasBg,
                  fontScale: widget.themeController.fontScale,
                  expandFullHeight: true,
                  onTogglePin: () => _togglePin(scene),
                  onCopy: () => _copySingleScene(scene),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyResults() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 0, 32, 90),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.search_off_rounded,
              size: 42,
              color: withAlphaF(Colors.white, 0.22),
            ),
            const SizedBox(height: 14),
            const Text(
              'No mentions found',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Try another character name or upload your .epub / .txt arcs in Library.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                color: withAlphaF(Colors.white, 0.48),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLibraryTab(bool hasBg) {
    final accent = Theme.of(context).colorScheme.primary;
    final cardBg = hasBg
        ? withAlphaF(const Color(0xFF111117), 0.78)
        : const Color(0xFF121217);

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 110),
      children: [
        const Text(
          'Library',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Load multiple .epub, .txt, or .html novel arcs. Parsed offline by the Rust core.',
          style: TextStyle(
            fontSize: 13.5,
            color: withAlphaF(Colors.white, 0.55),
          ),
        ),
        const SizedBox(height: 18),
        InkWell(
          onTap: _pickNovelFiles,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: withAlphaF(accent, 0.10),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: withAlphaF(accent, 0.35)),
            ),
            child: Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: withAlphaF(accent, 0.18),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(Icons.add_rounded, color: accent, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Import Novel Files',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Select one or multiple EPUB, TXT, or HTML files',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: withAlphaF(Colors.white, 0.60),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: withAlphaF(Colors.white, 0.08)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Re:Zero Built-in Sample',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _usingSample
                          ? 'Active — 5 sample scenes loaded'
                          : 'Switch back to sample data anytime',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: withAlphaF(Colors.white, 0.50),
                      ),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: _usingSample,
                activeColor: accent,
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  setState(() => _usingSample = v);
                  _runExtraction();
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            Text(
              'LOADED FILES (${_libraryFiles.length})',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.0,
                color: withAlphaF(Colors.white, 0.45),
              ),
            ),
            const Spacer(),
            if (_libraryFiles.isNotEmpty)
              TextButton(
                onPressed: () {
                  HapticFeedback.lightImpact();
                  setState(() {
                    _libraryFiles.clear();
                    _usingSample = true;
                  });
                  _runExtraction();
                },
                child: Text(
                  'Clear all',
                  style: TextStyle(color: withAlphaF(Colors.white, 0.55)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (_libraryFiles.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: withAlphaF(Colors.white, 0.07)),
            ),
            child: Text(
              'No files imported yet. Tap "Import Novel Files" above to add your EPUB arcs.',
              style: TextStyle(
                fontSize: 13.5,
                color: withAlphaF(Colors.white, 0.48),
              ),
            ),
          )
        else
          ..._libraryFiles.map(
            (f) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: withAlphaF(Colors.white, 0.08)),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: withAlphaF(accent, 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        f.extLabel,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            f.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            f.sizeLabel,
                            style: TextStyle(
                              fontSize: 12,
                              color: withAlphaF(Colors.white, 0.45),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: withAlphaF(Colors.white, 0.45),
                      ),
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        setState(() {
                          _libraryFiles.remove(f);
                          if (_libraryFiles.isEmpty) _usingSample = true;
                        });
                        _runExtraction();
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSavedTab(bool hasBg) {
    final savedList = _savedScenes.values.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
          child: Row(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Saved',
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  Text(
                    '${savedList.length} pinned ${savedList.length == 1 ? 'scene' : 'scenes'}',
                    style: TextStyle(
                      fontSize: 13,
                      color: withAlphaF(Colors.white, 0.50),
                    ),
                  ),
                ],
              ),
              const Spacer(),
              if (savedList.isNotEmpty)
                FilledButton.tonalIcon(
                  onPressed: () => _openExportSheet(savedList),
                  icon: const Icon(Icons.ios_share_rounded, size: 17),
                  label: const Text('Export'),
                ),
            ],
          ),
        ),
        Expanded(
          child: savedList.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(32, 0, 32, 90),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.bookmark_border_rounded,
                          size: 40,
                          color: withAlphaF(Colors.white, 0.22),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'No saved dialogues yet',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Tap the bookmark icon or swipe right on any extracted scene to save it here.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: withAlphaF(Colors.white, 0.48),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 110),
                  itemCount: savedList.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final sc = savedList[index];
                    return SceneCard(
                      scene: sc,
                      highlightTerms: sc.matchedTerms,
                      isPinned: true,
                      translucentSurface: hasBg,
                      fontScale: widget.themeController.fontScale,
                      onTogglePin: () => _togglePin(sc),
                      onCopy: () => _copySingleScene(sc),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildSettingsTab(bool hasBg) {
    final tc = widget.themeController;
    final accent = Theme.of(context).colorScheme.primary;
    final cardBg = hasBg
        ? withAlphaF(const Color(0xFF111117), 0.78)
        : const Color(0xFF121217);

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 115),
      children: [
        const Text(
          'Settings',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 18),
        const _SectionLabel('CUSTOM PICTURE THEME (OPTIONAL)'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: withAlphaF(Colors.white, 0.085)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: withAlphaF(accent, 0.14),
                      borderRadius: BorderRadius.circular(14),
                      image: tc.hasCustomImage
                          ? DecorationImage(
                              image: FileImage(File(tc.customImagePath!)),
                              fit: BoxFit.cover,
                            )
                          : null,
                    ),
                    child: tc.hasCustomImage
                        ? null
                        : Icon(Icons.wallpaper_rounded, color: accent),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Picture Theme',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          tc.hasCustomImage
                              ? 'Custom wallpaper active'
                              : 'Off by default — upload any photo to theme the app',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: withAlphaF(Colors.white, 0.52),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        HapticFeedback.lightImpact();
                        final picker = ImagePicker();
                        final xfile = await picker.pickImage(
                          source: ImageSource.gallery,
                        );
                        if (xfile != null) {
                          await tc.setCustomImageFromSource(xfile.path);
                          _showToast('Theme picture applied');
                        }
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: const Color(0xFF09090B),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.upload_rounded, size: 18),
                      label: Text(
                        tc.hasCustomImage ? 'Change Picture' : 'Upload Picture',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  if (tc.hasCustomImage) ...[
                    const SizedBox(width: 10),
                    OutlinedButton(
                      onPressed: () async {
                        HapticFeedback.lightImpact();
                        await tc.clearCustomImage();
                        _showToast('Reset to default OLED theme');
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFFCA5A5),
                        side: BorderSide(
                          color: withAlphaF(const Color(0xFFFCA5A5), 0.35),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('Remove'),
                    ),
                  ],
                ],
              ),
              if (tc.hasCustomImage) ...[
                const SizedBox(height: 16),
                Divider(color: withAlphaF(Colors.white, 0.08), height: 1),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Auto-Match Accent Colors',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            'Extract dominant palette from your picture',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF9A9AA8),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch.adaptive(
                      value: tc.autoExtractColors,
                      activeColor: accent,
                      onChanged: (v) {
                        HapticFeedback.selectionClick();
                        tc.setAutoExtractColors(v);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _SliderRow(
                  label: 'Background Blur',
                  valueLabel: '${tc.imageBlur.round()} px',
                  value: tc.imageBlur,
                  min: 0,
                  max: 24,
                  accent: accent,
                  onChanged: tc.setImageBlur,
                ),
                const SizedBox(height: 6),
                _SliderRow(
                  label: 'Readability Dimmer',
                  valueLabel: '${(tc.imageDim * 100).round()}%',
                  value: tc.imageDim,
                  min: 0.30,
                  max: 0.90,
                  accent: accent,
                  onChanged: tc.setImageDim,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 22),
        const _SectionLabel('ACCENT COLOR'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: withAlphaF(Colors.white, 0.085)),
          ),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: kAccentPresets.map((preset) {
              final selected = tc.accentPresetId == preset.id &&
                  !(tc.hasCustomImage && tc.autoExtractColors);
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  if (tc.hasCustomImage && tc.autoExtractColors) {
                    tc.setAutoExtractColors(false);
                  }
                  tc.setAccentPreset(preset.id);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: selected
                        ? withAlphaF(preset.color, 0.18)
                        : withAlphaF(Colors.white, 0.04),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: selected
                          ? preset.color
                          : withAlphaF(Colors.white, 0.08),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: preset.color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        preset.label,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 22),
        const _SectionLabel('EXTRACTION & READING'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: withAlphaF(Colors.white, 0.085)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Context Size',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          'Default: 3 paragraphs (1 before + match + 1 after)',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF9A9AA8),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '${tc.contextRadius * 2 + 1} para',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                ],
              ),
              Slider(
                value: tc.contextRadius.toDouble(),
                min: 0,
                max: 3,
                divisions: 3,
                activeColor: accent,
                onChanged: (v) async {
                  HapticFeedback.selectionClick();
                  await tc.setContextRadius(v.round());
                  await _runExtraction();
                },
              ),
              const SizedBox(height: 8),
              _SliderRow(
                label: 'Reading Text Size',
                valueLabel: '${(tc.fontScale * 100).round()}%',
                value: tc.fontScale,
                min: 0.85,
                max: 1.30,
                accent: accent,
                onChanged: tc.setFontScale,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.1,
        color: withAlphaF(Colors.white, 0.45),
      ),
    );
  }
}

class _QuickToggleChip extends StatelessWidget {
  final String label;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  const _QuickToggleChip({
    required this.label,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? withAlphaF(accent, 0.20)
              : withAlphaF(Colors.white, 0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active
                ? withAlphaF(accent, 0.55)
                : withAlphaF(Colors.white, 0.08),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: active ? accent : withAlphaF(Colors.white, 0.78),
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? badge;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    this.badge,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = active ? accent : withAlphaF(Colors.white, 0.48);
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(icon, size: 22, color: color),
                if (badge != null)
                  Positioned(
                    right: -10,
                    top: -4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        badge!,
                        style: const TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF09090B),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final Color accent;
  final ValueChanged<double> onChanged;

  const _SliderRow({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.accent,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Text(
              label,
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Text(
              valueLabel,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: accent,
              ),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          activeColor: accent,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _SheetActionTile extends StatelessWidget {
  final IconData icon;
  final Color accent;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _SheetActionTile({
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: withAlphaF(Colors.white, 0.045),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: withAlphaF(Colors.white, 0.07)),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: withAlphaF(accent, 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: accent, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: withAlphaF(Colors.white, 0.50),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
