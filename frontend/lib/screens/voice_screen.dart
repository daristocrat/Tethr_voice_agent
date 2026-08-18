import 'package:flutter/material.dart';

import '../theme.dart';
import '../widgets/glow_orb.dart';
import '../widgets/waveform.dart';

enum VoiceState { listening, speaking }

/// Voice mode — design screens 1a (listening) and 1b (speaking).
///
/// UI-complete; audio capture and the OpenAI Realtime session are not wired
/// up yet (backend voice endpoint is still a stub). Tapping the orb toggles
/// between the two states so both can be previewed.
class VoiceScreen extends StatefulWidget {
  const VoiceScreen({super.key});

  @override
  State<VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<VoiceScreen> {
  VoiceState _state = VoiceState.listening;
  bool _muted = false;

  bool get _listening => _state == VoiceState.listening;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -.55),
            radius: 1.2,
            colors: _listening
                ? const [Color(0xFF3A1A0D), Color(0xFF1A100B), Color(0xFF0B0807)]
                : const [Color(0xFF45200F), Color(0xFF1C110B), Color(0xFF0B0807)],
            stops: const [0, .47, 1],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              _header(context),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    GestureDetector(
                      onTap: () => setState(() => _state =
                          _listening ? VoiceState.speaking : VoiceState.listening),
                      child: GlowOrb(
                        size: _listening ? 196 : 170,
                        fastPulse: !_listening,
                        overlay: _listening
                            ? null
                            : Waveform(
                                colors: List.filled(5, Colors.white),
                                barWidth: 4,
                                height: 38,
                                period: const Duration(milliseconds: 700),
                                heights: const [20, 34, 24, 38, 22],
                              ),
                      ),
                    ),
                    const SizedBox(height: 28),
                    Text(
                      _listening ? 'LISTENING' : 'TETHR IS SPEAKING',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 2.4,
                        color: TethrColors.accent,
                      ),
                    ),
                  ],
                ),
              ),
              _transcriptCard(),
              if (_listening) ...[
                const SizedBox(height: 16),
                Waveform(
                  colors: const [
                    TethrColors.orbMid,
                    Color(0xFFFF8A4A),
                    TethrColors.brandRed,
                    TethrColors.orbMid,
                    Color(0xFFFFB07A),
                    TethrColors.orbMid,
                    TethrColors.brandRed,
                    Color(0xFFFF8A4A),
                    TethrColors.orbMid,
                  ],
                  height: 26,
                ),
              ],
              _controls(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: TethrColors.surface(.06),
                border: Border.all(color: TethrColors.border()),
              ),
              child: const Icon(Icons.chevron_left,
                  size: 20, color: TethrColors.textPrimary),
            ),
          ),
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: TethrColors.brandGradient,
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFFFF5A28).withValues(alpha: .7),
                      blurRadius: 10,
                      spreadRadius: 1,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Text('TETHR',
                  style: TextStyle(
                      fontWeight: FontWeight.w300,
                      fontSize: 14,
                      color: TethrColors.textPrimary,
                      letterSpacing: 4)),
            ],
          ),
          Container(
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
          ),
        ],
      ),
    );
  }

  Widget _transcriptCard() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 18),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [TethrColors.surface(.06), TethrColors.surface(.015)],
        ),
        border: Border.all(color: TethrColors.orangeBorder()),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_listening) ...[
            const Text('LIVE TRANSCRIPT',
                style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.4,
                    color: TethrColors.textHint)),
            const SizedBox(height: 8),
          ],
          Text(
            _listening
                ? '"Waiting for you to speak — voice sessions are coming soon…"'
                : '"Voice replies will appear here once voice sessions are live."',
            style: const TextStyle(
                fontSize: 15, height: 1.5, color: TethrColors.textBody),
          ),
        ],
      ),
    );
  }

  Widget _controls() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 20, 0, 30),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _sideButton(
            icon: Icon(_muted ? Icons.mic_off : Icons.mic,
                size: 22, color: TethrColors.textBody),
            onTap: () => setState(() => _muted = !_muted),
          ),
          const SizedBox(width: 26),
          GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            child: Container(
              width: 74,
              height: 74,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                gradient: TethrColors.brandGradient,
                boxShadow: [
                  BoxShadow(
                    color: TethrColors.brandRed.withValues(alpha: .6),
                    blurRadius: 30,
                    offset: const Offset(0, 14),
                    spreadRadius: -6,
                  ),
                ],
              ),
              child: const Icon(Icons.stop_rounded, size: 30, color: Colors.white),
            ),
          ),
          const SizedBox(width: 26),
          _sideButton(
            icon: const Icon(Icons.chat_bubble_outline,
                size: 20, color: TethrColors.textBody),
            onTap: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }

  Widget _sideButton({required Widget icon, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: TethrColors.surface(.06),
          border: Border.all(color: TethrColors.border(.09)),
        ),
        child: icon,
      ),
    );
  }
}
