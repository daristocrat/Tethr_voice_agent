import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'theme.dart';

void main() {
  runApp(const TethrApp());
}

class TethrApp extends StatelessWidget {
  const TethrApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tethr',
      debugShowCheckedModeBanner: false,
      theme: tethrTheme(),
      home: const HomeScreen(),
    );
  }
}
