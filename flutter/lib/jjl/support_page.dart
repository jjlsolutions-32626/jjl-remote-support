import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';

import 'hub.dart';
import 'pc.dart';

/// Everything the page needs from the PC and the app, so it can be tested without either.
abstract class SupportHost {
  Future<Map<String, dynamic>> diagnostics();
  Future<PsResult> run(Fix fix);

  /// Base64 JPEG, or null if it couldn't be taken.
  Future<String?> screenshot();

  /// Set by JJL's installer so nobody has to type a code. Null when there isn't one.
  Future<String?> installedSetupCode();
  Map<String, String> loadContact();
  void saveContact(Map<String, String> contact);
}

enum _Step { loading, setup, ask, working, suggest, check, ticket, sent, solved }

class SupportPage extends StatefulWidget {
  final Hub hub;
  final SupportHost host;
  const SupportPage({Key? key, required this.hub, required this.host}) : super(key: key);

  @override
  State<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends State<SupportPage> with AutomaticKeepAliveClientMixin {
  static const _examples = [
    "My printer isn't printing",
    "A website won't load",
    'My PC is running slowly',
    'I have no sound',
  ];

  final _problem = TextEditingController();
  final _code = TextEditingController();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _phone = TextEditingController();
  final _form = GlobalKey<FormState>();

  _Step _step = _Step.loading;
  String? _client;
  String _label = '';
  String _message = '';
  String _error = '';
  String _number = '';
  bool _busy = false;
  bool _urgent = false;
  String _notes = '';
  Fix? _fix;
  PsResult? _result;
  Map<String, dynamic> _diagnostics = {};
  List<Map<String, dynamic>> _tried = [];
  String? _shot;
  // Kept until a ticket is confirmed, so pressing Send again can't make two.
  String _requestId = _newId();

  static String _newId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final contact = widget.host.loadContact();
    _name.text = contact['name'] ?? '';
    _email.text = contact['email'] ?? '';
    _phone.text = contact['phone'] ?? '';
    _start();
  }

  @override
  void dispose() {
    for (final c in [_problem, _code, _name, _email, _phone]) {
      c.dispose();
    }
    super.dispose();
  }

  void _set(VoidCallback change) {
    if (mounted) setState(change);
  }

  Future<void> _start() async {
    _client = widget.hub.clientName;
    if (_client == null) {
      final code = await widget.host.installedSetupCode();
      if (code != null) {
        final r = await widget.hub.enroll(code);
        if (r.ok) _client = r.value!['client'];
      }
    }
    _set(() => _step = _client == null ? _Step.setup : _Step.ask);
  }

  Future<void> _enroll() async {
    _set(() {
      _busy = true;
      _error = '';
    });
    final r = await widget.hub.enroll(_code.text.trim());
    _set(() {
      _busy = false;
      if (r.ok) {
        _client = r.value!['client'];
        _step = _Step.ask;
      } else {
        _error = r.error;
      }
    });
  }

  void _startOver() => _set(() {
        _problem.clear();
        _diagnostics = {};
        _tried = [];
        _shot = null;
        _error = _notes = '';
        _urgent = false;
        _requestId = _newId();
        _step = _Step.ask;
      });

  void _working(String label) => _set(() {
        _label = label;
        _step = _Step.working;
      });

  void _toTicket(String message) => _set(() {
        _message = message;
        _error = '';
        _step = _Step.ticket;
      });

  Future<void> _checkPc() async {
    _working('Checking this PC');
    _diagnostics = await widget.host.diagnostics();
  }

  Future<void> _skipToTicket() async {
    await _checkPc();
    _toTicket('Send this to a JJL technician.');
  }

  Future<void> _diagnose() async {
    await _checkPc();
    _working('Looking for a fix');
    final r = await widget.hub.call('/api/diagnose',
        {'problem': _problem.text.trim(), 'diagnostics': _diagnostics, 'tried': _tried});
    if (r.status == 401) {
      _set(() {
        _error = r.error;
        _step = _Step.setup;
      });
      return;
    }
    if (!r.ok) {
      _toTicket('${r.error} You can still send this to a JJL technician.');
      return;
    }
    _notes = '${r.value!['technician_note'] ?? ''}';
    _urgent = r.value!['urgent'] == true;
    final message = '${r.value!['client_message'] ?? ''}';
    final matches = kFixes.where((f) => f.id == r.value!['fix_id']);
    if (matches.isEmpty) {
      _toTicket(message);
      return;
    }
    _set(() {
      _message = message;
      _fix = matches.first;
      _step = _Step.suggest;
    });
  }

  Future<void> _run() async {
    final fix = _fix!;
    _working(fix.title);
    final r = await widget.host.run(fix);
    final out = r.output.length > 1500 ? r.output.substring(0, 1500) : r.output;
    _tried = [
      ..._tried,
      {'fix_id': fix.id, 'ok': r.ok, 'output': out}
    ];
    _set(() {
      _result = r;
      _step = _Step.check;
    });
  }

  void _answer(bool helped) {
    _tried.last['helped'] = helped;
    if (helped) {
      _set(() => _step = _Step.solved);
    } else if (_tried.length >= 2) {
      _toTicket("Let's get a JJL technician to look at this.");
    } else {
      _diagnose();
    }
  }

  Future<void> _capture() async {
    _set(() => _busy = true);
    final shot = await widget.host.screenshot();
    _set(() {
      _busy = false;
      _shot = shot;
      _error = shot == null ? "Couldn't take the screenshot." : '';
    });
  }

  Future<void> _send() async {
    if (!_form.currentState!.validate()) return;
    _set(() {
      _busy = true;
      _error = '';
    });
    final contact = {
      'name': _name.text.trim(),
      'email': _email.text.trim(),
      'phone': _phone.text.trim(),
    };
    final r = await widget.hub.call('/api/tickets', {
      ...contact,
      'request_id': _requestId,
      'problem': _problem.text.trim(),
      'diagnostics': _diagnostics,
      'tried': _tried,
      'technician_note': _notes,
      'urgent': _urgent,
      'screenshot': _shot,
    });
    if (r.ok) widget.host.saveContact(contact);
    _set(() {
      _busy = false;
      if (r.ok) {
        _number = '${r.value!['number']}';
        _step = _Step.sent;
      } else {
        _error =
            '${r.error} Your ticket was not confirmed. Try again, or email support@jjlsolutions.com.';
      }
    });
  }

  // --- layout ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final text = Theme.of(context).textTheme;
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      alignment: Alignment.topCenter,
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Get help from JJL', style: text.headlineSmall),
            if (_client != null) Text('Set up for $_client', style: text.bodySmall),
            const SizedBox(height: 22),
            ..._body(text),
          ]),
        ),
      ),
    );
  }

  List<Widget> _body(TextTheme text) {
    switch (_step) {
      case _Step.loading:
        return [const Center(child: CircularProgressIndicator())];
      case _Step.setup:
        return [
          _input('Setup code', _code, hint: 'XXXX-XXXX-XXXX-XXXX', onSubmitted: (_) => _enroll()),
          _note('JJL gives you this code. It sets up this PC once.'),
          _errorText(),
          _actions([_primary(_busy ? 'Setting up…' : 'Set up this PC', _busy ? null : _enroll)]),
        ];
      case _Step.ask:
        return [
          _input("What's going wrong?", _problem,
              lines: 5,
              hint: "Describe it the way you'd tell a person. Include any error message you see."),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final x in _examples)
              ActionChip(label: Text(x), onPressed: () => _problem.text = x),
          ]),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _problem,
            builder: (_, v, __) {
              final ready = v.text.trim().length >= 3;
              return _actions([
                _primary('Find a fix', ready ? _diagnose : null),
                _secondary('Skip to a technician', ready ? _skipToTicket : null),
              ]);
            },
          ),
          _note("Both options check this PC's health: disk space, memory, printers, network and "
              'recent errors. "Find a fix" sends your description and those results to JJL and to '
              'an AI service. Please leave out passwords.'),
        ];
      case _Step.working:
        return [
          const SizedBox(height: 50),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 16),
          Text('$_label…', textAlign: TextAlign.center),
        ];
      case _Step.suggest:
        return [
          Text(_message, style: text.bodyLarge),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              border: Border.all(color: Theme.of(context).dividerColor),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_fix!.title, style: text.titleMedium),
              const SizedBox(height: 4),
              Text(_fix!.detail),
              if (_fix!.admin) _note('Windows will ask for administrator approval.'),
            ]),
          ),
          _actions([
            _primary(_fix!.title, _run),
            _secondary('Get a technician instead',
                () => _toTicket('Send this to a JJL technician.')),
          ]),
        ];
      case _Step.check:
        final ok = _result!.ok;
        return [
          Text(ok ? "That's done. Is the problem gone?" : "That fix didn't go through",
              style: text.titleLarge),
          const SizedBox(height: 6),
          Text(ok
              ? '${_fix!.title} finished. Try what you were doing again.'
              : _result!.output),
          _actions(ok
              ? [
                  _primary("Yes, it's fixed", () => _answer(true)),
                  _secondary('No, still a problem', () => _answer(false)),
                ]
              : [
                  _primary('Send to a technician',
                      () => _toTicket('Send this to a JJL technician.')),
                ]),
        ];
      case _Step.ticket:
        return [_ticketForm(text)];
      case _Step.sent:
        return [
          Text('Ticket $_number is with JJL', style: text.titleLarge),
          const SizedBox(height: 6),
          const Text("A technician has your description and this PC's check results. "
              'Keep the PC on if you can.'),
          _actions([_primary('Done', _startOver)]),
        ];
      case _Step.solved:
        return [
          Text('Glad that worked', style: text.titleLarge),
          const SizedBox(height: 6),
          const Text('No ticket was sent.'),
          _actions([_primary('Done', _startOver)]),
        ];
    }
  }

  Widget _ticketForm(TextTheme text) => Form(
        key: _form,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(_message, style: text.bodyLarge),
          const SizedBox(height: 16),
          _input("What's going wrong?", _problem,
              lines: 3,
              check: (v) => v.trim().length < 3 ? 'Describe the problem' : null),
          const SizedBox(height: 14),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: _input('Your name', _name,
                    check: (v) => v.trim().isEmpty ? 'Enter your name' : null)),
            const SizedBox(width: 14),
            Expanded(
                child: _input('Email', _email,
                    check: (v) => RegExp(r'^[^@\s<>,;]+@[^@\s<>,;]+\.[^@\s<>,;]+$').hasMatch(v.trim())
                        ? null
                        : 'Enter a full email address')),
          ]),
          const SizedBox(height: 14),
          _input('Phone (optional)', _phone),
          const SizedBox(height: 14),
          if (_shot != null) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: Image.memory(base64Decode(_shot!),
                  fit: BoxFit.contain,
                  alignment: Alignment.centerLeft,
                  semanticLabel: 'Screenshot that will be sent'),
            ),
            const SizedBox(height: 8),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: _shot == null
                ? _secondary('Add a screenshot', _busy ? null : _capture)
                : _secondary('Remove screenshot', () => _set(() => _shot = null)),
          ),
          _note(_shot == null
              ? 'This window hides while the picture is taken.'
              : 'Check that nothing private is showing before you send.'),
          _errorText(),
          _actions([
            _primary(_busy ? 'Working…' : 'Send ticket', _busy ? null : _send),
            _secondary('Start over', _busy ? null : _startOver),
          ]),
        ]),
      );

  Widget _input(String label, TextEditingController controller,
          {int lines = 1,
          String? hint,
          String? Function(String)? check,
          ValueChanged<String>? onSubmitted}) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Semantics(
          label: label,
          child: TextFormField(
            controller: controller,
            minLines: lines,
            maxLines: lines == 1 ? 1 : lines + 3,
            maxLength: lines == 1 ? 100 : 4000,
            onFieldSubmitted: onSubmitted,
            validator: check == null ? null : (v) => check(v ?? ''),
            decoration: InputDecoration(
              hintText: hint,
              hintMaxLines: 2,
              counterText: '',
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: const OutlineInputBorder(),
            ),
          ),
        ),
      ]);

  Widget _actions(List<Widget> buttons) => Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Wrap(spacing: 10, runSpacing: 10, children: buttons),
      );

  static const _pad = EdgeInsets.symmetric(horizontal: 18, vertical: 14);

  Widget _primary(String label, VoidCallback? onPressed) => ElevatedButton(
        style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF1D4ED8), foregroundColor: Colors.white, padding: _pad),
        onPressed: onPressed,
        child: Text(label),
      );

  Widget _secondary(String label, VoidCallback? onPressed) => OutlinedButton(
        style: OutlinedButton.styleFrom(padding: _pad),
        onPressed: onPressed,
        child: Text(label),
      );

  Widget _note(String s) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text(s, style: Theme.of(context).textTheme.bodySmall),
      );

  Widget _errorText() => _error.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Semantics(
            liveRegion: true,
            child: Text(_error,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w600)),
          ),
        );
}
