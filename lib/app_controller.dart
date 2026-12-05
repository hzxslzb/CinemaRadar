import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'data/maoyan_provider.dart';
import 'data/subscription_store.dart';
import 'domain/models.dart';
import 'services/background_access_service.dart';
import 'services/background_monitor.dart';
import 'services/notification_service.dart';
import 'services/subscription_monitor.dart';

class AppController extends ChangeNotifier with WidgetsBindingObserver {
  AppController({
    ScheduleProvider? provider,
    SubscriptionStore? store,
  })  : provider = provider ?? MaoyanScheduleProvider(),
        store = store ?? SubscriptionStore();

  final ScheduleProvider provider;
  final SubscriptionStore store;

  Cinema cinema = knownCinemas.first;
  CinemaSnapshot? snapshot;
  MovieSchedule? selectedMovie;
  MovieSubscription? waitingForSchedule;
  List<MovieSubscription> subscriptions = <MovieSubscription>[];
  bool loading = false;
  bool darkMode = false;
  RefreshIntervalOption refreshInterval = refreshIntervalOptions[2];
  BackgroundAccessStatus backgroundAccessStatus =
      const BackgroundAccessStatus();
  NewSessionAlert? newSessionAlert;
  String? error;
  Timer? _foregroundTimer;
  bool _scheduledRefreshRunning = false;
  bool _observingLifecycle = false;
  int _refreshGeneration = 0;
  String? _loadingCinemaKey;

  Future<void> initialize() async {
    darkMode = await store.loadDarkTheme();
    final savedMinutes = await store.loadRefreshMinutes();
    refreshInterval = refreshIntervalOptions.firstWhere(
      (option) => option.minutes == savedMinutes,
      orElse: () => refreshIntervalOptions[2],
    );
    subscriptions = await store.load();
    if (subscriptions.isNotEmpty) {
      await BackgroundAccessService.instance.enablePersistentBackground();
    }
    newSessionAlert = await store.loadNewSessionAlert();
    await store.removeLegacyCinemaCache();
    notifyListeners();
    await refresh();
    await _checkSubscriptions();
    await refreshBackgroundAccessStatus();
    WidgetsBinding.instance.addObserver(this);
    _observingLifecycle = true;
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _configureTimerForLifecycle(lifecycleState);
    await BackgroundMonitor.syncSchedule(interval: refreshInterval);
  }

  Future<void> switchCinema(Cinema value) async {
    if (cinema.key == value.key) {
      cinema = value;
      notifyListeners();
      return;
    }
    cinema = value;
    snapshot = null;
    selectedMovie = null;
    waitingForSchedule = null;
    await refresh();
  }

  Future<void> openSubscription(MovieSubscription subscription) async {
    if (cinema.key == subscription.cinema.key) {
      final currentMovie = _scheduledMovie(snapshot, subscription.movieId);
      if (currentMovie != null) {
        selectMovie(currentMovie);
        return;
      }
    } else {
      cinema = subscription.cinema;
      snapshot = null;
    }
    waitingForSchedule = subscription;
    selectedMovie = null;
    notifyListeners();
    await refresh();
  }

  void selectMovie(MovieSchedule movie) {
    waitingForSchedule = null;
    selectedMovie = movie;
    notifyListeners();
  }

  Future<void> refresh() async {
    final requestedCinema = cinema;
    if (loading && _loadingCinemaKey == requestedCinema.key) return;
    final generation = ++_refreshGeneration;
    _loadingCinemaKey = requestedCinema.key;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final next = await provider.fetchCinema(requestedCinema);
      if (generation != _refreshGeneration) return;
      snapshot = next;
      final waiting = waitingForSchedule;
      if (waiting != null) {
        selectedMovie = _scheduledMovie(next, waiting.movieId);
        if (selectedMovie != null) waitingForSchedule = null;
      } else if (selectedMovie == null ||
          !next.movies.any((movie) => movie.id == selectedMovie!.id)) {
        selectedMovie = _regressionMovie(next) ?? next.movies.firstOrNull;
      } else {
        selectedMovie =
            next.movies.firstWhere((movie) => movie.id == selectedMovie!.id);
      }
    } catch (exception) {
      if (generation == _refreshGeneration) error = '$exception';
    } finally {
      if (generation == _refreshGeneration) {
        loading = false;
        _loadingCinemaKey = null;
        notifyListeners();
      }
    }
  }

  Future<void> refreshAndCheckSubscriptions() => _scheduledRefresh();

  MovieSchedule? _scheduledMovie(CinemaSnapshot? value, int id) => value?.movies
      .where((movie) => movie.id == id && movie.sessions.isNotEmpty)
      .firstOrNull;

  MovieSchedule? _regressionMovie(CinemaSnapshot value) {
    if (cinema.id != 37534) return null;
    for (final movie in value.movies) {
      if (movie.name == '奥德赛') return movie;
    }
    return null;
  }

  bool isSubscribed(MovieSchedule movie) => isSubscribedTo(cinema, movie.id);

  bool isSubscribedTo(Cinema target, int movieId) => subscriptions
      .any((item) => item.cinema.key == target.key && item.movieId == movieId);

  Future<bool> subscribeUpcomingMovie(Cinema target, UpcomingMovie movie) {
    final scheduled =
        target.key == cinema.key ? _scheduledMovie(snapshot, movie.id) : null;
    return _addSubscription(target, movie.id, movie.name, scheduled?.sessions);
  }

  Future<bool> toggleSubscription(MovieSchedule movie) async {
    final existing = subscriptions
        .where(
          (item) => item.cinema.key == cinema.key && item.movieId == movie.id,
        )
        .firstOrNull;
    if (existing != null) {
      await deleteSubscription(existing);
      return false;
    }
    return _addSubscription(cinema, movie.id, movie.name, movie.sessions);
  }

  Future<bool> _addSubscription(Cinema target, int movieId, String movieName,
      List<Session>? baseline) async {
    if (isSubscribedTo(target, movieId)) return false;
    final now = DateTime.now();
    subscriptions.add(MovieSubscription(
      cinema: target,
      movieId: movieId,
      movieName: movieName,
      seenSessionIds: baseline?.map((item) => item.id).toSet() ?? <String>{},
      createdAt: now,
      lastCheckedAt: baseline == null ? null : now,
    ));
    await store.save(subscriptions);
    try {
      await NotificationService.instance.requestPermissions();
    } on PlatformException {
      // The subscription and in-app alert do not depend on OS permissions.
    } on MissingPluginException {
      // Some targets do not expose notification permissions.
    }
    await BackgroundAccessService.instance.enablePersistentBackground();
    await _syncSubscriptionSchedule();
    return true;
  }

  Future<void> _syncSubscriptionSchedule() async {
    await BackgroundMonitor.syncSchedule(interval: refreshInterval);
    await refreshBackgroundAccessStatus(notify: false);
    _configureTimerForLifecycle(WidgetsBinding.instance.lifecycleState);
    notifyListeners();
  }

  Future<void> deleteSubscription(MovieSubscription subscription) async {
    subscriptions.removeWhere((item) => item.key == subscription.key);
    if (waitingForSchedule?.key == subscription.key) {
      waitingForSchedule = null;
      final current = snapshot;
      selectedMovie = current == null
          ? null
          : _regressionMovie(current) ?? current.movies.firstOrNull;
    }
    await store.save(subscriptions);
    await _syncSubscriptionSchedule();
  }

  Future<void> dismissNewSessionAlert() async {
    final current = newSessionAlert;
    if (current == null) return;
    newSessionAlert = null;
    notifyListeners();
    await store.clearNewSessionAlert(expectedId: current.id);
  }

  Future<void> reloadNewSessionAlert() async {
    final pending = await store.loadNewSessionAlert();
    if (pending?.id == newSessionAlert?.id) return;
    newSessionAlert = pending;
    notifyListeners();
  }

  Future<void> openNewSessionNotice(NewSessionNotice notice) =>
      openSubscription(notice.subscription);

  Future<void> toggleTheme() async {
    darkMode = !darkMode;
    notifyListeners();
    await store.saveDarkTheme(darkMode);
  }

  Future<void> setRefreshInterval(RefreshIntervalOption value) async {
    if (refreshInterval.minutes == value.minutes) return;
    refreshInterval = value;
    notifyListeners();
    await store.saveRefreshMinutes(value.minutes);
    await BackgroundMonitor.syncSchedule(interval: value);
    _configureTimerForLifecycle(WidgetsBinding.instance.lifecycleState);
  }

  Future<void> refreshBackgroundAccessStatus({bool notify = true}) async {
    backgroundAccessStatus = await BackgroundAccessService.instance.status();
    if (notify) notifyListeners();
  }

  Future<void> requestNotificationAccess() async {
    await NotificationService.instance.requestPermissions();
    await refreshBackgroundAccessStatus();
  }

  Future<bool> openBackgroundSettings() =>
      BackgroundAccessService.instance.openBackgroundSettings();

  Future<bool> openAppSettings() =>
      BackgroundAccessService.instance.openAppSettings();

  void _startForegroundTimer() {
    _startTimer(foregroundRefreshInterval);
  }

  void _startTimer(Duration duration) {
    _foregroundTimer?.cancel();
    _foregroundTimer = Timer.periodic(
      duration,
      (_) => _scheduledRefresh(),
    );
  }

  void _configureTimerForLifecycle(AppLifecycleState? state) {
    if (state == null || state == AppLifecycleState.resumed) {
      _startForegroundTimer();
      return;
    }
    if (Platform.isMacOS &&
        subscriptions.isNotEmpty &&
        state != AppLifecycleState.detached) {
      _startTimer(refreshInterval.duration);
      return;
    }
    _foregroundTimer?.cancel();
    _foregroundTimer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _configureTimerForLifecycle(state);
    if (state == AppLifecycleState.resumed) {
      reloadNewSessionAlert();
      refreshBackgroundAccessStatus();
    }
  }

  Future<void> _scheduledRefresh() async {
    if (_scheduledRefreshRunning) return;
    _scheduledRefreshRunning = true;
    try {
      await refresh();
      await _checkSubscriptions();
    } finally {
      _scheduledRefreshRunning = false;
    }
  }

  Future<void> _checkSubscriptions() async {
    if (subscriptions.isEmpty) return;
    final currentSnapshot = error == null ? snapshot : null;
    final result =
        await SubscriptionMonitor(provider: provider, store: store).checkAll(
      prefetched: currentSnapshot == null
          ? const <String, CinemaSnapshot>{}
          : <String, CinemaSnapshot>{cinema.key: currentSnapshot},
    );
    subscriptions = await store.load();
    if (result.alert != null) {
      newSessionAlert = await store.loadNewSessionAlert();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _foregroundTimer?.cancel();
    if (_observingLifecycle) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
