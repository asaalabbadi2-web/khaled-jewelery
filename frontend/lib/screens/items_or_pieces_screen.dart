import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api_service.dart';
import '../providers/settings_provider.dart';
import 'items_screen_enhanced.dart';
import 'pieces_screen.dart';

/// The one door to the stock's list (ADR-087 §8): the pieces once there are
/// any -- coding open (2026's stock coded piece by piece, from 25 Nov 2026) or
/// receiving working (2027's, where a piece is born on receiving alone) -- and
/// the catalogue's items only before either. The owner, 29 Nov 2026: «اريد ان
/// تظهر لي الجديدة والاصناف الموجوده حاليا غير مهمه». The items' screen and
/// this door go with the old path after the opening (R6).
class ItemsOrPiecesScreen extends StatelessWidget {
  const ItemsOrPiecesScreen({super.key, required this.api});

  final ApiService api;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    return settings.codingActive || settings.receivingActive
        ? PiecesScreen(api: api)
        : ItemsScreenEnhanced(api: api);
  }
}
