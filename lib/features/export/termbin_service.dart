import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Ανέβασμα σημείωσης σε δημόσιο pastebin.
///
/// Σειρά δοκιμών:
///  1. termbin.com (raw TCP, θύρα 9999)
///  2. paste.rs (HTTPS, θύρα 443) — εναλλακτική όταν μπλοκάρεται η 9999
///
/// ΠΡΟΣΟΧΗ (απόρρητο): και τα δύο είναι δημόσια και χωρίς κρυπτογράφηση.
class TermbinService {
  static const host = 'termbin.com';
  static const port = 9999;
  static final _fallbackUri = Uri.parse('https://paste.rs');

  static Future<String> upload(
    String content, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (content.trim().isEmpty) {
      throw const FormatException('Η σημείωση είναι κενή — δεν ανέβηκε τίποτα.');
    }
    final bytes = utf8.encode(content);
    if (bytes.length > 4 * 1024 * 1024) {
      throw const FormatException('Η σημείωση είναι πολύ μεγάλη (>4MB).');
    }

    String termbinError;
    try {
      return await _viaTermbin(bytes, timeout);
    } catch (e) {
      termbinError = _describe(e);
    }

    try {
      return await _viaHttps(bytes, timeout);
    } catch (e) {
      throw Exception(
        'Δεν έγινε ανέβασμα. termbin.com: $termbinError · paste.rs: ${_describe(e)}',
      );
    }
  }

  static Future<String> _viaTermbin(List<int> bytes, Duration timeout) async {
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      socket.add(bytes);
      await socket.flush();
      // Τέλος εισόδου: το termbin απαντά όταν κλείσει το write side.
      await socket.close();

      final chunks = <int>[];
      await socket.timeout(timeout).forEach(chunks.addAll);
      final url = _extractUrl(utf8.decode(chunks, allowMalformed: true));
      if (url == null) {
        throw const FormatException('Απρόσμενη απάντηση από το termbin.com');
      }
      return url;
    } finally {
      socket?.destroy();
    }
  }

  static Future<String> _viaHttps(List<int> bytes, Duration timeout) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.postUrl(_fallbackUri).timeout(timeout);
      req.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
      req.add(bytes);
      final res = await req.close().timeout(timeout);
      final body = (await res.transform(utf8.decoder).join()).trim();
      if (res.statusCode < 200 || res.statusCode > 299) {
        throw HttpException('HTTP ${res.statusCode}');
      }
      final url = _extractUrl(body);
      if (url == null) throw FormatException('Απρόσμενη απάντηση: $body');
      return url;
    } finally {
      client.close(force: true);
    }
  }

  static String _describe(Object e) {
    if (e is SocketException) return 'σύνδεση απέτυχε (${e.message})';
    if (e is TimeoutException) return 'λήξη χρόνου';
    if (e is HttpException) return e.message;
    return e.toString();
  }

  static String? _extractUrl(String response) {
    final clean = response.replaceAll('\u0000', '').trim();
    return RegExp(r'https?://[^\s]+').firstMatch(clean)?.group(0);
  }
}
