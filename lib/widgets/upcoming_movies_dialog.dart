import 'package:flutter/material.dart';

import '../data/upcoming_movie_provider.dart';
import '../domain/models.dart';

class UpcomingMoviesDialog extends StatefulWidget {
  const UpcomingMoviesDialog({
    super.key,
    required this.cinema,
    required this.provider,
    required this.subscribedIds,
  });

  final Cinema cinema;
  final UpcomingMovieProvider provider;
  final Set<int> subscribedIds;

  @override
  State<UpcomingMoviesDialog> createState() => _UpcomingMoviesDialogState();
}

class _UpcomingMoviesDialogState extends State<UpcomingMoviesDialog> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  UpcomingMoviePage? _catalogue;
  List<UpcomingMovie> _matches = const <UpcomingMovie>[];
  String _query = '';
  bool _loading = true;
  bool _failed = false;
  bool _loadingMore = false;
  bool _moreFailed = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load('');
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load(String keyword, {bool retry = false}) async {
    final query = keyword.trim();
    if (_generation > 0 && query == _query && !retry) return;
    final generation = ++_generation;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _query = query;
      _failed = false;
      _loading = query.isNotEmpty || _catalogue == null;
    });
    if (!_loading) return;
    try {
      if (query.isEmpty) {
        final result =
            await widget.provider.fetchUpcoming(widget.cinema.cityId);
        if (!mounted || generation != _generation) return;
        setState(() => _catalogue = result);
      } else {
        final matches =
            await widget.provider.searchUpcoming(widget.cinema.cityId, query);
        if (!mounted || generation != _generation) return;
        setState(() => _matches = matches);
      }
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() => _failed = true);
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _loadMore() async {
    final page = _catalogue;
    if (_loadingMore || page == null || page.remaining.isEmpty) return;
    setState(() {
      _loadingMore = true;
      _moreFailed = false;
    });
    try {
      final next = await widget.provider
          .fetchUpcoming(widget.cinema.cityId, remaining: page.remaining);
      if (!mounted) return;
      final ids = page.movies.map((movie) => movie.id).toSet();
      setState(() => _catalogue = UpcomingMoviePage(
            <UpcomingMovie>[
              ...page.movies,
              ...next.movies.where((movie) => ids.add(movie.id)),
            ],
            remaining: next.remaining,
          ));
    } catch (_) {
      if (mounted) setState(() => _moreFailed = true);
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _submit(String value) {
    FocusScope.of(context).unfocus();
    _load(value, retry: _failed);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('即将上映'),
        content: SizedBox(
          width: 560,
          height: 450,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '订阅此影院的新场次（含预售）\n${widget.cinema.name}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _input,
                textInputAction: TextInputAction.search,
                onSubmitted: _submit,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: '搜索待映影片',
                  prefixIcon: _input.text.isEmpty
                      ? null
                      : IconButton(
                          onPressed: () {
                            _input.clear();
                            setState(() {});
                            _submit('');
                          },
                          tooltip: '清空待映搜索',
                          icon: const Icon(Icons.clear_rounded),
                        ),
                  suffixIcon: IconButton(
                    onPressed: () => _submit(_input.text),
                    tooltip: '搜索待映影片',
                    icon: const Icon(Icons.search_rounded),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(child: _buildResults()),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      );

  Widget _buildResults() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_failed) {
      return Center(
        child: TextButton.icon(
          onPressed: () => _load(_query, retry: true),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('加载失败，点击重试'),
        ),
      );
    }
    final movies = _query.isEmpty ? _catalogue!.movies : _matches;
    final more = _query.isEmpty && _catalogue!.remaining.isNotEmpty;
    if (movies.isEmpty && !more) {
      return Center(child: Text(_query.isEmpty ? '暂无待映影片' : '未找到匹配的待映影片'));
    }
    return ListView.builder(
      controller: _scroll,
      itemCount: movies.length + (more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == movies.length) {
          return Center(
            child: TextButton(
              onPressed: _loadingMore ? null : _loadMore,
              child: Text(_loadingMore
                  ? '正在加载…'
                  : _moreFailed
                      ? '重试加载更多'
                      : '加载更多'),
            ),
          );
        }
        final movie = movies[index];
        final subscribed = widget.subscribedIds.contains(movie.id);
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(movie.name, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle:
              Text(movie.releaseDate.isEmpty ? '上映日期待定' : movie.releaseDate),
          trailing: TextButton(
            onPressed: subscribed ? null : () => Navigator.pop(context, movie),
            child: Text(subscribed ? '已订阅' : '订阅'),
          ),
        );
      },
    );
  }
}
