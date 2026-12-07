import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/bank.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

final _log = Logger('BankEditor');

/// Edit the contents of one user bank: reorder, remove and add pedalboards,
/// merge other banks into it, or delete the bank.
///
/// Uses the reference HMI commands (`br`, `pbd`, `ba`, `bd`). Note that mod-ui
/// keeps bank *order* changes in memory only (see
/// [HMIServer.reorderPedalboardInBank]); the next bank operation that saves
/// `banks.json` writes them out.
class BankEditorPage extends StatefulWidget {
  final HMIServer? hmiServer;
  final Bank bank;

  /// Every bank the host announced, used for the source/merge pickers.
  final List<Bank> banks;

  const BankEditorPage({
    super.key,
    this.hmiServer,
    required this.bank,
    required this.banks,
  });

  @override
  State<BankEditorPage> createState() => _BankEditorPageState();
}

class _BankEditorPageState extends State<BankEditorPage> {
  List<PedalboardEntry>? _entries;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final hmi = widget.hmiServer;
    if (hmi == null) {
      setState(() {
        _loading = false;
        _error = 'Not connected to the host';
      });
      return;
    }

    try {
      final entries = await hmi.listPedalboards(widget.bank.id);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      _log.warning('Could not list bank ${widget.bank.id}: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not read the bank';
      });
    }
  }

  /// Re-read this bank and let the rest of the app catch up (the bank list
  /// counts come from banks.json, the pedalboard view from the `p` listing).
  Future<void> _refreshAfterMutation() async {
    final hmi = widget.hmiServer;
    await _load();
    hmi?.getBanks();
    hmi?.getPedalboards(hmi.currentBankId, makeCurrent: false);
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _move(int from, int to) async {
    final entries = _entries;
    final hmi = widget.hmiServer;
    if (entries == null || hmi == null || _busy || from == to) return;

    // Reorder optimistically, then let the host's order win.
    final optimistic = List.of(entries);
    final item = optimistic.removeAt(from);
    optimistic.insert(to, item);
    setState(() {
      _entries = optimistic;
      _busy = true;
    });

    final ok = await hmi.reorderPedalboardInBank(widget.bank.id, from, to);
    if (!mounted) return;
    setState(() {
      _busy = false;
    });
    if (!ok) _snack('Could not reorder the bank');
    await _refreshAfterMutation();
  }

  Future<void> _remove(PedalboardEntry entry) async {
    final hmi = widget.hmiServer;
    if (hmi == null || _busy) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove pedalboard'),
        content: Text('Remove "${entry.title}" from "${widget.bank.title}"?\n\n'
            'The pedalboard itself is kept in All Pedalboards.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    setState(() {
      _busy = true;
    });
    final ok = await hmi.removePedalboardFromBank(widget.bank.id, entry.position);
    if (!mounted) return;
    setState(() {
      _busy = false;
    });
    _snack(ok ? 'Removed from the bank' : 'Could not remove the pedalboard');
    await _refreshAfterMutation();
  }

  Future<void> _deleteBank() async {
    final hmi = widget.hmiServer;
    if (hmi == null || _busy) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete bank'),
        content: Text('Delete "${widget.bank.title}"?\n\n'
            'Its pedalboards are kept in All Pedalboards.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    setState(() {
      _busy = true;
    });
    final ok = await hmi.deleteBank(widget.bank.id);
    if (!mounted) return;
    setState(() {
      _busy = false;
    });
    if (!ok) {
      _snack('Could not delete the bank');
      return;
    }

    // The bank list shifts; the parent re-resolves its selected bank by title.
    hmi.getBanks();
    hmi.getPedalboards(hmi.currentBankId, makeCurrent: false);
    Navigator.of(context).pop(true);
  }

  Future<void> _addPedalboards() async {
    final hmi = widget.hmiServer;
    if (hmi == null || _busy) return;

    final result = await Navigator.of(context).push<AddPedalboardsResult>(
      MaterialPageRoute(
        builder: (context) => AddPedalboardsPage(
          hmiServer: hmi,
          destination: widget.bank,
          banks: widget.banks,
        ),
      ),
    );
    if (result == null || !mounted) return;

    setState(() {
      _busy = true;
    });

    final added = await hmi.addPedalboardsToBank(
        widget.bank.id, result.sourceBankId, result.positions);

    var moved = false;
    var allRemoved = true;
    if (added && result.move) {
      // Remove from the source after the copies are in place. Highest position
      // first so earlier indices stay valid.
      final positions = List.of(result.positions)..sort((a, b) => b.compareTo(a));
      for (final position in positions) {
        if (!await hmi.removePedalboardFromBank(result.sourceBankId, position)) {
          allRemoved = false;
        }
      }
      moved = allRemoved;
    }

    if (!mounted) return;
    setState(() {
      _busy = false;
    });
    if (!added) {
      _snack('Could not add the pedalboards');
    } else if (result.move) {
      _snack(moved
          ? 'Moved ${result.positions.length} pedalboard(s)'
          : 'Copied, but could not remove every source entry');
    } else {
      _snack('Added ${result.positions.length} pedalboard(s)');
    }
    await _refreshAfterMutation();
  }

  Future<void> _mergeBanks() async {
    final hmi = widget.hmiServer;
    if (hmi == null || _busy) return;

    final candidates = widget.banks
        .where((b) => b.canEditContents && b.id != widget.bank.id)
        .toList();
    if (candidates.isEmpty) {
      _snack('No other user banks to merge');
      return;
    }

    final selected = <int>{};
    final ids = await showDialog<List<int>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Merge banks into this one'),
          content: SizedBox(
            width: 360,
            height: 240,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final bank in candidates)
                  CheckboxListTile(
                    dense: true,
                    title: Text(bank.title),
                    value: selected.contains(bank.id),
                    onChanged: (value) {
                      setLocal(() {
                        if (value == true) {
                          selected.add(bank.id);
                        } else {
                          selected.remove(bank.id);
                        }
                      });
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(context, selected.toList()),
              child: const Text('Merge'),
            ),
          ],
        ),
      ),
    );
    if (ids == null || ids.isEmpty || !mounted) return;

    setState(() {
      _busy = true;
    });
    final ok = await hmi.mergeBanksIntoBank(widget.bank.id, ids);
    if (!mounted) return;
    setState(() {
      _busy = false;
    });
    _snack(ok ? 'Banks merged' : 'Could not merge the banks');
    await _refreshAfterMutation();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.bank.title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            onPressed: _busy ? null : _addPedalboards,
            icon: const Icon(Icons.library_add),
            tooltip: 'Add pedalboards',
          ),
          PopupMenuButton<String>(
            enabled: !_busy,
            onSelected: (value) {
              if (value == 'merge') _mergeBanks();
              if (value == 'delete') _deleteBank();
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'merge', child: Text('Merge banks')),
              PopupMenuItem(value: 'delete', child: Text('Delete bank')),
            ],
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading && _entries == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final error = _error;
    if (error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(error),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      );
    }

    final entries = _entries ?? const <PedalboardEntry>[];
    if (entries.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('This bank is empty'),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy ? null : _addPedalboards,
              icon: const Icon(Icons.library_add),
              label: const Text('Add pedalboards'),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        if (_busy) const LinearProgressIndicator(),
        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            itemCount: entries.length,
            onReorder: (oldIndex, newIndex) {
              // Flutter reports the insertion point after removal.
              if (newIndex > oldIndex) newIndex -= 1;
              _move(oldIndex, newIndex);
            },
            itemBuilder: (context, index) {
              final entry = entries[index];
              return ListTile(
                key: ValueKey('${entry.position}:${entry.title}'),
                leading: ReorderableDragStartListener(
                  index: index,
                  child: const Icon(Icons.drag_handle),
                ),
                title: Text(entry.title, overflow: TextOverflow.ellipsis),
                subtitle: Text('Position ${index + 1} of ${entries.length}'),
                trailing: IconButton(
                  onPressed: _busy ? null : () => _remove(entry),
                  icon: const Icon(Icons.remove_circle_outline),
                  tooltip: 'Remove from bank',
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// What the add page returns: entries of [sourceBankId] (0-based positions) to
/// append to the destination, and whether to remove them from the source.
class AddPedalboardsResult {
  final int sourceBankId;
  final List<int> positions;
  final bool move;

  const AddPedalboardsResult(this.sourceBankId, this.positions, this.move);
}

/// Pick a source bank, then the pedalboards to add (or move) into [destination].
class AddPedalboardsPage extends StatefulWidget {
  final HMIServer hmiServer;
  final Bank destination;
  final List<Bank> banks;

  const AddPedalboardsPage({
    super.key,
    required this.hmiServer,
    required this.destination,
    required this.banks,
  });

  @override
  State<AddPedalboardsPage> createState() => _AddPedalboardsPageState();
}

class _AddPedalboardsPageState extends State<AddPedalboardsPage> {
  Bank? _source;
  List<PedalboardEntry>? _entries;
  bool _loading = false;
  String? _error;
  final Set<int> _selected = {};
  bool _move = false;

  Future<void> _selectSource(Bank source) async {
    setState(() {
      _source = source;
      _entries = null;
      _loading = true;
      _error = null;
      _selected.clear();
      _move = false;
    });

    try {
      final entries = await widget.hmiServer.listPedalboards(source.id);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (e) {
      _log.warning('Could not list bank ${source.id}: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not read the bank';
      });
    }
  }

  void _confirm() {
    final source = _source;
    if (source == null || _selected.isEmpty) return;
    final positions = _selected.toList()..sort();
    Navigator.of(context).pop(AddPedalboardsResult(
      source.id,
      positions,
      _move && source.canEditContents,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    return Scaffold(
      appBar: AppBar(
        title: Text(source == null
            ? 'Add pedalboards'
            : 'From ${source.title}'),
        leading: source == null
            ? null
            : IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () {
                  setState(() {
                    _source = null;
                    _entries = null;
                    _selected.clear();
                    _move = false;
                  });
                },
              ),
        actions: [
          if (source != null)
            TextButton(
              onPressed: _selected.isEmpty ? null : _confirm,
              child: Text(_move ? 'Move (${_selected.length})' : 'Add (${_selected.length})'),
            ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    final source = _source;
    if (source == null) return _buildSourceList();

    if (_loading) return const Center(child: CircularProgressIndicator());

    final error = _error;
    if (error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(error),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => _selectSource(source),
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    final entries = _entries ?? const <PedalboardEntry>[];
    if (entries.isEmpty) {
      return const Center(child: Text('This bank is empty'));
    }

    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            itemCount: entries.length,
            itemBuilder: (context, index) {
              final entry = entries[index];
              final selected = _selected.contains(entry.position);
              return CheckboxListTile(
                value: selected,
                title: Text(entry.title, overflow: TextOverflow.ellipsis),
                subtitle: Text(source.title, overflow: TextOverflow.ellipsis),
                onChanged: (value) {
                  setState(() {
                    if (value == true) {
                      _selected.add(entry.position);
                    } else {
                      _selected.remove(entry.position);
                    }
                  });
                },
              );
            },
          ),
        ),
        if (source.canEditContents)
          CheckboxListTile(
            value: _move,
            title: const Text('Move instead of copy'),
            subtitle: const Text('Remove the selected boards from the source bank'),
            onChanged: (value) => setState(() => _move = value == true),
          ),
      ],
    );
  }

  Widget _buildSourceList() {
    final sources = widget.banks
        .where((b) => b.canBeSource && b.id != widget.destination.id)
        .toList();
    if (sources.isEmpty) {
      return const Center(child: Text('No bank to copy from'));
    }

    return ListView.builder(
      itemCount: sources.length,
      itemBuilder: (context, index) {
        final bank = sources[index];
        return ListTile(
          leading: Icon(bank.isAllPedalboards ? Icons.library_music : Icons.folder_open),
          title: Text(bank.title, overflow: TextOverflow.ellipsis),
          subtitle: Text(bank.isAllPedalboards
              ? 'All available pedalboards'
              : (bank.pedalboardBundles.isNotEmpty
                  ? '${bank.pedalboardBundles.length} pedalboards'
                  : '')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _selectSource(bank),
        );
      },
    );
  }
}
