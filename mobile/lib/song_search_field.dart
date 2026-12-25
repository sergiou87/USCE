// Keep compatibility with Flutter releases that ship Material in the SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class SongSearchField extends StatefulWidget {
  const SongSearchField({
    super.key,
    required this.controller,
    required this.label,
    required this.onClear,
    this.enabled = true,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final VoidCallback onClear;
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
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    focusNode: _focus,
    enabled: widget.enabled,
    textInputAction: TextInputAction.search,
    onChanged: widget.onChanged,
    onSubmitted: widget.onSubmitted,
    decoration: InputDecoration(
      labelText: widget.label,
      prefixIcon: switch (widget.onSubmitted) {
        final submit? => IconButton(
          tooltip: 'Buscar',
          onPressed: widget.enabled
              ? () => submit(widget.controller.text)
              : null,
          icon: const Icon(Icons.search),
        ),
        null => const Icon(Icons.search),
      },
      suffixIcon: ValueListenableBuilder<TextEditingValue>(
        valueListenable: widget.controller,
        builder: (_, value, _) => value.text.isEmpty
            ? const SizedBox.shrink()
            : IconButton(
                tooltip: 'Borrar búsqueda',
                onPressed: widget.enabled
                    ? () {
                        widget.controller.clear();
                        widget.onClear();
                      }
                    : null,
                icon: const Icon(Icons.close),
              ),
      ),
    ),
  );
}
