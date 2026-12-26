// Keep compatibility with Flutter releases that ship Material in the SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class SongSearchField extends StatefulWidget {
  const SongSearchField({
    super.key,
    required this.controller,
    this.label = 'Search by title or artist',
    this.enabled = true,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<SongSearchField> createState() => _SongSearchFieldState();
}

class _SongSearchFieldState extends State<SongSearchField> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_selectQuery);
  }

  void _selectQuery() {
    if (!_focus.hasFocus) return;
    final controller = widget.controller;
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: widget.controller,
      focusNode: _focus,
      enabled: widget.enabled,
      maxLength: 96,
      textInputAction: TextInputAction.search,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      decoration: InputDecoration(
        hintText: widget.label,
        counterText: '',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: widget.controller,
          builder: (_, value, _) => value.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  tooltip: 'Clear search',
                  onPressed: widget.enabled
                      ? () {
                          widget.controller.clear();
                          widget.onChanged?.call('');
                        }
                      : null,
                  icon: const Icon(Icons.close),
                ),
        ),
      ),
    );
    final submit = widget.onSubmitted;
    if (submit == null) return field;
    return Row(
      children: [
        Expanded(child: field),
        const SizedBox(width: 8),
        FilledButton.tonal(
          onPressed: widget.enabled
              ? () {
                  _focus.unfocus();
                  submit(widget.controller.text);
                }
              : null,
          child: const Text('Search'),
        ),
      ],
    );
  }
}
