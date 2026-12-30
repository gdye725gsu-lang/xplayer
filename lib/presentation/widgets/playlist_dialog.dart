import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/data/models/playlist_model.dart';
import 'package:xplayer/data/repositories/playlist_repository.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/utils/toast.dart';

typedef OnSuccessCallback = void Function(Playlist playlist);

class PlaylistDialog extends StatefulWidget {
  final Playlist? initialPlaylist;
  final bool isNew;
  final OnSuccessCallback? onSuccess;

  const PlaylistDialog({
    super.key,
    this.initialPlaylist,
    this.isNew = false,
    this.onSuccess,
  });

  @override
  State<PlaylistDialog> createState() => _PlaylistDialogState();
}

class _PlaylistDialogState extends State<PlaylistDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;

  late final FocusNode _nameFocus;
  late final FocusNode _urlFocus;
  late final FocusNode _cancelFocus;
  late final FocusNode _okFocus;
  late final FocusNode _listenerFocus;
  late final FocusNode _pickFocus;

  final _nameOrder = const NumericFocusOrder(1.0);
  final _urlOrder = const NumericFocusOrder(2.0);
  final _pickOrder = const NumericFocusOrder(2.5);
  final _cancelOrder = const NumericFocusOrder(3.0);
  final _okOrder = const NumericFocusOrder(4.0);

  final PlaylistRepository _repository = PlaylistRepository();
  final List<String> _stagedLocalPaths = [];
  String? _committedLocalUri;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _nameController =
        TextEditingController(text: widget.initialPlaylist?.name ?? '');
    _urlController =
        TextEditingController(text: widget.initialPlaylist?.url ?? '');

    _nameFocus = FocusNode();
    _urlFocus = FocusNode();
    _cancelFocus = FocusNode();
    _okFocus = FocusNode();
    _listenerFocus = FocusNode();
    _pickFocus = FocusNode();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _listenerFocus.requestFocus();
        _nameFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _cleanupUncommittedLocalFiles();
    _nameController.dispose();
    _urlController.dispose();
    _nameFocus.dispose();
    _urlFocus.dispose();
    _cancelFocus.dispose();
    _okFocus.dispose();
    _listenerFocus.dispose();
    _pickFocus.dispose();
    super.dispose();
  }

  void _cleanupUncommittedLocalFiles() {
    String? committedPath;
    if (_committedLocalUri != null &&
        _committedLocalUri!.startsWith('file://')) {
      try {
        committedPath = Uri.parse(_committedLocalUri!).toFilePath();
      } catch (_) {}
    }
    for (final path in _stagedLocalPaths) {
      if (path == committedPath) continue;
      try {
        final f = File(path);
        if (f.existsSync()) {
          f.deleteSync();
        }
      } catch (_) {}
    }
    _stagedLocalPaths.clear();
  }

  Future<Playlist> _addPlaylist(String name, String url, String? epgUrl) async {
    final newPlaylist = Playlist(name: name, url: url, epgUrl: epgUrl);
    return _repository.insertPlaylist(newPlaylist);
  }

  Future<Playlist> _updatePlaylist(Playlist playlist) async {
    await _repository.updatePlaylist(playlist);
    return playlist;
  }

  void _handleKey(RawKeyEvent event) {
    if (event is! RawKeyDownEvent) return;
    final key = event.logicalKey;
    final primary = FocusManager.instance.primaryFocus;

    if (key == LogicalKeyboardKey.arrowDown) {
      if (primary == _nameFocus) {
        _urlFocus.requestFocus();
      } else if (primary == _urlFocus) {
        _pickFocus.requestFocus();
      } else if (primary == _cancelFocus) {
        _okFocus.requestFocus();
      } else if (primary == _pickFocus) {
        _cancelFocus.requestFocus();
      }
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (primary == _okFocus) {
        _cancelFocus.requestFocus();
      } else if (primary == _cancelFocus) {
        _pickFocus.requestFocus();
      } else if (primary == _urlFocus) {
        _nameFocus.requestFocus();
      } else if (primary == _pickFocus) {
        _urlFocus.requestFocus();
      }
    } else if (!event.repeat &&
        (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.select)) {
      // _okFocus 与 _cancelFocus 已由 XTextButton 自身响应回车/OK 键,此处不再重复触发,
      // 防止双击提交写入两条播放列表或连续 pop 两次路由。
      if (_pickFocus.hasFocus) {
        _pickLocalM3u();
      }
    }
  }

  Future<void> _onSubmit() async {
    if (_isSubmitting) return;
    final trimmedName = _nameController.text.trim();
    final trimmedUrl = _urlController.text.trim();

    if (trimmedName.isEmpty || trimmedUrl.isEmpty) {
      showToast(AppLocalizations.of(context)!.nameAndUrlOrFileRequired);
      return;
    }

    final preserveEpg = (widget.isNew ||
            trimmedUrl == widget.initialPlaylist?.url)
        ? widget.initialPlaylist?.epgUrl
        : null;
    final newPlaylist = Playlist(
      id: widget.initialPlaylist?.id,
      name: trimmedName,
      url: trimmedUrl,
      epgUrl: preserveEpg,
      createdAt: widget.initialPlaylist?.createdAt,
    );

    _isSubmitting = true;
    try {
      // 重名校验:不允许与已有播放列表同名(编辑时排除自己)
      final existing = await _repository.getAllPlaylists();
      if (!mounted) return;
      final dup = existing.any(
        (p) =>
            p.name.trim() == newPlaylist.name &&
            (widget.isNew || p.id != widget.initialPlaylist?.id),
      );
      if (dup) {
        showToast(AppLocalizations.of(context)!.playlistNameExists);
        return;
      }

      final Playlist playlist;
      if (widget.isNew) {
        playlist = await _addPlaylist(
          newPlaylist.name,
          newPlaylist.url,
          newPlaylist.epgUrl,
        );
      } else {
        playlist = await _updatePlaylist(newPlaylist);
      }
      _committedLocalUri = playlist.url;
      if (!mounted) return;
      final mediaProvider = Provider.of<MediaProvider?>(context, listen: false);
      mediaProvider?.configRevision.value++;
      Navigator.of(context).pop();
      widget.onSuccess?.call(playlist);
    } catch (e) {
      if (mounted) {
        showToast(e.toString());
      }
    } finally {
      _isSubmitting = false;
    }
  }

  Future<void> _pickLocalM3u() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['m3u', 'm3u8'],
      );
      if (!mounted || result == null || result.files.isEmpty) return;

      final picked = result.files.single;
      final filePath = picked.path;

      // 将文件复制到应用文档目录，保证长期可访问
      final docs = await getApplicationDocumentsDirectory();
      final targetDir = Directory(p.join(docs.path, 'm3u'));
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }
      final originalName = p.basename(
        filePath ?? (picked.name.isNotEmpty ? picked.name : 'playlist.m3u'),
      );
      final baseName = p.basenameWithoutExtension(originalName).isEmpty
          ? 'playlist'
          : p.basenameWithoutExtension(originalName);
      final ext = p.extension(originalName).isEmpty
          ? '.m3u'
          : p.extension(originalName);
      final ts = DateTime.now().millisecondsSinceEpoch;
      final safeName = '${baseName}_$ts$ext';
      final targetPath = p.join(targetDir.path, safeName);
      if (filePath != null) {
        final sourceFile = File(filePath);
        await sourceFile.copy(targetPath);
      } else if (picked.bytes != null) {
        final out = File(targetPath);
        await out.writeAsBytes(picked.bytes!);
      } else {
        throw Exception('No readable content from picker.');
      }
      _stagedLocalPaths.add(targetPath);

      if (!mounted) return;
      final fileUri = Uri.file(targetPath).toString();
      setState(() {
        _urlController.text = fileUri;
      });
    } catch (e) {
      if (!mounted) return;
      showToast('${AppLocalizations.of(context)!.loadingFailed}: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return RawKeyboardListener(
      focusNode: _listenerFocus,
      onKey: _handleKey,
      child: AlertDialog(
        title: Text(
          widget.isNew
              ? AppLocalizations.of(context)!.addPlaylist
              : AppLocalizations.of(context)!.editPlaylist,
          style: const TextStyle(color: Colors.white),
        ),
        backgroundColor: const Color.fromRGBO(34, 34, 34, 1),
        content: FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FocusTraversalOrder(
                order: _nameOrder,
                child: Focus(
                  onKey: (node, event) {
                    if (event is RawKeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.arrowDown) {
                      _urlFocus.requestFocus();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: TextField(
                    focusNode: _nameFocus,
                    decoration: InputDecoration(
                      labelText: AppLocalizations.of(context)!.name,
                      labelStyle: const TextStyle(color: Colors.white),
                    ),
                    controller: _nameController,
                    autofocus: true,
                    cursorColor: Colors.white,
                    style: const TextStyle(color: Colors.white),
                    textInputAction: TextInputAction.next,
                    onEditingComplete: () => _urlFocus.requestFocus(),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              FocusTraversalOrder(
                order: _urlOrder,
                child: Focus(
                  onKey: (node, event) {
                    if (event is RawKeyDownEvent) {
                      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                        _pickFocus.requestFocus();
                        return KeyEventResult.handled;
                      } else if (event.logicalKey ==
                          LogicalKeyboardKey.arrowUp) {
                        _nameFocus.requestFocus();
                        return KeyEventResult.handled;
                      }
                    }
                    return KeyEventResult.ignored;
                  },
                  child: TextField(
                    focusNode: _urlFocus,
                    decoration: InputDecoration(
                      labelText: AppLocalizations.of(context)!.url,
                      labelStyle: const TextStyle(color: Colors.white),
                    ),
                    controller: _urlController,
                    style: const TextStyle(color: Colors.white),
                    textInputAction: TextInputAction.done,
                    onEditingComplete: () => _cancelFocus.requestFocus(),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              FocusTraversalOrder(
                order: _pickOrder,
                child: Focus(
                  focusNode: _pickFocus,
                  onFocusChange: (_) => setState(() {}),
                  onKey: (node, event) {
                    if (event is RawKeyDownEvent) {
                      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                        _cancelFocus.requestFocus();
                        return KeyEventResult.handled;
                      } else if (event.logicalKey ==
                          LogicalKeyboardKey.arrowUp) {
                        _urlFocus.requestFocus();
                        return KeyEventResult.handled;
                      }
                    }
                    return KeyEventResult.ignored;
                  },
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Builder(
                      builder: (context) {
                        final bool isFocused = _pickFocus.hasFocus;
                        return TextButton.icon(
                          onPressed: _pickLocalM3u,
                          icon: Icon(
                            Icons.folder_open,
                            color: isFocused ? Colors.white : Colors.white70,
                          ),
                          label: Text(
                            AppLocalizations.of(context)!.pickLocalM3u,
                            style: TextStyle(
                              color: isFocused ? Colors.white : Colors.white70,
                              fontWeight:
                                  isFocused ? FontWeight.w600 : FontWeight.w400,
                            ),
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor:
                                isFocused ? Colors.white : Colors.white70,
                            backgroundColor: isFocused
                                ? Colors.white.withOpacity(0.12)
                                : Colors.transparent,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16.0,
                              vertical: 8.0,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          FocusTraversalOrder(
            order: _cancelOrder,
            child: XTextButton(
              focusNode: _cancelFocus,
              text: AppLocalizations.of(context)!.cancel,
              onArrowUp: () => _pickFocus.requestFocus(),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
          FocusTraversalOrder(
            order: _okOrder,
            child: XTextButton(
              focusNode: _okFocus,
              text: widget.isNew
                  ? AppLocalizations.of(context)!.add
                  : AppLocalizations.of(context)!.save,
              type: XTextButtonType.primary,
              onPressed: _onSubmit,
            ),
          ),
        ],
      ),
    );
  }
}
