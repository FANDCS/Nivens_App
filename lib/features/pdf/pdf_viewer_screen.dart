import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:syncfusion_flutter_core/theme.dart';
import 'package:syncfusion_flutter_pdfviewer/pdfviewer.dart';

import '../../core/i18n.dart';
import 'pdf_annotate_screen.dart';

/// Προβολή ενός PDF αρχείου μέσα στην εφαρμογή: σελίδες, διάταξη, εικόνες,
/// zoom (pinch, διπλό tap, κουμπιά), αναζήτηση και μετάβαση σε σελίδα.
///
/// Απόδοση:
///  * Ο viewer (`_viewer`) δημιουργείται ΜΙΑ φορά και ξαναχρησιμοποιείται ως
///    το ίδιο widget instance. Οι αλλαγές σελίδας/zoom ενημερώνουν συνεχώς το
///    state (δείκτης σελίδας, ποσοστό zoom) — χωρίς αυτό το cache, κάθε
///    αλλαγή θα ξανάχτιζε ολόκληρο τον viewer κατά τη διάρκεια του pinch.
///  * Η επιλογή κειμένου είναι ΠΑΝΤΑ διαθέσιμη (παρατεταμένο πάτημα σε
///    λέξη, μετά σύρσιμο των λαβών) — χωρίς κουμπί ενεργοποίησης, ώστε να
///    μη χρειάζονται δύο βήματα και να μην ξαναφορτώνεται ο viewer (που
///    επανέφερε το zoom στο 100%). Το μενού επιλογής είναι δικό μας
///    (δίγλωσσο: Αντιγραφή / Αναζήτηση), όχι το αγγλικό προεπιλεγμένο.
///
/// ΣΗΜΕΙΩΣΗ: Η αλλαγή αυτή δεν έχει μετρηθεί σε συσκευή (δεν υπήρχε
/// διαθέσιμο Flutter στο περιβάλλον ανάπτυξης).
class PdfViewerScreen extends StatefulWidget {
  final String filePath;
  final String? title;
  const PdfViewerScreen({super.key, required this.filePath, this.title});

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  static const double _minZoom = 1.0;
  static const double _maxZoom = 8.0;
  static const double _zoomStep = 0.25;

  final PdfViewerController _controller = PdfViewerController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  PdfTextSearchResult _searchResult = PdfTextSearchResult();

  late Widget _viewer;
  bool _searching = false;
  bool _loaded = false;
  String? _error;
  int _page = 1;
  int _pageCount = 0;
  double _zoom = 1.0;

  /// Μενού επιλογής κειμένου (floating, πάνω ή κάτω από την επιλογή).
  OverlayEntry? _selectionMenu;
  String _selectedText = '';

  @override
  void initState() {
    super.initState();
    _viewer = _buildViewer();
  }

  @override
  void dispose() {
    _hideSelectionMenu();
    _searchResult.removeListener(_onSearchChanged);
    _searchResult.clear();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Widget _buildViewer() {
    return SfPdfViewer.file(
      File(widget.filePath),
      controller: _controller,
      enableTextSelection: true,
      canShowTextSelectionMenu: false, // δικό μας δίγλωσσο μενού
      onTextSelectionChanged: _onSelectionChanged,
      enableDoubleTapZooming: true,
      canShowScrollHead: true,
      canShowScrollStatus: false, // τον δείκτη σελίδας δείχνει η κάτω μπάρα
      canShowPaginationDialog: false,
      maxZoomLevel: _maxZoom,
      pageSpacing: 8,
      onDocumentLoaded: (details) {
        if (!mounted) return;
        setState(() {
          _loaded = true;
          _pageCount = details.document.pages.count;
        });
      },
      onDocumentLoadFailed: (details) {
        if (!mounted) return;
        setState(() => _error = details.description);
      },
      onPageChanged: (details) {
        if (!mounted) return;
        _hideSelectionMenu();
        setState(() => _page = details.newPageNumber);
      },
      onZoomLevelChanged: (details) {
        if (!mounted) return;
        _hideSelectionMenu();
        setState(() => _zoom = details.newZoomLevel);
      },
    );
  }

  // ── Ενέργειες ────────────────────────────────────────────────────────────

  void _setZoom(double value) {
    _controller.zoomLevel = value.clamp(_minZoom, _maxZoom).toDouble();
  }

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _searchController.clear();
        _searchResult.removeListener(_onSearchChanged);
        _searchResult.clear();
      }
    });
  }

  void _doSearch(String query) {
    final q = query.trim();
    if (q.isEmpty) return;
    _searchResult.removeListener(_onSearchChanged);
    _searchResult.clear();
    _searchResult = _controller.searchText(q);
    // Το αποτέλεσμα συμπληρώνεται ασύγχρονα — ακούμε τις αλλαγές του.
    _searchResult.addListener(_onSearchChanged);
    setState(() {});
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _askPage() async {
    if (_pageCount == 0) return;
    final c = TextEditingController(text: '$_page');
    final page = await showDialog<int>(
      context: context,
      builder: (ctx) {
        void submit() => Navigator.of(ctx).pop(int.tryParse(c.text.trim()));
        return AlertDialog(
          title: Text(tr(ctx, el: 'Μετάβαση σε σελίδα', en: 'Go to page')),
          content: TextField(
            controller: c,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              suffixText: '/ $_pageCount',
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => submit(),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(tr(ctx, el: 'Άκυρο', en: 'Cancel'))),
            FilledButton(onPressed: submit, child: Text(tr(ctx, el: 'Μετάβαση', en: 'Go'))),
          ],
        );
      },
    );
    c.dispose();
    if (page != null && page >= 1 && page <= _pageCount) _controller.jumpToPage(page);
  }

  // ── Μενού επιλογής κειμένου ──────────────────────────────────────────────

  void _onSelectionChanged(PdfTextSelectionChangedDetails details) {
    final text = details.selectedText;
    final region = details.globalSelectedRegion;
    if (text == null || text.isEmpty || region == null) {
      _hideSelectionMenu();
      return;
    }
    _selectedText = text;
    _showSelectionMenu(region);
  }

  void _showSelectionMenu(Rect region) {
    _hideSelectionMenu();
    if (!mounted) return;
    final media = MediaQuery.of(context);
    const menuW = 250.0;
    const menuH = 48.0;
    final minTop = media.padding.top + kToolbarHeight + 4;
    // Πάνω από την επιλογή· αν δεν χωράει, από κάτω.
    final top = region.top - menuH - 14 < minTop ? region.bottom + 18 : region.top - menuH - 14;
    final left = (region.center.dx - menuW / 2).clamp(8.0, media.size.width - menuW - 8).toDouble();

    _selectionMenu = OverlayEntry(
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return Positioned(
          left: left,
          top: top,
          width: menuW,
          height: menuH,
          child: Material(
            color: cs.inverseSurface,
            elevation: 8,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: _copySelection,
                    child: _menuAction(Icons.copy_rounded, tr(ctx, el: 'Αντιγραφή', en: 'Copy'), cs.onInverseSurface),
                  ),
                ),
                SizedBox(height: 22, child: VerticalDivider(width: 1, color: cs.onInverseSurface.withValues(alpha: 0.3))),
                Expanded(
                  child: InkWell(
                    onTap: _searchSelection,
                    child: _menuAction(Icons.search_rounded, tr(ctx, el: 'Αναζήτηση', en: 'Search'), cs.onInverseSurface),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    Overlay.of(context).insert(_selectionMenu!);
  }

  Widget _menuAction(IconData icon, String label, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
      ],
    );
  }

  void _hideSelectionMenu() {
    _selectionMenu?.remove();
    _selectionMenu = null;
  }

  Future<void> _copySelection() async {
    final text = _selectedText;
    _hideSelectionMenu();
    _controller.clearSelection();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    HapticFeedback.selectionClick();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(tr(context, el: 'Αντιγράφηκε', en: 'Copied')),
        duration: const Duration(seconds: 1),
        behavior: SnackBarBehavior.floating,
      ));
  }

  /// Αναζήτηση του επιλεγμένου κειμένου στο PDF (ένα πάτημα, χωρίς να
  /// πληκτρολογήσει ο χρήστης).
  void _searchSelection() {
    final text = _selectedText.trim();
    _hideSelectionMenu();
    _controller.clearSelection();
    if (text.isEmpty) return;
    _searchController.text = text;
    setState(() => _searching = true);
    _doSearch(text);
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Ουδέτερο φόντο ώστε οι (λευκές) σελίδες να «επιπλέουν».
    final bg = dark ? const Color(0xFF121212) : const Color(0xFFE9ECEF);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        title: _searching ? _searchField(cs) : Text(widget.title ?? 'PDF', overflow: TextOverflow.ellipsis),
        actions: [
          if (_searching && _searchResult.hasResult) ...[
            Center(
              child: Text(
                '${_searchResult.currentInstanceIndex}/${_searchResult.totalInstanceCount}',
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.keyboard_arrow_up),
              tooltip: tr(context, el: 'Προηγούμενο αποτέλεσμα', en: 'Previous result'),
              onPressed: () => _searchResult.previousInstance(),
            ),
            IconButton(
              icon: const Icon(Icons.keyboard_arrow_down),
              tooltip: tr(context, el: 'Επόμενο αποτέλεσμα', en: 'Next result'),
              onPressed: () => _searchResult.nextInstance(),
            ),
          ],
          IconButton(
            icon: const Icon(Icons.draw_outlined),
            tooltip: tr(context, el: 'Σχολιασμός (ζωγραφιά και κείμενο)', en: 'Annotate (draw and text)'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => PdfAnnotateScreen(filePath: widget.filePath, title: widget.title, initialPage: _page - 1),
            )),
          ),
          IconButton(
            icon: Icon(_searching ? Icons.close : Icons.search),
            tooltip: _searching ? tr(context, el: 'Κλείσιμο αναζήτησης', en: 'Close search') : tr(context, el: 'Αναζήτηση', en: 'Search'),
            onPressed: _toggleSearch,
          ),
        ],
      ),
      body: _error != null
          ? _errorView(cs)
          : Stack(
              children: [
                Positioned.fill(
                  child: SfPdfViewerTheme(
                    data: SfPdfViewerThemeData(
                      backgroundColor: bg,
                      progressBarColor: cs.primary,
                    ),
                    child: _viewer,
                  ),
                ),
                if (!_loaded)
                  const Positioned(top: 0, left: 0, right: 0, child: LinearProgressIndicator(minHeight: 3)),
                if (_loaded)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 16,
                    child: SafeArea(top: false, child: Center(child: _controlBar(cs))),
                  ),
              ],
            ),
    );
  }

  Widget _searchField(ColorScheme cs) {
    return TextField(
      controller: _searchController,
      focusNode: _searchFocus,
      autofocus: true,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: tr(context, el: 'Αναζήτηση στο PDF', en: 'Search in PDF'),
        border: InputBorder.none,
      ),
      onSubmitted: _doSearch,
    );
  }

  /// Κάτω «κάψουλα» ελέγχου: σελίδα (tap = μετάβαση) και zoom.
  Widget _controlBar(ColorScheme cs) {
    final pct = '${(_zoom * 100).round()}%';
    return Material(
      color: cs.surfaceContainerHighest,
      elevation: 6,
      shadowColor: Colors.black54,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left),
              tooltip: tr(context, el: 'Προηγούμενη σελίδα', en: 'Previous page'),
              onPressed: _page > 1 ? _controller.previousPage : null,
            ),
            InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: _askPage,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Text(
                  '$_page / $_pageCount',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right),
              tooltip: tr(context, el: 'Επόμενη σελίδα', en: 'Next page'),
              onPressed: _page < _pageCount ? _controller.nextPage : null,
            ),
            SizedBox(height: 24, child: VerticalDivider(width: 12, color: cs.outlineVariant)),
            IconButton(
              icon: const Icon(Icons.remove),
              tooltip: tr(context, el: 'Σμίκρυνση', en: 'Zoom out'),
              onPressed: _zoom > _minZoom ? () => _setZoom(_zoom - _zoomStep) : null,
            ),
            InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _setZoom(1.0),
              child: Tooltip(
                message: tr(context, el: 'Επαναφορά zoom', en: 'Reset zoom'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                  child: SizedBox(
                    width: 44,
                    child: Text(pct, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.add),
              tooltip: tr(context, el: 'Μεγέθυνση', en: 'Zoom in'),
              onPressed: _zoom < _maxZoom ? () => _setZoom(_zoom + _zoomStep) : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorView(ColorScheme cs) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.picture_as_pdf_outlined, size: 48, color: cs.error),
            const SizedBox(height: 12),
            Text(
              tr(context, el: 'Αδυναμία ανοίγματος PDF', en: 'Unable to open PDF'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(_error ?? '', textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}
