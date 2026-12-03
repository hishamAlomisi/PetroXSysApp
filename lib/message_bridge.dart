import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// UI control only. The native service receives new work through SignalR.
class MessageBridge {
  static const channel = MethodChannel('petrox/messages');
  static const whatsapp = MethodChannel('com.messageapp/local_whatsapp');
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic>? values,
  ]) async {
    if (!supported) return {};
    final value = await channel.invokeMethod<dynamic>(method, values);
    return value is Map ? Map<String, dynamic>.from(value) : {};
  }

  static Future<void>? _sessionOperation;

  static Future<void> _forSession(Future<void> Function() action) {
    if (!supported) return Future<void>.value();
    final previous = _sessionOperation;
    final next = () async {
      if (previous != null) await previous;
      try {
        await action();
      } on PlatformException {
        // The settings page exposes native errors and recovery controls.
      } on MissingPluginException {
        // Desktop/widget test builds have no Android service.
      }
    }();
    _sessionOperation = next;
    return next.whenComplete(() {
      if (identical(_sessionOperation, next)) _sessionOperation = null;
    });
  }

  static Future<void> disconnectForSession() => _forSession(() async {
    await call('stop');
    await call('disconnect');
  });

  static Future<void> resumeForSession(String apiUrl, String userId) =>
      _forSession(() async {
        final status = await call('status');
        final settings = Map<String, dynamic>.from(
          status['settings'] as Map? ?? {},
        );
        if (status['configured'] != true) return;
        if (settings['apiUrl'] != apiUrl ||
            settings['userId'].toString() != userId ||
            userId.isEmpty) {
          await call('stop');
          await call('disconnect');
        } else if (settings['autoStart'] == true && status['running'] != true) {
          await call('start');
        }
      });
}

class LocalWhatsAppClient {
  LocalWhatsAppClient({http.Client? transport})
    : _http = transport ?? http.Client();
  final http.Client _http;
  Uri? _endpoint;
  String? _token;

  Future<void> ensureStarted({bool resume = false}) async {
    final result = await MessageBridge.whatsapp
        .invokeMapMethod<String, dynamic>('ensureStarted', {'resume': resume});
    final endpoint = Uri.tryParse(result?['url']?.toString() ?? '');
    final token = result?['token']?.toString() ?? '';
    if (endpoint == null ||
        endpoint.scheme != 'http' ||
        endpoint.host != '127.0.0.1' ||
        token.isEmpty) {
      throw const FormatException('تعذر تشغيل اتصال واتساب على الهاتف.');
    }
    _endpoint = endpoint;
    _token = token;
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    if (_endpoint == null) await ensureStarted();
    final uri = _endpoint!.resolve(path);
    final response = await _http
        .send(
          http.Request(method, uri)
            ..followRedirects = false
            ..headers.addAll({
              'Authorization': 'Bearer $_token',
              'Content-Type': 'application/json; charset=utf-8',
            })
            ..body = body == null ? '' : jsonEncode(body),
        )
        .timeout(const Duration(seconds: 45));
    final raw = await response.stream.bytesToString().timeout(
      const Duration(seconds: 45),
    );
    final value = jsonDecode(raw);
    final result = value is Map
        ? Map<String, dynamic>.from(value)
        : <String, dynamic>{};
    if (response.statusCode >= 300) {
      final error = result['error'];
      throw FormatException(
        error is Map
            ? error['message']?.toString() ?? 'تعذر إكمال طلب واتساب.'
            : result['message']?.toString() ?? 'تعذر إكمال طلب واتساب.',
      );
    }
    return result;
  }

  void dispose() => _http.close();
}
