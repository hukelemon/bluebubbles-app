import 'package:bluebubbles/database/models.dart';

enum SearchMode { local, network }

class SearchResultItem {
  final Chat chat;
  final Message message;
  const SearchResultItem({required this.chat, required this.message});
}

/// One page of results. [fetched] counts the matches the page read, including any that couldn't be shown, so the next
/// page starts in the right place.
class SearchPage {
  static const int size = 50;

  final List<SearchResultItem> items;
  final int fetched;
  const SearchPage({required this.items, required this.fetched});

  bool get hasMore => fetched >= size;
}
