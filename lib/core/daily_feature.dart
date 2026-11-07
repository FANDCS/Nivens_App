import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ρύθμιση «Καθημερινά» (Ρυθμίσεις → Λειτουργίες): όταν είναι ΑΝΕΝΕΡΓΗ, η
/// ενότητα Καθημερινά κρύβεται από την εφαρμογή (καρτέλα, κουμπιά,
/// στατιστικά, εξαγωγή). ΔΕΝ διαγράφεται τίποτα: οι καταχωρήσεις μένουν στη
/// βάση (και συνεχίζουν να συγχρονίζονται αν ο συγχρονισμός είναι ενεργός)
/// και επανεμφανίζονται μόλις ξαναενεργοποιηθεί η λειτουργία.
///
/// Προεπιλογή: ΕΝΕΡΓΗ. Ίδιο μοτίβο με το [DevMode] — static [ValueNotifier],
/// φορτώνεται μία φορά στην εκκίνηση.
class DailyFeature {
  DailyFeature._();

  static const _key = 'daily_feature_enabled';

  static final ValueNotifier<bool> enabled = ValueNotifier<bool>(true);

  static bool _loaded = false;

  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled.value = prefs.getBool(_key) ?? true;
    } catch (_) {
      // Αν αποτύχει η ανάγνωση, μένει στην προεπιλογή (ενεργή).
    }
  }

  static Future<void> setEnabled(bool value) async {
    enabled.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, value);
    } catch (_) {
      // Best effort — η τιμή στη μνήμη έχει ήδη αλλάξει για αυτό το session.
    }
  }
}
