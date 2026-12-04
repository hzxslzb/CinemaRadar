import 'package:flutter/material.dart';

import '../domain/models.dart';

class MovieSearchDialog extends StatefulWidget {
  const MovieSearchDialog({super.key, required this.movies});

  final List<MovieSchedule> movies;

  @override
  State<MovieSearchDialog> createState() => _MovieSearchDialogState();
}

class _MovieSearchDialogState extends State<MovieSearchDialog> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final matches = _findMovies(widget.movies, _search.text);
    return AlertDialog(
      title: const Text('搜索影片'),
      content: SizedBox(
        width: 480,
        height: (MediaQuery.sizeOf(context).height * 0.42)
            .clamp(140.0, 400.0)
            .toDouble(),
        child: Column(
          children: <Widget>[
            TextField(
              controller: _search,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (matches.isNotEmpty) {
                  Navigator.pop(context, matches.first.id);
                }
              },
              decoration: InputDecoration(
                labelText: '输入片名关键词',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空搜索',
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () => setState(_search.clear),
                      ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: matches.isEmpty
                  ? const Center(child: Text('当前影院没有匹配的影片'))
                  : ListView.builder(
                      itemCount: matches.length,
                      itemBuilder: (context, index) {
                        final movie = matches[index];
                        return ListTile(
                          title: Text(movie.name),
                          subtitle: Text('${movie.sessions.length} 场'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => Navigator.pop(context, movie.id),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

final _titleSeparators = RegExp(r'[\s\p{P}]+', unicode: true);

String _normalizeTitle(String value) =>
    value.toLowerCase().replaceAll(_titleSeparators, '');

List<MovieSchedule> _findMovies(List<MovieSchedule> movies, String query) {
  final needle = _normalizeTitle(query);
  if (needle.isEmpty) return movies;

  final exact = <MovieSchedule>[];
  final partial = <MovieSchedule>[];
  final fuzzy = <MovieSchedule>[];
  for (final movie in movies) {
    final title = _normalizeTitle(movie.name);
    if (title == needle) {
      exact.add(movie);
    } else if (title.contains(needle)) {
      partial.add(movie);
    } else if (_containsInOrder(title, needle)) {
      fuzzy.add(movie);
    }
  }
  return [...exact, ...partial, ...fuzzy];
}

bool _containsInOrder(String title, String needle) {
  var offset = 0;
  for (final rune in needle.runes) {
    final character = String.fromCharCode(rune);
    final index = title.indexOf(character, offset);
    if (index < 0) return false;
    offset = index + character.length;
  }
  return true;
}
