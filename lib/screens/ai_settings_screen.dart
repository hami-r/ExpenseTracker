import 'package:flutter/material.dart';
import '../services/ai_consent_service.dart';
import '../database/services/ai_service.dart';
import '../database/services/category_service.dart';
import '../database/services/payment_method_service.dart';
import '../services/api_key_store.dart';
import '../services/entry_engine.dart';
import '../widgets/ai_consent_dialog.dart';
import '../widgets/delete_confirmation_dialog.dart';
import '../widgets/entry_engine_picker.dart';

class AISettingsScreen extends StatefulWidget {
  const AISettingsScreen({super.key});

  @override
  State<AISettingsScreen> createState() => _AISettingsScreenState();
}

class _AISettingsScreenState extends State<AISettingsScreen> {
  final TextEditingController _newKeyNameController = TextEditingController();
  final TextEditingController _newKeyValueController = TextEditingController();

  final _keyStore = const ApiKeyStore();
  final _consentService = AiConsentService();
  bool _dataSharingAllowed = false;
  bool _isTesting = false;
  EntryEngine _engine = EntryEngine.offline;

  List<Map<String, dynamic>> _apiKeys = [];
  String? _activeKeyId;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final consent = await _consentService.isGranted();
    final engine = await EntryEngine.load();
    if (mounted) {
      setState(() {
        _dataSharingAllowed = consent;
        _engine = engine;
      });
    }
    try {
      final saved = await _keyStore.load();
      if (!mounted) return;
      setState(() {
        _apiKeys = [...saved.keys];
        _activeKeyId = saved.activeId;
      });
    } catch (e) {
      debugPrint('Could not load API keys: ${e.runtimeType}');
      _showError('Could not read your saved API keys');
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.red),
    );
  }

  Future<void> _setDataSharing(bool allowed) async {
    if (allowed) {
      allowed = await ensureAiConsent(context, alwaysAsk: true);
    } else {
      await _consentService.setGranted(false);
    }
    if (mounted) setState(() => _dataSharingAllowed = allowed);
  }

  Future<void> _testKey() async {
    final allowed = await ensureAiConsent(context, alwaysAsk: true);
    if (!mounted) return;
    setState(() => _dataSharingAllowed = allowed);
    if (!allowed) return;
    setState(() => _isTesting = true);
    try {
      await AIService(
        CategoryService(),
        PaymentMethodService(),
      ).testConnection();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Your key works. Google AI answered.')),
        );
      }
    } catch (e) {
      _showError('$e');
    } finally {
      if (mounted) setState(() => _isTesting = false);
    }
  }

  Future<void> _saveSettings() async {
    try {
      await _keyStore.save(ApiKeys(keys: _apiKeys, activeId: _activeKeyId));
    } catch (e) {
      debugPrint('Could not save API keys: ${e.runtimeType}');
      _showError('Could not save your API keys');
      return;
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Row(
            children: [
              Icon(Icons.check_circle, color: Colors.white),
              SizedBox(width: 12),
              Text('Configuration Saved Successfully'),
            ],
          ),
          backgroundColor: Theme.of(context).colorScheme.primary,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      );
    }
  }

  void _showKeyDialog({Map<String, dynamic>? keyToEdit}) {
    if (keyToEdit != null) {
      _newKeyNameController.text = keyToEdit['name'];
      _newKeyValueController.text = keyToEdit['key'];
    } else {
      _newKeyNameController.clear();
      _newKeyValueController.clear();
    }

    showDialog(
      context: context,
      builder: (context) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: Text(
            keyToEdit == null ? 'Add New API Key' : 'Edit API Key',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _newKeyNameController,
                decoration: InputDecoration(
                  labelText: 'Key Label (e.g. Work)',
                  labelStyle: TextStyle(
                    color: isDark ? Colors.white70 : Colors.black87,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _newKeyValueController,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  labelStyle: TextStyle(
                    color: isDark ? Colors.white70 : Colors.black87,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                _newKeyNameController.clear();
                _newKeyValueController.clear();
                Navigator.pop(context);
              },
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                if (_newKeyNameController.text.isNotEmpty &&
                    _newKeyValueController.text.isNotEmpty) {
                  setState(() {
                    if (keyToEdit == null) {
                      final id = DateTime.now().millisecondsSinceEpoch
                          .toString();
                      _apiKeys.add({
                        'id': id,
                        'name': _newKeyNameController.text.trim(),
                        'key': _newKeyValueController.text.trim(),
                      });
                      _activeKeyId ??= id;
                    } else {
                      final index = _apiKeys.indexWhere(
                        (k) => k['id'] == keyToEdit['id'],
                      );
                      if (index != -1) {
                        _apiKeys[index] = {
                          'id': keyToEdit['id'],
                          'name': _newKeyNameController.text.trim(),
                          'key': _newKeyValueController.text.trim(),
                        };
                      }
                    }
                    _newKeyNameController.clear();
                    _newKeyValueController.clear();
                  });
                  Navigator.pop(context);
                  _saveSettings();
                }
              },
              child: Text(keyToEdit == null ? 'Add' : 'Save'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _deleteKey(String id) async {
    final confirmed = await showDeleteConfirmationDialog(
      context,
      title: 'Delete API Key',
      message: 'Are you sure you want to delete this API key?',
    );
    if (!confirmed) return;

    setState(() {
      _apiKeys.removeWhere((k) => k['id'] == id);
      if (_activeKeyId == id) {
        _activeKeyId = _apiKeys.isNotEmpty ? _apiKeys.first['id'] : null;
      }
    });
    _saveSettings();
  }

  @override
  void dispose() {
    _newKeyNameController.dispose();
    _newKeyValueController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final backgroundColor = Theme.of(context).scaffoldBackgroundColor;
    final surfaceColor =
        Theme.of(context).cardTheme.color ??
        (isDark ? const Color(0xFF1E293B) : Colors.white);

    return Scaffold(
      backgroundColor: backgroundColor,
      body: Stack(
        children: [
          Positioned(
            top: -100,
            left: -100,
            child: Container(
              width: 300,
              height: 300,
              decoration: BoxDecoration(
                color: primaryColor.withValues(alpha: 0.05),
                shape: BoxShape.circle,
              ),
            ),
          ),

          SafeArea(
            child: Column(
              children: [
                _buildHeader(context, isDark),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Read text, voice and receipts with',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 12),
                        EntryEnginePicker(
                          value: _engine,
                          onChanged: (engine) {
                            setState(() => _engine = engine);
                            engine.save();
                          },
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'On phone works without internet and keeps your '
                          'entries private. Google AI understands more, needs '
                          'your API key, and sends the entry to Google. The '
                          'Financial Therapist always uses Google AI.',
                          style: TextStyle(fontSize: 12, height: 1.4),
                        ),
                        const SizedBox(height: 24),
                        _buildHeroCard(isDark, primaryColor, surfaceColor),
                        const SizedBox(height: 32),
                        _buildKeysListSection(
                          isDark,
                          primaryColor,
                          surfaceColor,
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _apiKeys.isEmpty || _isTesting
                                ? null
                                : _testKey,
                            icon: _isTesting
                                ? const SizedBox.square(
                                    dimension: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.wifi_tethering_rounded),
                            label: Text(_isTesting ? 'Testing...' : 'Test key'),
                          ),
                        ),
                        const SizedBox(height: 24),
                        Material(
                          color: surfaceColor,
                          borderRadius: BorderRadius.circular(24),
                          clipBehavior: Clip.antiAlias,
                          child: SwitchListTile(
                            title: const Text('Share data with Gemini'),
                            subtitle: const Text(
                              'Needed for AI features. When off, nothing is '
                              'sent to Google.',
                            ),
                            value: _dataSharingAllowed,
                            onChanged: _setDataSharing,
                          ),
                        ),
                        const SizedBox(height: 32),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(
              Icons.arrow_back_rounded,
              size: 28,
              color: isDark ? Colors.white70 : Colors.black87,
            ),
          ),
          Text(
            'AI CONFIGURATION',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.5,
              color: isDark ? Colors.white54 : Colors.black45,
            ),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }

  Widget _buildHeroCard(bool isDark, Color primary, Color surface) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: surface.withValues(alpha: isDark ? 0.6 : 0.7),
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: isDark ? Colors.white10 : Colors.white60),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 30,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            right: -40,
            bottom: -40,
            child: Icon(
              Icons.smart_toy_rounded,
              size: 120,
              color: primary.withValues(alpha: 0.08),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(Icons.vpn_key_rounded, color: primary, size: 24),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Multi-Key Management',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Store multiple Gemini API keys and switch between them instantly. Only the active key is used for AI processing.',
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.5,
                        color: isDark ? Colors.white60 : Colors.black54,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildKeysListSection(bool isDark, Color primary, Color surface) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text(
                'MANAGED KEYS',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: isDark ? Colors.white38 : Colors.black38,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => _showKeyDialog(),
              icon: Icon(Icons.add_rounded, size: 18, color: primary),
              label: Text(
                'Add Key',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: primary,
                ),
              ),
            ),
          ],
        ),
        if (_apiKeys.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: isDark ? Colors.white12 : const Color(0xFFf1f5f9),
              ),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.key_off_rounded,
                  size: 48,
                  color: isDark
                      ? Colors.white10
                      : Colors.black.withValues(alpha: 0.05),
                ),
                const SizedBox(height: 16),
                Text(
                  'No API keys added yet',
                  style: TextStyle(
                    color: isDark ? Colors.white38 : Colors.black38,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: isDark ? Colors.white12 : const Color(0xFFf1f5f9),
              ),
            ),
            child: RadioGroup<String>(
              groupValue: _activeKeyId,
              onChanged: (val) {
                setState(() => _activeKeyId = val);
                _saveSettings();
              },
              child: ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _apiKeys.length,
                separatorBuilder: (context, index) => Divider(
                  height: 1,
                  color: isDark ? Colors.white10 : Colors.black12,
                  indent: 16,
                  endIndent: 16,
                ),
                itemBuilder: (context, index) {
                  final keyData = _apiKeys[index];
                  final keyStr = keyData['key'] as String;
                  final maskedKey = keyStr.length > 8
                      ? '${keyStr.substring(0, 4)}••••${keyStr.substring(keyStr.length - 4)}'
                      : '••••••••';

                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    leading: Radio<String>(
                      value: keyData['id'],
                      fillColor: WidgetStateProperty.resolveWith<Color>((
                        states,
                      ) {
                        if (states.contains(WidgetState.selected)) {
                          return primary;
                        }
                        return isDark ? Colors.white24 : Colors.black12;
                      }),
                    ),
                    title: Text(
                      keyData['name'],
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    subtitle: Text(
                      maskedKey,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        color: isDark ? Colors.white54 : Colors.black54,
                        fontSize: 12,
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: Icon(
                            Icons.edit_outlined,
                            color: isDark ? Colors.white38 : Colors.black38,
                            size: 20,
                          ),
                          onPressed: () => _showKeyDialog(keyToEdit: keyData),
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.delete_outline_rounded,
                            color: Colors.redAccent,
                            size: 20,
                          ),
                          onPressed: () => _deleteKey(keyData['id']),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}
