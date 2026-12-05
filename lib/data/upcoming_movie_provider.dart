import 'dart:convert';

import 'package:http/http.dart' as http;

import '../domain/models.dart';
import 'maoyan_provider.dart';

abstract interface class UpcomingMovieProvider {
  Future<UpcomingMoviePage> fetchUpcoming(int cityId, {List<int>? remaining});
  Future<List<UpcomingMovie>> searchUpcoming(int cityId, String keyword);
}

class UpcomingMoviePage {
  const UpcomingMoviePage(this.movies, {this.remaining = const <int>[]});

  final List<UpcomingMovie> movies;
  final List<int> remaining;
}

class MaoyanUpcomingMovieProvider implements UpcomingMovieProvider {
  MaoyanUpcomingMovieProvider({http.Client? client, DateTime Function()? now})
      : _client = client ?? http.Client(),
        _now = now ?? DateTime.now;

  final http.Client _client;
  final DateTime Function() _now;
  static const _pageSize = 12;

  @override
  Future<UpcomingMoviePage> fetchUpcoming(int cityId,
      {List<int>? remaining}) async {
    if (remaining != null && remaining.isEmpty) {
      return const UpcomingMoviePage(<UpcomingMovie>[]);
    }
    final firstPage = remaining == null;
    final root = await _get(
      firstPage ? '/ajax/comingList' : '/ajax/moreComingList',
      <String, String>{
        'ci': '$cityId',
        'token': '',
        if (firstPage) 'limit': '$_pageSize',
        if (!firstPage) 'movieIds': remaining.take(_pageSize).join(','),
      },
    );
    final movies = _parseMovies(root['coming']);
    final ids = firstPage
        ? (root['movieIds'] as List<dynamic>? ?? const <dynamic>[])
            .map(_validId)
            .whereType<int>()
            .toSet()
            .difference(movies.map((movie) => movie.id).toSet())
        : remaining.skip(_pageSize);
    return UpcomingMoviePage(movies, remaining: ids.toList(growable: false));
  }

  @override
  Future<List<UpcomingMovie>> searchUpcoming(int cityId, String keyword) async {
    if (keyword.trim().isEmpty) return const <UpcomingMovie>[];
    final root = await _get('/ajax/search', <String, String>{
      'kw': keyword.trim(),
      'cityId': '$cityId',
      'stype': '-1',
    });
    final rawMovies = root['movies'];
    if (rawMovies == null) return const <UpcomingMovie>[];
    if (rawMovies is! Map<String, dynamic>) {
      throw const FormatException('无法解析猫眼影片搜索结果');
    }
    final chinaTime = _now().toUtc().add(const Duration(hours: 8));
    final today = DateTime.utc(chinaTime.year, chinaTime.month, chinaTime.day);
    return _parseMovies(rawMovies['list'], include: (row, movie) {
      final date = RegExp(r'^\d{4}-\d{2}-\d{2}').stringMatch(movie.releaseDate);
      final releaseDay =
          date == null ? null : DateTime.tryParse('${date}T00:00:00Z');
      // Search also returns past releases. For titles with no exact date,
      // only accept statuses used by Maoyan's upcoming catalogue.
      final upcoming = row['showst'] == 1 || row['showst'] == 4;
      if (releaseDay == null) return upcoming;
      return !releaseDay.isBefore(today) &&
          (upcoming || '${row['pubDesc'] ?? ''}'.contains('中国大陆上映'));
    });
  }

  Future<Map<String, dynamic>> _get(
      String path, Map<String, String> query) async {
    final response = await _client
        .get(Uri.https('m.maoyan.com', path, query), headers: <String, String>{
      'Accept': 'application/json',
    }).timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw ScheduleProviderException('数据源返回 HTTP ${response.statusCode}');
    }
    final root = jsonDecode(utf8.decode(response.bodyBytes));
    if (root is! Map<String, dynamic>) {
      throw const FormatException('无法解析猫眼待映影片响应');
    }
    return root;
  }

  static int? _validId(Object? value) {
    final id = value is int ? value : int.tryParse('$value');
    return id != null && id > 0 ? id : null;
  }

  static List<UpcomingMovie> _parseMovies(
    Object? rows, {
    bool Function(Map<String, dynamic>, UpcomingMovie)? include,
  }) {
    if (rows is! List<dynamic>) {
      throw const FormatException('无法解析猫眼待映影片列表');
    }
    final movies = <int, UpcomingMovie>{};
    for (final row in rows.whereType<Map<String, dynamic>>()) {
      final id = _validId(row['id']);
      final name = (row['nm'] as String?)?.trim() ?? '';
      if (id == null || name.isEmpty) continue;
      final movie = UpcomingMovie(
        id: id,
        name: name,
        releaseDate: (row['rt'] as String?)?.trim() ?? '',
      );
      if (include == null || include(row, movie)) {
        movies.putIfAbsent(id, () => movie);
      }
    }
    return movies.values.toList(growable: false);
  }
}
