import '../../../../../../core/widgets/atlas_student_roster_update_page.dart';
import '../../../../../../core/services/atlas_user_message.dart';

import 'dart:async';

import '../../../../../../core/services/atlas_operation.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../../../../core/theme/atlas_design.dart';
import '../../../../../../core/services/atlas_trash_service.dart';
import '../../../../../../core/services/atlas_maintenance_export.dart';
import '../../../widgets/admin_page_shell.dart';

class AdminMaintenancePage extends StatefulWidget {
  const AdminMaintenancePage({super.key});
  @override
  State<AdminMaintenancePage> createState() => _AdminMaintenancePageState();
}

class _AdminMaintenancePageState extends State<AdminMaintenancePage> {
  final _db = FirebaseFirestore.instance;
  bool _busy = false;
  bool _isBulk = false;
  bool _stopAfterStep = false;
  String _progress = '';
  String _progressTitle = 'Working';
  double? _progressValue;
  VoidCallback? _cancelImport;
  String? _rosterJobId, _rosterOwnerUid;
  final _rosterKey = GlobalKey();
  int? _initialTotal;
  String? _totalJobId;
  String _kind = 'student';
  int _trashLimit = 30;
  String? _jobId;
  String? _scope;
  String? _jobOwner;
  final _trash = AtlasTrashService();
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _jobListener;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _userStream;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _adminStream;

  @override
  void initState() {
    super.initState();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      _userStream = _db.collection('users').doc(uid).snapshots();
      _adminStream = _db.collection('admins').doc(uid).snapshots();
    }
  }

  @override
  void dispose() {
    _stopAfterStep = true;
    _jobListener?.cancel();
    super.dispose();
  }

  String _phaseLabel(Object? phase) => switch (phase) {
    'entities' => 'Deleting accounts or events',
    'orphanAttendance' => 'Updating attendance records',
    'cleanup' => 'Removing related records',
    'orphanUsers' => 'Removing remaining student accounts',
    'archives' => 'Removing archived data',
    'logs' => 'Deleting activity logs',
    'allData' => 'Removing application data',
    'adminMappings' => 'Preserving active administrators',
    'auth' => 'Deleting Authentication accounts',
    'storage' => 'Removing related files',
    'done' => 'Finishing',
    _ => 'Preparing deletion',
  };
  String _error(Object error) => AtlasUserMessage.error(error);

  void _setProgress(String title, String message, {double? fraction}) {
    if (!mounted) return;
    setState(() {
      _progressTitle = title;
      _progress = message;
      _progressValue = fraction?.clamp(0.0, 1.0).toDouble();
    });
    AtlasOperation.describe(title, message);
    AtlasOperation.report(message, fraction);
  }

  Future<void> _readInitialTotal(
    DocumentReference<Map<String, dynamic>> job,
  ) async {
    if (_totalJobId == _jobId) return;
    _totalJobId = _jobId;
    _initialTotal = null;
    try {
      // A resumed job has no stored original denominator. Keep its real count
      // instead of treating the remaining records as the original total.
      final saved = await job.get(const GetOptions(source: Source.server));
      if (saved.exists) return;
      if (_scope == 'logs') {
        final count = await _db.collection('audit_logs').count().get();
        _initialTotal = count.count;
      } else if (_scope == 'students' || _scope == 'events') {
        final collections = _scope == 'students'
            ? ['students', 'trashed_students']
            : ['events', 'trashed_events'];
        final snapshots = await Future.wait(
          collections.map(
            (name) => _db
                .collection(name)
                .get(const GetOptions(source: Source.server)),
          ),
        );
        // An interrupted trash operation may have both live and trash copies.
        _initialTotal = snapshots
            .expand((snapshot) => snapshot.docs)
            .map((document) => document.id)
            .toSet()
            .length;
      }
    } catch (_) {
      // Counting is presentation only; deletion still uses the existing job.
      _initialTotal = null;
    }
  }

  void _reportJob(Map<String, dynamic> data) {
    final phase = data['phase'];
    final processed = (data['processed'] as num?)?.toInt() ?? 0;
    final files = (data['filesDeleted'] as num?)?.toInt() ?? 0;
    final auth = (data['authDeleted'] as num?)?.toInt() ?? 0;
    final noun = _scope == 'students'
        ? 'students'
        : _scope == 'events'
        ? 'events'
        : _scope == 'logs'
        ? 'activity logs'
        : 'data records';
    final total = _initialTotal;
    final countText = total != null && processed <= total
        ? 'Deleted $processed out of $total $noun.'
        : 'Deleted $processed $noun.';
    final title = phase == 'entities' ? 'Deleting $noun' : _phaseLabel(phase);
    final details = [
      countText,
      if (files > 0) '$files related files removed.',
      if (auth > 0) '$auth Authentication accounts removed.',
      if (phase != 'entities' &&
          phase != 'logs' &&
          phase != 'allData' &&
          phase != 'done')
        'Continuing related-data cleanup.',
    ].join('\n');
    // Finishing the entity count does not finish related records and files.
    final fraction =
        (phase == 'entities' || phase == 'logs') && total != null && total > 0
        ? (processed / total).clamp(0.0, 1.0).toDouble()
        : null;
    _setProgress(
      _stopAfterStep ? 'Pausing deletion' : title,
      _stopAfterStep
          ? '$details\nFinishing the current step before pausing.'
          : details,
      fraction: fraction,
    );
  }

  Future<void> _message(
    String title,
    String text, {
    bool success = false,
  }) async {
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        child: AtlasFeedback(
          icon: success
              ? AtlasIcons.check_circle_outline_rounded
              : AtlasIcons.error_outline_rounded,
          color: success ? AtlasColors.green : AtlasColors.red,
          title: title,
          message: text,
          primaryLabel: 'OK',
          onPrimary: () => Navigator.pop(dialogContext),
          onClose: () => Navigator.pop(dialogContext),
        ),
      ),
    );
  }

  Future<bool> _confirmPermanent(String title, String details) async {
    final input = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => Dialog(
          backgroundColor: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AtlasColors.red,
              borderRadius: BorderRadius.circular(22),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: AtlasText.outfit(
                            fontSize: 21,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        icon: const AtlasIcon(
                          AtlasIcons.close_rounded,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    details,
                    style: AtlasText.poppins(fontSize: 13, color: Colors.white),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'This is permanent. Type i understand to continue.',
                    style: AtlasText.poppins(fontSize: 13, color: Colors.white),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: input,
                    onChanged: (_) => update(() {}),
                    autocorrect: false,
                    enableSuggestions: false,
                    style: const TextStyle(color: AtlasColors.primary),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: Colors.white,
                      hintText: 'i understand',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        child: const Text(
                          'CANCEL',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                      const Spacer(),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: AtlasColors.red,
                          disabledBackgroundColor: Colors.white24,
                          disabledForegroundColor: Colors.white54,
                        ),
                        onPressed: input.text == 'i understand'
                            ? () => Navigator.pop(dialogContext, true)
                            : null,
                        child: const Text('DELETE PERMANENTLY'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // Dispose after the dialog's reverse animation releases its TextField.
    Future<void>.delayed(const Duration(seconds: 1), input.dispose);
    return result == true;
  }

  Future<void> _download(String type) async {
    if (_busy) {
      return;
    }
    AtlasOperation.describe('Preparing download', 'Reading export data…');
    setState(() {
      _busy = true;
      _progressTitle = 'Preparing download';
      _progressValue = null;
      _progress = 'Preparing download…';
    });
    try {
      final saved = await AtlasMaintenanceExport().download(
        type,
        onProgress: (text) {
          AtlasOperation.report(text);
          if (mounted) {
            _setProgress('Downloading report', text);
          }
        },
      );
      if (mounted) {
        setState(() => _busy = false);
        if (saved) {
          await _message(
            'Download saved',
            'Your Excel file is ready.',
            success: true,
          );
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        await _message('Download failed', _error(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  String _description(String scope) => switch (scope) {
    'students' => 'Permanently delete all active and trashed students, their Auth accounts, attendance, eligibility records and related files. Event counters will be updated.',
    'events' => 'Permanently delete all active and trashed events, their attendance, requests and related files. Student summaries and servicing points will be updated.',
    'logs' => 'Permanently delete every activity log.',
    _ => 'Permanently delete application data, trash, files and non-admin Auth accounts. Active admin and super-admin accounts are preserved. Trashed admins are permanently removed.',
  };
  Future<void> _startDelete(String scope) async {
    if (_busy ||
        !await _confirmPermanent(
          'Delete ${scope == 'all' ? 'all data' : 'all $scope'}?',
          _description(scope),
        )) {
      return;
    }
    final owner = FirebaseAuth.instance.currentUser!.uid;
    _jobId = _db
        .collection('admins')
        .doc(owner)
        .collection('maintenanceJobs')
        .doc()
        .id;
    _scope = scope;
    _jobOwner = owner;
    await _runJob();
  }

  Future<void> _runJob() async {
    if (_busy || _jobId == null || _scope == null) {
      return;
    }
    AtlasOperation.describe(
      'Permanent deletion',
      'Starting the selected operation…',
    );
    setState(() {
      _busy = true;
      _isBulk = true;
      _stopAfterStep = false;
      _progressTitle = 'Starting permanent deletion';
      _progressValue = null;
      _progress = 'Reading the selected records…';
    });
    final ref = _db
        .collection('admins')
        .doc(_jobOwner)
        .collection('maintenanceJobs')
        .doc(_jobId);
    await _readInitialTotal(ref);
    if (!mounted) return;
    await _jobListener?.cancel();
    _jobListener = ref.snapshots().listen((snapshot) {
      final data = snapshot.data();
      if (mounted && data != null) {
        _reportJob(data);
      }
    }, onError: (Object _) {});
    try {
      bool complete = false;
      while (!complete && !_stopAfterStep) {
        final result =
            await FirebaseFunctions.instanceFor(region: 'asia-southeast1')
                .httpsCallable(
                  'manageAtlasMaintenance',
                  options: HttpsCallableOptions(
                    timeout: const Duration(seconds: 540),
                  ),
                )
                .call<Map<String, dynamic>>({
                  'scope': _scope,
                  'jobId': _jobId,
                  'jobOwnerUid': _jobOwner,
                  'confirmation': 'i understand',
                });
        if (result.data['success'] != true) {
          throw StateError(
            'Deletion was not confirmed. Resume the same operation.',
          );
        }
        complete = result.data['complete'] == true;
      }
      if (mounted) {
        setState(() => _busy = false);
        await _message(
          complete ? 'Deletion complete' : 'Deletion paused',
          complete
              ? 'The selected data was permanently deleted.'
              : 'Completed deletions remain permanent. Resume here to finish.',
          success: complete,
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        await _message(
          'Deletion paused',
          '${_error(error)} Resume the same operation here.',
        );
      }
    } finally {
      await _jobListener?.cancel();
      if (mounted) {
        setState(() {
          _busy = false;
          _isBulk = false;
        });
      }
    }
  }

  Future<void> _trashAction(String id, String action, String name) async {
    if (_busy) {
      return;
    }
    if (action == 'purge') {
      if (!await _confirmPermanent(
        'Permanently delete $name?',
        'This account or event and its archived data cannot be restored.',
      )) {
        return;
      }
    } else {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => Dialog(
          backgroundColor: Colors.transparent,
          child: AtlasFeedback(
            icon: AtlasIcons.restore_rounded,
            color: AtlasColors.primary,
            title: action == 'trash'
                ? 'Finish moving to trash?'
                : 'Restore $name?',
            message: action == 'trash'
                ? 'Resume preserving the item in trash.'
                : 'Restore the saved data and account access. Attendance is restored when both its student and event are available.',
            primaryLabel: 'CONTINUE',
            secondaryLabel: 'CANCEL',
            onPrimary: () => Navigator.pop(dialogContext, true),
            onSecondary: () => Navigator.pop(dialogContext, false),
            onClose: () => Navigator.pop(dialogContext, false),
          ),
        ),
      );
      if (accepted != true) {
        return;
      }
    }
    AtlasOperation.describe(
      'Managing trash',
      action == 'restore' ? 'Restoring saved data…' : 'Updating archived data…',
    );
    setState(() {
      _busy = true;
      _progressTitle = action == 'restore'
          ? 'Restoring $name'
          : action == 'trash'
          ? 'Moving $name to trash'
          : 'Deleting $name permanently';
      _progressValue = null;
      _progress = action == 'restore'
          ? 'Restoring 1 item and its related data…'
          : action == 'trash'
          ? 'Finishing trash operation…'
          : 'Permanently deleting archived data…';
    });
    try {
      await _trash.act(_kind, id, action);
      if (mounted) {
        setState(() => _busy = false);
        await _message(
          'Operation complete',
          action == 'restore'
              ? 'The item was restored.'
              : action == 'trash'
              ? 'The item is now in trash.'
              : 'The item was permanently deleted.',
          success: true,
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        await _message('Operation paused', _error(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _card(String title, List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 20),
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      boxShadow: const [AtlasShadows.surface],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title.toUpperCase(),
          style: AtlasText.outfit(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: AtlasColors.primary,
          ),
        ),
        const SizedBox(height: 14),
        const Divider(color: AtlasColors.border, height: 1),
        const SizedBox(height: 14),
        ...children,
      ],
    ),
  );
  Widget _actionButton({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
    bool destructive = false,
    bool filled = false,
  }) {
    final color = destructive ? AtlasColors.red : AtlasColors.primary;
    final child = Row(
      children: [
        SizedBox(width: 24, child: AtlasIcon(icon, size: 20)),
        const SizedBox(width: 12),
        Expanded(child: Text(label, textAlign: TextAlign.left)),
      ],
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    return SizedBox(
      width: double.infinity,
      child: filled
          ? FilledButton(
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                backgroundColor: color,
                foregroundColor: Colors.white,
                textStyle: AtlasText.outfit(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
                shape: shape,
              ),
              child: child,
            )
          : OutlinedButton(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                foregroundColor: color,
                side: BorderSide(
                  color: destructive ? AtlasColors.red : AtlasColors.lightBlue,
                ),
                textStyle: AtlasText.outfit(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
                shape: shape,
              ),
              child: child,
            ),
    );
  }

  Widget _tabs({
    required Map<String, String> options,
    required String selected,
    required ValueChanged<String> onSelected,
  }) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(6),
    decoration: BoxDecoration(
      color: AtlasColors.lightBlue.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      children: [
        for (final entry in options.entries)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: InkWell(
                onTap: _busy ? null : () => onSelected(entry.key),
                borderRadius: BorderRadius.circular(12),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: selected == entry.key
                        ? Colors.white
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    entry.value,
                    textAlign: TextAlign.center,
                    style: AtlasText.outfit(
                      color: selected == entry.key
                          ? AtlasColors.primary
                          : AtlasColors.muted,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _downloadRow(String label, String type) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: _actionButton(
      label: 'DOWNLOAD ${label.toUpperCase()}',
      icon: AtlasIcons.download_rounded,
      onPressed: _busy ? null : () => _download(type),
    ),
  );

  Widget _content() => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      _card('Trash and restoration', [
        Text(
          'Nothing in trash is deleted automatically.',
          style: AtlasText.poppins(fontSize: 13, color: AtlasColors.muted),
        ),
        const SizedBox(height: 12),
        _tabs(
          options: const {
            'student': 'Students',
            'event': 'Events',
            'admin': 'Admins',
          },
          selected: _kind,
          onSelected: (value) => setState(() {
            _kind = value;
            _trashLimit = 30;
          }),
        ),
        const SizedBox(height: 12),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _db
              .collection(
                _kind == 'student'
                    ? 'trashed_students'
                    : _kind == 'admin'
                    ? 'trashed_admins'
                    : 'trashed_events',
              )
              .orderBy('deletedAt', descending: true)
              .limit(_trashLimit)
              .snapshots(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Text('Trash could not load. ${_error(snapshot.error!)}');
            }
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final rows = snapshot.data!.docs;
            if (rows.isEmpty) {
              return SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        AtlasIcons.delete_outline_rounded,
                        size: 42,
                        color: AtlasColors.muted,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Trash is empty',
                        textAlign: TextAlign.center,
                        style: AtlasText.poppins(
                          fontSize: 13,
                          color: AtlasColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            return Column(
              children: [
                for (final row in rows) ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${row.data()['name'] ?? row.id}',
                      style: AtlasText.outfit(
                        fontWeight: FontWeight.w600,
                        color: AtlasColors.primary,
                      ),
                    ),
                    subtitle: Text(
                      '${row.data()['studentId'] ?? row.data()['eventCode'] ?? row.data()['adminId'] ?? ''}\n${row.data()['state'] ?? 'trashed'}${row.data()['lastError'] == null ? '' : '\nRetry the interrupted action.'}',
                    ),
                    isThreeLine: true,
                  ),
                  _actionButton(
                    label: row.data()['state'] == 'trashing'
                        ? 'FINISH TRASHING'
                        : 'RESTORE',
                    icon: AtlasIcons.restore_rounded,
                    onPressed: _busy || row.data()['state'] == 'purging'
                        ? null
                        : () => _trashAction(
                            row.id,
                            row.data()['state'] == 'trashing'
                                ? 'trash'
                                : 'restore',
                            '${row.data()['name'] ?? 'item'}',
                          ),
                  ),
                  const SizedBox(height: 12),
                  _actionButton(
                    label: 'DELETE PERMANENTLY',
                    icon: AtlasIcons.delete_outline_rounded,
                    destructive: true,
                    onPressed:
                        _busy ||
                            ![
                              'trashed',
                              'purging',
                            ].contains(row.data()['state'])
                        ? null
                        : () => _trashAction(
                            row.id,
                            'purge',
                            '${row.data()['name'] ?? 'item'}',
                          ),
                  ),
                  const SizedBox(height: 14),
                  const Divider(),
                ],
                if (rows.length >= _trashLimit)
                  _actionButton(
                    label: 'LOAD MORE',
                    icon: AtlasIcons.keyboard_arrow_down_rounded,
                    onPressed: _busy
                        ? null
                        : () => setState(() => _trashLimit += 30),
                  ),
              ],
            );
          },
        ),
      ]),
      AtlasStudentRosterUpdatePage(
        key: _rosterKey,
        jobId: _rosterJobId,
        ownerUid: _rosterOwnerUid,
        embedded: true,
        externalBusy: _busy,
        onCancelChanged: (callback) {
          if (mounted) setState(() => _cancelImport = callback);
        },
        onBusyChanged: (value) {
          if (mounted) setState(() => _busy = value);
        },
        onProgress: (title, message, fraction) =>
            _setProgress(title, message, fraction: fraction),
      ),
      _card('Download reports', [
        Text(
          'Save any reports you need before deleting data.',
          style: AtlasText.poppins(fontSize: 13, color: AtlasColors.muted),
        ),
        _downloadRow('students', 'students'),
        _downloadRow('events', 'events'),
        _downloadRow('logs', 'logs'),
        _downloadRow('servicing', 'servicing'),
      ]),
      _card('Permanent deletion', [
        Text(
          'These actions permanently remove data. Download reports first. Confirmation requires typing i understand.',
          style: AtlasText.poppins(color: AtlasColors.red, fontSize: 12),
        ),
        const SizedBox(height: 16),
        for (final scope in const ['students', 'events', 'logs']) ...[
          _actionButton(
            label: 'DELETE ALL ${scope.toUpperCase()}',
            icon: AtlasIcons.delete_outline_rounded,
            destructive: true,
            onPressed: _busy ? null : () => _startDelete(scope),
          ),
          const SizedBox(height: 12),
        ],
        const SizedBox(height: 8),
        _actionButton(
          label: 'DELETE ALL DATA',
          icon: AtlasIcons.delete_outline_rounded,
          destructive: true,
          filled: true,
          onPressed: _busy ? null : () => _startDelete('all'),
        ),
      ]),
      StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: _db.doc('atlas_maintenance_control/state').snapshots(),
        builder: (context, snapshot) {
          final data = snapshot.data?.data();
          if (data?['active'] != true) return const SizedBox.shrink();
          final parts = '${data!['jobPath']}'.split('/');
          return _card(
            data['operation'] == 'rosterUpdate'
                ? 'Student update in progress'
                : 'Permanent deletion in progress',
            [
              Text(
                data['scope'] == 'logs'
                    ? 'Log changes are paused. Attendance remains available. Completed deletions cannot be undone.'
                    : 'Writes are paused until this operation finishes. Completed deletions cannot be undone.',
                style: AtlasText.poppins(fontSize: 13, color: AtlasColors.red),
              ),
              const SizedBox(height: 16),
              _actionButton(
                label: data['operation'] == 'rosterUpdate'
                    ? 'RESUME UPDATE'
                    : 'RESUME DELETION',
                icon: AtlasIcons.refresh_rounded,
                filled: true,
                onPressed: _busy || parts.length != 4
                    ? null
                    : () {
                        if (data['operation'] == 'rosterUpdate') {
                          setState(() {
                            _rosterJobId = parts.last;
                            _rosterOwnerUid = parts[1];
                          });
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            final target = _rosterKey.currentContext;
                            if (mounted && target != null) {
                              Scrollable.ensureVisible(
                                target,
                                duration: const Duration(milliseconds: 300),
                              );
                            }
                          });
                          return;
                        }
                        _scope = '${data['scope']}';
                        _jobId = parts.last;
                        _jobOwner = parts[1];
                        _runJob();
                      },
              ),
            ],
          );
        },
      ),
    ],
  );

  void _cancelProgress() {
    if (_isBulk) {
      setState(() => _stopAfterStep = true);
      _setProgress(
        'Pausing deletion',
        'Finishing the current step before pausing. Completed deletions remain permanent.',
      );
    } else if (_cancelImport != null) {
      _cancelImport!();
      if (mounted) {
        setState(() {
          _progressTitle = 'Pausing operation';
          _progress = 'Finishing the current submitted step before pausing. Saved progress is retained.';
          _progressValue = null;
        });
      }
    } else {
      _setProgress(
        _progressTitle,
        'The current operation is already running. Please wait for its result.',
      );
    }
  }

  Widget _loadingPanel() => Container(
    constraints: const BoxConstraints(maxWidth: 430),
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(22),
      boxShadow: const [AtlasShadows.surface],
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: Alignment.topRight,
          child: AtlasMessageClose(onPressed: _cancelProgress, loading: true),
        ),
        const SizedBox(height: 6),
        const AtlasIcon(
          AtlasIcons.hourglass_top_rounded,
          color: AtlasColors.primary,
          size: 32,
        ),
        const SizedBox(height: 18),
        Text(
          _progressTitle,
          textAlign: TextAlign.center,
          style: AtlasText.outfit(
            fontSize: 21,
            fontWeight: FontWeight.w700,
            color: AtlasColors.primary,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          _progress,
          textAlign: TextAlign.center,
          style: AtlasText.poppins(fontSize: 13, color: AtlasColors.muted),
        ),
        const SizedBox(height: 20),
        LinearProgressIndicator(
          value: _progressValue,
          color: AtlasColors.primary,
          backgroundColor: AtlasColors.lightBlue.withValues(alpha: .25),
          minHeight: 6,
        ),
        const SizedBox(height: 10),
        TextButton(onPressed: _cancelProgress, child: const Text('CANCEL')),
        if (_isBulk) ...[
          const SizedBox(height: 18),
          _actionButton(
            label: _stopAfterStep
                ? 'PAUSING AFTER CURRENT STEP'
                : 'PAUSE AFTER THIS STEP',
            icon: AtlasIcons.hourglass_top_rounded,
            onPressed: _stopAfterStep
                ? null
                : () {
                    setState(() => _stopAfterStep = true);
                    _setProgress(
                      'Pausing deletion',
                      'Finishing the current step before pausing. Completed deletions remain permanent.',
                    );
                  },
          ),
        ],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'MAINTENANCE',
      currentPage: null,
      showBackButton: true,
      navigationEnabled: !_busy,
      child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: _userStream,
        builder: (context, userSnapshot) {
          final user = userSnapshot.data?.data();
          if (userSnapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (user?['role'] != 'superAdmin' || user?['isActive'] != true) {
            return const Center(
              child: Text('Maintenance is available to super admins only.'),
            );
          }
          return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _adminStream,
            builder: (context, adminSnapshot) {
              if (!adminSnapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              if (adminSnapshot.data?.data()?['isActive'] != true) {
                return const Center(
                  child: Text('An active super-admin profile is required.'),
                );
              }
              return PopScope(
                canPop: !_busy,
                child: Stack(
                  children: [
                    _content(),
                    if (_busy)
                      Positioned.fill(
                        child: ColoredBox(
                          color: Colors.black38,
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: _loadingPanel(),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}
