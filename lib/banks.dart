import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/bank.dart';
import 'package:stom_pi_hmi/bank_editor.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

final log = Logger('Banks');

/// Bank picker and bank management.
///
/// The list comes from the host (`b` command) with the bundle lists from
/// banks.json merged in by the parent; the ids are the ones the host expects in
/// `pb <bank> <pedalboard>`. User banks can be edited (contents/delete) through
/// [BankEditorPage]; the All/factory banks are read-only.
class BanksWidget extends StatefulWidget {
  final int selectedBankId;
  final List<Bank> banks;
  final bool loading;
  final HMIServer? hmiServer;
  final void Function(Bank bank) onBankSelected;

  const BanksWidget({
    super.key,
    required this.selectedBankId,
    required this.banks,
    required this.onBankSelected,
    this.hmiServer,
    this.loading = false,
  });

  @override
  State<BanksWidget> createState() => _BanksWidgetState();
}

class _BanksWidgetState extends State<BanksWidget> {
  Future<void> _editBank(Bank bank) async {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    final deleted = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (context) => BankEditorPage(
          hmiServer: hmi,
          bank: bank,
          banks: widget.banks,
        ),
      ),
    );

    // Deleting shifts ids and the counts in banks.json; ask for both again.
    hmi.getBanks();
    if (deleted == true) {
      log.info('Bank ${bank.id} deleted');
    }
  }

  Future<void> _createBank() async {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    final controller = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('New bank'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Bank name',
              hintText: 'Enter a bank name',
            ),
            textCapitalization: TextCapitalization.words,
            onSubmitted: (value) => Navigator.pop(context, value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('Create'),
            ),
          ],
        );
      },
    );

    final clean = title?.trim() ?? '';
    if (clean.isEmpty || !mounted) return;

    final ok = await hmi.createBank(clean);
    if (!mounted) return;

    if (ok) {
      hmi.getBanks();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Bank "$clean" created')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not create the bank (name already used?)'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.loading && widget.banks.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (widget.banks.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('No banks available'),
            if (widget.hmiServer != null) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _createBank,
                icon: const Icon(Icons.create_new_folder),
                label: const Text('New bank'),
              ),
            ],
          ],
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Banks',
                  style: TextStyle(fontSize: 14, color: Colors.grey),
                ),
              ),
              if (widget.hmiServer != null)
                OutlinedButton.icon(
                  onPressed: _createBank,
                  icon: const Icon(Icons.create_new_folder, size: 18),
                  label: const Text('New bank'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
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
                  overflow: TextOverflow.ellipsis,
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
                      : (bank.isReadOnly || bank.isAllPedalboards
                          ? 'All available pedalboards'
                          : ''),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isSelected)
                      Icon(Icons.check,
                          color: Theme.of(context).colorScheme.primary),
                    if (bank.canEditContents && widget.hmiServer != null)
                      PopupMenuButton<String>(
                        tooltip: 'Bank actions',
                        onSelected: (value) {
                          if (value == 'edit') _editBank(bank);
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(
                            value: 'edit',
                            child: Text('Edit contents'),
                          ),
                        ],
                      ),
                  ],
                ),
                onTap: () {
                  log.info('Selected bank: ${bank.title} (id=${bank.id})');
                  widget.onBankSelected(bank);
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
