import '../../../../../../core/widgets/atlas_admin_recovery.dart';

import 'dart:async';

import '../../../../../../core/services/atlas_maintenance_status.dart';
import '../../../../../../core/services/atlas_trash_service.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../../../../core/services/atlas_audit.dart';
import '../../../widgets/admin_page_shell.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

class AdminDetailsPage extends StatefulWidget {
  const AdminDetailsPage({
    required this.adminUid,
    required this.adminId,
    required this.adminName,
    super.key,
  });
  final String adminUid;
  final String adminId;
  final String adminName;
  @override
  State<AdminDetailsPage> createState() => _AdminDetailsPageState();
}

class _AdminDetailsPageState extends State<AdminDetailsPage> {
  static const Color _primary = AtlasColors.primary;

  static const Color _muted = AtlasColors.muted;
  static const Color _red = AtlasColors.red;
  static const Color _green = AtlasColors.green;

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final _activityKey = GlobalKey<_AdminActivityLogsState>();
  Map<String, dynamic> _admin = <String, dynamic>{};
  bool _loading = true;
  bool _isSuperAdmin = false;

  bool _editing = false;
  bool get _busy => _editing || _deleting;

  bool _deleting = false;
  String? _error;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _adminChanges;
  Map<String, String>? _pendingEdits;
  String get _name {
    final value = _admin['fullName']?.toString().trim() ?? '';
    return value.isEmpty ? widget.adminName : value;
  }

  String get _adminId {
    final value = _admin['adminId']?.toString().trim() ?? '';
    return value.isEmpty ? widget.adminId : value;
  }

  String get _initials {
    final words = _name
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .toList();
    if (words.isEmpty) {
      return '?';
    }
    if (words.length == 1) {
      return words.first[0].toUpperCase();
    }
    return '${words.first[0]}${words.last[0]}'.toUpperCase();
  }

  @override
  void initState() {
    super.initState();
    _loadAdmin();
    _loadCaller();
    _adminChanges = _firestore
        .collection('admins')
        .doc(widget.adminUid)
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            if (!mounted || snapshot.metadata.isFromCache) {
              return;
            }
            setState(() {
              if (snapshot.exists) {
                _applyLatestAdmin({...?snapshot.data()});
                _error = null;
              } else {
                _error = 'This administrator is no longer available. It may have been moved to trash.';
              }
            });
          },
          onError: (Object error) {
            if (mounted) {
              setState(
                () => _error = 'The administrator details could not be refreshed. Check your connection or permissions.',
              );
            }
          },
        );
  }

  @override
  void dispose() {
    unawaited(_adminChanges?.cancel());
    super.dispose();
  }

  void _applyLatestAdmin(Map<String, dynamic> incoming) {
    final currentTime = _admin['updatedAt'];
    final incomingTime = incoming['updatedAt'];
    if (currentTime is Timestamp &&
        incomingTime is Timestamp &&
        currentTime.compareTo(incomingTime) > 0) {
      return;
    }
    _admin = incoming;
  }

  Future<void> _readFreshAdmin() async {
    final snapshot = await _firestore
        .collection('admins')
        .doc(widget.adminUid)
        .get(const GetOptions(source: Source.server));
    if (!snapshot.exists) {
      throw StateError(
        'This administrator is no longer available. It may have been moved to trash.',
      );
    }
    if (mounted) {
      setState(() => _applyLatestAdmin({...?snapshot.data()}));
    }
  }

  Future<void> _loadCaller() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = FirebaseAuth.instance.currentUser?.uid;
      try {
        final snapshot = uid == null
            ? null
            : await AtlasOperation.wait(
                _firestore
                    .collection('users')
                    .doc(uid)
                    .get(const GetOptions(source: Source.server)),
                atlasAttempt,
              );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        final data = snapshot?.data();
        setState(() {
          _isSuperAdmin =
              data?['role'] == 'superAdmin' && data?['isActive'] == true;
        });
      } catch (_) {
        if (mounted) {}
      }
    });
  }

  Future<void> _editAdmin() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!_isSuperAdmin || _busy) {
        return;
      }
      try {
        await AtlasMaintenanceStatus.checkBeforeWrite(includesAudit: true);
        await _readFreshAdmin();
        if (_admin['deletionStatus'] == 'deleting') {
          throw StateError(
            'This administrator is being moved to trash. Please try again after it finishes.',
          );
        }
      } catch (error) {
        if (mounted) {
          await _showMessage(
            error is StateError ? error.message.toString() : error.toString(),
          );
        }
        return;
      }
      if (!mounted) {
        return;
      }
      final editBase = Map<String, dynamic>.from(_admin);
      final changes = await showDialog<Map<String, String>>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (_) => _EditAdministratorDialog(
          name: _pendingEdits?['fullName'] ?? _name,
          position: _pendingEdits?['position'] ?? _text('position'),
          adminId: _pendingEdits?['adminId'] ?? _adminId,
        ),
      );
      atlasAttempt?.check();
      if (!mounted || changes == null) {
        return;
      }
      final confirmed = await _confirmAction(
        title: 'Update administrator?',
        message: 'Save the changes to $_name?',
        label: 'SAVE',
      );
      atlasAttempt?.check();
      if (!mounted || confirmed != true) {
        return;
      }
      setState(() => _editing = true);
      try {
        await AtlasMaintenanceStatus.checkBeforeWrite(includesAudit: true);
        final actor = FirebaseAuth.instance.currentUser?.uid;
        if (actor == null) {
          throw StateError('Your session expired. Log in again.');
        }
        final oldId = editBase['adminId'].toString().trim().toUpperCase(),
            newId = changes['adminId']!.trim().toUpperCase();
        final fullName = changes['fullName']!.trim(),
            position = changes['position']!.trim();
        if (!RegExp(r'^[A-Z0-9-]{3,30}$').hasMatch(newId) ||
            fullName.isEmpty ||
            fullName.length > 150 ||
            position.isEmpty ||
            position.length > 150) {
          throw StateError(
            'Enter a valid Admin ID, full name and position (maximum 150 characters).',
          );
        }
        final adminRef = _firestore.collection('admins').doc(widget.adminUid);
        final userRef = _firestore.collection('users').doc(widget.adminUid);
        final oldMap = _firestore.collection('admin_ids').doc(oldId),
            newMap = _firestore.collection('admin_ids').doc(newId);
        final auditActor = await AtlasAudit.actor(_firestore, actor);
        atlasAttempt?.check();
        final audit = _firestore.collection('audit_logs').doc();
        atlasAttempt?.check();
        await _firestore.runTransaction((tx) async {
          final caller = await AtlasOperation.wait(
            tx.get(_firestore.collection('users').doc(actor)),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final profile = await AtlasOperation.wait(
                tx.get(adminRef),
                atlasAttempt,
              ),
              user = await AtlasOperation.wait(tx.get(userRef), atlasAttempt);
          atlasAttempt?.check();
          final mapping = await AtlasOperation.wait(
            tx.get(oldMap),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final target = newId != oldId
              ? await AtlasOperation.wait(tx.get(newMap), atlasAttempt)
              : mapping;
          atlasAttempt?.check();
          if (caller.data()?['role'] != 'superAdmin' ||
              caller.data()?['isActive'] != true) {
            throw StateError(
              'Only an active super administrator can edit administrators.',
            );
          }
          if (!profile.exists || !user.exists) {
            throw StateError(
              'The administrator profile or account record is missing. Refresh and try again.',
            );
          }
          if (profile.data()?['deletionStatus'] == 'deleting') {
            throw StateError(
              'This administrator is being moved to trash. Please try again after it finishes.',
            );
          }
          if (profile.data()?['role'] != 'admin' ||
              user.data()?['role'] != 'admin') {
            throw StateError(
              'This account is not an editable administrator account.',
            );
          }
          if (profile.data()?['adminId'] != oldId ||
              user.data()?['accountId'] != oldId ||
              [
                'fullName',
                'position',
              ].any((key) => profile.data()?[key] != editBase[key])) {
            throw StateError(
              'The administrator details changed while you were editing. Your entries are saved; reopen Edit to review and retry.',
            );
          }
          if (mapping.exists && mapping.data()?['uid'] != widget.adminUid) {
            throw StateError(
              'The Admin ID mapping belongs to another account.',
            );
          }
          if (newId != oldId && target.exists) {
            throw StateError('That Admin ID is already used.');
          }
          final now = FieldValue.serverTimestamp();
          atlasAttempt?.check();
          tx.update(adminRef, {
            'adminId': newId,
            'fullName': fullName,
            'position': position,
            'updatedBy': actor,
            'updatedAt': now,
          });
          atlasAttempt?.check();
          tx.update(userRef, {
            'accountId': newId,
            'displayName': fullName,
            'updatedAt': now,
          });
          if (newId != oldId || !mapping.exists) {
            atlasAttempt?.check();
            tx.set(newMap, {
              'uid': widget.adminUid,
              'adminId': newId,
              'createdAt': now,
            });
            if (mapping.exists && newId != oldId) {
              atlasAttempt?.check();
              tx.delete(oldMap);
            }
          }
          atlasAttempt?.check();
          tx.set(audit, {
            ...auditActor,
            'action': AtlasAudit.changes(
              'Administrator ${AtlasAudit.name(profile.data()!, fallback: oldId)} ($oldId)',
              profile.data()!,
              {'adminId': newId, 'fullName': fullName, 'position': position},
            ),
            'actionType': 'administratorUpdated',
            'targetUid': widget.adminUid,
            'targetAdminId': newId,
            'previousAdminId': oldId,
            'performedBy': actor,
            'before': {
              'adminId': oldId,
              'fullName': profile.data()?['fullName'],
              'position': profile.data()?['position'],
            },
            'after': {
              'adminId': newId,
              'fullName': fullName,
              'position': position,
            },
            'createdAt': now,
          });
        });
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        _pendingEdits = null;
        try {
          await _readFreshAdmin();
        } catch (_) {
          /* The live listener will refresh a committed save. */
        }
        await _showResult(
          'The administrator details were updated.',
          success: true,
          title: 'Administrator updated',
        );
        atlasAttempt?.check();
      } catch (error) {
        _pendingEdits = Map<String, String>.from(changes);
        try {
          await _readFreshAdmin();
        } catch (_) {
          /* Preserve the original error and draft. */
        }
        if (mounted) {
          await _showMessage(
            error is StateError
                ? error.message.toString()
                : error is FirebaseException
                ? error.message ?? 'The details could not be updated.'
                : 'The details could not be updated. Check your connection.',
          );
          atlasAttempt?.check();
        }
      } finally {
        if (mounted) {
          setState(() => _editing = false);
        }
      }
    });
  }

  Future<void> _loadAdmin() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy) {
        return;
      }
      if (mounted) {
        setState(() {
          _loading = true;
          _error = null;
        });
      }
      try {
        final snapshot = await AtlasOperation.wait(
          _firestore
              .collection('admins')
              .doc(widget.adminUid)
              .get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!snapshot.exists) {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'not-found',
            message: 'This administrator no longer exists.',
          );
        }
        if (!mounted) {
          return;
        }
        setState(() {
          _applyLatestAdmin({...?snapshot.data()});
          _loading = false;
        });
      } on FirebaseException catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loading = false;
          _error = error.code == 'permission-denied'
              ? 'You do not have permission to view this administrator.'
              : error.message ?? 'The administrator could not be loaded.';
        });
      } catch (_) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loading = false;
          _error = 'The administrator could not be loaded.';
        });
      }
    });
  }

  Future<bool?> _confirmAction({
    required String title,
    required String message,
    required String label,
    bool destructive = false,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: AtlasIcons.help_outline_rounded,
        color: AtlasColors.amber,
        title: title,
        message: message,
        secondaryLabel: 'CANCEL',
        primaryLabel: label,
        primaryColor: destructive ? _red : _primary,
        onSecondary: () => Navigator.pop(dialogContext, false),
        onPrimary: () => Navigator.pop(dialogContext, true),
      ),
    );
  }

  Future<void> _confirmDelete() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!_isSuperAdmin || _busy) {
        return;
      }
      final confirmed = await _confirmAction(
        title: 'Move administrator to trash?',
        message:
            'Move $_name to trash and disable their account? A super admin can restore it from Maintenance. Existing audit logs are retained.',
        label: 'MOVE TO TRASH',
        destructive: true,
      );
      atlasAttempt?.check();
      if (confirmed == true && mounted) {
        await _deleteAdmin();
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _deleteAdmin() async {
    if (!_isSuperAdmin || _busy) {
      return;
    }
    setState(() => _deleting = true);
    try {
      AtlasOperation.describe(
        'Moving administrator to trash',
        'Disabling the account and preserving its data…',
      );
      await AtlasTrashService().trashAdmin(widget.adminUid);
      if (mounted) {
        await _showDeletedDialog();
      }
    } catch (error) {
      if (mounted) {
        await _showResult(
          error is FirebaseFunctionsException
              ? error.message ?? 'The operation was interrupted. Retry safely.'
              : 'The operation was interrupted. Retry safely.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _deleting = false);
      }
    }
  }

  Future<void> _showDeletedDialog() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await _showResult(
        'The account is disabled and saved in trash.',
        success: true,
        title: 'Administrator moved to trash',
      );
      atlasAttempt?.check();
      if (mounted) {
        Navigator.pop(context, true);
      }
    });
  }

  Future<void> _showResult(
    String message, {
    bool success = false,
    String? title,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: success
              ? AtlasIcons.check_circle_outline_rounded
              : AtlasIcons.error_outline_rounded,
          color: success ? _green : _red,
          title: title ?? (success ? 'Success' : 'Something went wrong'),
          message: message,
          primaryLabel: 'DONE',
          onPrimary: () => Navigator.pop(dialogContext),
        ),
      );
      atlasAttempt?.check();
    });
  }

  Future<void> _showMessage(String message) => _showResult(message);

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'ADMIN DETAILS',
      showBackButton: true,
      currentPage: null,
      navigationEnabled: !(_busy || _loading),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: RefreshIndicator(
              color: _primary,
              onRefresh: () async {
                await _loadCaller();
                await _loadAdmin();
                await _activityKey.currentState?.refresh();
              },
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(
                  parent: ClampingScrollPhysics(),
                ),
                padding: const EdgeInsets.fromLTRB(14, 17, 14, 34),
                children: [
                  if (_loading)
                    _loadingCard()
                  else if (_error != null)
                    _errorCard()
                  else ...[
                    _profileCard(),
                    if (_isSuperAdmin) ...[
                      const SizedBox(height: 18),
                      _AdminActivityLogs(
                        key: _activityKey,
                        adminUid: widget.adminUid,
                        adminName: _name,
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          if (_busy || _loading) _loadingOverlay(),
        ],
      ),
    );
  }

  Widget _profileCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(19, 22, 19, 20),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 76,
                height: 76,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _primary,
                  boxShadow: [AtlasShadows.focus],
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _initials,
                  style: AtlasText.outfit(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(height: 13),
              Text(
                _name,
                textAlign: TextAlign.center,
                style: AtlasText.outfit(
                  color: _primary,
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _adminId,
                style: AtlasText.poppins(
                  color: _muted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 18),
              const Divider(height: 1, color: AtlasColors.border),
              const SizedBox(height: 10),
              _detailRow('Position', _text('position')),
              _detailRow('Email', _text('email')),
              _detailRow('Role', _roleLabel),
              _detailRow(
                'Account status',
                _admin['isActive'] == false ? 'Inactive' : 'Active',
              ),
              const SizedBox(height: 16),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_isSuperAdmin) ...[
                AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _editAdmin,
                    icon: const AtlasIcon(AtlasIcons.edit_outlined, size: 20),
                    label: const Text('EDIT'),
                    style: FilledButton.styleFrom(
                      backgroundColor: _primary,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(49),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              AtlasActionShell(
                child: FilledButton.icon(
                  onPressed:
                      _isSuperAdmin &&
                          !_busy &&
                          _admin['role'] == 'admin' &&
                          widget.adminUid !=
                              FirebaseAuth.instance.currentUser?.uid
                      ? _confirmDelete
                      : null,
                  icon: const AtlasIcon(
                    AtlasIcons.delete_outline_rounded,
                    size: 20,
                  ),
                  label: Text(
                    _admin['deletionStatus'] == 'deleting'
                        ? 'RESUME DELETION'
                        : 'DELETE ADMINISTRATOR',
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: _red,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(49),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (!_isSuperAdmin)
            AtlasAdminRecoveryActions(
              ownerUid: widget.adminUid,
              onReturned: () {
                unawaited(_loadAdmin());
              },
            ),
        ],
      ),
    );
  }

  Widget _loadingCard() => const SizedBox(height: 330);
  Widget _errorCard() => _AtlasMessageDialog(
    icon: AtlasIcons.error_outline_rounded,
    color: _red,
    title: 'Something went wrong',
    message: _error!,
    primaryLabel: 'TRY AGAIN',
    secondaryLabel: 'BACK',
    onPrimary: _loadAdmin,
    onSecondary: () => Navigator.pop(context),
  );

  Widget _loadingOverlay() => AtlasDismissibleLayer(
    child: Positioned.fill(
      child: PopScope(
        canPop: false,
        child: ColoredBox(
          color: Colors.black.withValues(alpha: .32),
          child: _AtlasMessageDialog(
            icon: AtlasIcons.hourglass_top_rounded,
            color: _primary,
            title: 'Please wait',
            message: _editing
                ? 'ATLAS is updating the administrator details.'
                : _deleting
                ? 'ATLAS is deleting the administrator account.'
                : 'ATLAS is loading the administrator details.',
            showProgress: true,
          ),
        ),
      ),
    ),
  );

  Widget _detailRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 112,
          child: Text(
            label,
            style: AtlasText.outfit(
              color: _muted,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: AtlasText.poppins(
              color: AtlasColors.text,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
  BoxDecoration _cardDecoration() => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(20),
    boxShadow: [AtlasShadows.surface],
  );
  String _text(String field) {
    final value = _admin[field]?.toString().trim() ?? '';
    return value.isEmpty ? 'Not available' : value;
  }

  String get _roleLabel {
    final role = _admin['role']?.toString() ?? 'admin';
    return role == 'superAdmin' ? 'Super Administrator' : 'Administrator';
  }
}

/// Reads only actions performed by this administrator; no function is called.
class _AdminActivityLogs extends StatefulWidget {
  const _AdminActivityLogs({
    required this.adminUid,
    required this.adminName,
    super.key,
  });

  final String adminUid;
  final String adminName;

  @override
  State<_AdminActivityLogs> createState() => _AdminActivityLogsState();
}

class _AdminActivityLogsState extends State<_AdminActivityLogs> {
  static const _pageSize = 10;
  final _pages = <List<QueryDocumentSnapshot<Map<String, dynamic>>>>[];
  final _moreByPage = <bool>[];
  int _page = 0;
  bool _loading = true;
  String? _error;
  String? _indexMessage;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load(0);
  }

  @override
  void didUpdateWidget(covariant _AdminActivityLogs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.adminUid != widget.adminUid) {
      refresh();
    }
  }

  Future<void> refresh() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_loading && _pages.isNotEmpty) {
        return;
      }
      _generation++;
      _pages.clear();
      _moreByPage.clear();
      _page = 0;
      await _load(0);
      atlasAttempt?.check();
    });
  }

  Future<void> _load(int target) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = widget.adminUid;
      final generation = _generation;
      if (uid.trim().isEmpty) {
        setState(() {
          _loading = false;
          _error = 'This administrator account could not be identified.';
        });
        return;
      }
      if (target < 0) {
        return;
      }
      if (target < _pages.length) {
        setState(() {
          _page = target;
          _error = null;
          _indexMessage = null;
          _loading = false;
        });
        return;
      }
      setState(() {
        _loading = true;
        _error = null;
        _indexMessage = null;
      });
      try {
        Query<Map<String, dynamic>> query = FirebaseFirestore.instance
            .collection('audit_logs')
            .where(
              Filter.or(
                Filter('performedBy', isEqualTo: uid),
                Filter('actorUid', isEqualTo: uid),
              ),
            )
            .orderBy('createdAt', descending: true)
            .limit(_pageSize + 1);
        if (_pages.isNotEmpty && _pages.last.isNotEmpty) {
          query = query.startAfterDocument(_pages.last.last);
        }
        final snapshot = await AtlasOperation.wait(
          query.get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!mounted || uid != widget.adminUid || generation != _generation) {
          return;
        }
        final rows = snapshot.docs.take(_pageSize).toList();
        atlasAttempt?.check();
        setState(() {
          if (rows.isEmpty && _pages.isNotEmpty) {
            _moreByPage[_pages.length - 1] = false;
          } else {
            atlasAttempt?.check();
            _pages.add(rows);
            atlasAttempt?.check();
            _moreByPage.add(snapshot.docs.length > _pageSize);
            _page = _pages.length - 1;
          }
          _loading = false;
        });
      } catch (error) {
        if (!mounted || uid != widget.adminUid || generation != _generation) {
          return;
        }
        setState(() {
          _loading = false;
          if (error is FirebaseException && error.code == 'permission-denied') {
            _error = 'You do not have permission to view administrator logs.';
          } else if (error is FirebaseException &&
              error.code == 'failed-precondition') {
            _error = 'A Firestore index is required to display these logs.';
            _indexMessage = error.message;
          } else {
            _error =
                'Could not load logs. Check your connection and try again.';
          }
        });
      }
    });
  }

  String _date(Object? value) {
    final DateTime? raw = value is Timestamp
        ? value.toDate()
        : value is DateTime
        ? value
        : DateTime.tryParse(value?.toString() ?? '');
    if (raw == null) {
      return 'Date and time not recorded';
    }
    final date = raw.toUtc().add(const Duration(hours: 8));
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
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '${months[date.month - 1]} ${date.day}, ${date.year} · '
        '$hour:$minute $period PHT';
  }

  Widget _entry(QueryDocumentSnapshot<Map<String, dynamic>> document) {
    final data = document.data();
    final storedName = (data['performedByName'] ?? data['adminName'] ?? '')
        .toString()
        .trim();
    final action = data['action']?.toString().trim() ?? '';
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AtlasColors.fill(AtlasColors.blue),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            storedName.isEmpty ? widget.adminName : storedName,
            style: AtlasText.outfit(
              color: AtlasColors.primary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _date(data['createdAt']),
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 10.5),
          ),
          const SizedBox(height: 8),
          Text(
            action.isEmpty ? 'Action details were not recorded.' : action,
            style: AtlasText.poppins(
              color: AtlasColors.text,
              fontSize: 12,
              height: 1.5,
            ),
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
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(19),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'ACTIVITY LOGS',
                  style: AtlasText.outfit(
                    color: AtlasColors.primary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Divider(height: 1, thickness: 1, color: AtlasColors.border),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: CircularProgressIndicator(color: AtlasColors.primary),
              ),
            )
          else if (_error != null) ...[
            Text(
              _error!,
              style: AtlasText.poppins(color: AtlasColors.red, fontSize: 12),
            ),
            if (_indexMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText(
                  _indexMessage!,
                  style: AtlasText.poppins(
                    color: AtlasColors.muted,
                    fontSize: 10.5,
                  ),
                ),
              ),
            TextButton(onPressed: refresh, child: const Text('TRY AGAIN')),
          ] else if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 15),
              child: Text(
                'No activity recorded for this administrator yet.',
                style: AtlasText.poppins(
                  color: AtlasColors.muted,
                  fontSize: 12,
                ),
              ),
            )
          else ...[
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              _entry(rows[i]),
            ],
          ],
          if (_pages.isNotEmpty && _error == null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Previous logs',
                    onPressed: _loading || _page == 0
                        ? null
                        : () => _load(_page - 1),
                    icon: const AtlasIcon(AtlasIcons.chevron_left_rounded),
                  ),
                  Expanded(
                    child: Text(
                      'Page ${_page + 1}',
                      textAlign: TextAlign.center,
                      style: AtlasText.poppins(
                        color: AtlasColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Next logs',
                    onPressed: _loading || !_moreByPage[_page]
                        ? null
                        : () => _load(_page + 1),
                    icon: const AtlasIcon(AtlasIcons.chevron_right_rounded),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _EditAdministratorDialog extends StatefulWidget {
  const _EditAdministratorDialog({
    required this.name,
    required this.position,
    required this.adminId,
  });
  final String name;
  final String position;
  final String adminId;
  @override
  State<_EditAdministratorDialog> createState() =>
      _EditAdministratorDialogState();
}

class _EditAdministratorDialogState extends State<_EditAdministratorDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _position;
  late final TextEditingController _id;
  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.name);
    _position = TextEditingController(text: widget.position);
    _id = TextEditingController(text: widget.adminId);
  }

  @override
  void dispose() {
    _name.dispose();
    _position.dispose();
    _id.dispose();
    super.dispose();
  }

  String? _required(String? value) =>
      value == null || value.trim().isEmpty ? 'This field is required.' : null;
  @override
  Widget build(BuildContext context) => AtlasDialog(
    showCloseButton: false,
    backgroundColor: Colors.white,
    surfaceTintColor: Colors.transparent,
    insetPadding: const EdgeInsets.all(22),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'EDIT ADMINISTRATOR',
                          style: AtlasText.outfit(
                            color: AtlasColors.primary,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Update the administrator details below.',
                          style: AtlasText.poppins(
                            color: AtlasColors.muted,
                            fontSize: 11.5,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () {
                      FocusScope.of(context).unfocus();
                      Navigator.pop(context);
                    },
                    style: IconButton.styleFrom(
                      foregroundColor: AtlasColors.primary,
                      backgroundColor: const Color(0xFF93C5FD)
                          .withValues(alpha: 0.15),
                      minimumSize: const Size(40, 40),
                      maximumSize: const Size(40, 40),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const AtlasIcon(AtlasIcons.close_rounded, size: 21),
                  ),
                ],
              ),
              const SizedBox(height: 17),
              const Divider(height: 1, thickness: 1, color: AtlasColors.border),
              const SizedBox(height: 20),
              _AdminFormField(
                controller: _name,
                label: 'Full name',
                hint: 'Enter the administrator name',
                icon: AtlasIcons.person_outline,
                validator: _required,
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: 15),
              _AdminFormField(
                controller: _position,
                label: 'Position',
                hint: 'Enter administrator position',
                icon: AtlasIcons.badge_outlined,
                validator: _required,
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: 15),
              _AdminFormField(
                controller: _id,
                label: 'Admin ID',
                hint: 'Enter administrator ID',
                icon: AtlasIcons.badge_outlined,
                textCapitalization: TextCapitalization.characters,
                validator: (value) =>
                    RegExp(r'^[A-Z0-9-]{3,30}$')
                        .hasMatch(value?.trim().toUpperCase() ?? '')
                    ? null
                    : 'Use 3 to 30 letters, numbers, or hyphens.',
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: AtlasActionShell(
                  child: FilledButton(
                    onPressed: () {
                      if (_form.currentState!.validate()) {
                        Navigator.pop(context, <String, String>{
                          'fullName': _name.text.trim(),
                          'position': _position.text.trim(),
                          'adminId': _id.text.trim().toUpperCase(),
                        });
                      }
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: AtlasColors.primary,
                      minimumSize: const Size.fromHeight(52),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      'SAVE',
                      style: AtlasText.outfit(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _AdminFormField extends StatefulWidget {
  const _AdminFormField({
    required this.controller,
    required this.label,
    required this.hint,
    required this.icon,
    required this.validator,
    this.textCapitalization = TextCapitalization.none,
  });
  final TextEditingController controller;
  final String label;
  final String hint;
  final IconData icon;
  final String? Function(String?) validator;
  final TextCapitalization textCapitalization;
  @override
  State<_AdminFormField> createState() => _AdminFormFieldState();
}

class _AdminFormFieldState extends State<_AdminFormField> {
  static const _primary = AtlasColors.primary;
  static const _muted = AtlasColors.muted;
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;
  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocus);
  }

  void _handleFocus() {
    if (mounted) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocus);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FormField<String>(
      initialValue: widget.controller.text,
      validator: (_) => widget.validator(widget.controller.text),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      builder: (field) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.label.toUpperCase(),
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.55,
            ),
          ),
          const SizedBox(height: 7),
          AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              boxShadow: _focused
                  ? [AtlasShadows.focus]
                  : [AtlasShadows.surface],
            ),
            child: AtlasFieldShell(
              child: TextField(
                controller: widget.controller,
                focusNode: _focusNode,
                keyboardType: TextInputType.text,
                textCapitalization: widget.textCapitalization,
                onChanged: field.didChange,
                style: AtlasText.poppins(
                  color: _primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: field.hasError
                          ? AtlasColors.red
                          : AtlasColors.lightBlue,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: AtlasColors.lightBlue,
                      width: 1.6,
                    ),
                  ),
                  hintText: widget.hint,
                  hintStyle: AtlasText.poppins(color: _muted, fontSize: 11.5),
                  prefixIcon: AtlasIcon(widget.icon, color: _primary, size: 20),
                  filled: true,
                  fillColor: Colors.white,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 15,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  errorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AtlasColors.red),
                  ),
                  focusedErrorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: AtlasColors.red,
                      width: 1.7,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (field.hasError)
            Padding(
              padding: const EdgeInsets.only(left: 14, right: 14, top: 6),
              child: Text(
                field.errorText!,
                style: AtlasText.poppins(
                  color: AtlasColors.red,
                  fontSize: 11.5,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AtlasMessageDialog extends StatelessWidget {
  const _AtlasMessageDialog({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.secondaryLabel,
    this.primaryColor = AtlasColors.primary,
    this.onPrimary,
    this.onSecondary,
    this.showProgress = false,
  });
  final IconData icon;
  final Color color;
  final String title;
  final String message;
  final String? primaryLabel;
  final String? secondaryLabel;
  final Color primaryColor;
  final VoidCallback? onPrimary;
  final VoidCallback? onSecondary;
  final bool showProgress;
  @override
  Widget build(BuildContext context) => AtlasFeedback(
    icon: icon,
    color: color,
    title: title,
    message: message,
    primaryLabel: primaryLabel,
    secondaryLabel: secondaryLabel,
    primaryColor: primaryColor,
    onPrimary: onPrimary,
    onSecondary: onSecondary,
    showProgress: showProgress,
  );
}
