import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/phone_glass_theme.dart';
import '../utils/ar_normalize.dart';

/// Anchored desktop selection. Explicit pages keep every result reachable
/// without creating a second scrolling surface over the visit form.
Future<T?> showDesktopChoicePicker<T>(
  BuildContext context, {
  required String title,
  required List<T> options,
  required String Function(T) label,
  String? selectedValue,
}) {
  final box = context.findRenderObject()! as RenderBox;
  final anchor = box.localToGlobal(Offset.zero) & box.size;
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'إغلاق قائمة الاختيار',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 100),
    pageBuilder: (ctx, _, _) => _ChoicePopup<T>(
      anchor: anchor,
      title: title,
      options: options,
      label: label,
      selectedValue: selectedValue,
    ),
  );
}

class _ChoicePopup<T> extends StatefulWidget {
  const _ChoicePopup({
    required this.anchor,
    required this.title,
    required this.options,
    required this.label,
    this.selectedValue,
  });
  final Rect anchor;
  final String title;
  final List<T> options;
  final String Function(T) label;
  final String? selectedValue;
  @override
  State<_ChoicePopup<T>> createState() => _ChoicePopupState<T>();
}

class _ChoicePopupState<T> extends State<_ChoicePopup<T>> {
  final search = TextEditingController();
  final searchFocus = FocusNode();
  late final labels = widget.options
      .map((v) => arNorm(widget.label(v)))
      .toList();
  var matches = <int>[];
  int page = 0, cursor = 0;
  bool initialPage = true;
  @override
  void initState() {
    super.initState();
    matches = List.generate(widget.options.length, (i) => i);
    final selected = widget.options.indexWhere(
      (v) => widget.label(v) == widget.selectedValue,
    );
    if (selected >= 0) cursor = selected;
  }

  @override
  void dispose() {
    search.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  void filter(String value) {
    final q = arNorm(value);
    setState(() {
      matches = [
        for (var i = 0; i < labels.length; i++)
          if (labels[i].contains(q)) i,
      ];
      page = 0;
      cursor = 0;
      initialPage = false;
    });
  }

  void select(int i) => Navigator.of(context).pop(widget.options[matches[i]]);
  @override
  Widget build(BuildContext context) {
    final g = GlassColors.of(context);
    final media = MediaQuery.of(context);
    final size = media.size;
    final width = math.min(420.0, size.width - 32);
    final availableHeight = size.height - media.viewInsets.bottom - 32;
    final rowHeight = math.max(40.0, media.textScaler.scale(16) * 1.6 + 12);
    final pageSize = math.max(
      1,
      ((math.min(400.0, availableHeight) - 166) / rowHeight).floor(),
    );
    if (initialPage) {
      page = cursor ~/ pageSize;
      initialPage = false;
    }
    final pageCount = math.max(1, (matches.length / pageSize).ceil());
    final currentPage = page.clamp(0, pageCount - 1);
    final start = currentPage * pageSize;
    final end = math.min(start + pageSize, matches.length);
    final height = 166 + math.max(1, end - start) * rowHeight;
    final below = widget.anchor.bottom + 6;
    final top = below + height <= size.height - 16
        ? below
        : math.max(16.0, widget.anchor.top - height - 6);
    final left = (widget.anchor.right - width).clamp(
      16.0,
      size.width - width - 16,
    );
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            width: width,
            child: Focus(
              onKeyEvent: (_, event) {
                if (event is! KeyDownEvent) return KeyEventResult.ignored;
                if (event.logicalKey == LogicalKeyboardKey.escape) {
                  Navigator.of(context).pop();
                  return KeyEventResult.handled;
                }
                if (!searchFocus.hasFocus) return KeyEventResult.ignored;
                if (matches.isEmpty) return KeyEventResult.ignored;
                if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
                    event.logicalKey == LogicalKeyboardKey.arrowUp) {
                  final delta = event.logicalKey == LogicalKeyboardKey.arrowDown
                      ? 1
                      : -1;
                  setState(() {
                    cursor = (cursor + delta).clamp(0, matches.length - 1);
                    page = cursor ~/ pageSize;
                  });
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.enter) {
                  select(cursor.clamp(start, end - 1));
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Material(
                elevation: 12,
                shadowColor: Colors.black26,
                color: g.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: g.line),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              widget.title,
                              style: TextStyle(
                                color: g.brandText,
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          Text(
                            '${matches.length} / ${widget.options.length}',
                            style: TextStyle(color: g.mut2, fontSize: 12),
                          ),
                          SizedBox(
                            width: 32,
                            height: 32,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              tooltip: 'إغلاق',
                              onPressed: () => Navigator.of(context).pop(),
                              icon: const Icon(Icons.close, size: 17),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        key: const Key('choice-search'),
                        controller: search,
                        focusNode: searchFocus,
                        autofocus: true,
                        onChanged: filter,
                        style: const TextStyle(fontSize: 14),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'ابحث بالاسم…',
                          prefixIcon: const Icon(Icons.search, size: 19),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          contentPadding: const EdgeInsets.all(10),
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (matches.isEmpty)
                        SizedBox(
                          height: rowHeight,
                          child: const Center(child: Text('لا توجد نتائج')),
                        )
                      else
                        for (var i = start; i < end; i++)
                          SizedBox(
                            height: rowHeight,
                            child: Material(
                              color:
                                  cursor == i ||
                                      widget.label(
                                            widget.options[matches[i]],
                                          ) ==
                                          widget.selectedValue
                                  ? g.brand600.withValues(alpha: .09)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(6),
                              child: InkWell(
                                onTap: () => select(i),
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          widget.label(
                                            widget.options[matches[i]],
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            color: g.ink,
                                          ),
                                        ),
                                      ),
                                      if (widget.label(
                                            widget.options[matches[i]],
                                          ) ==
                                          widget.selectedValue)
                                        Icon(
                                          Icons.check,
                                          size: 17,
                                          color: g.brandIcon,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      const Divider(height: 12),
                      Row(
                        children: [
                          IconButton(
                            key: const Key('choice-prev'),
                            tooltip: 'الصفحة السابقة',
                            visualDensity: VisualDensity.compact,
                            onPressed: currentPage == 0
                                ? null
                                : () => setState(() {
                                    page = currentPage - 1;
                                    cursor = page * pageSize;
                                  }),
                            icon: const Icon(Icons.chevron_right, size: 20),
                          ),
                          Expanded(
                            child: Text(
                              'صفحة ${currentPage + 1} من $pageCount',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: g.mut),
                            ),
                          ),
                          IconButton(
                            key: const Key('choice-next'),
                            tooltip: 'الصفحة التالية',
                            visualDensity: VisualDensity.compact,
                            onPressed: currentPage + 1 >= pageCount
                                ? null
                                : () => setState(() {
                                    page = currentPage + 1;
                                    cursor = page * pageSize;
                                  }),
                            icon: const Icon(Icons.chevron_left, size: 20),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
