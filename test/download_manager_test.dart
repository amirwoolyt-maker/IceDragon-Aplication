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

  testWidgets('download manager separates direct ABDM/IDM downloads and Telegram downloader', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: DownloadManagerPage()));
    await tester.pump();

    expect(find.text('Download Manager'), findsWidgets);
    expect(find.text('Telegram Downloader'), findsOneWidget);
    expect(find.text('Telegram link workflow'), findsNothing);
    expect(find.text('Start download'), findsOneWidget);
    expect(find.text('4x'), findsOneWidget);

    await tester.tap(find.text('Telegram Downloader'));
    await tester.pump();
    expect(find.text('Telegram Downloader'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });
}
