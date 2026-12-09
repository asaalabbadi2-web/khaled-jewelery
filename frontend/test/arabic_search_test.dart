// A string as a search compares it: the samples the server's search_key answers the same
// (backend/tests/test_arabic_search_key.py) -- the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف».

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/utils/arabic_search.dart';

void main() {
  final samples = (jsonDecode(File('test/fixtures/arabic_search_samples.json').readAsStringSync())
      as Map<String, dynamic>)['samples'] as List;

  test('each sample reads as the server reads it', () {
    for (final s in samples) {
      final [input, key] = (s as List).cast<String>();
      expect(normalizeForSearch(input), key, reason: input);
    }
  });
}
