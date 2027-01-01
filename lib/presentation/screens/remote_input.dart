import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/screens/pro_membership.dart';
import 'package:xplayer/presentation/widgets/bg_wrapper.dart';
import 'package:xplayer/services/remote/remote_protocol.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer_storekit/xplayer_storekit.dart';

import '../../providers/remote_provider.dart';

class RemoteInputScreen extends StatefulWidget {
  const RemoteInputScreen({super.key});

  @override
  State<RemoteInputScreen> createState() => _RemoteInputScreenState();
}

class _RemoteInputScreenState extends State<RemoteInputScreen> {
  final TextEditingController _controller = TextEditingController();
  VoidCallback? _controllerListener;
  Timer? _debounce;
  RemoteProvider? _remoteProvider;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _remoteProvider = context.read<RemoteProvider>();
      _remoteProvider!.startDiscovery();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _remoteProvider ??= context.read<RemoteProvider>();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    if (_controllerListener != null) {
      _controller.removeListener(_controllerListener!);
    }
    _controller.dispose();
    _remoteProvider?.stopDiscovery();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final store = context.watch<ProMembership>();
    final unlocked = store.canUseLanPro;

    return BgWrapper(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: Text(
            l10n.remoteInput,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          backgroundColor: Colors.transparent,
          elevation: 0,
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 12,
                bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
              ),
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: AppTokens.surfaceGlass,
                  borderRadius: BorderRadius.circular(AppDimens.radiusXl),
                  border: Border.all(color: AppTokens.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Consumer<RemoteProvider>(
                      builder: (context, rp, _) {
                        final selected = rp.devices
                            .where((d) => d == rp.current)
                            .firstOrNull;
                        return Row(
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<RemoteDeviceInfo>(
                                key: ValueKey(selected?.id),
                                initialValue: selected,
                                items: rp.devices
                                    .map(
                                      (d) => DropdownMenuItem<RemoteDeviceInfo>(
                                        value: d,
                                        child: Text(
                                          '${d.name} (${d.host})',
                                          style: const TextStyle(
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (v) async {
                                  if (v != null) await rp.connect(v);
                                },
                                dropdownColor: AppTokens.surfacePanel,
                                decoration: InputDecoration(
                                  labelText: l10n.selectTv,
                                  labelStyle: const TextStyle(
                                    color: Colors.white70,
                                  ),
                                  filled: true,
                                  fillColor: Colors.white.withValues(
                                    alpha: 0.05,
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(
                                      color: AppTokens.borderSubtle,
                                    ),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide(
                                      color: AppTokens.brand,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              onPressed: () => rp.startDiscovery(),
                              icon: const Icon(
                                Icons.refresh_rounded,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _controller,
                      decoration: InputDecoration(
                        labelText: l10n.inputPlaceholder,
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.05),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: AppTokens.borderSubtle,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: AppTokens.borderSubtle,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: AppTokens.brand),
                        ),
                        labelStyle: const TextStyle(color: Colors.white70),
                      ),
                      style: const TextStyle(color: Colors.white),
                      minLines: 1,
                      maxLines: 4,
                    ),
                    const SizedBox(height: 14),
                    Consumer<RemoteProvider>(
                      builder: (context, rp, _) {
                        return Row(
                          children: [
                            XTextButton(
                              type: XTextButtonType.primary,
                              size: XTextButtonSize.flexible,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                              ),
                              onPressed: rp.isConnected
                                  ? () async {
                                      final text = _controller.text.trim();
                                      if (text.isEmpty) return;
                                      if (!await ensureLanProAccess(context) ||
                                          !mounted) {
                                        return;
                                      }
                                      final ok = await rp.sendText(text);
                                      if (ok && _controllerListener == null) {
                                        _controllerListener = () {
                                          _debounce?.cancel();
                                          _debounce = Timer(
                                            const Duration(milliseconds: 120),
                                            () {
                                              if (mounted &&
                                                  context
                                                      .read<ProMembership>()
                                                      .canUseLanPro &&
                                                  context
                                                      .read<RemoteProvider>()
                                                      .isConnected) {
                                                context
                                                    .read<RemoteProvider>()
                                                    .sendText(_controller.text);
                                              }
                                            },
                                          );
                                        };
                                        _controller.addListener(
                                          _controllerListener!,
                                        );
                                      }
                                    }
                                  : null,
                              text: l10n.send,
                            ),
                            if (!unlocked) ...[
                              const SizedBox(width: 10),
                              InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () => ensureLanProAccess(context),
                                child: buildProPill(),
                              ),
                            ],
                            const SizedBox(width: 12),
                            if (rp.isConnected && rp.current != null)
                              Expanded(
                                child: Text(
                                  l10n.connectedTo(
                                    rp.current!.name,
                                    rp.current!.host,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
