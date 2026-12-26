import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Simple counter signal used by desktop keyboard shortcuts (`Ctrl+F`, `Ctrl+K`,
/// `Ctrl+R`) to notify active screens without coupling them directly.
class SearchFocusSignal extends Notifier<int> {
  @override
  int build() => 0;

  void trigger() => state++;
}

final searchFocusSignalProvider =
    NotifierProvider<SearchFocusSignal, int>(SearchFocusSignal.new);

final librarySearchFocusSignalProvider =
    NotifierProvider<SearchFocusSignal, int>(SearchFocusSignal.new);

final searchRandomPickSignalProvider =
    NotifierProvider<SearchFocusSignal, int>(SearchFocusSignal.new);

final libraryRandomPickSignalProvider =
    NotifierProvider<SearchFocusSignal, int>(SearchFocusSignal.new);

final searchFocusNodeProvider = Provider.autoDispose<FocusNode>((ref) {
  final node = FocusNode(debugLabel: 'search_input');
  ref.onDispose(node.dispose);
  return node;
});
