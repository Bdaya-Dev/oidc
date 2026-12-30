import 'dart:async';

import 'package:flutter/material.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_example/app_state.dart' as app_state;
import 'package:oidc_example/flow_outcome.dart';

/// Several managers sharing one native browser.
///
/// Add managers, select some, and start their logins or logouts together:
/// on Android, iOS and macOS the flows run one after another (each manager's
/// card shows its own native browser events only), and nothing is cancelled
/// unless you ask. Each card can also cancel its manager's flow, dispose the
/// manager mid-flow, or try signInSilent(); the last result line names the
/// typed error when there is one (timeout, interaction in progress, silent
/// sign-in unavailable, superseded).
class ManagersPage extends StatefulWidget {
  const ManagersPage({super.key});

  @override
  State<ManagersPage> createState() => _ManagersPageState();
}

class _ManagersPageState extends State<ManagersPage> {
  final _selected = <OidcUserManager>{};
  final _events = <OidcUserManager, List<String>>{};
  final _outcome = <OidcUserManager, String>{};
  final _busy = <OidcUserManager, int>{};
  final _subs = <OidcUserManager, StreamSubscription<OidcEvent>>{};

  // Options for the next manager the page adds.
  OidcInteractiveFlowMode _mode = OidcInteractiveFlowMode.queue;
  bool _shortTimeout = false;
  bool _allowVisiblePromptNone = false;
  int _counter = 1;

  @override
  void dispose() {
    for (final sub in _subs.values) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }

  void _watch(OidcUserManager manager) {
    if (_subs.containsKey(manager)) return;
    _subs[manager] = manager.events().listen((event) {
      if (event is! OidcNativeBrowserEvent || !mounted) return;
      setState(() {
        final log = _events.putIfAbsent(manager, () => [])
          ..insert(0, describeNativeEventForLog(event));
        if (log.length > 8) log.removeLast();
      });
    });
  }

  Future<void> _run(
    OidcUserManager manager,
    String action,
    Future<Object?> Function() flow,
  ) async {
    setState(() {
      _busy[manager] = (_busy[manager] ?? 0) + 1;
      _outcome[manager] = '$action: running...';
    });
    String line;
    try {
      await manager.init();
      _watch(manager);
      line = describeFlowOutcome(action: action, result: await flow());
    } on Object catch (e) {
      line = describeFlowOutcome(action: action, error: e);
    }
    if (!mounted) return;
    setState(() {
      _busy[manager] = (_busy[manager] ?? 1) - 1;
      _outcome[manager] = line;
    });
  }

  Future<void> _login(OidcUserManager m) =>
      _run(m, 'login', m.loginAuthorizationCodeFlow);

  Future<void> _logout(OidcUserManager m) => _run(m, 'logout', () async {
    await m.logout();
    return null;
  });

  Future<void> _silent(OidcUserManager m) =>
      _run(m, 'signInSilent', m.signInSilent);

  Future<void> _cancel(OidcUserManager m) async {
    await m.cancelInteraction();
    if (mounted) setState(() => _outcome[m] = 'cancelInteraction() sent');
  }

  Future<void> _dispose(OidcUserManager m) async {
    await _subs.remove(m)?.cancel();
    if (app_state.currentManagerRx.value == m) {
      app_state.currentManagerRx.value = app_state.duendeManager;
    }
    app_state.managersRx.value = [
      ...app_state.managersRx.value.where((other) => other != m),
    ];
    setState(() {
      _selected.remove(m);
      _events.remove(m);
      _outcome.remove(m);
    });
    // Any flow it still had open ends with null.
    await m.dispose();
  }

  void _addManager() {
    final id = 'duende-${_counter++}';
    final manager = app_state.createDuendeManager(
      id: id,
      interactiveFlowMode: _mode,
      flowTimeoutSeconds: _shortTimeout ? 10 : null,
      allowVisiblePromptNoneOnNative: _allowVisiblePromptNone,
    );
    app_state.managersRx.value = [...app_state.managersRx.value, manager];
    setState(() => _selected.add(manager));
  }

  Future<void> _together(Future<void> Function(OidcUserManager) action) =>
      Future.wait(_selected.map(action));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app_state.managersRx,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final managers = app_state.managersRx.value;
    _selected.retainWhere(managers.contains);
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(8),
      children: [
        Text('Multiple managers', style: theme.textTheme.titleLarge),
        const Text(
          'Select managers and run their flows together. On Android, iOS and '
          'macOS they share one browser and wait for each other.',
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<OidcInteractiveFlowMode>(
              key: const Key('managers.mode'),
              value: _mode,
              onChanged: (v) => setState(() => _mode = v ?? _mode),
              items: [
                for (final m in OidcInteractiveFlowMode.values)
                  DropdownMenuItem(value: m, child: Text('mode: ${m.name}')),
              ],
            ),
            FilterChip(
              label: const Text('10 s flow timeout'),
              selected: _shortTimeout,
              onSelected: (v) => setState(() => _shortTimeout = v),
            ),
            FilterChip(
              label: const Text('visible prompt=none on native'),
              selected: _allowVisiblePromptNone,
              onSelected: (v) => setState(() => _allowVisiblePromptNone = v),
            ),
            ElevatedButton.icon(
              key: const Key('managers.add'),
              onPressed: _addManager,
              icon: const Icon(Icons.add),
              label: const Text('Add manager'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              key: const Key('managers.loginSelected'),
              onPressed: _selected.isEmpty ? null : () => _together(_login),
              child: Text('Log in ${_selected.length} at once'),
            ),
            FilledButton(
              key: const Key('managers.logoutSelected'),
              onPressed: _selected.isEmpty ? null : () => _together(_logout),
              child: Text('Log out ${_selected.length} at once'),
            ),
            const OutlinedButton(
              key: Key('managers.cancelAll'),
              onPressed: OidcFlutter.cancelAllInteractions,
              child: Text('Cancel all interactions'),
            ),
          ],
        ),
        const Divider(),
        for (final manager in managers)
          _ManagerCard(
            key: ValueKey('managers.card.${manager.interactionOwnerId}'),
            manager: manager,
            selected: _selected.contains(manager),
            busy: (_busy[manager] ?? 0) > 0,
            outcome: _outcome[manager],
            events: _events[manager] ?? const [],
            canDispose: manager != app_state.duendeManager,
            onSelected: (v) => setState(
              () => v ? _selected.add(manager) : _selected.remove(manager),
            ),
            onLogin: () => _login(manager),
            onLogout: () => _logout(manager),
            onSilent: () => _silent(manager),
            onCancel: () => _cancel(manager),
            onDispose: () => _dispose(manager),
          ),
      ],
    );
  }
}

class _ManagerCard extends StatelessWidget {
  const _ManagerCard({
    required this.manager,
    required this.selected,
    required this.busy,
    required this.outcome,
    required this.events,
    required this.canDispose,
    required this.onSelected,
    required this.onLogin,
    required this.onLogout,
    required this.onSilent,
    required this.onCancel,
    required this.onDispose,
    super.key,
  });

  final OidcUserManager manager;
  final bool selected;
  final bool busy;
  final String? outcome;
  final List<String> events;
  final bool canDispose;
  final ValueChanged<bool> onSelected;
  final VoidCallback onLogin;
  final VoidCallback onLogout;
  final VoidCallback onSilent;
  final VoidCallback onCancel;
  final VoidCallback onDispose;

  @override
  Widget build(BuildContext context) {
    final settings = manager.settings;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Checkbox(
                  value: selected,
                  onChanged: (v) => onSelected(v ?? false),
                ),
                Expanded(
                  child: Text(
                    '${manager.id ?? manager.interactionOwnerId} '
                    '(${settings.interactiveFlowMode.name}'
                    '${settings.allowVisiblePromptNoneOnNative ? ', visible prompt=none' : ''})',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (busy)
                  const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            StreamBuilder<OidcUser?>(
              stream: manager.userChanges(),
              builder: (context, snapshot) => Text(
                snapshot.data == null
                    ? 'signed out'
                    : 'signed in as ${snapshot.data!.claims.subject}',
              ),
            ),
            if (outcome != null)
              Text(outcome!, key: ValueKey('managers.outcome.${manager.id}')),
            Wrap(
              spacing: 4,
              children: [
                TextButton(onPressed: onLogin, child: const Text('Login')),
                TextButton(onPressed: onLogout, child: const Text('Logout')),
                TextButton(
                  onPressed: onSilent,
                  child: const Text('signInSilent'),
                ),
                TextButton(
                  onPressed: onCancel,
                  child: const Text('cancelInteraction'),
                ),
                if (canDispose)
                  TextButton(
                    onPressed: onDispose,
                    child: const Text('Dispose'),
                  ),
              ],
            ),
            if (events.isNotEmpty) ...[
              const Text('Native browser events (this manager only):'),
              for (final e in events)
                Text(e, style: Theme.of(context).textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }
}
