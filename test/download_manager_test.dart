import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:icedragon_app_hub/app_hub/download_task.dart';
import 'package:icedragon_app_hub/app_hub/pages/download_manager_page.dart';
import 'package:icedragon_app_hub/app_hub/pages/jalali_timer_sheet.dart';

void main() {
  test('download task parses native status, computes bounded progress, and infers apk category', () {
    final task = HubDownloadTask.fromPlatformMap({
      'id': 42,
      'url': 'https://example.com/Omnix.apk?dl=1',
      'title': 'file.apk',
      'status': 'running',
      'totalBytes': 100,
      'downloadedBytes': 130,
      'reason': 0,
    });

    expect(task.id, 42);
    expect(task.isActive, isTrue);
    expect(task.progress, 1);
    expect(task.category, 'apk');
    expect(
      HubDownloadTask.inferCategory(
        title: 'CustomName',
        url: 'https://cdn.site.com/app-release.apk?v=3',
      ),
      'apk',
    );
  });

  testWidgets('download manager separates direct ABDM/IDM downloads and Telegram downloader', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: DownloadManagerPage()));
    await tester.pump();

    expect(find.text('Download Manager'), findsWidgets);
    expect(find.text('Telegram Downloader'), findsOneWidget);
    expect(find.text('Telegram link workflow'), findsNothing);
    expect(find.text('Add to Queue'), findsOneWidget);
    expect(find.text('Set Timer'), findsOneWidget);
    expect(find.text('16x'), findsNothing);
    expect(find.text('Proxy'), findsNothing);

    await tester.tap(find.text('Telegram Downloader'));
    await tester.pump();
    expect(find.text('Telegram Downloader'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  test('JalaliDate converts Gregorian dates accurately and compares past vs future', () {
    final nowruz2026 = JalaliDate.fromDateTime(DateTime(2026, 3, 21, 12));
    expect(nowruz2026, const JalaliDate(1405, 1, 1));
    expect(nowruz2026.addDays(1), const JalaliDate(1405, 1, 2));
    expect(nowruz2026.toDateTime(hour: 5, minute: 30), DateTime(2026, 3, 21, 5, 30));
    expect(const JalaliDate(1405, 1, 1).compareTo(const JalaliDate(1405, 1, 2)), lessThan(0));
  });

  test('extractBatchDownloadUrls splits newline, comma, and concatenated URLs cleanly', () {
    final urls = extractBatchDownloadUrls(
      'https://a.com/1.apkhttps://b.com/2.zip,https://c.com/3.mp4\nhttps://d.com/4.pdf',
    );
    expect(urls, [
      'https://a.com/1.apk',
      'https://b.com/2.zip',
      'https://c.com/3.mp4',
      'https://d.com/4.pdf',
    ]);
  });
}
