import 'dart:io' show File;
import 'cover_store.dart';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
import 'player_bar.dart' show playerHandlerRef;

/// 播放队列抽屉：展示当前队列，点播、删除。
/// 从播放页右下角按钮拉起（showModalBottomSheet）。
class QueueSheet extends StatelessWidget {
  const QueueSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    return ValueListenableBuilder<int>(
      valueListenable: handler.queueVersion,
      builder: (context, _, __) {
        final queue = handler.songQueue;
        final curId = (handler.index >= 0 && handler.index < queue.length)
            ? queue[handler.index].id
            : null;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    Text('当前播放（${queue.length}首）',
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15)),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: queue.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('队列为空', style: TextStyle(color: Colors.grey)),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: queue.length,
                        itemBuilder: (context, i) {
                          final s = queue[i];
                          final isCur = s.id == curId;
                          return ListTile(
                            dense: true,
                            // v2.9.46：封面本地优先（离线可见）
                            leading: ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: (s.coverId != null && handler.client != null)
                                  ? FutureBuilder<File?>(
                                      future: CoverStore.fileOf(s.coverId!, 120),
                                      initialData: null,
                                      builder: (context, snap) => snap.data != null
                                          ? Image.file(snap.data!,
                                              width: 36, height: 36,
                                              fit: BoxFit.cover)
                                          : CachedNetworkImage(
                                              imageUrl: handler.client!
                                                  .coverUrl(s.coverId!, size: 80),
                                              width: 36, height: 36,
                                              fit: BoxFit.cover,
                                              errorWidget: (_, __, ___) =>
                                                  const Icon(Icons.music_note,
                                                      size: 24),
                                            ))
                                  : const Icon(Icons.music_note, size: 24),
                            ),
                            title: Text(s.title,
                                maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13,
                                    color: isCur
                                        ? const Color(0xFF7C4DFF)
                                        : null,
                                    fontWeight: isCur
                                        ? FontWeight.bold
                                        : null)),
                            subtitle: Text(s.artist,
                                maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11)),
                            trailing: isCur
                                ? const Icon(Icons.graphic_eq,
                                    color: Color(0xFF7C4DFF), size: 18)
                                : IconButton(
                                    icon: const Icon(Icons.close,
                                        size: 18, color: Colors.grey),
                                    tooltip: '从队列移除',
                                    onPressed: () =>
                                        handler.removeFromQueue(s.id),
                                  ),
                            onTap: () => handler.playFromQueue(s.id),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 拉起队列抽屉的入口函数。
void showQueueSheet(BuildContext context) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
    builder: (_) => const QueueSheet(),
  );
}
