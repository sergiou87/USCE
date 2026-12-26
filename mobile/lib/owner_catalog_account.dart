import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'owner_api.dart';
import 'room_theme.dart';
import 'room_widgets.dart';

class OwnerCatalogAccountPage extends StatefulWidget {
  const OwnerCatalogAccountPage({super.key, required this.api});

  final OwnerApi api;

  @override
  State<OwnerCatalogAccountPage> createState() =>
      _OwnerCatalogAccountPageState();
}

class _OwnerCatalogAccountPageState extends State<OwnerCatalogAccountPage> {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  final _form = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  String _state = 'unknown';
  bool _working = true;
  bool _signedIn = false;
  String _action = 'status';
  bool _loadingCredentials = true;
  bool _hasSavedCredentials = false;
  bool _storageError = false;

  String get _storageKey => 'usce_espana_account_${widget.api.fingerprint}';

  @override
  void initState() {
    super.initState();
    _loadCredentials();
    _run('status');
  }

  Future<void> _loadCredentials() async {
    try {
      final saved = await _storage.read(key: _storageKey);
      if (saved == null || !mounted) return;
      final values = jsonDecode(saved) as Map<String, dynamic>;
      _username.text = values['username'] as String;
      _password.text = values['password'] as String;
      _hasSavedCredentials = true;
    } on Exception {
      _storageError = true;
    } finally {
      if (mounted) setState(() => _loadingCredentials = false);
    }
  }

  Future<void> _forgetCredentials() async {
    setState(() => _loadingCredentials = true);
    try {
      await _storage.delete(key: _storageKey);
      if (!mounted) return;
      _username.clear();
      _password.clear();
      _hasSavedCredentials = false;
      _storageError = false;
    } on Exception {
      _storageError = true;
    } finally {
      if (mounted) setState(() => _loadingCredentials = false);
    }
  }

  Future<void> _run(String action, {String? username, String? password}) async {
    setState(() {
      _working = true;
      _action = action;
    });
    var state = 'site_unavailable';
    try {
      try {
        if (action == 'sign_in') {
          try {
            await _storage.write(
              key: _storageKey,
              value: jsonEncode({'username': username, 'password': password}),
            );
            _hasSavedCredentials = true;
            _storageError = false;
          } on Exception {
            _storageError = true;
          }
          if (!mounted) return;
        }
        await widget.api.catalogAccountAction(
          action,
          username: username,
          password: password,
        );
      } on OwnerApiException catch (error) {
        if (error.code != 'catalog_account_busy' || action != 'status') rethrow;
      } finally {
        username = null;
        password = null;
      }
      final timer = Stopwatch()..start();
      const timeout = Duration(seconds: 40);
      while (mounted && timer.elapsed < timeout) {
        state = await widget.api.catalogAccount();
        if (state != 'working') break;
        await Future<void>.delayed(const Duration(milliseconds: 650));
      }
      if (state == 'working') state = 'site_unavailable';
    } on OwnerApiException catch (error) {
      state = switch (error.code) {
        'catalog_account_unavailable' || 'not_found' => 'unavailable',
        'catalog_account_busy' => 'busy',
        'invalid_credentials' || 'invalid_body' => 'invalid_credentials',
        _ => 'site_unavailable',
      };
    } on Exception {
      state = 'site_unavailable';
    } finally {
      if (mounted) {
        if (state == 'signed_in') _password.clear();
        if (action == 'sign_out' && state == 'signed_out') {
          _loadingCredentials = true;
          _loadCredentials();
        }
        setState(() {
          _state = state;
          if (state == 'signed_in' || state == 'signed_out') {
            _signedIn = state == 'signed_in';
          }
          _working = false;
        });
      }
    }
  }

  void _signIn() {
    if (_working || _loadingCredentials || !_form.currentState!.validate()) {
      return;
    }
    final username = _username.text.trim();
    final password = _password.text;
    FocusScope.of(context).unfocus();
    _run('sign_in', username: username, password: password);
  }

  String get _message => switch (_state) {
    'signed_in' => 'Signed in on the UltraStar computer.',
    'signed_out' => 'Signed out.',
    'unavailable' => 'This UltraStar computer does not support signing in.',
    'verification_required' =>
      'UltraStar España did not complete its browser check. Try again later.',
    'login_failed' => 'UltraStar could not confirm the sign-in. Try again.',
    'login_form_invalid' =>
      'UltraStar España rejected the login form. Try again.',
    'password_rejected' =>
      'UltraStar España says the password is incorrect. Edit the saved password and try again.',
    'logout_failed' =>
      'UltraStar España did not sign you out. Please try again.',
    'invalid_credentials' =>
      'Enter a username and password of a supported length.',
    'busy' => 'Another sign-in operation is running. Check again in a moment.',
    _ => 'Could not check the UltraStar España account. Try again.',
  };

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('UltraStar España account')),
    body: SafeArea(
      child: RoomColumn(
        child: ListView(
          padding: roomPadding,
          children: [
            const Text(
              'The UltraStar computer uses this account to search and install songs.',
              style: TextStyle(color: roomMuted),
            ),
            RoomNotice(
              _working ? 'Contacting UltraStar España…' : _message,
              busy: _working,
            ),
            const SizedBox(height: 8),
            if (_storageError)
              const Text(
                'Could not access the credentials saved on this device.',
              ),
            if (_signedIn && _state != 'unavailable')
              FilledButton.tonal(
                onPressed: _working ? null : () => _run('sign_out'),
                child: const Text('Sign out'),
              )
            else if (_state != 'unavailable')
              Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFormField(
                      controller: _username,
                      enabled:
                          !_loadingCredentials &&
                          (!_working || _action == 'status'),
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(labelText: 'Username'),
                      validator: (value) => (value ?? '').trim().isEmpty
                          ? 'Enter your username.'
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _password,
                      enabled:
                          !_loadingCredentials &&
                          (!_working || _action == 'status'),
                      obscureText: true,
                      enableIMEPersonalizedLearning: false,
                      enableSuggestions: false,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'Password'),
                      validator: (value) =>
                          (value ?? '').isEmpty ? 'Enter your password.' : null,
                      onFieldSubmitted: (_) => _signIn(),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _working || _loadingCredentials
                          ? null
                          : _signIn,
                      child: const Text('Sign in'),
                    ),
                  ],
                ),
              ),
            if (_state != 'unavailable')
              TextButton(
                onPressed: _working ? null : () => _run('status'),
                child: const Text('Check account status'),
              ),
            if (_hasSavedCredentials)
              TextButton(
                onPressed: _working || _loadingCredentials
                    ? null
                    : _forgetCredentials,
                child: const Text('Forget saved credentials'),
              ),
          ],
        ),
      ),
    ),
  );
}
