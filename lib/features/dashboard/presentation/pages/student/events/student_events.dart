import '../../../../../../core/services/atlas_student_records.dart';

import 'package:firebase_auth/firebase_auth.dart';

import '../../../../../../core/services/atlas_firestore_cache.dart';
import '../attendance/check_location.dart';
import '../excuses/submit_excuse_letter.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';
import '../../../../../../core/services/atlas_event_pager.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

enum _EventFilter { all, ongoing, upcoming, closed }

class StudentEventsPage extends StatefulWidget {
  const StudentEventsPage({required this.onBack, super.key});
  final VoidCallback onBack;
  @override
  State<StudentEventsPage> createState() => _StudentEventsPageState();
}

class _StudentEventsPageState extends State<StudentEventsPage> {
  static const Color _primary = AtlasColors.primary;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _muted = AtlasColors.muted;
  static const Color _green = AtlasColors.green;
  static const Color _orange = AtlasColors.amber;
  static const Color _red = AtlasColors.red;
  static const int _eventsPerPage = 5;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  String get _uid => FirebaseAuth.instance.currentUser?.uid ?? '';
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final AtlasEventPager _pager = AtlasEventPager();
  final Map<String, Stream<AtlasEventPage>> _eventStreams = {};
  String _searchQuery = '';
  int _currentPage = 0;
  _EventFilter _selectedFilter = _EventFilter.ongoing;
  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _searchFocusNode.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _currentPage = 0;
    });
    _searchFocusNode.requestFocus();
  }

  void _selectFilter(_EventFilter filter) {
    if (_selectedFilter == filter) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _selectedFilter = filter;
      _currentPage = 0;
    });
  }

  Stream<AtlasEventPage> _eventsFor(_EventFilter filter) {
    final searching = _searchQuery.trim().isNotEmpty;
    final key = '${filter.name}:${searching ? "search" : _currentPage}';
    return _eventStreams.putIfAbsent(key, () {
      Query<Map<String, dynamic>> query = _firestore.collection('events');
      switch (filter) {
        case _EventFilter.all:
          break;
        case _EventFilter.ongoing:
          query = query.where('status', isEqualTo: 'ongoing');
          break;
        case _EventFilter.upcoming:
          query = query.where('status', isEqualTo: 'upcoming');
          break;
        case _EventFilter.closed:
          query = query.where('status', whereIn: const ['closed', 'ended']);
          break;
      }
      return _pager.watch(
        query,
        page: _currentPage,
        pageSize: _eventsPerPage,
        searching: searching,
      );
    });
  }

  void _goToPreviousPage() {
    if (_currentPage <= 0) {
      return;
    }
    setState(() {
      _currentPage--;
    });
  }

  void _goToNextPage(int totalPages) {
    if (_currentPage >= totalPages - 1) {
      return;
    }
    setState(() {
      _currentPage++;
    });
  }

  void _goToPage(int page) {
    if (_currentPage == page) {
      return;
    }
    setState(() {
      _currentPage = page;
    });
  }

  Future<void> _refreshEvents() async {
    return AtlasOperation.run(() async {
      _pager.clear();
      if (!mounted) {
        return;
      }
      setState(() {
        _eventStreams.clear();
        _currentPage = 0;
      });
    });
  }

  List<Map<String, dynamic>> _readEvents(
    AsyncSnapshot<AtlasEventPage> snapshot,
  ) {
    if (!snapshot.hasData) {
      return <Map<String, dynamic>>[];
    }
    final events = snapshot.data!.snapshot.docs.map((document) {
      return <String, dynamic>{...document.data(), '_documentId': document.id};
    }).toList();
    events.sort((first, second) {
      final firstDate = _eventSortDate(first);
      final secondDate = _eventSortDate(second);
      final dateOrder = secondDate.compareTo(firstDate);
      if (dateOrder != 0) {
        return dateOrder;
      }
      final firstStart = _readDate(first['startTime']) ?? firstDate;
      final secondStart = _readDate(second['startTime']) ?? secondDate;
      final timeOrder = secondStart.compareTo(firstStart);
      if (timeOrder != 0) {
        return timeOrder;
      }
      return '${second['_documentId']}'.compareTo('${first['_documentId']}');
    });
    return events;
  }

  DateTime _eventSortDate(Map<String, dynamic> event) {
    return _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(event['startAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  bool _matchesSearch(Map<String, dynamic> event) {
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) {
      return true;
    }
    final searchableValues = <String>[
      _eventName(event),
      _eventLocation(event),
      _eventStatus(event),
      _attendancePhaseLabel(event),
      _eventDateLabel(event),
      _eventShortDateLabel(event),
      _eventNumericDate(event),
      _eventStartTime(event),
      _eventDescription(event),
      _pointsLabel(event),
      _radiusLabel(event),
    ].map((value) => value.toLowerCase());
    return searchableValues.any((value) => value.contains(query));
  }

  String _eventName(Map<String, dynamic> event) {
    final value = event['eventName'] ?? event['name'] ?? event['title'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Unnamed Event' : result;
  }

  String _eventDescription(Map<String, dynamic> event) {
    final value = event['description'] ?? event['eventDescription'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'No event description was provided.' : result;
  }

  String _eventLocation(Map<String, dynamic> event) {
    final value = event['locationName'] ?? event['location'] ?? event['venue'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Location not provided' : result;
  }

  String _eventStatus(Map<String, dynamic> event) {
    final status = event['status']?.toString().trim() ?? '';
    return status.isEmpty ? 'Unknown' : status;
  }

  String _attendancePhase(Map<String, dynamic> event) {
    return event['attendancePhase']?.toString().trim() ?? '';
  }

  String _attendancePhaseLabel(Map<String, dynamic> event) {
    switch (_attendancePhase(event)) {
      case 'waiting':
        return 'Waiting to start';
      case 'signInOpen':
        return 'Sign-in is open';
      case 'signInClosed':
        return 'Sign-in is closed';
      case 'signOutOpen':
        return 'Sign-out is open';
      case 'finalizing':
        return 'Finalizing attendance';
      case 'closed':
        return 'Attendance closed';
      default:
        return 'Attendance unavailable';
    }
  }

  String _eventDateLabel(Map<String, dynamic> event) {
    final date =
        _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(event['startAt']);
    if (date == null) {
      final rawValue =
          (event['date'] ?? event['eventDate'])?.toString().trim() ?? '';
      return rawValue.isEmpty ? 'Date not provided' : rawValue;
    }
    return _formatDate(date);
  }

  String _eventShortDateLabel(Map<String, dynamic> event) {
    final date =
        _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(event['startAt']);
    if (date == null) {
      return '';
    }
    return '${_shortMonth(date.month)} '
        '${date.day}, ${date.year}';
  }

  String _eventNumericDate(Map<String, dynamic> event) {
    final date =
        _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(event['startAt']);
    if (date == null) {
      return '';
    }
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day '
        '$month/$day/${date.year} '
        '$day/$month/${date.year}';
  }

  String _eventStartTime(Map<String, dynamic> event) {
    return _readTime(event['startTime'] ?? event['startAt'] ?? event['start']);
  }

  String _pointsLabel(Map<String, dynamic> event) {
    final points = _number(event['pointsPerSignature']);
    if (points == null) {
      return 'Not provided';
    }
    return _cleanNumber(points);
  }

  String _radiusLabel(Map<String, dynamic> event) {
    final radius = _number(event['radiusMeters']);
    if (radius == null) {
      return 'Not provided';
    }
    if (radius >= 1000) {
      return '${(radius / 1000).toStringAsFixed(2)} km';
    }
    return '${radius.round()} m';
  }

  DateTime? _readDate(Object? value) {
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

  double? _number(Object? value) {
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse(value?.toString() ?? '');
  }

  String _cleanNumber(double value) {
    if (value == value.roundToDouble()) {
      return value.round().toString();
    }
    return value.toStringAsFixed(1);
  }

  String _readTime(Object? value) {
    final date = _readDate(value);
    if (date != null) {
      return _formatTime(date);
    }
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Not provided' : result;
  }

  String _formatDate(DateTime date) {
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
    return '${months[date.month - 1]} '
        '${date.day}, ${date.year}';
  }

  String _shortMonth(int month) {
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
    return months[month - 1];
  }

  String _formatTime(DateTime date) {
    final hour = date.hour == 0
        ? 12
        : date.hour > 12
        ? date.hour - 12
        : date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  Color _statusColor(String status) {
    switch (status.trim().toLowerCase()) {
      case 'ongoing':
        return _green;
      case 'upcoming':
        return AtlasColors.blue;
      case 'closed':
      case 'ended':
        return AtlasColors.muted;
      case 'cancelled':
      case 'canceled':
        return _red;
      default:
        return _primary;
    }
  }

  IconData _statusIcon(String status) {
    switch (status.trim().toLowerCase()) {
      case 'ongoing':
        return AtlasIcons.play_circle_outline_rounded;
      case 'upcoming':
        return AtlasIcons.upcoming_outlined;
      case 'closed':
      case 'ended':
        return AtlasIcons.event_available_outlined;
      case 'cancelled':
      case 'canceled':
        return AtlasIcons.event_busy_outlined;
      default:
        return AtlasIcons.event_note_rounded;
    }
  }

  void _openEventDetails(Map<String, dynamic> event) {
    FocusScope.of(context).unfocus();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final status = _eventStatus(event);
        final statusColor = _statusColor(status);
        return DraggableScrollableSheet(
          initialChildSize: 0.82,
          minChildSize: 0.55,
          maxChildSize: 0.94,
          expand: false,
          builder: (context, scrollController) {
            return Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
              ),
              child: Column(
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 42,
                    height: 5,
                    decoration: BoxDecoration(
                      color: AtlasColors.border,
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(20, 17, 20, 30),
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 50,
                              height: 50,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: AtlasColors.fill(statusColor),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: AtlasIcon(
                                _statusIcon(status),
                                color: statusColor,
                                size: 26,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _eventName(event),
                                    style: AtlasText.outfit(
                                      color: _primary,
                                      fontSize: 21,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  _buildStatusBadge(status, statusColor),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Close',
                              onPressed: () {
                                Navigator.pop(sheetContext);
                              },
                              style: IconButton.styleFrom(
                                foregroundColor: _primary,
                                backgroundColor: AtlasColors.greyFill,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              icon: const AtlasIcon(AtlasIcons.close_rounded),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        _buildDescriptionSection(event),
                        const SizedBox(height: 15),
                        _buildDetailSection(event),
                        const SizedBox(height: 18),
                        _buildPhaseNotice(event),
                        const SizedBox(height: 18),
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
  }

  @override
  Widget build(BuildContext context) {
    final bottomSafeArea = MediaQuery.paddingOf(context).bottom;
    return ColoredBox(
      color: Colors.transparent,
      child: StreamBuilder<AtlasEventPage>(
        stream: _eventsFor(_selectedFilter),
        builder: (context, snapshot) {
          final events = _readEvents(snapshot);
          final filteredEvents = events.where(_matchesSearch).toList();
          final searching = _searchQuery.trim().isNotEmpty;
          final totalResults = searching
              ? filteredEvents.length
              : snapshot.data?.total ?? 0;
          final totalPages = math.max(
            1,
            (totalResults / _eventsPerPage).ceil(),
          );
          final effectivePage = math.min(_currentPage, totalPages - 1);
          final startIndex = searching ? effectivePage * _eventsPerPage : 0;
          final endIndex = math.min(
            startIndex + _eventsPerPage,
            filteredEvents.length,
          );
          final visibleEvents = filteredEvents.isEmpty
              ? <Map<String, dynamic>>[]
              : filteredEvents.sublist(startIndex, endIndex);
          if (effectivePage != _currentPage) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) {
                return;
              }
              setState(() {
                _currentPage = effectivePage;
              });
            });
          }
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              FocusScope.of(context).unfocus();
            },
            child: RefreshIndicator(
              color: _primary,
              onRefresh: _refreshEvents,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      12,
                      14,
                      bottomSafeArea + 34,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: _buildMainContainer(
                            snapshot: snapshot,
                            allEvents: events,
                            totalResults: totalResults,
                            filteredEvents: filteredEvents,
                            visibleEvents: visibleEvents,
                            effectivePage: effectivePage,
                            totalPages: totalPages,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildMainContainer({
    required AsyncSnapshot<AtlasEventPage> snapshot,
    required List<Map<String, dynamic>> allEvents,
    required int totalResults,
    required List<Map<String, dynamic>> filteredEvents,
    required List<Map<String, dynamic>> visibleEvents,
    required int effectivePage,
    required int totalPages,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 23),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'EVENTS',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${snapshot.data?.total ?? 0} ${_filterLabel(_selectedFilter).toLowerCase()} '
            'events available. Select an event to view its details.',
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1, thickness: 1, color: AtlasColors.border),
          const SizedBox(height: 20),
          _buildSearchField(),
          const SizedBox(height: 14),
          _buildFilterTabs(),
          const SizedBox(height: 18),
          if (snapshot.connectionState == ConnectionState.waiting)
            _buildLoadingState()
          else if (snapshot.hasError)
            _buildErrorState(snapshot.error)
          else if (visibleEvents.isEmpty)
            _buildEmptyState()
          else ...[
            _buildResultsInformation(totalResults, effectivePage),
            const SizedBox(height: 12),
            ...visibleEvents.map(_buildEventCard),
            const SizedBox(height: 8),
            _buildPagination(
              effectivePage: effectivePage,
              totalPages: totalPages,
              totalResults: totalResults,
            ),
          ],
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
        children: [
          Expanded(
            child: _buildFilterChip(filter: _EventFilter.all, label: 'All'),
          ),
          Expanded(
            child: _buildFilterChip(
              filter: _EventFilter.ongoing,
              label: 'Ongoing',
            ),
          ),
          Expanded(
            child: _buildFilterChip(
              filter: _EventFilter.upcoming,
              label: 'Upcoming',
            ),
          ),
          Expanded(
            child: _buildFilterChip(
              filter: _EventFilter.closed,
              label: 'Closed',
            ),
          ),
        ],
      ),
    );
  }

  String _filterLabel(_EventFilter filter) {
    switch (filter) {
      case _EventFilter.all:
        return 'All';
      case _EventFilter.ongoing:
        return 'Ongoing';
      case _EventFilter.upcoming:
        return 'Upcoming';
      case _EventFilter.closed:
        return 'Closed';
    }
  }

  Widget _buildFilterChip({
    required _EventFilter filter,
    required String label,
  }) {
    final selected = filter == _selectedFilter;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        onTap: () {
          _selectFilter(filter);
        },
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: selected ? _primary : _muted,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultsInformation(int resultCount, int effectivePage) {
    final firstResult = effectivePage * _eventsPerPage + 1;
    final finalResult = math.min(firstResult + _eventsPerPage - 1, resultCount);
    return Row(
      children: [
        const AtlasIcon(
          AtlasIcons.event_note_outlined,
          color: _primary,
          size: 16,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Showing $firstResult–$finalResult '
            'of $resultCount events',
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 9.5),
          ),
        ),
      ],
    );
  }

  Widget _buildEventActions(Map<String, dynamic> event) {
    final eventId = (event['_documentId'] ?? event['eventId'] ?? '').toString();
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _uid.isEmpty
          ? const Stream.empty()
          : AtlasStudentRecords.cachedSnapshots(_firestore, _uid),
      builder: (context, profileSnapshot) {
        final sid =
            profileSnapshot.data
                ?.data()?['studentId']
                ?.toString()
                .trim()
                .toUpperCase() ??
            '';
        return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
          stream: sid.isEmpty || eventId.isEmpty
              ? const Stream.empty()
              : _firestore
                    .collection('events')
                    .doc(eventId)
                    .collection('attendance')
                    .doc(sid)
                    .atlasSnapshots(),
          builder: (context, attendanceSnapshot) =>
              StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                stream: _uid.isEmpty || eventId.isEmpty
                    ? const Stream.empty()
                    : _firestore
                          .collection('excuseLetters')
                          .doc('${eventId}_$_uid')
                          .atlasSnapshots(),
                builder: (context, excuseSnapshot) {
                  final attendanceLoading =
                      sid.isEmpty ||
                      eventId.isEmpty ||
                      profileSnapshot.hasError ||
                      attendanceSnapshot.hasError ||
                      !attendanceSnapshot.hasData;
                  final excuseLoading =
                      _uid.isEmpty ||
                      eventId.isEmpty ||
                      excuseSnapshot.hasError ||
                      !excuseSnapshot.hasData;
                  final excuse = excuseSnapshot.data;
                  return _StudentEventButtons(
                    attendance:
                        attendanceSnapshot.data?.data() ?? <String, dynamic>{},
                    attendanceLoading: attendanceLoading,
                    excuseLoading: excuseLoading,
                    excuseSubmitted:
                        (excuse?.exists ?? false) &&
                        excuse?.data()?['status'] != 'rejected',
                    ongoing: _eventStatus(event) == 'ongoing',
                    phase: event['attendancePhase']?.toString() ?? '',
                    onAttendanceAction: (action) => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CheckLocationPage(
                          eventId: eventId,
                          attendanceAction: action,
                        ),
                      ),
                    ),
                    onAlreadyRecorded: (message) =>
                        _showExcuseError(context, message),
                    onSubmitExcuse: () =>
                        _openExcuseSubmission(context, eventId),
                  );
                },
              ),
        );
      },
    );
  }

  Widget _buildEventCard(Map<String, dynamic> event) {
    final eventName = _eventName(event);
    final date = _eventDateLabel(event);
    final status = _eventStatus(event);
    final startTime = _eventStartTime(event);
    final statusColor = _statusColor(status);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openEventDetails(event),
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
                eventCode: event['eventCode']?.toString() ?? '',
                name: eventName,
                date: date,
                time: startTime,
                color: statusColor,
                badge: _buildStatusBadge(status, statusColor),
              ),
              const SizedBox(height: 12),
              const Divider(height: 1, color: AtlasColors.border),
              const SizedBox(height: 12),
              _buildEventActions(event),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String status, Color statusColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: AtlasColors.fill(statusColor),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        status.toUpperCase(),
        style: AtlasText.outfit(
          color: AtlasColors.ink(statusColor),
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _buildDescriptionSection(Map<String, dynamic> event) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: AtlasColors.background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const AtlasIcon(
                AtlasIcons.description_outlined,
                color: AtlasColors.blue,
                size: 19,
              ),
              const SizedBox(width: 8),
              Text(
                'Description',
                style: AtlasText.outfit(
                  color: _primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Text(
            _eventDescription(event),
            style: AtlasText.poppins(
              color: AtlasColors.greyInk,
              fontSize: 11,
              height: 1.55,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailSection(Map<String, dynamic> event) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: AtlasColors.background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          _detailRow(
            icon: AtlasIcons.event_outlined,
            label: 'Event ID',
            value: event['eventCode']?.toString() ?? 'Not assigned',
            color: _primary,
          ),
          if (event['status'] == 'closed' && event['noSignOut'] == true)
            _detailRow(
              icon: AtlasIcons.logout_rounded,
              label: 'Sign-out',
              value: 'Not required',
              color: _primary,
            ),
          _detailRow(
            icon: AtlasIcons.calendar_today_outlined,
            label: 'Date',
            value: _eventDateLabel(event),
            color: AtlasColors.blue,
          ),
          _detailRow(
            icon: AtlasIcons.schedule_rounded,
            label: 'Start time',
            value: _eventStartTime(event),
            color: _orange,
          ),
          _detailRow(
            icon: AtlasIcons.location_on_outlined,
            label: 'Location',
            value: _eventLocation(event),
            color: AtlasColors.purple,
          ),
          _detailRow(
            icon: AtlasIcons.radar_rounded,
            label: 'Radius',
            value: _radiusLabel(event),
            color: AtlasColors.green,
          ),
          _detailRow(
            icon: AtlasIcons.stars_outlined,
            label: 'Points per signature',
            value: _pointsLabel(event),
            color: AtlasColors.amber,
            showDivider: false,
          ),
        ],
      ),
    );
  }

  Widget _detailRow({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
    bool showDivider = true,
  }) {
    return Column(
      children: [
        Row(
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AtlasColors.fill(color),
                borderRadius: BorderRadius.circular(12),
              ),
              child: AtlasIcon(icon, color: color, size: 19),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: AtlasText.poppins(color: _muted, fontSize: 9.5),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    style: AtlasText.poppins(
                      color: AtlasColors.text,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (showDivider)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, color: AtlasColors.border),
          ),
      ],
    );
  }

  Widget _buildPhaseNotice(Map<String, dynamic> event) {
    const color = AtlasColors.muted;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AtlasIcon(
            AtlasIcons.info_outline_rounded,
            color: color,
            size: 21,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _attendancePhaseLabel(event),
              style: AtlasText.poppins(
                color: AtlasColors.ink(color),
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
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
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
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
            'Loading events…',
            style: AtlasText.poppins(color: _muted, fontSize: 12),
          ),
        ],
      ),
    ),
  );
  Widget _buildErrorState(Object? error) => _AtlasMessageDialog(
    icon: AtlasIcons.error_outline_rounded,
    color: _red,
    title: 'Unable to load events',
    message: 'Check your connection and Firestore permissions, then try again.',
    primaryLabel: 'RETRY',
    onPrimary: () => unawaited(_refreshEvents()),
  );

  Widget _buildEmptyState() {
    final searching = _searchQuery.trim().isNotEmpty;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 35),
      decoration: BoxDecoration(
        color: AtlasColors.background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Container(
            width: 60,
            height: 60,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _focusBlue.withValues(alpha: 0.20),
              borderRadius: BorderRadius.circular(16),
            ),
            child: AtlasIcon(
              searching
                  ? AtlasIcons.event_busy_outlined
                  : AtlasIcons.calendar_month_outlined,
              color: _primary,
              size: 32,
            ),
          ),
          const SizedBox(height: 13),
          Text(
            searching ? 'No matching events' : 'No events available',
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: AtlasColors.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            searching
                ? 'Try searching with another event name, location, or date.'
                : 'There are no events available in the selected category.',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 11.5,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openExcuseSubmission(
    BuildContext context,
    String eventId,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_uid.isEmpty) {
        _showExcuseError(context, 'Your session has expired. Log in again.');
        return;
      }
      final navigator = Navigator.of(context);
      final loadingRoute = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: _AtlasMessageDialog(
            icon: AtlasIcons.hourglass_top_rounded,
            color: AtlasColors.primary,
            title: 'Please wait',
            message: 'ATLAS is checking your excuse-letter eligibility.',
            showProgress: true,
          ),
        ),
      );
      unawaited(navigator.push(loadingRoute));
      String? failure;
      try {
        final student = await AtlasOperation.wait(
          (await AtlasStudentRecords.reference(
            _firestore,
            _uid,
          )).get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final studentId =
            student.data()?['studentId']?.toString().trim().toUpperCase() ?? '';
        if (studentId.isEmpty) {
          throw StateError('Student ID unavailable.');
        }
        final keys = {studentId, _uid};
        final records = await AtlasOperation.wait(
          Future.wait(
            keys.map(
              (key) => _firestore
                  .collection('events')
                  .doc(eventId)
                  .collection('attendance')
                  .doc(key)
                  .get(const GetOptions(source: Source.server)),
            ),
          ),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (records.any((record) => _hasRecordedSignIn(record.data() ?? {}))) {
          failure = 'You have already signed in. Excuse submission is unavailable for this event.';
        } else {
          final letter = await AtlasOperation.wait(
            _firestore
                .collection('excuseLetters')
                .doc('${eventId}_$_uid')
                .get(const GetOptions(source: Source.server)),
            atlasAttempt,
          );
          atlasAttempt?.check();
          if (letter.exists && letter.data()?['status'] != 'rejected') {
            failure = 'You already submitted an excuse letter for this event.';
          }
        }
      } on FirebaseException catch (error) {
        failure = error.code == 'permission-denied'
            ? 'Firestore access rules prevented the eligibility check. '
                  'An administrator needs to update the attendance and '
                  'excuse-letter rules for upcoming events.'
            : 'ATLAS could not check eligibility. Check your connection '
                  'and try again.';
      } catch (_) {
        failure = 'ATLAS could not check your excuse-letter eligibility.';
      } finally {
        if (navigator.mounted && loadingRoute.isActive) {
          navigator.removeRoute(loadingRoute);
        }
      }
      if (!context.mounted) {
        return;
      }
      if (failure != null) {
        _showExcuseError(context, failure);
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.help_outline_rounded,
          color: AtlasColors.primary,
          title: 'Submit an excuse letter?',
          message: 'Continue to the excuse-letter form for this event?',
          primaryLabel: 'CONTINUE',
          secondaryLabel: 'CANCEL',
          onPrimary: () => Navigator.pop(dialogContext, true),
          onSecondary: () => Navigator.pop(dialogContext, false),
        ),
      );
      atlasAttempt?.check();
      if (confirmed != true || !context.mounted) {
        return;
      }
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => SubmitExcuseLetterPage(eventId: eventId),
        ),
      );
      atlasAttempt?.check();
    });
  }

  void _showExcuseError(BuildContext context, String message) {
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.error_outline_rounded,
          color: AtlasColors.red,
          title: 'Unable to continue',
          message: message,
          primaryLabel: 'OK',
          primaryColor: AtlasColors.red,
          onPrimary: () => Navigator.pop(dialogContext),
        ),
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

class _StudentEventButtons extends StatelessWidget {
  const _StudentEventButtons({
    required this.attendance,
    required this.attendanceLoading,
    required this.excuseLoading,
    required this.excuseSubmitted,
    required this.ongoing,
    required this.phase,
    required this.onAttendanceAction,
    required this.onAlreadyRecorded,
    required this.onSubmitExcuse,
  });
  final Map<String, dynamic> attendance;
  final bool attendanceLoading, excuseLoading, excuseSubmitted, ongoing;
  final String phase;
  final ValueChanged<String> onAttendanceAction, onAlreadyRecorded;
  final VoidCallback onSubmitExcuse;
  static const _primary = AtlasColors.primary;
  @override
  Widget build(BuildContext context) {
    final hasTimeIn = _hasRecordedSignIn(attendance);
    final hasTimeOut = attendance['timeOut'] is Timestamp;
    final action = _actionForPhase(
      phase: phase,
      attendanceLoading: attendanceLoading,
      hasTimeIn: hasTimeIn,
      hasTimeOut: hasTimeOut,
    );
    final signInUnavailable = excuseLoading || excuseSubmitted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ongoing) ...[
          SizedBox(
            width: double.infinity,
            height: 48,
            child: AtlasActionShell(
              child: FilledButton.icon(
                onPressed: signInUnavailable
                    ? null
                    : action.showRecordedError
                    ? () => onAlreadyRecorded(action.errorMessage)
                    : action.enabled
                    ? () => onAttendanceAction(action.action)
                    : null,
                style: FilledButton.styleFrom(
                  backgroundColor: action.showRecordedError
                      ? AtlasColors.disabled
                      : _primary,
                  foregroundColor: action.showRecordedError
                      ? AtlasColors.muted
                      : Colors.white,
                  disabledBackgroundColor: AtlasColors.disabled,
                  disabledForegroundColor: AtlasColors.muted,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: attendanceLoading
                    ? const SizedBox(
                        width: 17,
                        height: 17,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : AtlasIcon(action.icon, size: 18),
                label: Text(
                  signInUnavailable
                      ? (excuseLoading
                            ? 'CHECKING ELIGIBILITY...'
                            : 'EXCUSE LETTER SUBMITTED')
                      : action.label,
                  style: AtlasText.outfit(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 9),
        ],

        SizedBox(
          width: double.infinity,
          height: 48,
          child: OutlinedButton.icon(
            onPressed:
                attendanceLoading ||
                    hasTimeIn ||
                    hasTimeOut ||
                    excuseLoading ||
                    excuseSubmitted
                ? null
                : onSubmitExcuse,
            style: OutlinedButton.styleFrom(
              foregroundColor: _primary,
              side: const BorderSide(color: AtlasColors.lightBlue),
              backgroundColor: Colors.white,
              disabledForegroundColor: AtlasColors.muted,
              disabledBackgroundColor: AtlasColors.border,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: attendanceLoading || excuseLoading
                ? const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(
                      color: AtlasColors.muted,
                      strokeWidth: 2,
                    ),
                  )
                : AtlasIcon(
                    hasTimeIn
                        ? AtlasIcons.lock_outline_rounded
                        : excuseSubmitted
                        ? AtlasIcons.check_circle_outline_rounded
                        : AtlasIcons.description_outlined,
                    size: 18,
                  ),
            label: Text(
              attendanceLoading || excuseLoading
                  ? 'CHECKING ELIGIBILITY...'
                  : hasTimeIn
                  ? 'UNAVAILABLE AFTER SIGN-IN'
                  : excuseSubmitted
                  ? 'EXCUSE LETTER SUBMITTED'
                  : 'SUBMIT EXCUSE LETTER',
              style: AtlasText.outfit(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.35,
              ),
            ),
          ),
        ),
      ],
    );
  }

  _EventAttendanceAction _actionForPhase({
    required String phase,
    required bool attendanceLoading,
    required bool hasTimeIn,
    required bool hasTimeOut,
  }) {
    if (attendanceLoading) {
      return const _EventAttendanceAction(
        label: 'CHECKING ATTENDANCE...',
        icon: AtlasIcons.hourglass_top_rounded,
      );
    }
    if (phase == 'signInOpen') {
      if (hasTimeIn) {
        return const _EventAttendanceAction(
          label: 'ALREADY SIGNED IN',
          icon: AtlasIcons.check_circle_outline_rounded,
          showRecordedError: true,
          errorMessage: 'You have already signed in to this event.',
        );
      }
      return const _EventAttendanceAction(
        label: 'SIGN IN',
        icon: AtlasIcons.login_rounded,
        enabled: true,
        action: 'signIn',
      );
    }
    if (phase == 'signOutOpen') {
      if (hasTimeOut) {
        return const _EventAttendanceAction(
          label: 'ALREADY SIGNED OUT',
          icon: AtlasIcons.check_circle_outline_rounded,
          showRecordedError: true,
          errorMessage: 'You have already signed out of this event.',
        );
      }
      return const _EventAttendanceAction(
        label: 'SIGN OUT',
        icon: AtlasIcons.logout_rounded,
        enabled: true,
        action: 'signOut',
      );
    }
    if (phase == 'signInClosed') {
      return const _EventAttendanceAction(
        label: 'SIGN-IN IS CLOSED',
        icon: AtlasIcons.lock_clock_outlined,
      );
    }
    if (phase == 'closed' || phase == 'finalizing') {
      return const _EventAttendanceAction(
        label: 'EVENT CLOSED',
        icon: AtlasIcons.event_busy_outlined,
      );
    }
    return const _EventAttendanceAction(
      label: 'EVENT HAS NOT STARTED',
      icon: AtlasIcons.schedule_outlined,
    );
  }
}

class _EventAttendanceAction {
  const _EventAttendanceAction({
    required this.label,
    required this.icon,
    this.enabled = false,
    this.action = '',
    this.showRecordedError = false,
    this.errorMessage = '',
  });
  final String label;
  final IconData icon;
  final bool enabled;
  final String action;
  final bool showRecordedError;
  final String errorMessage;
}

bool _hasRecordedSignIn(Map<String, dynamic> attendance) {
  final value = attendance['timeIn'];
  if (value is Timestamp || value is DateTime) {
    return true;
  }
  if (value is String && DateTime.tryParse(value) != null) {
    return true;
  }
  final status = attendance['attendanceStatus']?.toString().toLowerCase();
  return status == 'present' || status == 'inonly';
}
