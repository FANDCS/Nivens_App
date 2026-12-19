import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart' as rx;
import 'package:printing/printing.dart' as pr;
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import '../../core/i18n.dart';
import '../../core/storage/nivens_folder.dart';
import 'pdf_viewer_screen.dart';

/// Σχολιασμός PDF: ζωγραφιά (στυλό / μαρκαδόρος / γόμα) και πλαίσια κειμένου
/// πάνω στις σελίδες, με εξαγωγή σε νέο PDF (αποθήκευση / κοινοποίηση /
/// εκτύπωση). Το αρχικό αρχείο ΔΕΝ αλλάζει ποτέ.
///
/// Σχεδιασμός:
///  * Κάθε σελίδα αποδίδεται ως εικόνα (`printing` → PDFium/PdfRenderer) και
///    εμφανίζεται μία-μία. Έτσι οι συντεταγμένες του σχολιασμού είναι ΑΚΡΙΒΕΙΣ
///    (κανονικοποιημένες 0..1 πάνω στη σελίδα) και δεν εξαρτώνται από το
///    scroll/zoom κάποιου έτοιμου viewer.
///  * Οι γραμμές/κείμενα αποθηκεύονται κανονικοποιημένα (x, y, πάχος, μέγεθος
///    ως ποσοστό του πλάτους σελίδας) και στην εξαγωγή μετατρέπονται σε
///    points με το `syncfusion_flutter_pdf` — τα ελληνικά δουλεύουν γιατί
///    ενσωματώνεται το Noto Sans του project.
///  * Σελίδες με περιστροφή (/Rotate) εμφανίζονται μόνο για ανάγνωση: ο
///    σχολιασμός τους δεν υποστηρίζεται.
///
/// ΣΗΜΕΙΩΣΗ: Δεν έχει δοκιμαστεί σε συσκευή (δεν υπήρχε Flutter στο
/// περιβάλλον ανάπτυξης)· το πιο ευαίσθητο σημείο είναι οι κλήσεις του
/// `syncfusion_flutter_pdf` στην εξαγωγή (`_buildPdf`).
class PdfAnnotateScreen extends StatefulWidget {
  final String filePath;
  final String? title;
  const PdfAnnotateScreen({super.key, required this.filePath, this.title});

  @override
  State<PdfAnnotateScreen> createState() => _PdfAnnotateScreenState();
}

enum _Tool { hand, pen, marker, eraser, text }

/// Πλάτος αναφοράς για τα πάχη γραμμής: οι τιμές των sliders είναι «px»
/// πάνω σε σελίδα πλάτους 600 και αποθηκεύονται ως ποσοστό του πλάτους.
const double _refWidth = 600;

class _Stroke {
  final List<Offset> pts; // κανονικοποιημένα 0..1
  final Color color;
  final double width; // ποσοστό του πλάτους σελίδας
  final bool marker;
  const _Stroke(this.pts, this.color, this.width, this.marker);
}

class _Txt {
  final int id;
  final String text;
  final Offset pos; // πάνω-αριστερά, κανονικοποιημένο
  final double size; // ύψος γραμματοσειράς ως ποσοστό του πλάτους σελίδας
  final double boxW; // πλάτος πλαισίου ως ποσοστό του πλάτους σελίδας
  final Color color;
  final bool border;
  const _Txt({
    required this.id,
    required this.text,
    required this.pos,
    required this.size,
    required this.boxW,
    required this.color,
    required this.border,
  });

  _Txt copyWith({String? text, Offset? pos, double? size, double? boxW, Color? color, bool? border}) => _Txt(
        id: id,
        text: text ?? this.text,
        pos: pos ?? this.pos,
        size: size ?? this.size,
        boxW: boxW ?? this.boxW,
        color: color ?? this.color,
        border: border ?? this.border,
      );
}

/// Αμετάβλητο σύνολο σχολίων μιας σελίδας (οι λίστες δεν τροποποιούνται
/// ποτέ επί τόπου — αντικαθίστανται), ώστε το undo να είναι απλά snapshot.
class _Notes {
  final List<_Stroke> strokes;
  final List<_Txt> texts;
  const _Notes(this.strokes, this.texts);
  static const empty = _Notes([], []);
  bool get isEmpty => strokes.isEmpty && texts.isEmpty;
}

class _PageImg {
  final ui.Image image; // αποδομένη σελίδα (χωρίς PNG encode/decode)
  final double aspect; // πλάτος / ύψος
  const _PageImg(this.image, this.aspect);
}

class _TextResult {
  final _Txt? value;
  final bool deleted;
  const _TextResult(this.value, {this.deleted = false});
}

/// Αποτέλεσμα ανάγνωσης της δομής του PDF (στέλνεται από το isolate).
class _PdfInfo {
  final int count;
  final List<bool> rotated;
  const _PdfInfo(this.count, this.rotated);
}

/// Τρέχει ΜΟΝΟ μέσα στο isolate. Δεν πιάνει τίποτα από το State.
_PdfInfo _readPdfInfo(String path) {
  final doc = sf.PdfDocument(inputBytes: File(path).readAsBytesSync());
  try {
    final n = doc.pages.count;
    final rot = <bool>[
      for (var i = 0; i < n; i++) doc.pages[i].rotation != sf.PdfPageRotateAngle.rotateAngle0,
    ];
    return _PdfInfo(n, rot);
  } finally {
    doc.dispose();
  }
}

class _PdfAnnotateScreenState extends State<PdfAnnotateScreen> {
  static const _palette = <Color>[
    Color(0xFF111111),
    Color(0xFFD32F2F),
    Color(0xFF1976D2),
    Color(0xFF2E7D32),
    Color(0xFFF57C00),
    Color(0xFF7B1FA2),
    Color(0xFFFFEB3B),
  ];

  Uint8List? _bytes;
  rx.PdfDocument? _doc; // ανοίγει ΜΙΑ φορά, σελίδες αποδίδονται on demand
  String? _error;
  int _pageCount = 0;
  List<bool> _rotated = const [];
  int _page = 0;

  final Map<int, _PageImg> _images = {};
  final Set<int> _loading = {};

  final TransformationController _zoom = TransformationController();

  _Tool _tool = _Tool.hand;
  final Map<_Tool, Color> _colors = {
    _Tool.pen: _palette[0],
    _Tool.marker: _palette.last,
    _Tool.text: _palette[0],
  };
  final Map<_Tool, double> _widths = {_Tool.pen: 3, _Tool.marker: 18};
  double _textSize = 0.03;

  Map<int, _Notes> _notes = {};
  final List<Map<int, _Notes>> _undo = [];
  final List<Map<int, _Notes>> _redo = [];
  bool _dirty = false;
  bool _exporting = false;
  int _nextTextId = 1;

  // Κίνηση που βρίσκεται σε εξέλιξη (stroke / γόμα / μετακίνηση κειμένου).
  List<Offset>? _livePts;
  Map<int, _Notes>? _gestureBase;
  bool _gestureChanged = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _zoom.dispose();
    _doc?.dispose();
    for (final img in _images.values) {
      img.image.dispose();
    }
    _images.clear();
    super.dispose();
  }

  // ── Φόρτωση ──────────────────────────────────────────────────────────────

  Future<void> _load() async {
    try {
      // Το βαρύ parse του PDF (μέτρηση σελίδων + rotation) γίνεται σε
      // ξεχωριστό isolate, ώστε να μην «κολλάει» η UI σε μεγάλα αρχεία.
      final path = widget.filePath;
      final bytes = await File(path).readAsBytes();
      // compute() παίρνει top-level συνάρτηση + όρισμα: χωρίς closure, άρα
      // δεν σέρνει το context του async (που δεν στέλνεται σε isolate).
      final info = await compute(_readPdfInfo, path);
      if (!mounted) return;
      final doc = await rx.PdfDocument.openFile(path);
      if (!mounted) {
        doc.dispose();
        return;
      }
      _doc = doc;
      setState(() {
        _bytes = bytes;
        _pageCount = doc.pages.length;
        _rotated = info.rotated;
      });
      await _ensurePage(0);
      _prefetch(1);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _ensurePage(int i) async {
    final doc = _doc;
    if (doc == null || i < 0 || i >= _pageCount) return;
    if (_images.containsKey(i) || _loading.contains(i)) return;
    _loading.add(i);
    try {
      final page = doc.pages[i];
      const targetW = 1600; // px, αρκετό για ευκρινές zoom έως 6x
      final targetH = (page.height * targetW / page.width).round();
      final pdfImage = await page.render(
        fullWidth: targetW.toDouble(),
        fullHeight: targetH.toDouble(),
      );
      if (pdfImage == null) throw 'Η σελίδα $i δεν αποδόθηκε';
      try {
        final image = await pdfImage.createImage();
        _images[i] = _PageImg(image, image.width / image.height);
      } finally {
        pdfImage.dispose();
      }
      // Κρατάμε στη μνήμη μόνο τις κοντινές σελίδες.
      if (_images.length > 8) {
        final far = _images.keys.where((k) => (k - _page).abs() > 3).toList();
        for (final k in far) {
          _images.remove(k)?.image.dispose();
        }
      }
    } catch (e) {
      if (mounted && _images.isEmpty) _error = '$e';
    } finally {
      _loading.remove(i);
      if (mounted) setState(() {});
    }
  }

  void _prefetch(int i) {
    if (i >= 0 && i < _pageCount) _ensurePage(i);
  }

  void _goTo(int i) {
    if (i < 0 || i >= _pageCount || i == _page) return;
    setState(() {
      _page = i;
      _zoom.value = Matrix4.identity();
      _livePts = null;
    });
    _ensurePage(i);
    _prefetch(i + 1);
  }

  // ── Αλλαγές + undo ───────────────────────────────────────────────────────

  _Notes _n(int page) => _notes[page] ?? _Notes.empty;

  /// Εφαρμόζει μια αλλαγή ως ΕΝΑ βήμα undo.
  void _commit(void Function() change) {
    _undo.add(Map.of(_notes));
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
    setState(() {
      change();
      _dirty = true;
    });
  }

  void _setNotes(int page, _Notes n) {
    final m = Map.of(_notes);
    if (n.isEmpty) {
      m.remove(page);
    } else {
      m[page] = n;
    }
    _notes = m;
  }

  void _doUndo() {
    if (_undo.isEmpty) return;
    _redo.add(Map.of(_notes));
    setState(() => _notes = _undo.removeLast());
  }

  void _doRedo() {
    if (_redo.isEmpty) return;
    _undo.add(Map.of(_notes));
    setState(() => _notes = _redo.removeLast());
  }

  /// Αρχή/τέλος κίνησης που αλλάζει συνεχώς τα σχόλια (γόμα, μετακίνηση):
  /// ένα μόνο βήμα undo για ολόκληρη την κίνηση.
  void _beginGesture() {
    _gestureBase = Map.of(_notes);
    _gestureChanged = false;
  }

  void _endGesture() {
    final base = _gestureBase;
    if (base != null && _gestureChanged) {
      _undo.add(base);
      if (_undo.length > 100) _undo.removeAt(0);
      _redo.clear();
      _dirty = true;
    }
    _gestureBase = null;
    _gestureChanged = false;
    if (mounted) setState(() {});
  }

  // ── Ζωγραφιά ─────────────────────────────────────────────────────────────

  void _penStart(Offset local, Size s) {
    setState(() => _livePts = [Offset(local.dx / s.width, local.dy / s.height)]);
  }

  void _penUpdate(Offset local, Size s) {
    final pts = _livePts;
    if (pts == null) return;
    final np = Offset((local.dx / s.width).clamp(0.0, 1.0), (local.dy / s.height).clamp(0.0, 1.0));
    final last = pts.last;
    // Αραιώνουμε τα σημεία (< 1.5px) για μικρότερα PDF και ομαλότερη γραμμή.
    final dx = (np.dx - last.dx) * s.width;
    final dy = (np.dy - last.dy) * s.height;
    if (dx * dx + dy * dy < 2.25) return;
    setState(() => pts.add(np));
  }

  void _penEnd() {
    final pts = _livePts;
    _livePts = null;
    if (pts == null || pts.isEmpty) {
      setState(() {});
      return;
    }
    final marker = _tool == _Tool.marker;
    final stroke = _Stroke(
      List.unmodifiable(pts),
      _colors[_tool] ?? _palette[0],
      (_widths[_tool] ?? 3) / _refWidth,
      marker,
    );
    final page = _page;
    _commit(() {
      final cur = _n(page);
      _setNotes(page, _Notes([...cur.strokes, stroke], cur.texts));
    });
  }

  // ── Γόμα ─────────────────────────────────────────────────────────────────

  double _distToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  void _eraseAt(Offset local, Size s) {
    final cur = _n(_page);
    if (cur.strokes.isEmpty) return;
    final kept = <_Stroke>[];
    for (final st in cur.strokes) {
      final px = [for (final q in st.pts) Offset(q.dx * s.width, q.dy * s.height)];
      final reach = math.max(12.0, st.width * s.width / 2 + 8);
      var hit = false;
      if (px.length == 1) {
        hit = (px.first - local).distance <= reach;
      } else {
        for (var i = 0; i < px.length - 1 && !hit; i++) {
          hit = _distToSegment(local, px[i], px[i + 1]) <= reach;
        }
      }
      if (!hit) kept.add(st);
    }
    if (kept.length != cur.strokes.length) {
      _gestureChanged = true;
      setState(() => _setNotes(_page, _Notes(kept, cur.texts)));
    }
  }

  // ── Κείμενο ──────────────────────────────────────────────────────────────

  Future<void> _addTextAt(Offset local, Size s) async {
    final base = _Txt(
      id: _nextTextId,
      text: '',
      pos: Offset((local.dx / s.width).clamp(0.0, 0.9), (local.dy / s.height).clamp(0.0, 0.95)),
      size: _textSize,
      boxW: 0.4,
      color: _colors[_Tool.text] ?? _palette[0],
      border: false,
    );
    final res = await _textDialog(base, isNew: true);
    if (res == null || res.value == null) return;
    _nextTextId++;
    final page = _page;
    final t = res.value!;
    _textSize = t.size;
    _colors[_Tool.text] = t.color;
    _commit(() {
      final cur = _n(page);
      _setNotes(page, _Notes(cur.strokes, [...cur.texts, t]));
    });
  }

  Future<void> _editText(_Txt t) async {
    final res = await _textDialog(t, isNew: false);
    if (res == null) return;
    final page = _page;
    _commit(() {
      final cur = _n(page);
      final list = [...cur.texts];
      final i = list.indexWhere((x) => x.id == t.id);
      if (i < 0) return;
      if (res.deleted) {
        list.removeAt(i);
      } else if (res.value != null) {
        list[i] = res.value!;
        _textSize = res.value!.size;
        _colors[_Tool.text] = res.value!.color;
      }
      _setNotes(page, _Notes(cur.strokes, list));
    });
  }

  void _deleteText(_Txt t) {
    final page = _page;
    _commit(() {
      final cur = _n(page);
      _setNotes(page, _Notes(cur.strokes, [for (final x in cur.texts) if (x.id != t.id) x]));
    });
  }

  void _moveText(_Txt t, Offset deltaNorm) {
    final cur = _n(_page);
    final list = [...cur.texts];
    final i = list.indexWhere((x) => x.id == t.id);
    if (i < 0) return;
    final np = Offset(
      (list[i].pos.dx + deltaNorm.dx).clamp(0.0, 1.0 - list[i].boxW),
      (list[i].pos.dy + deltaNorm.dy).clamp(0.0, 0.97),
    );
    list[i] = list[i].copyWith(pos: np);
    _gestureChanged = true;
    setState(() => _setNotes(_page, _Notes(cur.strokes, list)));
  }

  Future<_TextResult?> _textDialog(_Txt initial, {required bool isNew}) {
    final controller = TextEditingController(text: initial.text);
    var size = initial.size;
    var boxW = initial.boxW;
    var color = initial.color;
    var border = initial.border;
    return showDialog<_TextResult>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(isNew ? tr(ctx, el: 'Νέο πλαίσιο κειμένου', en: 'New text box') : tr(ctx, el: 'Πλαίσιο κειμένου', en: 'Text box')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    hintText: tr(ctx, el: 'Κείμενο', en: 'Text'),
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Text(tr(ctx, el: 'Μέγεθος', en: 'Size'), style: Theme.of(ctx).textTheme.labelMedium),
                Slider(value: size, min: 0.015, max: 0.08, onChanged: (v) => setLocal(() => size = v)),
                Text(tr(ctx, el: 'Πλάτος πλαισίου', en: 'Box width'), style: Theme.of(ctx).textTheme.labelMedium),
                Slider(value: boxW, min: 0.15, max: 0.95, onChanged: (v) => setLocal(() => boxW = v)),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final c in _palette)
                      GestureDetector(
                        onTap: () => setLocal(() => color = c),
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: c,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: color == c ? Theme.of(ctx).colorScheme.primary : Colors.black26,
                              width: color == c ? 3 : 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr(ctx, el: 'Περίγραμμα', en: 'Border')),
                  value: border,
                  onChanged: (v) => setLocal(() => border = v),
                ),
              ],
            ),
          ),
          actions: [
            if (!isNew)
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(const _TextResult(null, deleted: true)),
                child: Text(tr(ctx, el: 'Διαγραφή', en: 'Delete'), style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ),
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(tr(ctx, el: 'Άκυρο', en: 'Cancel'))),
            FilledButton(
              onPressed: () {
                final text = controller.text.trim();
                if (text.isEmpty) {
                  // Κενό κείμενο: σε υπάρχον πλαίσιο σημαίνει διαγραφή, σε νέο ακύρωση.
                  Navigator.of(ctx).pop(isNew ? null : const _TextResult(null, deleted: true));
                  return;
                }
                Navigator.of(ctx).pop(_TextResult(initial.copyWith(text: text, size: size, boxW: boxW, color: color, border: border)));
              },
              child: Text(tr(ctx, el: 'Εντάξει', en: 'OK')),
            ),
          ],
        ),
      ),
    );
    // Ο controller δεν γίνεται dispose εδώ: το πεδίο ζει λίγο ακόμα κατά την
    // κινούμενη εικόνα κλεισίματος του διαλόγου (το dispose θα έριχνε σφάλμα).
  }

  // ── Εξαγωγή ──────────────────────────────────────────────────────────────

  Future<Uint8List> _buildPdf() async {
    final doc = sf.PdfDocument(inputBytes: _bytes!);
    try {
      final fontBytes = (await rootBundle.load('assets/fonts/NotoSans-Regular.ttf')).buffer.asUint8List();
      final fonts = <double, sf.PdfTrueTypeFont>{};
      sf.PdfColor col(Color c) => sf.PdfColor((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round());

      for (final e in _notes.entries) {
        if (e.key >= doc.pages.count) continue;
        final n = e.value;
        if (n.isEmpty) continue;
        final page = doc.pages[e.key];
        final g = page.graphics;
        final sz = page.size;

        for (final s in n.strokes) {
          final pen = sf.PdfPen(col(s.color), width: math.max(0.3, s.width * sz.width));
          pen.lineCap = sf.PdfLineCap.round;
          pen.lineJoin = sf.PdfLineJoin.round;
          final path = sf.PdfPath();
          final pts = [for (final q in s.pts) Offset(q.dx * sz.width, q.dy * sz.height)];
          if (pts.length == 1) {
            path.addLine(pts.first, pts.first + const Offset(0.01, 0));
          } else {
            for (var i = 0; i < pts.length - 1; i++) {
              path.addLine(pts[i], pts[i + 1]);
            }
          }
          final state = g.save();
          if (s.marker) g.setTransparency(0.4);
          g.drawPath(path, pen: pen);
          g.restore(state);
        }

        for (final t in n.texts) {
          final fontSize = math.max(4.0, t.size * sz.width);
          final font = fonts.putIfAbsent(fontSize, () => sf.PdfTrueTypeFont(fontBytes, fontSize));
          final pad = 0.01 * sz.width;
          final x = t.pos.dx * sz.width;
          final y = t.pos.dy * sz.height;
          final w = t.boxW * sz.width;
          final layoutW = w - 2 * pad;
          g.drawString(
            t.text,
            font,
            brush: sf.PdfSolidBrush(col(t.color)),
            bounds: Rect.fromLTWH(x + pad, y + pad, layoutW, 0),
          );
          if (t.border) {
            final m = font.measureString(t.text, layoutArea: Size(layoutW, 0));
            g.drawRectangle(
              pen: sf.PdfPen(col(t.color), width: 0.8),
              bounds: Rect.fromLTWH(x, y, w, m.height + 2 * pad),
            );
          }
        }
      }
      return Uint8List.fromList(await doc.save());
    } finally {
      doc.dispose();
    }
  }

  String get _baseName => p.basenameWithoutExtension(widget.filePath);

  Future<void> _export(String action) async {
    if (_exporting) return;
    final messenger = ScaffoldMessenger.of(context);
    final isEn = Localizations.maybeLocaleOf(context)?.languageCode == 'en';
    String t(String el, String en) => isEn ? en : el;
    setState(() => _exporting = true);
    try {
      final out = await _buildPdf();
      final fileName = '${_baseName}_annotated.pdf';
      if (action == 'share') {
        await pr.Printing.sharePdf(bytes: out, filename: fileName);
      } else if (action == 'print') {
        await pr.Printing.layoutPdf(onLayout: (_) async => out, name: fileName);
      } else {
        final dir = await NivensFolder.sub('exports');
        var path = p.join(dir.path, fileName);
        if (await File(path).exists()) {
          final now = DateTime.now();
          String two(int v) => v.toString().padLeft(2, '0');
          path = p.join(dir.path, '${_baseName}_annotated_${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}.pdf');
        }
        await File(path).writeAsBytes(out);
        _dirty = false;
        if (!mounted) return;
        messenger.showSnackBar(SnackBar(
          content: Text('${t('Αποθηκεύτηκε', 'Saved')}: $path'),
          action: SnackBarAction(
            label: t('Άνοιγμα', 'Open'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => PdfViewerScreen(filePath: path, title: p.basename(path)),
            )),
          ),
        ));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('${t('Αποτυχία εξαγωγής', 'Export failed')}: $e')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(ctx, el: 'Μη αποθηκευμένες αλλαγές', en: 'Unsaved changes')),
        content: Text(tr(ctx, el: 'Οι αλλαγές στο PDF θα χαθούν αν βγεις χωρίς εξαγωγή.', en: 'Changes to the PDF will be lost if you leave without exporting.')),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(tr(ctx, el: 'Παραμονή', en: 'Stay'))),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(tr(ctx, el: 'Έξοδος', en: 'Leave'))),
        ],
      ),
    );
    return leave ?? false;
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF121212) : const Color(0xFFE9ECEF);

    return WillPopScope(
      onWillPop: _confirmLeave,
      child: Scaffold(
        backgroundColor: bg,
        appBar: AppBar(
          backgroundColor: bg,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          title: Text(widget.title ?? tr(context, el: 'Σχολιασμός PDF', en: 'Annotate PDF'), overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              icon: const Icon(Icons.undo),
              tooltip: tr(context, el: 'Αναίρεση', en: 'Undo'),
              onPressed: _undo.isEmpty ? null : _doUndo,
            ),
            IconButton(
              icon: const Icon(Icons.redo),
              tooltip: tr(context, el: 'Επανάληψη', en: 'Redo'),
              onPressed: _redo.isEmpty ? null : _doRedo,
            ),
            if (_exporting)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14),
                child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
              )
            else
              PopupMenuButton<String>(
                icon: const Icon(Icons.ios_share_outlined),
                tooltip: tr(context, el: 'Εξαγωγή', en: 'Export'),
                onSelected: _export,
                itemBuilder: (ctx) => [
                  PopupMenuItem(
                    value: 'save',
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.save_alt),
                      title: Text(tr(ctx, el: 'Αποθήκευση PDF', en: 'Save PDF')),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'share',
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.share_outlined),
                      title: Text(tr(ctx, el: 'Κοινοποίηση', en: 'Share')),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'print',
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.print_outlined),
                      title: Text(tr(ctx, el: 'Εκτύπωση', en: 'Print')),
                    ),
                  ),
                ],
              ),
          ],
        ),
        body: _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('${tr(context, el: 'Αδυναμία ανοίγματος PDF', en: 'Unable to open PDF')}\n$_error', textAlign: TextAlign.center),
                ),
              )
            : Column(
                children: [
                  Expanded(child: _pageArea(cs)),
                  _toolbar(cs),
                ],
              ),
      ),
    );
  }

  Widget _pageArea(ColorScheme cs) {
    final img = _images[_page];
    if (_bytes == null || img == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final locked = _rotated.length > _page && _rotated[_page];
    return Stack(
      children: [
        Positioned.fill(
          child: LayoutBuilder(builder: (context, c) {
            const margin = 12.0;
            final availW = c.maxWidth - 2 * margin;
            final availH = c.maxHeight - 2 * margin;
            var w = availW;
            var h = w / img.aspect;
            if (h > availH) {
              h = availH;
              w = h * img.aspect;
            }
            final hand = _tool == _Tool.hand || locked;
            return InteractiveViewer(
              transformationController: _zoom,
              minScale: 1,
              maxScale: 6,
              panEnabled: hand,
              scaleEnabled: hand,
              child: SizedBox(
                width: c.maxWidth,
                height: c.maxHeight,
                child: Center(child: _canvas(img, Size(w, h), locked)),
              ),
            );
          }),
        ),
        if (locked)
          Positioned(
            top: 8,
            left: 16,
            right: 16,
            child: Material(
              color: cs.errorContainer,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  tr(context, el: 'Σελίδα με περιστροφή — μόνο προβολή, ο σχολιασμός δεν υποστηρίζεται.', en: 'Rotated page — view only, annotation is not supported.'),
                  style: TextStyle(color: cs.onErrorContainer),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _canvas(_PageImg img, Size s, bool locked) {
    final notes = _n(_page);
    final drawing = !locked && (_tool == _Tool.pen || _tool == _Tool.marker);
    final live = _livePts;
    final liveStroke = (drawing && live != null && live.isNotEmpty)
        ? _Stroke(live, _colors[_tool] ?? _palette[0], (_widths[_tool] ?? 3) / _refWidth, _tool == _Tool.marker)
        : null;

    Widget? gestureLayer;
    if (!locked) {
      switch (_tool) {
        case _Tool.pen:
        case _Tool.marker:
          gestureLayer = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) => _penStart(d.localPosition, s),
            onPanUpdate: (d) => _penUpdate(d.localPosition, s),
            onPanEnd: (_) => _penEnd(),
            onPanCancel: () => setState(() => _livePts = null),
            // Απλό πάτημα = τελεία.
            onTapDown: (d) => _penStart(d.localPosition, s),
            onTapUp: (_) => _penEnd(),
          );
        case _Tool.eraser:
          gestureLayer = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) {
              _beginGesture();
              _eraseAt(d.localPosition, s);
            },
            onPanUpdate: (d) => _eraseAt(d.localPosition, s),
            onPanEnd: (_) => _endGesture(),
            onTapDown: (d) {
              _beginGesture();
              _eraseAt(d.localPosition, s);
              _endGesture();
            },
          );
        case _Tool.text:
          gestureLayer = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => _addTextAt(d.localPosition, s),
          );
        case _Tool.hand:
          gestureLayer = null;
      }
    }

    return Material(
      elevation: 3,
      color: Colors.white,
      child: SizedBox(
        width: s.width,
        height: s.height,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(child: RawImage(image: img.image, fit: BoxFit.fill)),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(painter: _StrokePainter(notes.strokes, liveStroke)),
              ),
            ),
            if (gestureLayer != null) Positioned.fill(child: gestureLayer),
            for (final t in notes.texts) _textBox(t, s, drawing),
          ],
        ),
      ),
    );
  }

  Widget _textBox(_Txt t, Size s, bool drawing) {
    final pad = 0.01 * s.width;
    final editorHint = _tool == _Tool.text || _tool == _Tool.hand;
    final box = Container(
      padding: EdgeInsets.all(pad),
      decoration: BoxDecoration(
        border: t.border
            ? Border.all(color: t.color, width: 1)
            : (editorHint ? Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.35)) : null),
      ),
      child: Text(
        t.text,
        style: TextStyle(
          fontFamily: 'NotoSansPdf',
          fontSize: t.size * s.width,
          color: t.color,
          height: 1.2,
        ),
      ),
    );
    return Positioned(
      left: t.pos.dx * s.width,
      top: t.pos.dy * s.height,
      width: t.boxW * s.width,
      child: IgnorePointer(
        ignoring: drawing,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_tool == _Tool.eraser) {
              _deleteText(t);
            } else {
              _editText(t);
            }
          },
          onPanStart: (_) {
            if (_tool == _Tool.text || _tool == _Tool.hand) _beginGesture();
          },
          onPanUpdate: (d) {
            if (_tool == _Tool.text || _tool == _Tool.hand) {
              _moveText(t, Offset(d.delta.dx / s.width, d.delta.dy / s.height));
            }
          },
          onPanEnd: (_) {
            if (_tool == _Tool.text || _tool == _Tool.hand) _endGesture();
          },
          child: box,
        ),
      ),
    );
  }

  Widget _toolbar(ColorScheme cs) {
    final hasOptions = _tool == _Tool.pen || _tool == _Tool.marker || _tool == _Tool.text;
    return Material(
      color: cs.surfaceContainerHigh,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasOptions) _optionsRow(cs),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
              child: Row(
                children: [
                  _toolButton(Icons.pan_tool_alt_outlined, tr(context, el: 'Ζουμ', en: 'Zoom'), _Tool.hand, cs),
                  _toolButton(Icons.edit_outlined, tr(context, el: 'Στυλό', en: 'Pen'), _Tool.pen, cs),
                  _toolButton(Icons.brush_outlined, tr(context, el: 'Μαρκαδόρος', en: 'Marker'), _Tool.marker, cs),
                  _toolButton(Icons.cleaning_services_outlined, tr(context, el: 'Γόμα', en: 'Eraser'), _Tool.eraser, cs),
                  _toolButton(Icons.text_fields, tr(context, el: 'Κείμενο', en: 'Text'), _Tool.text, cs),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  tooltip: tr(context, el: 'Προηγούμενη σελίδα', en: 'Previous page'),
                  onPressed: _page > 0 ? () => _goTo(_page - 1) : null,
                ),
                Text('${_page + 1} / $_pageCount', style: const TextStyle(fontWeight: FontWeight.w600)),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  tooltip: tr(context, el: 'Επόμενη σελίδα', en: 'Next page'),
                  onPressed: _page < _pageCount - 1 ? () => _goTo(_page + 1) : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _optionsRow(ColorScheme cs) {
    final isText = _tool == _Tool.text;
    final color = _colors[_tool] ?? _palette[0];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (final c in _palette)
                GestureDetector(
                  onTap: () => setState(() => _colors[_tool] = c),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 5),
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: color == c ? cs.primary : Colors.black26,
                        width: color == c ? 3 : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (!isText)
            Row(
              children: [
                const Icon(Icons.line_weight, size: 18),
                Expanded(
                  child: Slider(
                    value: _widths[_tool] ?? 3,
                    min: _tool == _Tool.marker ? 8 : 1,
                    max: _tool == _Tool.marker ? 40 : 16,
                    onChanged: (v) => setState(() => _widths[_tool] = v),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _toolButton(IconData icon, String label, _Tool tool, ColorScheme cs) {
    final selected = _tool == tool;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() {
          _tool = tool;
          _livePts = null;
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: selected ? cs.secondaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: selected ? cs.onSecondaryContainer : cs.onSurfaceVariant),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? cs.onSecondaryContainer : cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StrokePainter extends CustomPainter {
  final List<_Stroke> strokes;
  final _Stroke? live;
  _StrokePainter(this.strokes, this.live);

  @override
  void paint(Canvas canvas, Size size) {
    void draw(_Stroke s) {
      final w = math.max(0.5, s.width * size.width);
      final color = s.marker ? s.color.withValues(alpha: 0.4) : s.color;
      final pts = [for (final q in s.pts) Offset(q.dx * size.width, q.dy * size.height)];
      if (pts.length == 1) {
        canvas.drawCircle(pts.first, w / 2, Paint()..color = color..isAntiAlias = true);
        return;
      }
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 1; i < pts.length; i++) {
        path.lineTo(pts[i].dx, pts[i].dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..isAntiAlias = true,
      );
    }

    for (final s in strokes) {
      draw(s);
    }
    final l = live;
    if (l != null) draw(l);
  }

  @override
  bool shouldRepaint(covariant _StrokePainter old) => true;
}
