import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_student_history.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

enum _AttendanceFilter { absent, present, inOnly, outOnly, excused }

class StudentAttendancePage extends StatefulWidget {
  const StudentAttendancePage({this.onBack, this.isActive = true, super.key});
  final bool isActive;
  final VoidCallback? onBack;
  @override
  State<StudentAttendancePage> createState() => _StudentAttendancePageState();
}

class _StudentAttendancePageState extends State<StudentAttendancePage> {
  static const Color _primary = AtlasColors.primary;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _muted = AtlasColors.muted;
  static const Color _red = AtlasColors.red;
  static const Color _green = AtlasColors.green;
  static const Color _orange = AtlasColors.amber;
  static const Color _purple = AtlasColors.purple;
  static const int _eventsPerPage = 5;
  int _currentPage = 0;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final Map<String, Future<List<_StudentAttendanceRecord>>> _loadedCategories =
      {};
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  _profileSubscription;
  _AttendanceFilter _selectedFilter = _AttendanceFilter.absent;

  AtlasStudentHistory? _history;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _historyChanges;
  Timer? _historyRefreshTimer;
  String? _profileFingerprint;
  String? _latestHistoryFingerprint;
  bool _historyDirty = false;

  void _watchHistoryChanges() {
    if (!widget.isActive || _historyChanges != null || _history == null) {
      return;
    }
    _historyChanges = _history!.changes().listen(
      (snapshot) {
        final fingerprint = snapshot.docs
            .map((doc) => '${doc.reference.path}:${doc.data()['updatedAt']}')
            .join('|');
        final previous = _latestHistoryFingerprint;
        _latestHistoryFingerprint = fingerprint;
        if (previous != null && previous != fingerprint) {
          _queueHistoryRefresh();
        }
      },
      onError: (Object error) {
        // The explicit history load/refresh presents query errors.
      },
    );
  }

  void _queueHistoryRefresh() {
    if (!widget.isActive || !mounted) {
      _historyDirty = true;
      return;
    }
    _historyRefreshTimer?.cancel();
    _historyRefreshTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || !widget.isActive) {
        return;
      }
      setState(() {
        _historyDirty = false;
        unawaited(_historyChanges?.cancel());
        _historyChanges = null;
        _latestHistoryFingerprint = null;
        _history = null;
        _loadedCategories.clear();
      });
    });
  }

  @override
  void didUpdateWidget(StudentAttendancePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive == widget.isActive) {
      return;
    }
    if (widget.isActive) {
      // Hidden tabs do not fetch history. Revisit also catches updates/deletes
      // made while its bounded history listener was detached.
      _historyDirty = false;
      _latestHistoryFingerprint = null;
      _history = null;
      _loadedCategories.clear();
    } else {
      _historyDirty = true;
      _historyRefreshTimer?.cancel();
      unawaited(_historyChanges?.cancel());
      _historyChanges = null;
    }
  }

  String _cachedStudentId = '';
  @override
  void initState() {
    super.initState();
    final uid = _auth.currentUser?.uid;
    if (uid != null) {
      _profileSubscription =
          AtlasStudentRecords.cachedSnapshots(_firestore, uid).listen((
            snapshot,
          ) {
            if (!mounted || !snapshot.exists || _auth.currentUser?.uid != uid) {
              return;
            }
            final data = snapshot.data();
            final fingerprint = atlasHistoryFingerprint(data);
            _cachedStudentId = data?['studentId']?.toString().trim() ?? '';
            final previous = _profileFingerprint;
            _profileFingerprint = fingerprint;
            if (previous != null && previous != fingerprint) {
              _queueHistoryRefresh();
            }
          }, onError: (Object error) {});
    }
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _currentPage = 0;
    });
    _searchFocusNode.requestFocus();
  }

  @override
  void dispose() {
    unawaited(_profileSubscription?.cancel());
    unawaited(_historyChanges?.cancel());
    _historyRefreshTimer?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _goToPreviousPage() {
    if (_currentPage > 0) {
      setState(() {
        _currentPage--;
      });
    }
  }

  void _goToNextPage(int totalPages) {
    if (_currentPage < totalPages - 1) {
      setState(() {
        _currentPage++;
      });
    }
  }

  void _goToPage(int page) {
    setState(() {
      _currentPage = page;
    });
  }

  bool _matchesSearch(_StudentAttendanceRecord record) {
    final query = _searchQuery.trim().toLowerCase();
    return query.isEmpty ||
        [
          record.eventName,
          record.locationName,
          record.eventDateLabel,
          record.statusLabel,
          record.timeInLabel,
          record.timeOutLabel,
          record.servicePointsLabel,
        ].any((value) => value.toLowerCase().contains(query));
  }

  Future<List<_StudentAttendanceRecord>> _loadAttendance(
    _AttendanceFilter filter,
  ) async {
    final requestedPage = _currentPage;
    final searching = _searchQuery.trim().isNotEmpty;
    if (_auth.currentUser == null) {
      throw const _AttendanceException(
        'Your student session has expired. Please log in again.',
      );
    }
    if (_cachedStudentId.isEmpty) {
      final profile = await (await AtlasStudentRecords.reference(
        _firestore,
        _auth.currentUser!.uid,
      )).get(const GetOptions(source: Source.serverAndCache));
      _cachedStudentId = profile.data()?['studentId']?.toString().trim() ?? '';
    }
    if (_cachedStudentId.isEmpty) {
      throw const _AttendanceException(
        'Your student profile does not contain a Student ID.',
      );
    }
    final history = _history ??= AtlasStudentHistory(
      studentId: _cachedStudentId,
      pageSize: _eventsPerPage,
    );
    _watchHistoryChanges();
    final records = await history.load(
      status: _statusValue(filter),
      page: requestedPage,
      searching: searching,
    );
    return records
        .map(
          (record) => _StudentAttendanceRecord(
            eventId: record.eventId,
            attendanceId: record.attendanceId,
            attendance: record.attendance,
            event: record.event,
          ),
        )
        .toList();
  }

  Future<List<_StudentAttendanceRecord>> _recordsForFilter(
    _AttendanceFilter filter,
  ) {
    if (!widget.isActive) {
      return Future.value(<_StudentAttendanceRecord>[]);
    }
    if (_historyDirty) {
      _historyDirty = false;
      _history = null;
      _loadedCategories.clear();
    }
    final key =
        '${filter.name}|$_currentPage|${_searchQuery.trim().isNotEmpty}';
    return _loadedCategories.putIfAbsent(key, () => _loadAttendance(filter));
  }

  void _selectFilter(_AttendanceFilter filter) {
    if (_selectedFilter == filter) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _selectedFilter = filter;
      _currentPage = 0;
      _recordsForFilter(filter);
    });
  }

  Future<void> _refreshCurrentCategory() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      AtlasHistoryEvents.instance.clear();
      setState(() {
        _currentPage = 0;
        _history = null;
        _loadedCategories.clear();
      });
      try {
        await _recordsForFilter(_selectedFilter);
        atlasAttempt?.check();
      } catch (_) {
        // FutureBuilder displays the error.
      }
    });
  }

  String _statusValue(_AttendanceFilter filter) {
    switch (filter) {
      case _AttendanceFilter.absent:
        return 'absent';
      case _AttendanceFilter.present:
        return 'present';
      case _AttendanceFilter.inOnly:
        return 'inOnly';
      case _AttendanceFilter.outOnly:
        return 'outOnly';
      case _AttendanceFilter.excused:
        return 'excused';
    }
  }

  String _statusLabel(_AttendanceFilter filter) {
    switch (filter) {
      case _AttendanceFilter.absent:
        return 'Absent';
      case _AttendanceFilter.present:
        return 'Present';
      case _AttendanceFilter.inOnly:
        return 'In Only';
      case _AttendanceFilter.outOnly:
        return 'Out Only';
      case _AttendanceFilter.excused:
        return 'Excused';
    }
  }

  IconData _statusIcon(_AttendanceFilter filter) {
    switch (filter) {
      case _AttendanceFilter.absent:
        return AtlasIcons.cancel_outlined;
      case _AttendanceFilter.present:
        return AtlasIcons.check_circle_outline_rounded;
      case _AttendanceFilter.inOnly:
        return AtlasIcons.login_rounded;
      case _AttendanceFilter.outOnly:
        return AtlasIcons.logout_rounded;
      case _AttendanceFilter.excused:
        return AtlasIcons.assignment_turned_in_outlined;
    }
  }

  Color _statusColor(_AttendanceFilter filter) {
    switch (filter) {
      case _AttendanceFilter.absent:
        return AtlasColors.red;
      case _AttendanceFilter.present:
        return AtlasColors.green;
      case _AttendanceFilter.inOnly:
        return AtlasColors.purple;
      case _AttendanceFilter.outOnly:
        return AtlasColors.blue;
      case _AttendanceFilter.excused:
        return AtlasColors.yellow;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomSafeArea = MediaQuery.paddingOf(context).bottom;
    return ColoredBox(
      color: Colors.transparent,
      child: RefreshIndicator(
        color: _primary,
        onRefresh: _refreshCurrentCategory,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(14, 12, 14, bottomSafeArea + 38),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: _buildMainContainer(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMainContainer() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ATTENDANCE',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            'Review your attendance records from every event.',
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 18),
          // Thin line under the Attendance header.
          const Divider(height: 1, thickness: 1, color: AtlasColors.border),
          // Requested 20-pixel space before the tabs.
          const SizedBox(height: 20),
          _buildSearchField(),
          const SizedBox(height: 14),
          _buildFilterTabs(),
          const SizedBox(height: 18),
          FutureBuilder<List<_StudentAttendanceRecord>>(
            future: _recordsForFilter(_selectedFilter),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return _buildLoadingState();
              }
              if (snapshot.hasError) {
                return _buildErrorState(snapshot.error);
              }
              final records = (snapshot.data ?? <_StudentAttendanceRecord>[])
                  .where(_matchesSearch)
                  .toList();
              final searching = _searchQuery.trim().isNotEmpty;
              final totalResults = searching
                  ? records.length
                  : (_history?.total(_statusValue(_selectedFilter)) ??
                        records.length);
              final totalPages = math.max(
                1,
                (totalResults / _eventsPerPage).ceil(),
              );
              final effectivePage = math.min(_currentPage, totalPages - 1);
              final first = effectivePage * _eventsPerPage;
              final last = math.min(first + _eventsPerPage, totalResults);
              if (_currentPage != effectivePage) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    setState(() {
                      _currentPage = effectivePage;
                    });
                  }
                });
              }
              if (records.isEmpty) {
                return _buildEmptyState();
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      AtlasIcon(
                        _statusIcon(_selectedFilter),
                        color: _statusColor(_selectedFilter),
                        size: 19,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          'Showing ${first + 1}–$last of $totalResults records',
                          style: AtlasText.poppins(
                            color: _muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 13),
                  ...(searching ? records.sublist(first, last) : records).map(
                    _buildAttendanceCard,
                  ),
                  _buildPagination(
                    effectivePage: effectivePage,
                    totalPages: totalPages,
                    totalResults: totalResults,
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSearchField() {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [AtlasShadows.focus],
      ),
      child: AtlasFieldShell(
        child: TextField(
          controller: _searchController,
          focusNode: _searchFocusNode,
          textInputAction: TextInputAction.search,
          onChanged: (value) {
            setState(() {
              _searchQuery = value;
              _currentPage = 0;
            });
          },
          style: AtlasText.poppins(color: AtlasColors.text, fontSize: 12.5),
          decoration: InputDecoration(
            hintText: 'Search events',
            hintStyle: AtlasText.poppins(
              color: AtlasColors.muted,
              fontSize: 11.5,
            ),
            prefixIcon: const AtlasIcon(
              AtlasIcons.search_rounded,
              color: _primary,
              size: 20,
            ),
            suffixIcon: _searchQuery.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: _clearSearch,
                    icon: const AtlasIcon(
                      AtlasIcons.close_rounded,
                      color: AtlasColors.muted,
                      size: 19,
                    ),
                  ),
            filled: true,
            fillColor: Colors.white,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 13,
            ),
            border: _searchBorder(_focusBlue.withValues(alpha: 0.35)),
            enabledBorder: _searchBorder(_focusBlue.withValues(alpha: 0.35)),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(
                color: AtlasColors.lightBlue,
                width: 1.6,
              ),
            ),
          ),
        ),
      ),
    );
  }

  OutlineInputBorder _searchBorder(Color color, [double width = 1]) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  Widget _buildFilterTabs() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: _focusBlue.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: _AttendanceFilter.values
            .map((filter) => Expanded(child: _buildFilterTab(filter: filter)))
            .toList(),
      ),
    );
  }

  Widget _buildFilterTab({required _AttendanceFilter filter}) {
    final selected = filter == _selectedFilter;
    final color = _statusColor(filter);
    return Padding(
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _selectFilter(filter),
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 170),
            padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 9),
            decoration: BoxDecoration(
              color: selected ? Colors.white : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _statusLabel(filter),
              textAlign: TextAlign.center,
              style: AtlasText.outfit(
                color: selected ? color : _muted,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAttendanceCard(_StudentAttendanceRecord record) {
    final eventName = record.eventName;
    final date = record.eventDateLabel;
    final status = record.statusLabel;
    final startTime = record.startTimeLabel;
    final statusColor = _statusColor(_selectedFilter);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [AtlasShadows.accent(statusColor)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            StudentEventHeading(
              eventCode: record.event['eventCode']?.toString() ?? '',
              name: eventName,
              date: date,
              time: startTime,
              color: statusColor,
              badge: _buildStatusBadge(status, statusColor),
            ),
            const SizedBox(height: 12),
            const Divider(height: 1, color: AtlasColors.border),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: AtlasActionShell(
                child: FilledButton.icon(
                  onPressed: () => _showEventDetails(record),
                  style: FilledButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: _primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    shadowColor: _focusBlue.withValues(alpha: 0.10),
                    elevation: 0,
                  ),
                  icon: const AtlasIcon(
                    AtlasIcons.visibility_outlined,
                    size: 18,
                  ),
                  label: Text(
                    'VIEW DETAILS',
                    style: AtlasText.outfit(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label.toUpperCase(),
        style: AtlasText.outfit(
          color: AtlasColors.ink(color),
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Future<void> _showEventDetails(_StudentAttendanceRecord record) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final color = _statusColor(_selectedFilter);
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) {
          return DraggableScrollableSheet(
            initialChildSize: 0.78,
            minChildSize: 0.55,
            maxChildSize: 0.94,
            expand: false,
            builder: (context, scrollController) {
              return Container(
                decoration: const BoxDecoration(
                  color: AtlasColors.background,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                ),
                child: Column(
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 42,
                      height: 5,
                      decoration: BoxDecoration(
                        color: AtlasColors.disabled,
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 10, 12),
                      child: Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: _focusBlue.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const AtlasIcon(
                              AtlasIcons.calendar_month_outlined,
                              color: _primary,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Text(
                              'Event Details',
                              style: AtlasText.outfit(
                                color: _primary,
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Close',
                            onPressed: () => Navigator.pop(sheetContext),
                            icon: const AtlasIcon(AtlasIcons.close_rounded),
                            color: _primary,
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 30),
                        children: [
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(20),
                              boxShadow: [AtlasShadows.surface],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        record.eventName,
                                        style: AtlasText.outfit(
                                          color: _primary,
                                          fontSize: 22,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    _buildStatusBadge(
                                      record.statusLabel,
                                      color,
                                    ),
                                  ],
                                ),
                                if (record.description.isNotEmpty) ...[
                                  const SizedBox(height: 13),
                                  const Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: AtlasColors.border,
                                  ),
                                  const SizedBox(height: 13),
                                  Text(
                                    record.description,
                                    style: AtlasText.poppins(
                                      color: AtlasColors.greyInk,
                                      fontSize: 12.5,
                                      height: 1.55,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(17),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(20),
                              boxShadow: [AtlasShadows.surface],
                            ),
                            child: Column(
                              children: [
                                _buildEventDetailRow(
                                  icon: AtlasIcons.calendar_today_outlined,
                                  iconColor: AtlasColors.blue,
                                  label: 'Event date',
                                  value: record.eventDateLabel,
                                ),
                                _buildEventDetailRow(
                                  icon: AtlasIcons.schedule_rounded,
                                  iconColor: _orange,
                                  label: 'Start time',
                                  value: record.startTimeLabel,
                                ),
                                _buildEventDetailRow(
                                  icon: AtlasIcons.location_on_outlined,
                                  iconColor: _purple,
                                  label: 'Location',
                                  value: record.locationName,
                                ),
                                _buildEventDetailRow(
                                  icon: AtlasIcons.radar_rounded,
                                  iconColor: AtlasColors.blue,
                                  label: 'Allowed radius',
                                  value: record.radiusLabel,
                                ),
                                _buildEventDetailRow(
                                  icon: AtlasIcons.stars_outlined,
                                  iconColor: AtlasColors.amber,
                                  label: 'Points',
                                  value: record.pointsPerSignatureLabel,
                                  showDivider: false,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(17),
                            decoration: BoxDecoration(
                              color: AtlasColors.fill(color),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Your Attendance',
                                  style: AtlasText.outfit(
                                    color: _primary,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                _buildEventDetailRow(
                                  icon: _statusIcon(_selectedFilter),
                                  iconColor: color,
                                  label: 'Status',
                                  value: record.statusLabel,
                                ),
                                _buildEventDetailRow(
                                  icon: AtlasIcons.login_rounded,
                                  iconColor: AtlasColors.blue,
                                  label: 'Time in',
                                  value: record.timeInLabel,
                                ),
                                _buildEventDetailRow(
                                  icon: AtlasIcons.logout_rounded,
                                  iconColor: _orange,
                                  label: 'Time out',
                                  value: record.timeOutLabel,
                                ),
                                _buildEventDetailRow(
                                  icon: AtlasIcons.stars_outlined,
                                  iconColor: record.servicePoints > 0
                                      ? _orange
                                      : _green,
                                  label: 'Service points',
                                  value: record.servicePointsLabel,
                                  showDivider: false,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 18),
                          SizedBox(
                            width: double.infinity,
                            height: 48,
                            child: AtlasActionShell(
                              child: FilledButton(
                                onPressed: () => Navigator.pop(sheetContext),
                                style: FilledButton.styleFrom(
                                  backgroundColor: _primary,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  shadowColor: _primary.withValues(alpha: 0.20),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                child: Text(
                                  'CLOSE',
                                  style: AtlasText.outfit(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
      atlasAttempt?.check();
    });
  }

  Widget _buildEventDetailRow({
    required IconData icon,
    required Color iconColor,
    required String label,
    required String value,
    bool showDivider = true,
  }) {
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 39,
              height: 39,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: AtlasIcon(icon, color: iconColor, size: 21),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label.toUpperCase(),
                    style: AtlasText.outfit(
                      color: _muted,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    value,
                    style: AtlasText.poppins(
                      color: _primary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (showDivider) ...[
          const SizedBox(height: 12),
          const Divider(height: 1, thickness: 1, color: AtlasColors.border),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _buildPagination({
    required int effectivePage,
    required int totalPages,
    required int totalResults,
  }) {
    if (totalResults <= _eventsPerPage) {
      return const SizedBox.shrink();
    }
    final visiblePages = _visiblePageIndexes(effectivePage, totalPages);
    return Column(
      children: [
        const SizedBox(height: 10),
        Row(
          children: [
            _paginationArrow(
              tooltip: 'Previous page',
              icon: AtlasIcons.chevron_left_rounded,
              enabled: effectivePage > 0,
              onPressed: _goToPreviousPage,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.center,
                runSpacing: 6,
                children: visiblePages.map((page) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: _pageButton(
                      pageIndex: page,
                      selected: page == effectivePage,
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(width: 7),
            _paginationArrow(
              tooltip: 'Next page',
              icon: AtlasIcons.chevron_right_rounded,
              enabled: effectivePage < totalPages - 1,
              onPressed: () {
                _goToNextPage(totalPages);
              },
            ),
          ],
        ),
        const SizedBox(height: 9),
        Text(
          'Page ${effectivePage + 1} '
          'of $totalPages',
          style: AtlasText.poppins(color: _muted, fontSize: 9),
        ),
      ],
    );
  }

  List<int> _visiblePageIndexes(int currentPage, int totalPages) {
    if (totalPages <= 5) {
      return List<int>.generate(totalPages, (index) => index);
    }
    var start = currentPage - 2;
    var end = currentPage + 2;
    if (start < 0) {
      start = 0;
      end = 4;
    }
    if (end >= totalPages) {
      end = totalPages - 1;
      start = end - 4;
    }
    return List<int>.generate(end - start + 1, (index) => start + index);
  }

  Widget _pageButton({required int pageIndex, required bool selected}) {
    return InkWell(
      onTap: () {
        _goToPage(pageIndex);
      },
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _primary : _focusBlue.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          '${pageIndex + 1}',
          style: AtlasText.outfit(
            color: selected ? Colors.white : _primary,
            fontSize: 10.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _paginationArrow({
    required String tooltip,
    required IconData icon,
    required bool enabled,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: enabled ? onPressed : null,
      style: IconButton.styleFrom(
        foregroundColor: _primary,
        disabledForegroundColor: AtlasColors.border,
        backgroundColor: _focusBlue.withValues(alpha: enabled ? 0.14 : 0.05),
        minimumSize: const Size(36, 36),
        maximumSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      icon: AtlasIcon(icon, size: 20),
    );
  }

  Widget _buildLoadingState() => SizedBox(
    height: 300,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(color: _primary, strokeWidth: 2.4),
          ),
          const SizedBox(height: 12),
          Text(
            'Loading attendance…',
            style: AtlasText.poppins(color: _muted, fontSize: 12),
          ),
        ],
      ),
    ),
  );
  Widget _buildErrorState(Object? error) => _AtlasMessageDialog(
    icon: AtlasIcons.error_outline_rounded,
    color: _red,
    title: 'Unable to load attendance',
    message: 'Check your connection and Firestore permissions, then try again.',
    primaryLabel: 'RETRY',
    onPrimary: () => unawaited(_refreshCurrentCategory()),
  );
  Widget _buildEmptyState() {
    final color = _statusColor(_selectedFilter);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 35),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Container(
            width: 61,
            height: 61,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(color),
              borderRadius: BorderRadius.circular(16),
            ),
            child: AtlasIcon(
              _statusIcon(_selectedFilter),
              color: color,
              size: 33,
            ),
          ),
          const SizedBox(height: 13),
          Text(
            'No ${_statusLabel(_selectedFilter).toLowerCase()} records',
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'You currently have no attendance records '
            'under this category.',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 12.5,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _StudentAttendanceRecord {
  const _StudentAttendanceRecord({
    required this.eventId,
    required this.attendanceId,
    required this.attendance,
    required this.event,
  });
  final String eventId;
  final String attendanceId;
  final Map<String, dynamic> attendance;
  final Map<String, dynamic> event;
  String get eventName {
    final value = event['eventName'] ?? event['name'] ?? event['title'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Event' : result;
  }

  String get description {
    final value = event['description']?.toString().trim() ?? '';
    if (value.toLowerCase() == 'n/a') {
      return '';
    }
    return value;
  }

  String get locationName {
    final value = event['locationName'] ?? event['location'] ?? event['venue'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Location not provided' : result;
  }

  String get attendanceStatus {
    final value = attendance['attendanceStatus'] ?? attendance['appliedStatus'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'unknown' : result;
  }

  String get statusLabel {
    switch (attendanceStatus) {
      case 'inOnly':
        return 'In Only';
      case 'outOnly':
        return 'Out Only';
      case 'present':
        return 'Present';
      case 'absent':
        return 'Absent';
      case 'excused':
        return 'Excused';
      default:
        return 'Unknown';
    }
  }

  DateTime get eventDate {
    return _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(attendance['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  DateTime? get startTime {
    return _readDate(event['startTime']);
  }

  String get eventDateLabel {
    final date = eventDate;
    if (date.millisecondsSinceEpoch == 0) {
      return 'Date not provided';
    }
    return _formatDate(date);
  }

  String get startTimeLabel {
    final value = startTime;
    if (value == null) {
      return 'Time not provided';
    }
    return _formatTime(value);
  }

  DateTime? get timeIn {
    return _readDate(attendance['timeIn']);
  }

  DateTime? get timeOut {
    return _readDate(attendance['timeOut'] ?? attendance['timeout']);
  }

  String get timeInLabel {
    final value = timeIn;
    if (value == null) {
      return 'No sign-in';
    }
    return _formatDateAndTime(value);
  }

  String get timeOutLabel {
    final value = timeOut;
    if (value == null) {
      return 'No sign-out';
    }
    return _formatDateAndTime(value);
  }

  double get servicePoints {
    final value =
        attendance['servicePoints'] ?? attendance['appliedServicePoints'] ?? 0;
    return _readNumber(value);
  }

  String get servicePointsLabel {
    return _formatNumber(servicePoints);
  }

  double get radiusMeters {
    return _readNumber(event['radiusMeters']);
  }

  String get radiusLabel {
    if (radiusMeters <= 0) {
      return 'Not provided';
    }
    if (radiusMeters >= 1000) {
      final kilometers = radiusMeters / 1000;
      if (kilometers == kilometers.roundToDouble()) {
        return '${kilometers.round()} km';
      }
      return '${kilometers.toStringAsFixed(1)} km';
    }
    return '${_formatNumber(radiusMeters)} meters';
  }

  double get pointsPerSignature {
    return _readNumber(event['pointsPerSignature']);
  }

  String get pointsPerSignatureLabel {
    if (pointsPerSignature <= 0) {
      return '0 points';
    }
    final formatted = _formatNumber(pointsPerSignature);
    return '$formatted ${pointsPerSignature == 1 ? 'point' : 'points'}';
  }

  static double _readNumber(Object? value) {
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  static String _formatNumber(double value) {
    if (value == value.roundToDouble()) {
      return value.round().toString();
    }
    return value.toStringAsFixed(1);
  }

  static DateTime? _readDate(Object? value) {
    if (value is Timestamp) {
      return value.toDate();
    }
    if (value is DateTime) {
      return value;
    }
    if (value is String) {
      return DateTime.tryParse(value);
    }
    return null;
  }

  static String _formatDate(DateTime date) {
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sept',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[date.month - 1]} ${date.day}, ${date.year}';
  }

  static String _formatTime(DateTime date) {
    final hour = date.hour == 0
        ? 12
        : date.hour > 12
        ? date.hour - 12
        : date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  static String _formatDateAndTime(DateTime date) {
    return '${_formatDate(date)}, ${_formatTime(date)}';
  }
}

class _AttendanceException implements Exception {
  const _AttendanceException(this.message);
  final String message;
  @override
  String toString() => message;
}

class _AtlasMessageDialog extends StatelessWidget {
  const _AtlasMessageDialog({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.onPrimary,
  });
  final IconData icon;
  final Color color;
  final String title;
  final String message;
  final String? primaryLabel;
  final VoidCallback? onPrimary;

  @override
  Widget build(BuildContext context) => AtlasFeedback(
    icon: icon,
    color: color,
    title: title,
    message: message,
    primaryLabel: primaryLabel,
    onPrimary: onPrimary,
  );
}
