/// File-table validation shared by CSV and Excel uploads. No network or writes.
class AtlasRosterUpdateParser {
  static List<Map<String, dynamic>> parse(List<List<Object?>> table) {
    String text(Object? value) => (value?.toString() ?? '').trim();
    final header = table.indexWhere(
      (row) => row.any((v) => text(v).isNotEmpty),
    );
    if (header < 0) {
      throw StateError('The file is empty.');
    }
    final names = table[header]
        .map(
          (v) => text(v)
              .replaceFirst('\uFEFF', '')
              .toLowerCase()
              .replaceAll(RegExp(r'[\s_]'), ''),
        )
        .toList();
    final usedNames = names.where((v) => v.isNotEmpty).toList();
    if (usedNames.toSet().length != usedNames.length) {
      throw StateError('Remove duplicate column headings.');
    }
    int column(List<String> aliases) => names.indexWhere(aliases.contains);
    final id = column(['studentno', 'studentid']);
    final year = column(['year', 'yearlevel']);
    final section = column(['section']);
    if (id < 0 || year < 0 || section < 0) {
      throw StateError(
        'Use the template columns: StudentNo, Year and Section.',
      );
    }
    final rows = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (var i = header + 1; i < table.length; i++) {
      final row = table[i];
      if (row.every((v) => text(v).isEmpty)) {
        continue;
      }
      String value(int index) => index < row.length ? text(row[index]) : '';
      final studentId = value(id).toUpperCase();
      final level = int.tryParse(value(year).replaceFirst(RegExp(r'\.0$'), ''));
      final group = value(section);
      if (!RegExp(r'^\d{2}-\d{5}$').hasMatch(studentId) ||
          level == null ||
          level < 1 ||
          level > 4 ||
          group.isEmpty ||
          group.length > 50) {
        throw StateError('Row ${i + 1}: check StudentNo, Year and Section.');
      }
      if (!seen.add(studentId)) {
        throw StateError('Row ${i + 1}: duplicate Student ID $studentId.');
      }
      rows.add({'studentId': studentId, 'yearLevel': level, 'section': group});
    }
    if (rows.isEmpty || rows.length > 2000) {
      throw StateError('Include 1–2,000 students in the file.');
    }
    return rows;
  }
}
