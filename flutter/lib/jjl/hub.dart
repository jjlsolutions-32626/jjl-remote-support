// Talks to the JJL Support Hub.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'secret_store.dart';

/// Test address on JJL's private network. Must become an https address before
/// this goes to clients.
const kHubUrl = 'http://100.122.128.72:8790';

/// A failure always carries a message, so it is never mistaken for success.
class HubResult {
  final Map<String, dynamic>? value;
  final int status;
  final String error;
  const HubResult.ok(Map<String, dynamic> this.value)
      : status = 200,
        error = '';
  const HubResult.failed(this.error, {this.status = 0}) : value = null;
  bool get ok => value != null;
}

class Hub {
  final SecretStore store;
  final http.Client client;
  final String url;
  Hub({SecretStore? store, http.Client? client, this.url = kHubUrl})
      : store = store ?? SecretStore(),
        client = client ?? http.Client();

  String? get clientName => store.load()?['client'];

  Future<HubResult> enroll(String code) async {
    final r = await _post('/api/enroll', {'code': code, 'hostname': Platform.localHostname}, null);
    if (!r.ok) return r;
    try {
      store.save({'token': '${r.value!['token']}', 'client': '${r.value!['client']}'});
    } catch (_) {
      return const HubResult.failed("This PC couldn't store its setup securely.");
    }
    return r;
  }

  Future<HubResult> call(String route, Map<String, dynamic> body) async {
    final token = store.load()?['token'];
    if (token == null) {
      return const HubResult.failed('This PC is not set up with JJL support.', status: 401);
    }
    return _post(route, body, token);
  }

  Future<HubResult> _post(String route, Map<String, dynamic> body, String? token) async {
    try {
      final res = await client
          .post(Uri.parse(url + route),
              headers: {
                'Content-Type': 'application/json',
                if (token != null) 'Authorization': 'Bearer $token',
              },
              body: utf8.encode(jsonEncode(body)))
          .timeout(const Duration(seconds: 100));
      dynamic data;
      try {
        data = jsonDecode(utf8.decode(res.bodyBytes));
      } catch (_) {}
      if (res.statusCode < 300 && data is Map<String, dynamic>) return HubResult.ok(data);
      final detail = data is Map ? data['detail'] : null;
      return HubResult.failed(
          detail is String ? detail : 'JJL support sent an unexpected reply.',
          status: res.statusCode);
    } catch (_) {
      return const HubResult.failed("Couldn't reach JJL support. Check your internet connection.");
    }
  }
}
