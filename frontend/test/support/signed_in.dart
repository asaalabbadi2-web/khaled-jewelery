import 'dart:convert';

import 'package:frontend/models/app_user_model.dart';
import 'package:frontend/providers/auth_provider.dart';

/// The user a screen under test is opened by, as the app keeps them on the
/// device after a login. No permissions: what a screen offers is what it
/// offered with no one signed in -- only who owns the drafts changes.
const testUserId = 7;

Map<String, Object> signedInAs([int id = testUserId]) => {
      'jwt_token': 'token',
      'auth_current_user': jsonEncode(AppUserModel.fromJson({
        'id': id,
        'username': 'user$id',
        'full_name': 'مستخدم $id',
        'role': 'employee',
        'is_active': true,
        'is_admin': false,
        'employee_id': null,
        'effective_permissions': <String>[],
        'permissions': null,
        'must_change_password': false,
      }).toStorageMap()),
    };

/// An [AuthProvider] holding the user [signedInAs] put on the device;
/// call after `SharedPreferences.setMockInitialValues`.
Future<AuthProvider> signedInAuth() async {
  final auth = AuthProvider();
  await auth.init();
  return auth;
}
