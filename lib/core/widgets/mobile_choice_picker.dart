import 'package:flutter/material.dart';

import '../theme/phone_glass_theme.dart';
import '../utils/ar_normalize.dart';

/// A searchable phone selection surface. Its shell stays in place while the
/// keyboard reduces the results viewport; the entire sheet never lifts.
Future<T?> showMobileChoicePicker<T>(
  BuildContext context, {
  required String title,
  required List<T> options,
  required String Function(T) label,
  String? selectedValue,
}) => showModalBottomSheet<T>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  enableDrag: false,
  backgroundColor: Colors.transparent,
  builder: (context) => LayoutBuilder(
    builder: (context, constraints) => SizedBox(
      height: constraints.maxHeight - 12,
      child: _MobileChoicePicker<T>(
        title: title,
        options: options,
        label: label,
        selectedValue: selectedValue,
      ),
    ),
  ),
);

class _MobileChoicePicker<T> extends StatefulWidget {
  const _MobileChoicePicker({
    required this.title,
    required this.options,
    required this.label,
    this.selectedValue,
  });

  final String title;
  final List<T> options;
  final String Function(T) label;
  final String? selectedValue;

  @override
  State<_MobileChoicePicker<T>> createState() => _MobileChoicePickerState<T>();
}

class _MobileChoicePickerState<T> extends State<_MobileChoicePicker<T>> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  late final _labels = widget.options.map(widget.label).toList();
  late final _normalized = _labels.map(arNorm).toList();
  late List<int> _matches = List.generate(widget.options.length, (i) => i);

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter(String value) {
    final query = arNorm(value);
    setState(() {
      _matches = [
        for (var i = 0; i < _normalized.length; i++)
          if (_normalized[i].contains(query)) i,
      ];
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final colors = GlassColors.of(context);
    return Material(
      key: const Key('mobile-choice-shell'),
      color: colors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: colors.line.withValues(alpha: .6)),
      ),
      child: Scaffold(
        backgroundColor: colors.surface,
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: const Key('mobile-choice-header'),
                padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 8, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.title,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: colors.brandText,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('mobile-choice-close'),
                      tooltip: 'إغلاق',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(Icons.close_rounded, color: colors.mut),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  key: const Key('mobile-choice-search'),
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  onChanged: _filter,
                  onSubmitted: (_) => FocusScope.of(context).unfocus(),
                  decoration: InputDecoration(
                    hintText: 'ابحث في ${widget.title}',
                    prefixIcon: Icon(Icons.search_rounded, color: colors.mut2),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            key: const Key('mobile-choice-clear'),
                            tooltip: 'مسح البحث',
                            onPressed: () {
                              _search.clear();
                              _filter('');
                            },
                            icon: const Icon(Icons.close_rounded, size: 20),
                          ),
                    filled: true,
                    fillColor: colors.surface2,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.line),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.line),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.brand600, width: 1.5),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
                child: Text(
                  '${_matches.length} نتيجة',
                  key: const Key('mobile-choice-count'),
                  style: TextStyle(fontSize: 12, color: colors.mut2),
                ),
              ),
              Divider(height: 1, color: colors.line.withValues(alpha: .5)),
              Expanded(
                child: _matches.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            'لا توجد نتائج',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: colors.mut),
                          ),
                        ),
                      )
                    : ListView.builder(
                        key: const Key('mobile-choice-results'),
                        controller: _scroll,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: _matches.length,
                        itemBuilder: (context, i) {
                          final index = _matches[i];
                          final selected = _labels[index] == widget.selectedValue;
                          return Semantics(
                            selected: selected,
                            child: InkWell(
                              key: ValueKey('mobile-choice-option-$index'),
                              onTap: () => Navigator.of(context).pop(
                                widget.options[index],
                              ),
                              child: Container(
                                constraints: const BoxConstraints(minHeight: 52),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 12,
                                ),
                                color: selected
                                    ? colors.brand600.withValues(alpha: .09)
                                    : null,
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        _labels[index],
                                        style: TextStyle(
                                          fontSize: 15,
                                          color: selected
                                              ? colors.brandText
                                              : colors.ink,
                                          fontWeight: selected
                                              ? FontWeight.w800
                                              : FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                    if (selected) ...[
                                      const SizedBox(width: 12),
                                      Icon(
                                        Icons.check_rounded,
                                        color: colors.brandIcon,
                                        size: 22,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
