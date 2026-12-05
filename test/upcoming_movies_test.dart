import 'dart:async';
import 'dart:convert';

import 'package:cinema_radar/app.dart';
import 'package:cinema_radar/app_controller.dart';
import 'package:cinema_radar/data/maoyan_provider.dart';
import 'package:cinema_radar/data/subscription_store.dart';
import 'package:cinema_radar/data/upcoming_movie_provider.dart';
import 'package:cinema_radar/domain/models.dart';
import 'package:cinema_radar/services/subscription_monitor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _upcoming =
    UpcomingMovie(id: 1491711, name: '流浪地球3', releaseDate: '2027-02-06');
const _other = UpcomingMovie(id: 837, name: '另一部待映影片');
const _presale = Session(
  id: 'presale-seq',
  date: '2027-02-06',
  time: '10:20',
  language: '国语',
  format: 'IMAX',
  hall: 'IMAX 厅',
  ticketStatus: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('loads the city catalogue and fetches remaining movie IDs on demand',
      () async {
    final paths = <String>[];
    final provider =
        MaoyanUpcomingMovieProvider(client: MockClient((request) async {
      final uri = request.url;
      paths.add(uri.path);
      expect(uri.queryParameters['ci'], '50');
      expect(uri.queryParameters.containsKey('cinemaId'), isFalse);
      if (uri.path == '/ajax/comingList') {
        return _json({
          'coming': [
            {'id': 1, 'nm': '首批影片', 'rt': '2027-01-01'},
            {'id': 1, 'nm': '重复影片'},
          ],
          'movieIds': [1, ...List.generate(14, (index) => index + 2)],
        });
      }
      expect(uri.queryParameters['movieIds'],
          List.generate(12, (index) => index + 2).join(','));
      return _json({
        'coming': [
          {'id': 2, 'nm': '翻页影片'},
        ],
      });
    }));

    final first = await provider.fetchUpcoming(50);
    expect(paths, ['/ajax/comingList']);
    expect(first.movies.single.name, '首批影片');
    expect(first.remaining, List.generate(14, (index) => index + 2));
    final second = await provider.fetchUpcoming(50, remaining: first.remaining);
    expect(paths, ['/ajax/comingList', '/ajax/moreComingList']);
    expect(second.movies.single.id, 2);
    expect(second.remaining, [14, 15]);
  });

  test('search filters past and overseas-only titles using the China calendar',
      () async {
    final provider = MaoyanUpcomingMovieProvider(
      now: () => DateTime.utc(2026, 12, 5, 17), // December 6 in China.
      client: MockClient((request) async {
        expect(request.url.path, '/ajax/search');
        expect(request.url.queryParameters['kw'], '流浪地球');
        expect(request.url.queryParameters['cityId'], '50');
        return _json({
          'movies': {
            'list': [
              {'id': 1, 'nm': '过去场', 'rt': '2026-12-05 18:00', 'showst': 1},
              {'id': 2, 'nm': '今天场', 'rt': '2026-12-06 18:00', 'showst': 1},
              {'id': 3, 'nm': '待映场', 'rt': '2027-02-06', 'showst': 4},
              {'id': 4, 'nm': '待定场', 'rt': '', 'showst': 1},
              {'id': 5, 'nm': '无待映信息', 'rt': '', 'showst': 2},
              {
                'id': 6,
                'nm': '仅海外上映',
                'rt': '2027-02-06',
                'showst': 2,
                'pubDesc': '日本上映'
              },
            ],
          },
        });
      }),
    );
    final results = await provider.searchUpcoming(50, ' 流浪地球 ');
    expect(results.map((movie) => movie.id), [2, 3, 4]);
  });

  test('a pending subscription alerts once when the cinema posts presale',
      () async {
    final store = SubscriptionStore();
    final provider = _ScheduleFake();
    final controller = AppController(provider: provider, store: store);
    addTearDown(controller.dispose);
    final cinema = controller.cinema;

    expect(await controller.subscribeUpcomingMovie(cinema, _upcoming), isTrue);
    expect(await controller.subscribeUpcomingMovie(cinema, _upcoming), isFalse);
    final subscription = (await store.load()).single;
    expect(subscription.cinema.key, cinema.key);
    expect(subscription.seenSessionIds, isEmpty);
    expect(subscription.lastCheckedAt, isNull);
    await controller.refreshAndCheckSubscriptions();
    expect(provider.calls, 1);
    expect(controller.newSessionAlert, isNull);

    provider.movies = [_presaleMovie()];
    await controller.refreshAndCheckSubscriptions();
    expect(provider.calls, 2);
    expect(controller.newSessionAlert?.notices.single.sessions.single.id,
        _presale.id);
    expect((await store.load()).single.seenSessionIds, {_presale.id});
    await controller.dismissNewSessionAlert();
    await controller.refreshAndCheckSubscriptions();
    expect(provider.calls, 3);
    expect(controller.newSessionAlert, isNull);
  });

  test('an existing presale is saved as the baseline', () async {
    final store = SubscriptionStore();
    final provider = _ScheduleFake()..movies = [_presaleMovie()];
    final controller = AppController(provider: provider, store: store);
    addTearDown(controller.dispose);
    await controller.refresh();
    expect(
        await controller.subscribeUpcomingMovie(controller.cinema, _upcoming),
        isTrue);
    expect((await store.load()).single.seenSessionIds, {_presale.id});
    await controller.refreshAndCheckSubscriptions();
    expect(controller.newSessionAlert, isNull);
  });

  test('monitor preserves a new subscription added during a cinema request',
      () async {
    final store = SubscriptionStore();
    final provider = _ScheduleFake()
      ..pending = Completer<List<MovieSchedule>>();
    final controller = AppController(provider: provider, store: store);
    addTearDown(controller.dispose);
    final cinema = controller.cinema;
    await controller.subscribeUpcomingMovie(cinema, _upcoming);
    final check =
        SubscriptionMonitor(provider: provider, store: store).checkAll();
    await provider.started.future;
    await controller.subscribeUpcomingMovie(cinema, _other);
    provider.pending!.complete([]);
    await check;
    expect((await store.load()).map((movie) => movie.movieId),
        [_upcoming.id, _other.id]);
  });

  testWidgets(
      'finds a future film from an empty cinema and opens its waiting page',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final store = SubscriptionStore();
    final schedule = _ScheduleFake();
    final controller = AppController(provider: schedule, store: store);
    final catalogue = _CatalogueFake();
    await controller.refresh();
    await tester.pumpWidget(CinemaRadarApp(
      controller: controller,
      home: CinemaHomePage(
          controller: controller, upcomingMovieProvider: catalogue),
    ));
    expect(catalogue.calls, isEmpty);
    await tester.tap(find.text('即将上映'));
    await tester.pumpAndSettle();
    expect(catalogue.calls, ['browse:${controller.cinema.cityId}']);
    expect(find.text(_other.name), findsOneWidget);
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(find.text('翻页影片'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '流浪地球');
    await tester.pump();
    expect(catalogue.calls.length, 2);
    await tester.tap(find.byTooltip('搜索待映影片'));
    await tester.pumpAndSettle();
    expect(find.text(_upcoming.name), findsOneWidget);
    await tester.tap(find.text('订阅'));
    await tester.pumpAndSettle();
    if (find.text('稍后').evaluate().isNotEmpty) {
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
    }
    expect((await store.load()).single.movieId, _upcoming.id);
    expect(schedule.calls, 1);

    await tester.tap(find.byTooltip('管理订阅'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(Drawer), matching: find.text(_upcoming.name)));
    await tester.pumpAndSettle();
    expect(find.text('等待该影院发布排片'), findsOneWidget);
    expect(find.text(_upcoming.name), findsOneWidget);

    schedule.movies = [_presaleMovie()];
    await controller.refresh();
    await tester.pumpAndSettle();
    expect(controller.waitingForSchedule, isNull);
    expect(controller.selectedMovie?.id, _upcoming.id);
    expect(find.text('正在排片'), findsOneWidget);
    expect(find.text('10:20'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });
}

http.Response _json(Map<String, Object> body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

MovieSchedule _presaleMovie() => MovieSchedule(
      id: _upcoming.id,
      name: _upcoming.name,
      durationMinutes: 100,
      description: '',
      posterUrl: '',
      sessions: const [_presale],
    );

class _ScheduleFake implements ScheduleProvider {
  int calls = 0;
  List<MovieSchedule> movies = [];
  Completer<List<MovieSchedule>>? pending;
  final started = Completer<void>();

  @override
  Future<CinemaSnapshot> fetchCinema(Cinema cinema) async {
    calls++;
    if (!started.isCompleted) started.complete();
    return CinemaSnapshot(
      cinemaId: cinema.id,
      cinemaName: cinema.name,
      movies: pending == null ? movies : await pending!.future,
      fetchedAt: DateTime.now(),
    );
  }
}

class _CatalogueFake implements UpcomingMovieProvider {
  final calls = <String>[];

  @override
  Future<UpcomingMoviePage> fetchUpcoming(int cityId,
      {List<int>? remaining}) async {
    if (remaining != null) {
      calls.add('more:$cityId');
      return const UpcomingMoviePage([UpcomingMovie(id: 900, name: '翻页影片')]);
    }
    calls.add('browse:$cityId');
    return const UpcomingMoviePage([_other], remaining: [900]);
  }

  @override
  Future<List<UpcomingMovie>> searchUpcoming(int cityId, String keyword) async {
    calls.add('search:$cityId:$keyword');
    return const [_upcoming];
  }
}
