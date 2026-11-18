/// حقل اسم حجز مع قائمة قصيرة بآخر المرضى: سهم على يسار الحقل، قائمة
/// منبثقة لا تعرض أكثر من أربعة أسماء دفعة واحدة ويمكن تمريرها حتى عشرين.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/search/normalize.dart' show normalizeSearchName;
import '../../core/theme/phone_glass_theme.dart';

/// أقصى عددٍ لاقتراحات آخر المرضى في القائمة المنبثقة.
const int kMaxRecentPatientOptions = 20;

class RecentPatientNameField extends StatefulWidget {
  const RecentPatientNameField({
    super.key,
    required this.fieldId,
    required this.controller,
    required this.focusNode,
    required this.recentNames,
    required this.onSelected,
    required this.decoration,
    this.onChanged,
    this.style,
    this.keyboardType,
    this.textInputAction,
    this.onSubmitted,
    this.autofocus = false,
  });

  final String fieldId;
  final TextEditingController controller;
  final FocusNode focusNode;
  final List<String> recentNames;
  final ValueChanged<String> onSelected;
  final InputDecoration decoration;
  final ValueChanged<String>? onChanged;
  final TextStyle? style;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;

  @override
  State<RecentPatientNameField> createState() => _RecentPatientNameFieldState();
}

class _RecentPatientNameFieldState extends State<RecentPatientNameField> {
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;
  double _width = 280;
  Timer? _debounce;
  String _debouncedQuery = '';

  @override
  void initState() {
    super.initState();
    _debouncedQuery = normalizeSearchName(widget.controller.text);
  }

  List<String> get _options {
    final query = _debouncedQuery;
    final seen = <String>{};
    return [
      for (final raw in widget.recentNames)
        if (raw.trim().isNotEmpty &&
            (query.isEmpty || normalizeSearchName(raw).contains(query)) &&
            seen.add(raw.trim()))
          raw.trim(),
    ].take(kMaxRecentPatientOptions).toList();
  }

  void _refresh() => _entry?.markNeedsBuild();

  void _onInputChanged(String value) {
    widget.onChanged?.call(value);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      _debouncedQuery = normalizeSearchName(widget.controller.text);
      _refresh();
    });
  }

  void _show() {
    _debounce?.cancel();
    _debouncedQuery = normalizeSearchName(widget.controller.text);
    if (_options.isEmpty) return;
    widget.focusNode.requestFocus();
    if (_entry != null) {
      _refresh();
      return;
    }
    _entry = OverlayEntry(builder: (context) {
      final names = _options;
      if (names.isEmpty) return const SizedBox.shrink();
      const rowHeight = 46.0;
      final height = names.length.clamp(1, 4) * rowHeight;
      return Positioned.fill(
        child: TapRegion(
          onTapOutside: (_) => _hide(),
          child: Stack(children: [
            CompositedTransformFollower(
              link: _link,
              showWhenUnlinked: false,
              // RTL: align the popup to the right edge (input start), not
              // the left edge occupied by the arrow button.
              targetAnchor: Alignment.bottomRight,
              followerAnchor: Alignment.topRight,
              offset: const Offset(0, 4),
              child: Material(
                elevation: 8,
                color: GlassColors.of(context).surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: GlassColors.of(context).line),
                ),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  key: Key('${widget.fieldId}-recent-menu'),
                  width: _width,
                  height: height,
                  child: ListView.builder(
                    padding: EdgeInsets.zero,
                    itemCount: names.length,
                    itemBuilder: (context, i) => ListTile(
                      key: Key('${widget.fieldId}-recent-$i'),
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: Icon(Icons.person_outline_rounded,
                          size: 18, color: GlassColors.of(context).brandIcon),
                      title: Text(names[i],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: const TextStyle(fontSize: 12.5)),
                      onTap: () {
                        widget.controller.value = TextEditingValue(
                          text: names[i],
                          selection: TextSelection.collapsed(offset: names[i].length),
                        );
                        widget.onSelected(names[i]);
                        _hide();
                      },
                    ),
                  ),
                ),
              ),
            ),
          ]),
        ),
      );
    });
    Overlay.of(context).insert(_entry!);
  }

  void _hide() {
    _entry?.remove();
    _entry = null;
  }

  @override
  void didUpdateWidget(covariant RecentPatientNameField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _debouncedQuery = normalizeSearchName(widget.controller.text);
    }
    if (oldWidget.recentNames != widget.recentNames) _refresh();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _hide();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          _width = constraints.maxWidth;
          return CompositedTransformTarget(
            link: _link,
            child: Row(children: [
              Expanded(
                child: TextField(
                  key: Key(widget.fieldId),
                  controller: widget.controller,
                  focusNode: widget.focusNode,
                  autofocus: widget.autofocus,
                  style: widget.style,
                  keyboardType: widget.keyboardType,
                  textInputAction: widget.textInputAction,
                  onSubmitted: widget.onSubmitted,
                  onChanged: _onInputChanged,
                  decoration: widget.decoration,
                ),
              ),
              IconButton(
                key: Key('${widget.fieldId}-recent-open'),
                tooltip: 'اختيار من آخر المرضى',
                visualDensity: VisualDensity.compact,
                onPressed: _show,
                icon: Icon(Icons.keyboard_arrow_down_rounded,
                    color: GlassColors.of(context).brandIcon),
              ),
            ]),
          );
        },
      );
}
