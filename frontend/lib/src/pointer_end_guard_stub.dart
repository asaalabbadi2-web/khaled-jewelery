import '../utils/pointer_end_guard.dart';

/// Not the web: the platform's own touch reaches Flutter whole -- no guard.
void installPointerEndGuard() {}

PointerEndGuard? get installedPointerEndGuard => null;
