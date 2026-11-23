import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';

import '../../../../../../core/services/atlas_firestore_cache.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'add_students_page.dart';
import 'admin_student_details.dart';
import '../../../widgets/admin_page_shell.dart';

enum _StudentDirectoryTab { all, registered, eligible }

class AdminStudentsPage extends StatefulWidget {
  const AdminStudentsPage({super.key});
  @override
  State<AdminStudentsPage> createState() => _AdminStudentsPageState();
}

class _AdminStudentsPageState extends State<AdminStudentsPage> {
  static const Color _primary = AtlasColors.primary;
  static const Color _focusBlue = AtlasColors.lightBlue;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final Map<String, Stream<QuerySnapshot<Map<String, dynamic>>>>
  _directoryStreams = {};
  Stream<QuerySnapshot<Map<String, dynamic>>> _directoryStream(
    String collection,
  ) => _directoryStreams.putIfAbsent(
    collection,
    () => _firestore.collection(collection).atlasSnapshots(),
  );
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  _StudentDirectoryTab _selectedTab = _StudentDirectoryTab.all;
  int? _selectedYear;
  String? _selectedSection;
  String _searchQuery = '';
  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _searchFocusNode.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _selectTab(_StudentDirectoryTab tab) {
    if (_selectedTab == tab) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedTab = tab;
      _selectedYear = null;
      _selectedSection = null;
    });
    _scrollToTop();
  }

  void _goToRoot() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedYear = null;
      _selectedSection = null;
    });
  }

  void _goToYear() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedSection = null;
    });
  }

  void _selectYear(int year) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedYear = year;
      _selectedSection = null;
    });
  }

  void _selectSection(String section) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedSection = section;
    });
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
    });
    _searchFocusNode.requestFocus();
  }

  void _scrollToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) {
        return;
      }
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _openAddStudentPage() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      FocusManager.instance.primaryFocus?.unfocus();
      await Navigator.of(context).push<int>(
        MaterialPageRoute<int>(builder: (_) => const AddStudentsPage()),
      );
      atlasAttempt?.check();
    });
  }

  void _openStudentDetails(Map<String, dynamic> student) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AdminStudentDetailsPage(student: student),
      ),
    );
  }

  int? _readYearLevel(Map<String, dynamic> data) {
    final value = data['yearLevel'] ?? data['year_level'];
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '');
  }

  String _readSection(Map<String, dynamic> data) {
    final value = data['section']?.toString().trim() ?? '';
    return value.isEmpty ? 'Unassigned' : value;
  }

  String _readStudentId(Map<String, dynamic> data) {
    return data['studentId']?.toString().trim() ??
        data['student_id']?.toString().trim() ??
        data['_documentId']?.toString().trim() ??
        '';
  }

  String _readFullName(Map<String, dynamic> data) {
    final firstName =
        data['firstName']?.toString().trim() ??
        data['first_name']?.toString().trim() ??
        '';
    final middleName =
        data['middleName']?.toString().trim() ??
        data['middle_name']?.toString().trim() ??
        '';
    final lastName =
        data['lastName']?.toString().trim() ??
        data['last_name']?.toString().trim() ??
        '';
    final fullName = <String>[
      firstName,
      middleName,
      lastName,
    ].where((value) => value.isNotEmpty).join(' ');
    if (fullName.isNotEmpty) {
      return fullName;
    }
    return data['displayName']?.toString().trim() ?? '';
  }

  bool _matchesSearch(Map<String, dynamic> student) {
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) {
      return true;
    }
    final studentId = _readStudentId(student).toLowerCase();
    final fullName = _readFullName(student).toLowerCase();
    final section = _readSection(student).toLowerCase();
    final year = _readYearLevel(student)?.toString() ?? '';
    return studentId.contains(query) ||
        fullName.contains(query) ||
        section.contains(query) ||
        year.contains(query);
  }

  String _yearLabel(int year) {
    switch (year) {
      case 1:
        return '1st Year';
      case 2:
        return '2nd Year';
      case 3:
        return '3rd Year';
      case 4:
        return '4th Year';
      default:
        return 'Year $year';
    }
  }

  List<Map<String, dynamic>> _readDocuments(
    AsyncSnapshot<QuerySnapshot<Map<String, dynamic>>> snapshot,
  ) {
    if (!snapshot.hasData) {
      return <Map<String, dynamic>>[];
    }
    final documents = snapshot.data!.docs
        .where((document) => document.data()['trashed'] != true)
        .where(
          (document) =>
              _selectedTab == _StudentDirectoryTab.all ||
              (_selectedTab == _StudentDirectoryTab.registered
                  ? AtlasStudentRecords.registered(document.data())
                  : !AtlasStudentRecords.registered(document.data())),
        )
        .map((document) {
          return <String, dynamic>{
            ...document.data(),
            '_documentId': document.id,
          };
        })
        .toList();
    documents.sort((first, second) {
      final firstName = _readFullName(first).toLowerCase();
      final secondName = _readFullName(second).toLowerCase();
      if (firstName.isNotEmpty || secondName.isNotEmpty) {
        final comparison = firstName.compareTo(secondName);
        if (comparison != 0) {
          return comparison;
        }
      }
      return _readStudentId(first).compareTo(_readStudentId(second));
    });
    return documents;
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'STUDENTS',
      currentPage: AdminPrimaryPage.students,
      child: _buildPageContent(context),
    );
  }

  Widget _buildPageContent(BuildContext context) {
    const collectionName = 'students';
    final stableMediaQuery = MediaQuery.of(
      context,
    ).copyWith(viewInsets: EdgeInsets.zero);
    return MediaQuery(
      data: stableMediaQuery,
      child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _directoryStream(collectionName),
        builder: (context, snapshot) {
          final documents = _readDocuments(snapshot);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              FocusManager.instance.primaryFocus?.unfocus();
            },
            child: _buildSmoothFadingScrollArea(
              collectionName: collectionName,
              snapshot: snapshot,
              documents: documents,
            ),
          );
        },
      ),
    );
  }

  Widget _buildSmoothFadingScrollArea({
    required String collectionName,
    required AsyncSnapshot<QuerySnapshot<Map<String, dynamic>>> snapshot,
    required List<Map<String, dynamic>> documents,
  }) {
    return RefreshIndicator(
      color: _primary,
      onRefresh: () async {
        await _firestore
            .collection(collectionName)
            .limit(1)
            .get(const GetOptions(source: Source.server));
      },
      child: CustomScrollView(
        controller: _scrollController,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: const AlwaysScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
            sliver: SliverToBoxAdapter(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: _buildMainContainer(
                    snapshot: snapshot,
                    documents: documents,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMainContainer({
    required AsyncSnapshot<QuerySnapshot<Map<String, dynamic>>> snapshot,
    required List<Map<String, dynamic>> documents,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 23, 22, 30),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildPageHeading(),
          const SizedBox(height: 17),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Divider(height: 1, thickness: 1, color: AtlasColors.border),
          ),
          const SizedBox(height: 25),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: _buildSearchField()),
              const SizedBox(width: 8),
              _addStudentAction(),
            ],
          ),
          const SizedBox(height: 17),
          _buildDirectoryTabs(),
          const SizedBox(height: 10),
          _registrationProgress(),
          const SizedBox(height: 20),
          if (_selectedYear != null) ...[
            _buildBreadcrumb(),
            const SizedBox(height: 18),
          ],
          if (snapshot.connectionState == ConnectionState.waiting)
            _buildLoadingState()
          else if (snapshot.hasError)
            _buildErrorState()
          else if (_selectedTab == _StudentDirectoryTab.eligible)
            _buildEligibleStudents(documents)
          else
            _buildRegisteredDirectory(documents),
        ],
      ),
    );
  }

  Widget _buildPageHeading() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'STUDENTS',
                style: AtlasText.outfit(
                  color: _primary,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.05,
                ),
              ),
            ),
          ],
        ),
        Text(
          'Browse all students, including those who have not registered.',
          style: AtlasText.poppins(
            color: AtlasColors.muted,
            fontSize: 11.5,
            height: 1.45,
          ),
        ),
      ],
    );
  }

  Widget _addStudentAction() => Tooltip(
    message: 'Add student',
    child: Container(
      width: 40,
      height: 40,
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [AtlasShadows.accent(_primary)],
      ),
      child: Material(
        color: _primary,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openAddStudentPage,
          child: const Center(
            child: AtlasIcon(
              AtlasIcons.person_add_alt_1_rounded,
              color: Colors.white,
              size: 20,
            ),
          ),
        ),
      ),
    ),
  );
  Widget _buildSearchField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'SEARCH STUDENTS',
          style: AtlasText.outfit(
            color: AtlasColors.text,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.65,
          ),
        ),
        const SizedBox(height: 7),
        AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            boxShadow: [AtlasShadows.focus],
          ),
          child: AtlasFieldShell(
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocusNode,
              textInputAction: TextInputAction.search,
              autocorrect: false,
              onChanged: (value) {
                setState(() {
                  _searchQuery = value;
                });
              },
              style: AtlasText.poppins(
                color: AtlasColors.text,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                hintText: _selectedTab == _StudentDirectoryTab.registered
                    ? 'Search Student ID or name'
                    : 'Search eligible Student ID or name',
                hintStyle: AtlasText.poppins(
                  color: AtlasColors.muted,
                  fontSize: 12.5,
                ),
                prefixIcon: const AtlasIcon(
                  AtlasIcons.search_rounded,
                  color: _primary,
                  size: 19,
                ),
                suffixIcon: _searchQuery.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: _clearSearch,
                        icon: const AtlasIcon(
                          AtlasIcons.close_rounded,
                          color: AtlasColors.muted,
                          size: 18,
                        ),
                      ),
                filled: true,
                fillColor: Colors.white,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AtlasColors.lightBlue),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(
                    color: AtlasColors.lightBlue,
                    width: 1,
                  ),
                ),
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
        ),
      ],
    );
  }

  Widget
  _registrationProgress() => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
    stream: _directoryStream('eligible_students'),
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Text(
          'Registration progress unavailable.',
          style: AtlasText.poppins(color: AtlasColors.red, fontSize: 12),
        );
      }
      if (!snapshot.hasData) {
        return const LinearProgressIndicator();
      }
      final roster = snapshot.data!.docs
          .where((doc) => doc.data()['trashed'] != true)
          .toList();
      final registered = roster
          .where(
            (doc) =>
                (doc.data()['claimedBy']?.toString().trim() ?? '').isNotEmpty,
          )
          .length;
      return Text(
        '$registered out of ${roster.length} eligible students are registered.',
        style: AtlasText.poppins(color: _primary, fontSize: 12),
      );
    },
  );

  Widget _buildDirectoryTabs() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _focusBlue.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            child: _tabButton(
              label: 'All',
              selected: _selectedTab == _StudentDirectoryTab.all,
              onTap: () => _selectTab(_StudentDirectoryTab.all),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _tabButton(
              label: 'Registered',
              selected: _selectedTab == _StudentDirectoryTab.registered,
              onTap: () {
                _selectTab(_StudentDirectoryTab.registered);
              },
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _tabButton(
              label: 'Unregistered',
              selected: _selectedTab == _StudentDirectoryTab.eligible,
              onTap: () {
                _selectTab(_StudentDirectoryTab.eligible);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabButton({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            boxShadow: selected ? [AtlasShadows.focus] : const [],
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: selected ? _primary : AtlasColors.muted,
              fontSize: 10.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBreadcrumb() {
    final selectedYear = _selectedYear;
    if (selectedYear == null) {
      return const SizedBox.shrink();
    }
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      runSpacing: 4,
      children: [
        InkWell(
          onTap: _goToRoot,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _focusBlue.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const AtlasIcon(
              AtlasIcons.folder_open_rounded,
              color: _primary,
              size: 17,
            ),
          ),
        ),
        const SizedBox(width: 2),
        _breadcrumbItem(
          label: _yearLabel(selectedYear),
          active: _selectedSection == null,
          onTap: _goToYear,
        ),
        if (_selectedSection != null) ...[
          _breadcrumbArrow(),
          _breadcrumbItem(
            label: 'Section $_selectedSection',
            active: true,
            onTap: null,
          ),
        ],
      ],
    );
  }

  Widget _breadcrumbItem({
    required String label,
    required bool active,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
        child: Text(
          label,
          style: AtlasText.poppins(
            color: active ? _primary : AtlasColors.muted,
            fontSize: 12,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _breadcrumbArrow() {
    return const AtlasIcon(
      AtlasIcons.chevron_right_rounded,
      color: AtlasColors.muted,
      size: 17,
    );
  }

  Widget _buildRegisteredDirectory(List<Map<String, dynamic>> students) {
    if (_searchQuery.trim().isNotEmpty) {
      final results = students.where(_matchesSearch).toList();
      return _buildRegisteredSearchResults(results);
    }
    if (_selectedYear == null) {
      return _buildYearFolders(students);
    }
    if (_selectedSection == null) {
      return _buildSectionFolders(students);
    }
    return _buildStudentList(students);
  }

  Widget _buildRegisteredSearchResults(List<Map<String, dynamic>> students) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _directoryHeading(
          title: 'SEARCH RESULTS',
          subtitle:
              '${students.length} ${_selectedTab == _StudentDirectoryTab.eligible ? 'unregistered' : 'roster'} student'
              '${students.length == 1 ? '' : 's'} found',
        ),
        const SizedBox(height: 13),
        if (students.isEmpty)
          _buildEmptyState(
            icon: AtlasIcons.person_search_outlined,
            title: 'No students found',
            message: 'Try another Student ID or student name.',
          )
        else
          ...students.map(_directoryStudentTile),
      ],
    );
  }

  Widget _buildYearFolders(List<Map<String, dynamic>> students) {
    final years = students.map(_readYearLevel).whereType<int>().toSet().toList()
      ..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _directoryHeading(
          title: 'YEAR LEVELS',
          subtitle: 'Select a year level to view its sections.',
        ),
        const SizedBox(height: 13),
        if (years.isEmpty)
          _buildEmptyState(
            icon: AtlasIcons.folder_off_outlined,
            title: 'No students available',
            message: 'Students in this directory will appear here.',
          )
        else
          ...years.map((year) {
            final total = students.where((student) {
              return _readYearLevel(student) == year;
            }).length;
            return _buildFolderTile(
              title: _yearLabel(year),
              subtitle: '$total student${total == 1 ? '' : 's'}',
              icon: AtlasIcons.folder_outlined,
              onTap: () {
                _selectYear(year);
              },
            );
          }),
      ],
    );
  }

  Widget _buildSectionFolders(List<Map<String, dynamic>> students) {
    final selectedYear = _selectedYear;
    if (selectedYear == null) {
      return const SizedBox.shrink();
    }
    final studentsInYear = students.where((student) {
      return _readYearLevel(student) == selectedYear;
    }).toList();
    final sections = studentsInYear.map(_readSection).toSet().toList()
      ..sort(_compareSections);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _directoryHeading(
          title: 'SECTIONS',
          subtitle: 'Select a section from ${_yearLabel(selectedYear)}.',
        ),
        const SizedBox(height: 13),
        if (sections.isEmpty)
          _buildEmptyState(
            icon: AtlasIcons.folder_off_outlined,
            title: 'No sections found',
            message: 'There are no students in this year level.',
          )
        else
          ...sections.map((section) {
            final total = studentsInYear.where((student) {
              return _readSection(student) == section;
            }).length;
            return _buildFolderTile(
              title: 'Section $section',
              subtitle: '$total student${total == 1 ? '' : 's'}',
              icon: AtlasIcons.folder_open_outlined,
              onTap: () {
                _selectSection(section);
              },
            );
          }),
      ],
    );
  }

  int _compareSections(String first, String second) {
    final firstNumber = int.tryParse(first);
    final secondNumber = int.tryParse(second);
    if (firstNumber != null && secondNumber != null) {
      return firstNumber.compareTo(secondNumber);
    }
    if (firstNumber != null) {
      return -1;
    }
    if (secondNumber != null) {
      return 1;
    }
    return first.toLowerCase().compareTo(second.toLowerCase());
  }

  Widget _buildStudentList(List<Map<String, dynamic>> students) {
    final selectedYear = _selectedYear;
    final selectedSection = _selectedSection;
    if (selectedYear == null || selectedSection == null) {
      return const SizedBox.shrink();
    }
    final filteredStudents = students.where((student) {
      return _readYearLevel(student) == selectedYear &&
          _readSection(student) == selectedSection;
    }).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _directoryHeading(
          title: 'STUDENT LIST',
          subtitle:
              '${filteredStudents.length} student'
              '${filteredStudents.length == 1 ? '' : 's'} in '
              '${_yearLabel(selectedYear)}, Section $selectedSection',
        ),
        const SizedBox(height: 13),
        if (filteredStudents.isEmpty)
          _buildEmptyState(
            icon: AtlasIcons.people_outline_rounded,
            title: 'No students found',
            message: 'There are no students in this section.',
          )
        else
          ...filteredStudents.map(_directoryStudentTile),
      ],
    );
  }

  Widget _buildEligibleStudents(List<Map<String, dynamic>> students) {
    return _buildRegisteredDirectory(students);
  }

  Widget _directoryStudentTile(Map<String, dynamic> student) {
    return _selectedTab == _StudentDirectoryTab.eligible
        ? _buildStudentTile(student)
        : _buildStudentTile(student);
  }

  Widget _directoryHeading({required String title, required String subtitle}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AtlasText.outfit(
            color: _primary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.65,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: AtlasText.poppins(
            color: AtlasColors.muted,
            fontSize: 12,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  BoxDecoration _cardDecoration() => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(12),
    boxShadow: [AtlasShadows.accent(_primary)],
  );

  Widget _buildFolderTile({
    required String title,
    required String subtitle,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 11),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: _cardDecoration(),
            child: Row(
              children: [
                _tileIcon(icon),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AtlasText.outfit(
                          color: AtlasColors.text,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: AtlasText.poppins(
                          color: AtlasColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const AtlasIcon(
                  AtlasIcons.chevron_right_rounded,
                  color: _primary,
                  size: 21,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStudentTile(Map<String, dynamic> student) {
    final fullName = _readFullName(student);
    final studentId = _readStudentId(student);
    final year = _readYearLevel(student);
    final section = _readSection(student);
    return Padding(
      padding: const EdgeInsets.only(bottom: 11),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: () {
            _openStudentDetails(student);
          },
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 13),
            decoration: _cardDecoration(),
            child: Row(
              children: [
                _buildAvatar(fullName),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${fullName.isEmpty ? 'Unnamed Student' : fullName} • ${AtlasStudentRecords.registered(student) ? 'Registered' : 'Unregistered'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AtlasText.outfit(
                          color: AtlasColors.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        studentId.isEmpty ? 'No Student ID' : studentId,
                        style: AtlasText.poppins(
                          color: _primary,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${year == null ? 'Unassigned year' : _yearLabel(year)}'
                        ' • Section $section',
                        style: AtlasText.poppins(
                          color: AtlasColors.muted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const AtlasIcon(
                  AtlasIcons.chevron_right_rounded,
                  color: _primary,
                  size: 21,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tileIcon(IconData icon) {
    return Container(
      width: 43,
      height: 43,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _focusBlue.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(12),
      ),
      child: AtlasIcon(icon, color: _primary, size: 22),
    );
  }

  Widget _buildAvatar(String fullName) {
    final parts = fullName
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    String initials = '?';
    if (parts.length == 1) {
      initials = parts.first.substring(0, 1).toUpperCase();
    } else if (parts.length > 1) {
      initials =
          '${parts.first.substring(0, 1)}'
                  '${parts.last.substring(0, 1)}'
              .toUpperCase();
    }
    return Container(
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _focusBlue.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        initials,
        style: AtlasText.outfit(
          color: _primary,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildLoadingState() {
    return SizedBox(
      height: 230,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 58,
              height: 58,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _focusBlue.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(16),
              ),
              child: const SizedBox(
                width: 25,
                height: 25,
                child: CircularProgressIndicator(
                  color: _primary,
                  strokeWidth: 2.5,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Loading student records...',
              style: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    return _buildEmptyState(
      icon: AtlasIcons.error_outline_rounded,
      title: 'Unable to load students',
      message: 'Check your connection and Firestore permissions.',
    );
  }

  Widget _buildEmptyState({
    required IconData icon,
    required String title,
    required String message,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 30, 20, 30),
      decoration: BoxDecoration(
        color: _focusBlue.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          AtlasIcon(icon, color: _primary, size: 38),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: AtlasColors.text,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: AtlasColors.muted,
              fontSize: 12,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}
