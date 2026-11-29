import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:hive_ce/hive.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:openair/views/widgets/update_dialog.dart';

class UpdateService {
  static const String _boxName = 'openAirBox';
  static const String _dismissedKey = 'updateDismissedVersion';

  /// Returns true if [current] < [latest] using simple semver comparison.
  static bool isOutdated(String current, String latest) {
    final c = _parse(current);
    final l = _parse(latest);
    for (int i = 0; i < 3; i++) {
      if (c[i] < l[i]) return true;
      if (c[i] > l[i]) return false;
    }
    return false;
  }

  static List<int> _parse(String v) {
    final cleaned = v.split('+').first;
    final parts = cleaned.split('.');
    final result = <int>[0, 0, 0];
    for (int i = 0; i < parts.length && i < 3; i++) {
      result[i] = int.tryParse(parts[i]) ?? 0;
    }
    return result;
  }

  static const String _versionUrl =
      'https://raw.githubusercontent.com/OpenAir-Podcast/OpenAir/main/version.json';

  static Future<String?> fetchLatestVersion() async {
    try {
      final dio = Dio();
      final res = await dio.get<String>(_versionUrl);
      final data = jsonDecode(res.data ?? '{}');
      return data['latestVersion']?.toString();
    } catch (_) {
      return null;
    }
  }

  static Future<void> checkForUpdate(
    BuildContext context, {
    String? latestVersion,
    String updateUrl = '',
    String title = 'A fresh update is ready',
    String subtitle = 'Update to keep things running smoothly.',
    String summary = 'Fixes & improvements.',
    List<UpdateHighlight> highlights = const [],
  }) async {
    try {
      final info = await PackageInfo.fromPlatform();
      final current = info.version;

      final remote = latestVersion ?? await fetchLatestVersion();
      if (remote == null || remote.isEmpty) return;
      final latest = remote;

      if (!isOutdated(current, latest)) return;

      final box = await Hive.openBox(_boxName);
      final dismissed = box.get(_dismissedKey)?.toString();
      if (dismissed == latest) return;

      await Future.delayed(const Duration(seconds: 2));
      if (!context.mounted) return;

      await showUpdateDialog(
        context,
        title: title,
        version: latest,
        subtitle: subtitle,
        summary: summary,
        highlights: highlights,
        onUpdate: () async {
          if (updateUrl.isNotEmpty) {
            final uri = Uri.parse(updateUrl);
            if (await canLaunchUrl(uri)) {
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            }
          }
        },
        onDismiss: () async {
          final b = await Hive.openBox(_boxName);
          await b.put(_dismissedKey, latest);
        },
      );
    } catch (_) {}
  }
}