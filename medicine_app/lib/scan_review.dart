import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'scan_tools.dart';

class ScanReviewPage extends StatefulWidget {
  final List<ScanItem> items;
  const ScanReviewPage({super.key, required this.items});
  @override
  State<ScanReviewPage> createState() => _ScanReviewPageState();
}

class _ScanReviewPageState extends State<ScanReviewPage> {
  @override
  void dispose() {
    for (final i in widget.items) {
      i.name.dispose();
      i.dosage.dispose();
    }
    super.dispose();
  }

  void snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> pickTime(ScanItem item, int? index) async {
    final t = await showTimePicker(
        context: context,
        initialTime: index == null ? TimeOfDay.now() : item.times[index]);
    if (t == null || !mounted) return;
    setState(() {
      if (index == null) {
        item.times.add(t);
      } else {
        item.times[index] = t;
      }
      item.times.sort(
          (a, b) => (a.hour * 60 + a.minute).compareTo(b.hour * 60 + b.minute));
    });
  }

  void confirm() {
    final chosen = widget.items.where((i) => i.selected).toList();
    if (chosen.isEmpty) {
      snack('nothing_selected'.tr());
      return;
    }
    for (final i in chosen) {
      if (i.name.text.trim().isEmpty) {
        snack('name'.tr());
        return;
      }
      if (i.times.isEmpty) {
        snack('${'need_time'.tr()} ${i.name.text}');
        return;
      }
    }
    Navigator.pop(
      context,
      chosen
          .map((i) => ScanPick(i.name.text.trim(), i.dosage.text.trim(), i.food,
              List.of(i.times)))
          .toList(),
    );
  }

  Widget _line(IconData icon, Color color, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(
              child: Text(text, style: TextStyle(fontSize: 12, color: color))),
        ]),
      );

  Widget _status(ScanItem item) {
    final lines = <Widget>[];
    if (!item.matched) {
      lines.add(_line(Icons.help_outline, Colors.orange, 'check_manually'.tr()));
    } else if (item.match < 100) {
      lines.add(_line(Icons.warning_amber, Colors.orange,
          'match_close'.tr(args: ['${item.match}'])));
    } else {
      lines.add(_line(Icons.check_circle, Colors.teal, 'match_ok'.tr()));
    }
    if (item.ocrConf > 0 && item.ocrConf < 0.7) {
      lines.add(_line(Icons.visibility_off, Colors.orange,
          'blurry'.tr(args: [(item.ocrConf * 100).round().toString()])));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines);
  }

  Widget _card(ScanItem item) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Checkbox(
                  value: item.selected,
                  onChanged: (v) => setState(() => item.selected = v ?? false),
                ),
                Expanded(
                  child: TextField(
                    controller: item.name,
                    decoration: InputDecoration(labelText: 'name'.tr()),
                  ),
                ),
              ]),
              if (item.info.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(item.info,
                      style: Theme.of(context).textTheme.bodySmall),
                ),
              _status(item),
              TextField(
                controller: item.dosage,
                decoration: InputDecoration(labelText: 'dosage'.tr()),
              ),
              const SizedBox(height: 8),
              Text('food'.tr(), style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                children: ['', 'before', 'after', 'with']
                    .map((f) => ChoiceChip(
                          label: Text(foodLabel(f)),
                          selected: item.food == f,
                          onSelected: (_) => setState(() => item.food = f),
                        ))
                    .toList(),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 4, children: [
                for (var k = 0; k < item.times.length; k++)
                  InputChip(
                    label: Text(item.times[k].format(context)),
                    onPressed: () => pickTime(item, k),
                    onDeleted: () => setState(() => item.times.removeAt(k)),
                  ),
                ActionChip(
                  avatar: const Icon(Icons.add, size: 18),
                  label: Text('add_time'.tr()),
                  onPressed: () => pickTime(item, null),
                ),
              ]),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final count = widget.items.where((i) => i.selected).length;
    return Scaffold(
      appBar: AppBar(title: Text('scan_review'.tr())),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('scan_hint'.tr(),
                style: Theme.of(context).textTheme.bodySmall),
          ),
          ...widget.items.map(_card),
          const SizedBox(height: 16),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(
            onPressed: confirm,
            child: Text('${'add_selected'.tr()} ($count)'),
          ),
        ),
      ),
    );
  }
}