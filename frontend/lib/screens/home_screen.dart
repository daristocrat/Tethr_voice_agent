import 'package:flutter/material.dart';

import '../services/api.dart';
import '../theme.dart';
import 'chat_screen.dart';
import 'voice_screen.dart';

/// Home & history — design screen 1d: greeting, chat/voice toggle,
/// past sessions, dual-mode composer.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _Session {
  final String title;
  final String subtitle;
  final String timeLabel;
  final bool isVoice;

  _Session(this.title, this.subtitle, this.timeLabel, this.isVoice);
}

class _HomeScreenState extends State<HomeScreen> {
  final _api = TethrApi();
  bool _voiceMode = false;
  List<_Session> _sessions = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final messages = await _api.getConversation(limit: 100);
      if (!mounted) return;
      setState(() {
        _sessions = _groupIntoSessions(messages);
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Groups the flat message log into sessions using a 30-minute gap rule.
  List<_Session> _groupIntoSessions(List<ChatMessage> messages) {
    if (messages.isEmpty) return [];
    final sessions = <_Session>[];
    var start = 0;
    for (var i = 1; i <= messages.length; i++) {
      final isBreak = i == messages.length ||
          (messages[i].createdAt != null &&
              messages[i - 1].createdAt != null &&
              messages[i]
                      .createdAt!
                      .difference(messages[i - 1].createdAt!)
                      .inMinutes >
                  30);
      if (isBreak) {
        final chunk = messages.sublist(start, i);
        final firstUser = chunk.firstWhere((m) => m.isUser, orElse: () => chunk.first);
        final last = chunk.last;
        sessions.add(_Session(
          _truncate(firstUser.content, 34),
          _truncate(last.content, 48),
          _timeLabel(chunk.last.createdAt),
          chunk.any((m) => m.type == 'voice'),
        ));
        start = i;
      }
    }
    return sessions.reversed.toList();
  }

  String _truncate(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max).trimRight()}…';

  String _timeLabel(DateTime? dt) {
    if (dt == null) return '';
    final now = DateTime.now().toUtc();
    final diff = now.difference(dt.toUtc());
    if (diff.inMinutes < 5) return 'now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays < 7) {
      const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return days[dt.weekday - 1];
    }
    return '${dt.day}/${dt.month}';
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  void _openConversation() {
    Navigator.of(context)
        .push(MaterialPageRoute(
            builder: (_) =>
                _voiceMode ? const VoiceScreen() : const ChatScreen()))
        .then((_) => _load());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          _header(context),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(color: TethrColors.brandOrange))
                : _sessions.isEmpty
                    ? _emptyState()
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                        itemCount: _sessions.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, i) =>
                            _sessionCard(_sessions[i], highlight: i == 0),
                      ),
          ),
          _composer(),
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(
          22, MediaQuery.of(context).padding.top + 16, 22, 8),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [TethrColors.headerTop, TethrColors.headerBottom],
        ),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_greeting().toUpperCase(),
                      style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 2,
                          color: TethrColors.accent)),
                  const SizedBox(height: 2),
                  const Text('Your sessions',
                      style: TextStyle(
                          fontSize: 23,
                          fontWeight: FontWeight.w600,
                          color: TethrColors.textPrimary,
                          letterSpacing: -.3)),
                ],
              ),
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF4A3A34), Color(0xFF241B18)],
                  ),
                  border: Border.all(color: TethrColors.border()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: TethrColors.surface(.05),
              border: Border.all(color: TethrColors.border(.07)),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                _toggleTab('Chat', Icons.chat_bubble_outline, !_voiceMode,
                    () => setState(() => _voiceMode = false)),
                _toggleTab('Voice', Icons.graphic_eq, _voiceMode,
                    () => setState(() => _voiceMode = true)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _toggleTab(
      String label, IconData icon, bool active, VoidCallback onTap) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            gradient: active ? TethrColors.brandGradient : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 15,
                  color: active ? Colors.white : TethrColors.textSecondary),
              const SizedBox(width: 7),
              Text(label,
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                      color:
                          active ? Colors.white : TethrColors.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sessionCard(_Session s, {bool highlight = false}) {
    return GestureDetector(
      onTap: _openConversation,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              TethrColors.surface(highlight ? .06 : .05),
              TethrColors.surface(highlight ? .015 : .01),
            ],
          ),
          border: Border.all(
              color: highlight
                  ? TethrColors.orangeBorder()
                  : TethrColors.border(.07)),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                color: s.isVoice
                    ? const Color(0xFFFF5A28).withValues(alpha: .14)
                    : TethrColors.surface(.05),
                border: Border.all(
                    color: s.isVoice
                        ? const Color(0xFFFF783C).withValues(alpha: .25)
                        : TethrColors.border(.09)),
              ),
              child: Icon(
                s.isVoice ? Icons.graphic_eq : Icons.chat_bubble_outline,
                size: 18,
                color: s.isVoice
                    ? TethrColors.accent
                    : const Color(0xFFCDBFB4),
              ),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14.5,
                          color: TethrColors.textPrimary)),
                  Text(s.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12.5, color: TethrColors.textSecondary)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(s.timeLabel,
                style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: TethrColors.textFaint)),
          ],
        ),
      ),
    );
  }

  Widget _emptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.auto_awesome, size: 40, color: TethrColors.accent),
          const SizedBox(height: 14),
          const Text('No sessions yet',
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                  color: TethrColors.textPrimary)),
          const SizedBox(height: 6),
          Text('Start a chat or voice session below.',
              style: TextStyle(fontSize: 13, color: TethrColors.textSecondary)),
        ],
      ),
    );
  }

  Widget _composer() {
    return Container(
      padding: EdgeInsets.fromLTRB(
          16, 10, 16, MediaQuery.of(context).padding.bottom + 16),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 10, 10, 10),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [TethrColors.surface(.07), TethrColors.surface(.02)],
          ),
          border: Border.all(color: TethrColors.orangeBorder(.16)),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          children: [
            Expanded(
              child: GestureDetector(
                onTap: _openConversation,
                child: const Text('Ask or discover something…',
                    style: TextStyle(
                        fontSize: 14.5, color: TethrColors.textHint)),
              ),
            ),
            GestureDetector(
              onTap: () {
                setState(() => _voiceMode = false);
                _openConversation();
              },
              child: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: TethrColors.surface(.06),
                  border: Border.all(color: TethrColors.border(.1)),
                ),
                child: const Icon(Icons.chat_bubble_outline,
                    size: 17, color: TethrColors.textBody),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () {
                setState(() => _voiceMode = true);
                _openConversation();
              },
              child: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: TethrColors.brandGradient,
                  boxShadow: [
                    BoxShadow(
                      color: TethrColors.brandRed.withValues(alpha: .6),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                      spreadRadius: -4,
                    ),
                  ],
                ),
                child: const Icon(Icons.mic, size: 18, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
