import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

class ChatMessage {
  final String role;
  final String content;
  final String type;
  final DateTime? createdAt;

  ChatMessage({
    required this.role,
    required this.content,
    this.type = 'chat',
    this.createdAt,
  });

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        role: json['role'] as String,
        content: json['content'] as String,
        type: (json['type'] as String?) ?? 'chat',
        createdAt: json['created_at'] != null
            ? DateTime.tryParse(json['created_at'] as String)
            : null,
      );

  bool get isUser => role == 'user';
}

class TethrApi {
  final String baseUrl;
  final String userId;

  TethrApi({String? baseUrl, String? userId})
      : baseUrl = baseUrl ?? AppConfig.apiBaseUrl,
        userId = userId ?? AppConfig.devUserId;

  Future<String> sendMessage(String message) async {
    final res = await http.post(
      Uri.parse('$baseUrl/chat'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'user_id': userId, 'message': message}),
    );
    if (res.statusCode != 200) {
      throw Exception('Chat failed (${res.statusCode}): ${res.body}');
    }
    return (jsonDecode(res.body) as Map<String, dynamic>)['reply'] as String;
  }

  Future<List<ChatMessage>> getConversation({int limit = 50}) async {
    final res =
        await http.get(Uri.parse('$baseUrl/conversation/$userId?limit=$limit'));
    if (res.statusCode != 200) {
      throw Exception('History failed (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['messages'] as List)
        .map((m) => ChatMessage.fromJson(m as Map<String, dynamic>))
        .toList();
  }
}
