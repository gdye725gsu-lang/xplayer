import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LocaleProvider with ChangeNotifier {
  Locale _locale = const Locale('en');

  Locale get locale => _locale;

  static Locale _normalize(Locale locale) {
    final cc = locale.countryCode;
    return (cc == null || cc.isEmpty)
        ? Locale(locale.languageCode)
        : Locale(locale.languageCode, cc);
  }

  Future<void> setLocale(Locale newLocale) async {
    final normalized = _normalize(newLocale);
    if (_locale == normalized) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('language_code', normalized.languageCode);
    await prefs.setString('country_code', normalized.countryCode ?? '');

    _locale = normalized;
    notifyListeners();
  }

  Future<void> loadLocale() async {
    final prefs = await SharedPreferences.getInstance();
    final languageCode = prefs.getString('language_code') ?? 'en';
    final countryCode = prefs.getString('country_code') ?? '';

    _locale = countryCode.isEmpty
        ? Locale(languageCode)
        : Locale(languageCode, countryCode);
    notifyListeners();
  }
}
