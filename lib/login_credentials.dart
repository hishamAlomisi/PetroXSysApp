import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class LoginCredentials {
  const LoginCredentials({
    required this.apiUrl,
    required this.userName,
    required this.password,
  });
  final String apiUrl, userName, password;
}

abstract class LoginCredentialStore {
  bool get supported;
  Future<LoginCredentials?> read();
  Future<void> write(LoginCredentials credentials);
  Future<void> clear();
}

/// Passwords stay in Android Keystore-encrypted storage, outside Flutter prefs.
class AndroidLoginCredentialStore implements LoginCredentialStore {
  static const channel = MethodChannel('petrox/login_credentials');
  @override
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<LoginCredentials?> read() async {
    if (!supported) return null;
    final data = await channel.invokeMapMethod<String, dynamic>('read');
    if (data == null) return null;
    return LoginCredentials(
      apiUrl: data['apiUrl'] as String,
      userName: data['userName'] as String,
      password: data['password'] as String,
    );
  }

  @override
  Future<void> write(LoginCredentials credentials) =>
      channel.invokeMethod('write', {
        'apiUrl': credentials.apiUrl,
        'userName': credentials.userName,
        'password': credentials.password,
      });

  @override
  Future<void> clear() async {
    if (supported) await channel.invokeMethod<void>('clear');
  }
}
