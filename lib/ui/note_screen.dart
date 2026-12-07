import 'package:material_ui/material_ui.dart';

import '../print/print_source.dart';
import 'preview_screen.dart';
import 'theme.dart';
import 'widgets.dart';

class NoteScreen extends StatefulWidget {
  const NoteScreen({super.key});

  @override
  State<NoteScreen> createState() => _NoteScreenState();
}

class _NoteScreenState extends State<NoteScreen> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  bool _large = false;
  bool _bold = true;

  @override
  void initState() {
    super.initState();
    _body.addListener(() => setState(() {}));
    _title.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  bool get _empty => _title.text.trim().isEmpty && _body.text.trim().isEmpty;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            TopBar(
              title: 'Quick note',
              trailing: Pill(
                'Clear',
                color: AppColors.danger,
                onTap: () {
                  _title.clear();
                  _body.clear();
                },
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  AppCard(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
                    child: Column(
                      children: [
                        TextField(
                          controller: _title,
                          style: AppText.title,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: const InputDecoration(
                            hintText: 'Title',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding: EdgeInsets.symmetric(vertical: 8),
                          ),
                        ),
                        Divider(height: 1, color: AppColors.border),
                        TextField(
                          controller: _body,
                          minLines: 8,
                          maxLines: null,
                          style: AppText.body,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: const InputDecoration(
                            hintText: 'Type or paste your text…',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding: EdgeInsets.symmetric(vertical: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Column(
                      children: [
                        SettingRow(
                          icon: Icons.format_size_rounded,
                          title: 'Text size',
                          subtitle: 'Print size',
                          trailing: Segmented<bool>(
                            options: const {false: 'Normal', true: 'Large'},
                            value: _large,
                            onChanged: (v) => setState(() => _large = v),
                          ),
                        ),
                        SettingRow(
                          icon: Icons.format_bold_rounded,
                          title: 'Bold title',
                          subtitle: 'First line in bold',
                          divider: false,
                          trailing: Switch(value: _bold, onChanged: (v) => setState(() => _bold = v)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            BottomBar(
              child: LlButton(
                label: 'Preview & print',
                icon: Icons.print_rounded,
                onPressed: _empty
                    ? null
                    : () {
                        FocusScope.of(context).unfocus();
                        final src = TextNoteSource(
                          noteTitle: _title.text,
                          body: _body.text,
                          large: _large,
                          boldTitle: _bold,
                          fontFamily: AppText.family,
                        );
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => PreviewScreen(source: src)));
                      },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
