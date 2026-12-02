import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/bank.dart';

final log = Logger('Banks');

/// Bank picker.
///
/// The list comes from the host (`b` command) with the bundle lists from
/// banks.json merged in by the parent; the ids are the ones the host expects in
/// `pb <bank> <pedalboard>`.
class BanksWidget extends StatefulWidget {
  final int selectedBankId;
  final List<Bank> banks;
  final bool loading;
  final void Function(Bank bank) onBankSelected;

  const BanksWidget({
    super.key,
    required this.selectedBankId,
    required this.banks,
    required this.onBankSelected,
    this.loading = false,
  });

  @override
  State<BanksWidget> createState() => _BanksWidgetState();
}

class _BanksWidgetState extends State<BanksWidget> {
  @override
  Widget build(BuildContext context) {
    if (widget.loading && widget.banks.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (widget.banks.isEmpty) {
      return const Center(child: Text('No banks available'));
    }

    return ListView.builder(
      itemCount: widget.banks.length,
      itemBuilder: (context, index) {
        final bank = widget.banks[index];

        if (bank.isDivider) {
          return const Divider(height: 1);
        }

        final isSelected = bank.id == widget.selectedBankId;

        return ListTile(
          leading: Icon(
            bank.isReadOnly ? Icons.library_music : Icons.folder,
            color: isSelected
                ? Theme.of(context).colorScheme.primary
                : (bank.isFactory ? Theme.of(context).disabledColor : null),
          ),
          title: Text(
            bank.title,
            style: TextStyle(
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              color: isSelected
                  ? Theme.of(context).colorScheme.primary
                  : (bank.isFactory ? Theme.of(context).disabledColor : null),
            ),
          ),
          subtitle: Text(
            bank.pedalboardBundles.isNotEmpty
                ? '${bank.pedalboardBundles.length} pedalboards'
                : (bank.isReadOnly ? 'All available pedalboards' : ''),
          ),
          trailing: isSelected
              ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary)
              : null,
          onTap: () {
            log.info('Selected bank: ${bank.title} (id=${bank.id})');
            widget.onBankSelected(bank);
          },
        );
      },
    );
  }
}
