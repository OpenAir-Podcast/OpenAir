import 'dart:convert';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:openair/env.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:openair/config/config.dart';
import 'dart:io';
import 'package:openair/providers/openair_provider.dart';
import 'package:openair/services/podcast_namespace_service.dart';

final podcastIndexProvider = Provider(
  (ref) => PodcastIndexProvider(ref),
);

class PodcastIndexProvider {
  final String? podcastIndexApi = Env.podcastIndexApiKey;
  final String? podcastIndexSecret = Env.podcastIndexApiSecret;
  final String? podcastIndexUserAgent = Env.podcastUserAgent;

  late int unixTime;
  late String newUnixTime;

  late Digest digest;
  late Map<String, String> headers;
  late Dio _dio;
  String? _userAgent;

  final Ref ref;

  PodcastIndexProvider(this.ref) {
    _dio = Dio();
    debugPrint('PODCAST_INDEX_API_KEY: [$podcastIndexApi]');
    debugPrint('PODCAST_INDEX_API_SECRET: [$podcastIndexSecret]');
  }

  Future<String> _getUserAgent() async {
    if (_userAgent != null) return _userAgent!;
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final os = Platform.isAndroid
          ? "Android"
          : Platform.isIOS
              ? "iOS"
              : Platform.isLinux
                  ? "Linux"
                  : Platform.isMacOS
                      ? "macOS"
                      : Platform.isWindows
                          ? "Windows"
                          : "Unknown";
      _userAgent =
          "${packageInfo.appName}/${packageInfo.version} ($os; +https://github.com/OpenAir-Podcast/OpenAir)";
    } catch (e) {
      _userAgent = podcastIndexUserAgent ??
          "OpenAir/1.0.0 (Unknown; +https://github.com/OpenAir-Podcast/OpenAir)";
    }
    return _userAgent!;
  }

  void _generateHeaders(String ua) {
    unixTime = (DateTime.now().millisecondsSinceEpoch / 1000).round();
    newUnixTime = unixTime.toString();

    final firstChunk = utf8.encode(podcastIndexApi!);
    final secondChunk = utf8.encode(podcastIndexSecret!);
    final thirdChunk = utf8.encode(newUnixTime);

    final output = AccumulatorSink<Digest>();
    final ByteConversionSink input = sha1.startChunkedConversion(output);
    input.add(firstChunk);
    input.add(secondChunk);
    input.add(thirdChunk);
    input.close();

    digest = output.events.single;

    headers = {
      "X-Auth-Date": newUnixTime,
      "X-Auth-Key": podcastIndexApi!,
      "Authorization": digest.toString(),
      "User-Agent": ua,
    };

    _dio.options.headers = headers;
  }

  Future<Response<T>> _retry<T>(
    Future<Response<T>> Function() requestFactory, {
    int retries = 3,
    Duration delay = const Duration(seconds: 2),
  }) async {
    int attempt = 0;
    while (true) {
      try {
        final ua = await _getUserAgent();
        _generateHeaders(ua);
        return await requestFactory();
    } on DioException catch (e) {
        debugPrint('DioError type=${e.type} error=${e.error} message=${e.message} response=${e.response}');
        if (e.response?.statusCode == 429) {
          final retryAfter = e.response?.headers.value('retry-after');
          final seconds = int.tryParse(retryAfter ?? '') ?? 5;
          debugPrint('429 Too Many Requests, retrying after $seconds seconds');
          await Future.delayed(Duration(seconds: seconds));
          continue;
        }

        attempt++;
        if (attempt > retries) {
          debugPrint('DioError after $retries retries: ${e.message}');
          rethrow;
        }

        debugPrint('DioError attempt $attempt, retrying in $delay');

        await Future.delayed(delay);
        // Exponential backoff for subsequent retries
        delay *= 2;
      }
    }
  }

  Future<Map<String, dynamic>> getLiveEpisodes({int max = 20}) async {
    String url =
        'https://api.podcastindex.org/api/1.0/episodes/live?max=$max&pretty';

    final response = await _retry(() => _dio.get(url));
    return response.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> getEpisodesByFeedUrl(
      String podcastFeedUrl) async {
    String cat = podcastFeedUrl.replaceAll(' ', '%20');

    String url =
        'https://api.podcastindex.org/api/1.0/episodes/byfeedurl?url=$cat&pretty';

    final response = await _retry(() => _dio.get(url));
    final data = response.data as Map<String, dynamic>;

    // Enrich with Podcasting 2.0 namespace tags parsed directly from the
    // feed, since Podcast Index only exposes a subset of them.
    try {
      final parsed = await PodcastNamespaceParser().parseFeed(podcastFeedUrl);
      final items = parsed['items'] as Map<String, dynamic>? ?? {};
      final apiItems = data['items'];
      if (apiItems is List) {
        for (final raw in apiItems) {
          if (raw is Map<String, dynamic>) {
            final guid = raw['guid']?.toString();
            if (guid != null && items.containsKey(guid)) {
              final ns = items[guid] as Map<String, dynamic>;
              ns.forEach((k, v) {
                raw.putIfAbsent(k, () => v);
              });
            }
          }
        }
      }
      // Expose feed-level namespace data for callers that want it.
      data['namespace'] = parsed['feed'];
    } catch (_) {}

    return data;
  }

  Future<int> getPodcastEpisodeCountByPodcastId(int podcastId) async {
    String url =
        'https://api.podcastindex.org/api/1.0/podcasts/byfeedid?id=$podcastId&pretty';

    final response = await _retry(() => _dio.get(url));
    return response.data['feed']['episodeCount'];
  }

  Future<int> getPodcastEpisodeCountByTitle(String name) async {
    String cat = name
        .replaceAll(' ', '+')
        .replaceAll('/', '%2F')
        .replaceAll('&', '%26')
        .replaceAll('(', '%28')
        .replaceAll(')', '%29')
        .trim();

    String url = 'https://api.podcastindex.org/api/1.0/search/bytitle?q=$cat';
    String fullUrl = '$url&pretty';

    final hiveService = ref.read(openAirProvider).hiveService;
    final cached = await hiveService.getSearchCache(name);

    Map<String, dynamic> data;

    if (cached != null && !cached.isExpired) {
      data = cached.results;
    } else {
      final response = await _retry(() => _dio.get(fullUrl));
      data = response.data;
      await hiveService.putSearchCache(name, data);
    }

    final feeds = data['feeds'];

    if (feeds is List && feeds.isNotEmpty) {
      // The 'feeds' key returns a list of feeds.
      // We'll assume the first one is the one we want.
      final count = feeds.first['episodeCount'];
      return count;
    } else {
      // Return 0 or throw an exception if no feeds are found.
      return 0;
    }
  }

  Future<Map<String, dynamic>> getPodcastsByCategory(String category) async {
    String cat = category.replaceAll(' ', '%20').toLowerCase();

    String url =
        'https://api.podcastindex.org/api/1.0/recent/feeds?cat=$cat&lang=$podcastLanguageConfig&pretty';

    final response = await _retry(() => _dio.get(url));

    ref
        .watch(openAirProvider)
        .hiveService
        .putCategoryPodcast(category.replaceAll(' ', ''), response.data);
    return response.data;
  }

  Future<Map<String, dynamic>> getTrendingPodcasts() async {
    String url =
        'https://api.podcastindex.org/api/1.0/podcasts/trending?max=$max&lang=$podcastLanguageConfig&pretty';

    final response = await _retry(() => _dio.get(url));
    ref.watch(openAirProvider).hiveService.putTrendingPodcast(response.data);
    return response.data;
  }

  Future<Map<String, dynamic>> getTopPodcasts() async {
    final url =
        'https://api.podcastindex.org/api/1.0/recent/feeds?lang=$podcastLanguageConfig&pretty';

    final response = await _retry(() => _dio.get(url));
    ref.watch(openAirProvider).hiveService.putTopFeaturedPodcast(response.data);
    return response.data;
  }

  Future<Map<String, dynamic>> getEducationPodcasts() async {
    final url =
        'https://api.podcastindex.org/api/1.0/recent/feeds?cat=education&lang=$podcastLanguageConfig&pretty';

    final response = await _retry(() => _dio.get(url));
    ref
        .watch(openAirProvider)
        .hiveService
        .putCategoryPodcast('Education', response.data);
    return response.data;
  }

  Future<Map<String, dynamic>> getHealthPodcasts() async {
    final url =
        'https://api.podcastindex.org/api/1.0/recent/feeds?cat=health&lang=$podcastLanguageConfig&pretty';

    final response = await _retry(() => _dio.get(url));
    ref
        .watch(openAirProvider)
        .hiveService
        .putCategoryPodcast('Health', response.data);
    return response.data;
  }

  Future<Map<String, dynamic>> getTechnologyPodcasts() async {
    final url =
        'https://api.podcastindex.org/api/1.0/recent/feeds?cat=technology&lang=$podcastLanguageConfig&pretty';

    final response = await _retry(() => _dio.get(url));
    ref
        .watch(openAirProvider)
        .hiveService
        .putCategoryPodcast('Technology', response.data);
    return response.data;
  }

  Future<Map<String, dynamic>> getSportsPodcasts() async {
    final url =
        'https://api.podcastindex.org/api/1.0/recent/feeds?cat=sports&lang=$podcastLanguageConfig&pretty';

    final response = await _retry(() => _dio.get(url));
    ref
        .watch(openAirProvider)
        .hiveService
        .putCategoryPodcast('Sports', response.data);
    return response.data;
  }

  Future<Map<String, dynamic>> searchPodcasts(String title) async {
    String cat = title
        .replaceAll(' ', '+')
        .replaceAll('/', '%2F')
        .replaceAll('&', '%26')
        .replaceAll('(', '%28')
        .replaceAll(')', '%29')
        .trim();

    String url =
        'https://api.podcastindex.org/api/1.0/search/byterm?max=$max&q=$cat';
    String fullUrl = '$url&pretty';

    final hiveService = ref.read(openAirProvider).hiveService;
    final cached = await hiveService.getSearchCache(title);

    if (cached != null && !cached.isExpired) {
      return cached.results;
    }

    final response = await _retry(() => _dio.get(fullUrl));

    await hiveService.putSearchCache(title, response.data);

    return response.data;
  }

  Future<Map<String, dynamic>> getPodcastDetailsByTitle(String title) async {
    String cat = title
        .replaceAll(' ', '+')
        .replaceAll('/', '%2F')
        .replaceAll('&', '%26')
        .replaceAll('(', '%28')
        .replaceAll(')', '%29')
        .trim();

    String url = 'https://api.podcastindex.org/api/1.0/search/bytitle?q=$cat';
    String fullUrl = '$url&pretty';

    final hiveService = ref.read(openAirProvider).hiveService;
    final cached = await hiveService.getSearchCache(title);

    if (cached != null && !cached.isExpired) {
      final feed = Map<String, dynamic>.from(cached.results['feeds'][0]);
      try {
        final feedUrl = feed['url']?.toString() ?? '';
        if (feedUrl.isNotEmpty) {
          final parsed = await PodcastNamespaceParser().parseFeed(feedUrl);
          final ns = parsed['feed'] as Map<String, dynamic>? ?? {};
          ns.forEach((k, v) {
            feed.putIfAbsent(k, () => v);
          });
        }
      } catch (_) {}
      return feed;
    }

    final response = await _retry(() => _dio.get(fullUrl));

    final feed = response.data['feeds'][0] as Map<String, dynamic>;

    // Enrich with Podcasting 2.0 namespace tags parsed directly from feed.
    try {
      final feedUrl = feed['url']?.toString() ?? '';
      if (feedUrl.isNotEmpty) {
        final parsed = await PodcastNamespaceParser().parseFeed(feedUrl);
        final ns = parsed['feed'] as Map<String, dynamic>? ?? {};
        ns.forEach((k, v) {
          feed.putIfAbsent(k, () => v);
        });
      }
    } catch (_) {}

    hiveService.putPodcastInfo(feed['title'], feed);

    await hiveService.putSearchCache(title, response.data);

    return feed;
  }
}
