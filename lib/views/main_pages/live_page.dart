import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openair/providers/audio_provider.dart';
import 'package:openair/services/podcast_index_service.dart';

final liveEpisodesProvider = FutureProvider<Map<String, dynamic>>((ref) async {
  final svc = ref.watch(podcastIndexProvider);
  return await svc.getLiveEpisodes(max: 20);
});

class LivePage extends ConsumerWidget {
  const LivePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(liveEpisodesProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Live'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.invalidate(liveEpisodesProvider),
          ),
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (data) {
          final items = (data['items'] as List?) ?? [];
          if (items.isEmpty) {
            return const Center(child: Text('No live episodes right now.'));
          }
          return ListView.builder(
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = Map<String, dynamic>.from(items[index] as Map);
              final title = item['title']?.toString() ?? 'Live';
              final feedTitle = item['feedTitle']?.toString() ?? item['feedUrl']?.toString() ?? '';
              final status = item['liveStatus']?.toString() ?? item['status']?.toString() ?? '';
              final enclosure = item['enclosureUrl']?.toString();
              return ListTile(
                leading: const Icon(Icons.live_tv_outlined),
                title: Text(title),
                subtitle: Text('$feedTitle${status.isNotEmpty ? ' • $status' : ''}'),
                trailing: enclosure != null && enclosure.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.play_arrow_rounded),
                        onPressed: () {
                          ref.read(audioProvider).playLiveStream(enclosure, title);
                        },
                      )
                    : null,
              );
            },
          );
        },
      ),
    );
  }
}