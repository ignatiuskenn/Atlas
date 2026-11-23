import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../theme/atlas_design.dart';
import '../../features/authentication/presentation/pages/forgot_password.dart';
import '../../features/authentication/presentation/pages/change_email_page.dart';

/// Personal recovery controls, never an administrator's control over a target.
class AtlasAdminRecoveryActions extends StatefulWidget {
  const AtlasAdminRecoveryActions({
    required this.ownerUid,
    this.onReturned,
    super.key,
  });
  final String ownerUid;
  final VoidCallback? onReturned;
  @override
  State<AtlasAdminRecoveryActions> createState() =>
      _AtlasAdminRecoveryActionsState();
}

class _AtlasAdminRecoveryActionsState extends State<AtlasAdminRecoveryActions> {
  bool _allowed = false;
  bool _busy = false;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(AtlasAdminRecoveryActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ownerUid != widget.ownerUid) {
      _allowed = false;
      _refresh();
    } else if (!_allowed && !_busy) {
      _refresh();
    }
  }

  Future<User> _owner() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.uid != widget.ownerUid) {
      throw StateError('Only the account owner can use these options.');
    }
    final db = FirebaseFirestore.instance;
    final docs = await Future.wait([
      db
          .collection('users')
          .doc(user.uid)
          .get(const GetOptions(source: Source.server)),
      db
          .collection('admins')
          .doc(user.uid)
          .get(const GetOptions(source: Source.server)),
    ]);
    if (FirebaseAuth.instance.currentUser?.uid != user.uid ||
        widget.ownerUid != user.uid ||
        docs[0].data()?['role'] != 'admin' ||
        docs[1].data()?['role'] != 'admin' ||
        docs[0].data()?['isActive'] != true ||
        docs[1].data()?['isActive'] != true ||
        docs[1].data()?['deletionStatus'] == 'deleting') {
      throw StateError(
        'These recovery options are available only for your own active administrator account.',
      );
    }
    return user;
  }

  Future<void> _refresh() async {
    final id = widget.ownerUid;
    try {
      await _owner();
      if (mounted && id == widget.ownerUid) {
        setState(() => _allowed = true);
      }
    } catch (_) {
      if (mounted && id == widget.ownerUid) {
        setState(() => _allowed = false);
      }
    }
  }

  Future<void> _open(bool changeEmail) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final user = await _owner();
      if (!mounted) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => changeEmail
              ? ChangeEmailPage(
                  initialEmail: user.email,
                  ownerUid: user.uid,
                  adminOnly: true,
                  loginRoute: '/admin-login',
                )
              : ForgotPasswordPage(
                  initialEmail: user.email,
                  ownerUid: user.uid,
                  adminOnly: true,
                  loginRoute: '/admin-login',
                ),
        ),
      );
      if (!mounted) {
        return;
      }
      widget.onReturned?.call();
      await _refresh();
    } catch (error) {
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AtlasFeedback(
          icon: AtlasIcons.error_outline_rounded,
          color: AtlasColors.red,
          title: 'Unable to continue',
          message: error is StateError
              ? error.message.toString()
              : 'Could not verify your account. Check your connection and try again.',
          primaryLabel: 'OK',
          onPrimary: () => Navigator.pop(dialogContext),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1, color: AtlasColors.border),
          const SizedBox(height: 16),
          Text(
            'ACCOUNT SECURITY',
            style: AtlasText.outfit(
              color: AtlasColors.primary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _open(false),
            icon: const AtlasIcon(AtlasIcons.lock_reset_rounded, size: 20),
            label: const Text('FORGOT PASSWORD'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AtlasColors.primary,
              backgroundColor: Colors.white,
              minimumSize: const Size.fromHeight(48),
              side: const BorderSide(color: AtlasColors.lightBlue),
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _open(true),
            icon: const AtlasIcon(AtlasIcons.email_outlined, size: 20),
            label: const Text('CHANGE EMAIL'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AtlasColors.primary,
              backgroundColor: Colors.white,
              minimumSize: const Size.fromHeight(48),
              side: const BorderSide(color: AtlasColors.lightBlue),
            ),
          ),
        ],
      ),
    );
  }
}
