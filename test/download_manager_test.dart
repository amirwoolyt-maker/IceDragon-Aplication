import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:icedragon_app_hub/app_hub/download_task.dart';
import 'package:icedragon_app_hub/app_hub/pages/download_manager_page.dart';

void main() {
  test('download task parses native status and computes bounded progress', () {
    final task = HubDownloadTask.fromPlatformMap({
      'id': 42,
      'url': 'https://example.com/file.zip',
      'title': 'file.zip',
      'status': 'running',
      'totalBytes': 100,
      'downloadedBytes': 130,
      'reason': 0,
    });

    expect(task.id, 42);
    expect(task.isActive, isTrue);
    expect(task.progress, 1);
  });

  testWidgets('download manager explains direct links and Telegram workflow', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: DownloadManagerPage()));
    await tester.pump();

    expect(find.text('Download Manager'), findsNWidgets(2));
    expect(find.text('Telegram link workflow'), findsOneWidget);
    expect(find.text('Start download'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
