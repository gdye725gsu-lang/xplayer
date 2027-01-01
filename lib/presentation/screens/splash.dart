import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/screens/home.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer_storekit/xplayer_storekit.dart';

class SplashScreen extends StatefulWidget {
  final Duration loadingIndicatorDelay;

  const SplashScreen({
    super.key,
    this.loadingIndicatorDelay = const Duration(seconds: 5),
  });

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  Timer? _loadingDelayTimer;
  bool _showDelayedLoader = false;

  @override
  void initState() {
    super.initState();
    _loadingDelayTimer = Timer(widget.loadingIndicatorDelay, () {
      if (mounted) {
        setState(() => _showDelayedLoader = true);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _initializeAndNavigate(),
    );
  }

  @override
  void dispose() {
    _loadingDelayTimer?.cancel();
    super.dispose();
  }

  Future<void> _initializeAndNavigate() async {
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    final pro = Provider.of<ProMembership>(context, listen: false);

    if (!pro.ready) {
      unawaited(pro.refresh());
    }

    await mediaProvider.initializeApp();
    _loadingDelayTimer?.cancel();

    if (mounted) {
      Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          transitionDuration: const Duration(milliseconds: 180),
          pageBuilder: (context, animation, _) => const HomeScreen(),
          transitionsBuilder: (context, animation, _, child) =>
              FadeTransition(opacity: animation, child: child),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: AppTokens.surfaceCanvas,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTokens.surfaceGlass,
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(color: AppTokens.borderSubtle),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x80000000),
                      blurRadius: 28,
                      offset: Offset(0, 10),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: const Image(
                    width: 140,
                    height: 140,
                    fit: BoxFit.cover,
                    image: AssetImage('assets/images/mini-logo.png'),
                  ),
                ),
              ),
              const SizedBox(height: 22),
              Text(
                localizations.appDescription,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 36),
              SizedBox(
                height: 64,
                child: Consumer<MediaProvider>(
                  builder: (context, mediaProvider, child) {
                    final showSpinner =
                        _showDelayedLoader && mediaProvider.isInitializing;
                    if (!showSpinner) {
                      return const SizedBox.shrink();
                    }
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppTokens.surfaceGlass,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: AppTokens.borderSubtle),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.3,
                              color: AppTokens.brand,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            localizations.loading,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
