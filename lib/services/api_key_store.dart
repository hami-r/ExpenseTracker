import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ApiKeys {
  final List<Map<String, dynamic>> keys;
  final String? activeId;

  const ApiKeys({this.keys = const [], this.activeId});

  String? get activeKey {
    for (final key in keys) {
      if (key['id'] == activeId) return key['key'] as String?;
    }
    return null;
  }
}

/// Keeps the Gemini API keys encrypted with the device keystore.
class ApiKeyStore {
  static const _storageKey = 'gemini_api_keys';

  // Plain-text locations used by earlier versions.
  static const _oldList = 'ai_api_keys_list';
  static const _oldActiveId = 'active_ai_key_id';
  static const _oldSingleKey = 'gemini_api_key';

  final FlutterSecureStorage _storage;

  const ApiKeyStore([this._storage = const FlutterSecureStorage()]);

  Future<ApiKeys> load() async {
    await migrate();
    final json = await _storage.read(key: _storageKey);
    if (json == null) return const ApiKeys();
    final data = jsonDecode(json) as Map<String, dynamic>;
    return ApiKeys(
      keys: (data['keys'] as List)
          .map((key) => Map<String, dynamic>.from(key as Map))
          .toList(),
      activeId: data['activeId'] as String?,
    );
  }

  Future<void> save(ApiKeys value) => _storage.write(
    key: _storageKey,
    value: jsonEncode({'keys': value.keys, 'activeId': value.activeId}),
  );

  /// Moves keys saved as plain text by earlier versions, then erases them.
  /// The plain copies are only erased once the encrypted copy reads back.
  Future<void> migrate() async {
    final prefs = await SharedPreferences.getInstance();
    const oldNames = [_oldList, _oldActiveId, _oldSingleKey];
    if (!oldNames.any(prefs.containsKey)) return;

    if (await _storage.read(key: _storageKey) == null) {
      await save(_readOldKeys(prefs));
      if (await _storage.read(key: _storageKey) == null) {
        throw StateError('Secure storage is not available');
      }
    }
    for (final name in oldNames) {
      await prefs.remove(name);
    }
  }

  ApiKeys _readOldKeys(SharedPreferences prefs) {
    final json = prefs.getString(_oldList);
    if (json != null) {
      try {
        final keys = (jsonDecode(json) as List)
            .map((key) => Map<String, dynamic>.from(key as Map))
            .toList();
        final activeId = prefs.getString(_oldActiveId);
        final known = keys.any((key) => key['id'] == activeId);
        return ApiKeys(
          keys: keys,
          activeId: known
              ? activeId
              : (keys.isEmpty ? null : keys.first['id'] as String?),
        );
      } catch (_) {
        debugPrint('Saved API key list was unreadable');
      }
    }
    final single = prefs.getString(_oldSingleKey);
    if (single == null || single.isEmpty) return const ApiKeys();
    return ApiKeys(
      keys: [
        {'id': 'default', 'name': 'Default Key', 'key': single},
      ],
      activeId: 'default',
    );
  }
}
