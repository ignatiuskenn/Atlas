import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../widgets/admin_page_shell.dart';

class AdminLogsPage extends StatefulWidget {
  const AdminLogsPage({super.key});

  @override
  State<AdminLogsPage> createState() => _AdminLogsPageState();
}

class _AdminLogsPageState extends State<AdminLogsPage> {
  static const _blue = AtlasColors.primary;
  static const _muted = AtlasColors.muted;
  static const _pageSize = 10;

  final _db = FirebaseFirestore.instance;
  final _search = TextEditingController();
  final _pages = <List<QueryDocumentSnapshot<Map<String, dynamic>>>>[];
  final _names = <String, String>{};

  var _page = 0;
  var _busy = true;
  var _allowed = false;
  var _hasNext = false;
  final _nextByPage = <bool>[];
  var _query = '';
  String? _error;
  int _generation = 0;

  int _totalLogs = 0;

  int get _totalPages =>
      _totalLogs == 0 ? 1 : (_totalLogs + _pageSize - 1) ~/ _pageSize;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      try {
        final uid = FirebaseAuth.instance.currentUser?.uid;
        if (uid == null) {
          throw StateError('Please log in again.');
        }

        final profile = await AtlasOperation.wait(
          _db.collection('admins').doc(uid).get(),
          atlasAttempt,
        );
        atlasAttempt?.check();

        final data = profile.data() ?? {};
        if (!mounted) {
          return;
        }

        _allowed = data['isActive'] == true && data['role'] == 'superAdmin';

        if (!_allowed) {
          setState(() => _busy = false);
          return;
        }

        await _load(0);
        atlasAttempt?.check();
      } catch (_) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = 'Unable to check access. Check your connection and retry.';
          });
        }
      }
    });
  }

  Future<void> _resolveActors(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> rows,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uids = rows
          .map(
            (row) => (row.data()['performedBy'] ?? row.data()['actorUid'] ?? '')
                .toString(),
          )
          .where((uid) => uid.isNotEmpty && !_names.containsKey(uid))
          .toSet();

      // Cache once per administrator for this visit; never open per-row listeners.
      await Future.wait(
        uids.map((uid) async {
          try {
            final profile = await AtlasOperation.wait(
              _db.collection('admins').doc(uid).get(),
              atlasAttempt,
            );
            atlasAttempt?.check();

            final data = profile.data() ?? {};
            final name = data['fullName']?.toString().trim() ?? '';
            final id = data['adminId']?.toString().trim() ?? '';

            _names[uid] = name.isEmpty
                ? ''
                : '$name${id.isEmpty ? '' : ' ($id)'}';
          } catch (_) {
            // A captured name in the audit remains available on read failure.
          }
        }),
      );
      atlasAttempt?.check();
    });
  }

  Future<void> _load(int target) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final generation = _generation;
      if (!_allowed || target < 0) {
        return;
      }

      setState(() {
        _busy = true;
        _error = null;
      });

      try {
        if (_pages.isEmpty) {
          final countSnapshot = await AtlasOperation.wait(
            _db
                .collection('audit_logs')
                .orderBy('createdAt', descending: true)
                .count()
                .get(),
            atlasAttempt,
          );
          atlasAttempt?.check();

          if (!mounted || generation != _generation) {
            return;
          }

          _totalLogs = countSnapshot.count ?? 0;
        }

        if (target < _pages.length) {
          if (!mounted) {
            return;
          }

          setState(() {
            _page = target;
            _hasNext = _nextByPage[target];
            _busy = false;
          });
          return;
        }

        Query<Map<String, dynamic>> query = _db
            .collection('audit_logs')
            .orderBy('createdAt', descending: true)
            .limit(_pageSize + 1);

        if (_pages.isNotEmpty && _pages.last.isNotEmpty) {
          query = query.startAfterDocument(_pages.last.last);
        }

        final result = await AtlasOperation.wait(
          query.get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();

        final rows = result.docs.take(_pageSize).toList();

        await _resolveActors(rows);
        atlasAttempt?.check();

        if (!mounted || generation != _generation) {
          return;
        }

        if (rows.isEmpty && _pages.isNotEmpty) {
          setState(() {
            _hasNext = false;
            _busy = false;
          });
          return;
        }

        atlasAttempt?.check();

        setState(() {
          atlasAttempt?.check();
          _pages.add(rows);
          _page = _pages.length - 1;
          _hasNext = result.docs.length > _pageSize;
          atlasAttempt?.check();
          _nextByPage.add(_hasNext);
          _busy = false;
        });
      } catch (_) {
        if (mounted && generation == _generation) {
          setState(() {
            _busy = false;
            _error = 'Unable to load logs. Check your connection and Firestore rules.';
          });
        }
      }
    });
  }

  Future<void> _refresh() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy) {
        return;
      }

      _generation++;
      _pages.clear();
      _nextByPage.clear();
      _names.clear();
      _page = 0;

      if (_allowed) {
        await _load(0);
        atlasAttempt?.check();
      } else {
        await _initialize();
        atlasAttempt?.check();
      }
    });
  }

  String _actor(Map<String, dynamic> data) {
    final uid = (data['performedBy'] ?? data['actorUid'] ?? '').toString();

    // Preserve the identity at action time; current admins are the fallback
    // for historical logs that did not capture a name.
    final stored = (data['performedByName'] ?? data['adminName'] ?? '')
        .toString()
        .trim();
    final id = data['performedByAdminId']?.toString().trim() ?? '';

    if (stored.isNotEmpty) {
      return '$stored${id.isEmpty ? '' : ' ($id)'}';
    }

    final current = _names[uid] ?? '';

    return current.isNotEmpty
        ? current
        : uid.isEmpty
        ? 'System'
        : 'Former / unavailable administrator ($uid)';
  }

  String _date(Object? value) {
    final DateTime? raw = value is Timestamp
        ? value.toDate()
        : value is DateTime
        ? value
        : DateTime.tryParse(value?.toString() ?? '');

    if (raw == null) {
      return 'Time not recorded';
    }

    final date = raw.toUtc().add(const Duration(hours: 8));

    String two(int value) => value.toString().padLeft(2, '0');

    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];

    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;

    return '${months[date.month - 1]} ${date.day}, ${date.year} · '
        '$hour:${two(date.minute)}:${two(date.second)} '
        '${date.hour < 12 ? 'AM' : 'PM'} PHT';
  }

  String _action(Map<String, dynamic> data) {
    final text = data['action']?.toString().trim() ?? '';
    return text.isEmpty ? 'No action recorded.' : text;
  }

  Widget _card(Map<String, dynamic> data) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AtlasColors.lightBlue.withValues(alpha: 0.45),
          width: 0.7,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _actor(data),
            style: AtlasText.outfit(
              color: _blue,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            _date(data['createdAt']),
            style: AtlasText.poppins(color: _muted, fontSize: 10.5),
          ),
          const SizedBox(height: 12),
          SelectableText(
            _action(data),
            style: AtlasText.poppins(color: _blue, fontSize: 12, height: 1.55),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _pages.isEmpty
        ? <QueryDocumentSnapshot<Map<String, dynamic>>>[]
        : _pages[_page];

    final visible = rows.where((row) {
      final data = row.data();
      return '${_actor(data)} ${_date(data['createdAt'])} ${_action(data)}'
          .toLowerCase()
          .contains(_query);
    }).toList();

    return AdminPageShell(
      title: 'AUDIT LOGS',
      currentPage: null,
      child: RefreshIndicator(
        color: _blue,
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          padding: const EdgeInsets.fromLTRB(14, 18, 14, 34),
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'ACTIVITY LOGS',
                    style: AtlasText.outfit(
                      color: _blue,
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'All administrators · newest first · Philippine time',
                    style: AtlasText.poppins(color: _muted, fontSize: 11),
                  ),
                  const SizedBox(height: 18),
                  if (_allowed) ...[
                    AtlasFieldShell(
                      child: TextField(
                        controller: _search,
                        onChanged: (value) =>
                            setState(() => _query = value.trim().toLowerCase()),
                        decoration: InputDecoration(
                          hintText: 'Search this page',
                          prefixIcon: const AtlasIcon(
                            AtlasIcons.search_rounded,
                            color: _blue,
                          ),
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (_busy)
                    const Padding(
                      padding: EdgeInsets.all(30),
                      child: Center(
                        child: CircularProgressIndicator(color: _blue),
                      ),
                    )
                  else if (_error != null) ...[
                    Text(_error!, style: AtlasText.poppins(color: _muted)),
                    TextButton(onPressed: _refresh, child: const Text('RETRY')),
                  ] else if (!_allowed)
                    Text(
                      'Only an active super administrator can view activity logs.',
                      style: AtlasText.poppins(color: _muted),
                    )
                  else ...[
                    if (visible.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          _query.isEmpty
                              ? 'No activity logs yet.'
                              : 'No matches on this page.',
                          style: AtlasText.poppins(color: _muted),
                        ),
                      ),
                    ...visible.map((row) => _card(row.data())),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          tooltip: 'Previous page',
                          onPressed: _page > 0 ? () => _load(_page - 1) : null,
                          icon: const AtlasIcon(
                            AtlasIcons.chevron_left_rounded,
                          ),
                        ),
                        Text(
                          'Page ${_page + 1} of $_totalPages',
                          style: AtlasText.outfit(color: _blue),
                        ),
                        IconButton(
                          tooltip: 'Next page',
                          onPressed: (_page < _pages.length - 1 || _hasNext)
                              ? () => _load(_page + 1)
                              : null,
                          icon: const AtlasIcon(
                            AtlasIcons.chevron_right_rounded,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
