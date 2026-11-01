import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'code_highlighter.dart';

/// Αυτόματη εσοχή (auto-indent) για έγγραφα κώδικα.
///
///  * Enter κρατά την εσοχή της προηγούμενης γραμμής.
///  * Python: μετά από «:» προσθέτει ένα επίπεδο εσοχής (tab)· μετά από
///    return/pass/break/continue/raise αφαιρεί ένα.
///  * Java / Dart / JavaScript / PHP / CSS: μετά από { [ ( προσθέτει εσοχή·
///    αν ο κέρσορας είναι ανάμεσα σε {} [] () βάζει το κλείσιμο στη
///    δική του γραμμή. Πληκτρολογώντας } ] ) σε γραμμή που έχει μόνο εσοχή
///    το κλείσιμο πηγαίνει ένα επίπεδο πίσω.
///  * `case …:` / `default:` (Java, Dart, JS, PHP): εσοχή στην επόμενη γραμμή.
///  * HTML: μετά από ανοιχτό tag (εκτός void: br, img, meta…) προσθέτει εσοχή·
///    ανάμεσα σε <tag>|</tag> σπάει σε τρεις γραμμές.
///
/// Μονάδα εσοχής: Tab (\t). Αν η τρέχουσα γραμμή έχει ήδη εσοχή με κενά,
/// χρησιμοποιούνται 4 κενά, ώστε να μη γίνεται ανάμειξη tabs/spaces.
class CodeAutoIndentFormatter extends TextInputFormatter {
  final DocType Function() docType;
  CodeAutoIndentFormatter(this.docType);

  static const _voidTags = {
    'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link',
    'meta', 'source', 'track', 'wbr', 'param',
  };

  static String unitFor(String indent) =>
      (indent.isNotEmpty && !indent.contains('\t')) ? '    ' : '\t';

  static String _lessIndent(String indent) {
    if (indent.isEmpty) return indent;
    if (indent.endsWith('\t')) return indent.substring(0, indent.length - 1);
    final n = indent.length >= 4 ? 4 : indent.length;
    return indent.substring(0, indent.length - n);
  }

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue old, TextEditingValue nu) {
    final type = docType();
    if (!type.isCode) return nu;
    final sel = nu.selection;
    if (!sel.isValid || !sel.isCollapsed || sel.baseOffset < 1) return nu;
    // Μόνο όταν προστέθηκε ΑΚΡΙΒΩΣ ένας χαρακτήρας (πληκτρολόγηση).
    if (nu.text.length != old.text.length + 1) return nu;

    final c = sel.baseOffset;
    final typed = nu.text[c - 1];
    if (typed == '\n') return _onEnter(nu, c, type);
    if ('}])'.contains(typed) &&
        type != DocType.python &&
        type != DocType.html) {
      return _onCloser(nu, c);
    }
    return nu;
  }

  TextEditingValue _onCloser(TextEditingValue nu, int c) {
    final text = nu.text;
    final lineStart = text.lastIndexOf('\n', c - 2) + 1;
    final before = text.substring(lineStart, c - 1);
    if (before.isEmpty || before.trim().isNotEmpty) return nu;
    final less = _lessIndent(before);
    final removed = before.length - less.length;
    if (removed == 0) return nu;
    final out = text.substring(0, lineStart) + less + text.substring(c - 1);
    return TextEditingValue(
      text: out,
      selection: TextSelection.collapsed(offset: c - removed),
    );
  }

  TextEditingValue _onEnter(TextEditingValue nu, int c, DocType type) {
    final text = nu.text;
    final before = text.substring(0, c - 1);
    final after = text.substring(c);
    final lineStart = before.lastIndexOf('\n') + 1;
    final line = before.substring(lineStart);
    final indent = RegExp(r'^[ \t]*').firstMatch(line)!.group(0)!;
    final unit = unitFor(indent);
    var code = line.trimRight();
    if (type == DocType.python) {
      code = code.replaceFirst(RegExp(r'\s+#[^"\x27]*$'), '');
    }
    var more = false; // +1 επίπεδο
    var less = false; // -1 επίπεδο
    var splitPair = false;

    switch (type) {
      case DocType.python:
        if (code.endsWith(':')) {
          more = true;
        } else if (RegExp(r'^\s*(return|pass|break|continue|raise)\b')
            .hasMatch(code)) {
          less = true;
        }
        if (RegExp(r'[\{\[\(]$').hasMatch(code)) more = true;
        break;
      case DocType.html:
        final m = RegExp(r'<([A-Za-z][\w:-]*)(?:\s[^<>]*)?(?<!/)>$')
            .firstMatch(code);
        if (m != null && !_voidTags.contains(m.group(1)!.toLowerCase())) {
          more = true;
          if (after.startsWith('</')) splitPair = true;
        }
        break;
      case DocType.css:
        if (code.endsWith('{')) {
          more = true;
          if (after.startsWith('}')) splitPair = true;
        }
        break;
      default: // java, flutter, javascript, php
        if (RegExp(r'[\{\[\(]$').hasMatch(code)) {
          more = true;
          if (after.isNotEmpty && '}])'.contains(after[0])) splitPair = true;
        } else if (code.endsWith(':') &&
            RegExp(r'^\s*(case\b|default\b|(if|else|elseif|for|foreach|while|switch)\b)')
                .hasMatch(code) &&
            (type != DocType.php ||
                RegExp(r'^\s*(if|else|elseif|for|foreach|while|switch)\b|^\s*(case|default)\b')
                    .hasMatch(code))) {
          more = true;
        }
    }

    var newIndent = indent;
    if (more) newIndent = indent + unit;
    if (less) newIndent = _lessIndent(indent);

    String out;
    int caret;
    if (splitPair) {
      final first = '\n$newIndent';
      out = '$before$first\n$indent$after';
      caret = before.length + first.length;
    } else {
      final ins = '\n$newIndent';
      out = '$before$ins$after';
      caret = before.length + ins.length;
    }
    return TextEditingValue(
      text: out,
      selection: TextSelection.collapsed(offset: caret),
    );
  }
}

/// Μπάρα συμβόλων για κινητό: Tab και συχνά σύμβολα κώδικα. Δεν παίρνει
/// focus, ώστε το πληκτρολόγιο να μένει ανοιχτό.
class CodeKeyBar extends StatelessWidget {
  final TextEditingController controller;
  final DocType docType;
  const CodeKeyBar({super.key, required this.controller, required this.docType});

  List<String> get _keys {
    switch (docType) {
      case DocType.python:
        return [':', '(', ')', '[', ']', '{', '}', '"', "'", '=', '#', '_', '.', ','];
      case DocType.html:
        return ['<', '>', '/', '"', '=', '!', '-', '#', '&', ';'];
      case DocType.css:
        return ['{', '}', ':', ';', '#', '.', '(', ')', '%', '"', '-', '!'];
      case DocType.php:
        return [r'$', ';', '(', ')', '{', '}', '[', ']', '"', "'", '=', '>', '-', '<', '?'];
      default:
        return [';', '(', ')', '{', '}', '[', ']', '"', "'", '=', '<', '>', '.', ',', '/', '!', '&', '|'];
    }
  }

  void _insert(String s) {
    final v = controller.value;
    final sel = v.selection.isValid
        ? v.selection
        : TextSelection.collapsed(offset: v.text.length);
    final start = sel.start < 0 ? v.text.length : sel.start;
    final end = sel.end < 0 ? v.text.length : sel.end;
    final text = v.text.replaceRange(start, end, s);
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: start + s.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget key(String label, String insert, {double minW = 36}) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _insert(insert),
          child: Container(
            constraints: BoxConstraints(minWidth: minW, minHeight: 36),
            margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(label,
                style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 15,
                    color: scheme.onSurface)),
          ),
        );
    return Material(
      color: scheme.surface,
      child: SizedBox(
        height: 44,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          children: [
            key('Tab ⇥', '\t', minW: 56),
            for (final k in _keys) key(k, k),
          ],
        ),
      ),
    );
  }
}
