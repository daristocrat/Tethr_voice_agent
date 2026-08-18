import 'package:flutter/material.dart';

import '../services/api.dart';
import '../theme.dart';
import '../widgets/typing_dots.dart';
import 'voice_screen.dart';

/// Text chat — design screen 1c: dark assistant bubbles, orange-gradient
/// user replies, typing dots, composer with mic + send.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _api = TethrApi();
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  final List<ChatMessage> _messages = [];
  bool _sending = false;
  bool _loadingHistory = true;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    try {
      final history = await _api.getConversation();
      if (!mounted) return;
      setState(() {
        _messages.addAll(history);
        _loadingHistory = false;
      });
      _jumpToEnd();
    } catch (_) {
      if (mounted) setState(() => _loadingHistory = false);
    }
  }

  void _jumpToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sending) return;
    _controller.clear();
    setState(() {
      _messages.add(ChatMessage(role: 'user', content: text));
      _sending = true;
    });
    _jumpToEnd();
    try {
      final reply = await _api.sendMessage(text);
      if (!mounted) return;
      setState(() => _messages.add(ChatMessage(role: 'assistant', content: reply)));
    } catch (e) {
      if (!mounted) return;
      setState(() => _messages.add(ChatMessage(
          role: 'assistant',
          content: "Hmm, I couldn't reach the server just now — mind trying again?")));
    } finally {
      if (mounted) setState(() => _sending = false);
      _jumpToEnd();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          _header(context),
          Expanded(
            child: _loadingHistory
                ? const Center(
                    child: CircularProgressIndicator(color: TethrColors.brandOrange))
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                    itemCount: _messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i == _messages.length) return _typingBubble();
                      return _bubble(_messages[i]);
                    },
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
          18, MediaQuery.of(context).padding.top + 8, 18, 14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [TethrColors.headerTop, TethrColors.headerBottom],
        ),
        border: Border(bottom: BorderSide(color: TethrColors.border(.06))),
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            child: const Icon(Icons.chevron_left,
                color: TethrColors.textPrimary, size: 26),
          ),
          const SizedBox(width: 8),
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              gradient: const RadialGradient(
                center: Alignment(-.32, -.4),
                colors: [
                  TethrColors.orbLight,
                  TethrColors.orbMid,
                  TethrColors.orbDeep,
                ],
                stops: [0, .5, 1],
              ),
              boxShadow: [
                BoxShadow(
                  color: TethrColors.orbDeep.withValues(alpha: .6),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                  spreadRadius: -3,
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Tethr',
                    style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                        color: TethrColors.textPrimary,
                        letterSpacing: .3)),
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                          shape: BoxShape.circle, color: TethrColors.orbMid),
                    ),
                    const SizedBox(width: 5),
                    const Text('Knows your profile · online',
                        style: TextStyle(
                            fontSize: 11.5,
                            color: TethrColors.accent,
                            fontWeight: FontWeight.w500)),
                  ],
                ),
              ],
            ),
          ),
          _avatar(),
        ],
      ),
    );
  }

  Widget _avatar() {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF4A3A34), Color(0xFF241B18)],
        ),
        border: Border.all(color: TethrColors.border()),
      ),
    );
  }

  Widget _bubble(ChatMessage m) {
    final isUser = m.isUser;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * .82),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        decoration: BoxDecoration(
          gradient: isUser
              ? TethrColors.brandGradient
              : LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    TethrColors.surface(.07),
                    TethrColors.surface(.02),
                  ],
                ),
          border: isUser ? null : Border.all(color: TethrColors.border(.07)),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(20),
            topRight: const Radius.circular(20),
            bottomLeft: Radius.circular(isUser ? 20 : 6),
            bottomRight: Radius.circular(isUser ? 6 : 20),
          ),
        ),
        child: Text(
          m.content,
          style: TextStyle(
            fontSize: 14.5,
            height: 1.45,
            color: isUser ? Colors.white : TethrColors.textBody,
          ),
        ),
      ),
    );
  }

  Widget _typingBubble() {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [TethrColors.surface(.07), TethrColors.surface(.02)],
          ),
          border: Border.all(color: TethrColors.border(.07)),
          borderRadius: BorderRadius.circular(20),
        ),
        child: const TypingDots(),
      ),
    );
  }

  Widget _composer() {
    return Container(
      padding: EdgeInsets.fromLTRB(
          14, 10, 14, MediaQuery.of(context).padding.bottom + 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [TethrColors.headerTop, TethrColors.headerBottom],
        ),
        border: Border(top: BorderSide(color: TethrColors.border(.06))),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 7, 8, 7),
        decoration: BoxDecoration(
          color: TethrColors.surface(.05),
          border: Border.all(color: TethrColors.border()),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                style: const TextStyle(
                    fontSize: 14.5, color: TethrColors.textBody),
                decoration: const InputDecoration(
                  hintText: 'Message Tethr…',
                  hintStyle:
                      TextStyle(fontSize: 14.5, color: TethrColors.textHint),
                  border: InputBorder.none,
                  isDense: true,
                ),
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
              ),
            ),
            const SizedBox(width: 10),
            GestureDetector(
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const VoiceScreen())),
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: TethrColors.surface(.06),
                  border: Border.all(color: TethrColors.border(.1)),
                ),
                child: const Icon(Icons.mic,
                    size: 18, color: TethrColors.textBody),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: _send,
              child: Container(
                width: 40,
                height: 40,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: TethrColors.brandGradient,
                ),
                child:
                    const Icon(Icons.arrow_upward, size: 18, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
