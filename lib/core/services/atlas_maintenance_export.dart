import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel_community/excel_community.dart' as xlsx;
import 'package:file_picker/file_picker.dart';

import 'atlas_service_points.dart';

/// Explicit export fields: biometric and authentication secrets are never exported.
class AtlasMaintenanceExport {
  AtlasMaintenanceExport({FirebaseFirestore? firestore})
    : _db = firestore ?? FirebaseFirestore.instance;
  final FirebaseFirestore _db;
  static const _studentFields = [
    'studentId',
    'firstName',
    'middleName',
    'lastName',
    'fullName',
    'yearLevel',
    'section',
    'program',
    'accountStatus',
    'registrationStatus',
    'isActive',
    'present',
    'absent',
    'inOnly',
    'outOnly',
    'excused',
    'servicingPoints',
  ];
  static const _eventFields = [
    'eventCode',
    'eventName',
    'description',
    'status',
    'date',
    'startTime',
    'endTime',
    'locationName',
    'latitude',
    'longitude',
    'radiusMeters',
    'pointsPerSignature',
    'noSignOut',
    'eventStartedAt',
    'timeOutStartedAt',
    'eventClosedAt',
    'attendancePhase',
    'present',
    'absent',
    'inOnly',
    'outOnly',
    'excused',
    'attendanceCount',
    'totalServicePoints',
  ];
  static const _logFields = [
    'performedBy',
    'performedByName',
    'performedByAdminId',
    'actorUid',
    'actorName',
    'action',
    'actionType',
    'createdAt',
  ];
  static String _text(Object? value) {
    if (value is Timestamp) {
      // All export times are explicitly Philippines time, independent of phone timezone.
      return '${value.toDate().toUtc().add(const Duration(hours: 8)).toIso8601String().replaceAll('T', ' ').replaceAll('Z', '')} PHT';
    }
    if (value is GeoPoint) {
      return '${value.latitude}, ${value.longitude}';
    }
    final result = value?.toString() ?? '';
    return result.length > 32700 ? result.substring(0, 32700) : result;
  }

  xlsx.CellValue _cell(Object? value) => value is num && value.isFinite
      ? xlsx.DoubleCellValue(value.toDouble())
      : xlsx.TextCellValue(_text(value));
  void _table(
    xlsx.Sheet sheet,
    List<String> headers,
    List<List<Object?>> rows,
  ) {
    sheet.appendRow(headers.map((h) => xlsx.TextCellValue(h)).toList());
    for (int col = 0; col < headers.length; col++) {
      sheet.setColumnWidth(col, headers[col] == 'action' ? 80 : 25);
      sheet
          .cell(xlsx.CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 0))
          .cellStyle = xlsx.CellStyle(
        bold: true,
        fontFamily: 'Calibri',
        fontColorHex: xlsx.ExcelColor.white,
        backgroundColorHex: xlsx.ExcelColor.fromHexString('#060E4D'),
        textWrapping: xlsx.TextWrapping.WrapText,
      );
    }
    sheet.setRowHeight(0, 35);
    for (final row in rows) {
      sheet.appendRow(row.map(_cell).toList());
    }
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _all(
    Query<Map<String, dynamic>> query,
  ) async {
    final result = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    DocumentSnapshot<Map<String, dynamic>>? cursor;
    while (true) {
      var page = query.orderBy(FieldPath.documentId).limit(250);
      if (cursor != null) {
        page = page.startAfterDocument(cursor);
      }
      final snapshot = await page.get(const GetOptions(source: Source.server));
      result.addAll(snapshot.docs);
      if (snapshot.docs.length < 250) {
        break;
      }
      cursor = snapshot.docs.last;
    }
    return result;
  }

  Future<bool> download(
    String type, {
    required void Function(String) onProgress,
  }) async {
    final book = xlsx.Excel.createExcel();
    final defaultSheet = book.getDefaultSheet();
    onProgress(
      'Reading ${type == 'servicing' ? 'student servicing totals' : type}…',
    );
    if (type == 'students' || type == 'servicing') {
      final students = await _all(_db.collection('students'));
      final fields = type == 'students'
          ? _studentFields
          : [
              'studentId',
              'firstName',
              'middleName',
              'lastName',
              'yearLevel',
              'section',
              'servicingPoints',
            ];
      _table(
        book[type == 'students' ? 'Students' : 'Servicing'],
        [...fields, 'Servicing time (1 point = 1 minute)'],
        students
            .map(
              (s) => <Object?>[
                for (final field in fields) s.data()[field],
                AtlasServicePoints.duration(s.data()['servicingPoints']),
              ],
            )
            .toList(),
      );
    } else if (type == 'logs') {
      final logs = await _all(_db.collection('audit_logs'));
      logs.sort(
        (a, b) => _text(
          b.data()['createdAt'],
        ).compareTo(_text(a.data()['createdAt'])),
      );
      _table(
        book['Activity logs'],
        _logFields,
        logs
            .map((d) => <Object?>[for (final f in _logFields) d.data()[f]])
            .toList(),
      );
    } else if (type == 'events') {
      final events = await _all(_db.collection('events'));
      final students = await _all(_db.collection('students'));
      final profiles = <String, Map<String, dynamic>>{};
      for (final s in students) {
        profiles[s.id] = s.data();
        profiles['${s.data()['studentId']}'] = s.data();
      }
      final overview = book['Events'];
      final eventRows = <List<Object?>>[];
      // Existing analytics convention: one attendance worksheet per event.
      for (int i = 0; i < events.length; i++) {
        final event = events[i];
        final data = event.data();
        onProgress('Reading event ${i + 1} of ${events.length}…');
        final records = await _all(event.reference.collection('attendance'));
        final totals = <String, num>{
          'absent': 0,
          'present': 0,
          'inOnly': 0,
          'outOnly': 0,
          'excused': 0,
          'attendanceCount': records.length,
          'totalServicePoints': 0,
        };
        for (final record in records) {
          final row = record.data();
          final status = '${row['attendanceStatus']}';
          if (totals.containsKey(status)) totals[status] = totals[status]! + 1;
          totals['totalServicePoints'] =
              totals['totalServicePoints']! +
              AtlasServicePoints.read(
                row['servicePoints'] ?? row['appliedServicePoints'],
              );
        }
        data.addAll(totals);
        eventRows.add([
          for (final field in _eventFields) data[field],
          AtlasServicePoints.duration(data['totalServicePoints']),
        ]);
        final rawName =
            '${data['eventCode'] ?? i + 1} ${data['eventName'] ?? 'Event'}'
                .replaceAll(RegExp(r'[\[\]:*?/\\]'), ' ')
                .trim();
        final name =
            '${i + 1} ${rawName.length > 24 ? rawName.substring(0, 24) : rawName}';
        final sheet = book[name];
        sheet.appendRow([
          xlsx.TextCellValue('ATLAS — ${data['eventName'] ?? 'Event'}'),
        ]);
        for (final field in _eventFields) {
          sheet.appendRow([xlsx.TextCellValue(field), _cell(data[field])]);
        }
        sheet.appendRow([xlsx.TextCellValue('ATTENDANCE RECORDS')]);
        sheet.appendRow(
          [
            'Student ID',
            'First name',
            'Last name',
            'Status',
            'Servicing points',
            'Servicing time',
            'Time in',
            'Time out',
          ].map((v) => xlsx.TextCellValue(v)).toList(),
        );
        for (final record in records) {
          final row = record.data();
          final profile =
              profiles['${row['uid']}'] ??
              profiles['${row['studentId']}'] ??
              <String, dynamic>{};
          sheet.appendRow(
            [
              row['studentId'] ?? record.id,
              row['firstName'] ?? profile['firstName'],
              row['lastName'] ?? profile['lastName'],
              row['attendanceStatus'],
              row['servicePoints'],
              AtlasServicePoints.duration(row['servicePoints']),
              row['timeIn'],
              row['timeOut'],
            ].map(_cell).toList(),
          );
        }
        for (int col = 0; col < 8; col++) {
          sheet.setColumnWidth(col, 27);
        }
        sheet
            .cell(xlsx.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0))
            .cellStyle = xlsx.CellStyle(
          bold: true,
          fontColorHex: xlsx.ExcelColor.white,
          backgroundColorHex: xlsx.ExcelColor.fromHexString('#060E4D'),
        );
      }
      _table(overview, [
        ..._eventFields,
        'Servicing time (1 point = 1 minute)',
      ], eventRows);
    } else {
      throw ArgumentError('Unsupported export');
    }
    if (defaultSheet != null && book.tables.length > 1) {
      book.delete(defaultSheet);
    }
    onProgress('Preparing Excel download…');
    final bytes = book.encode();
    if (bytes == null) {
      throw StateError('The Excel file could not be generated.');
    }
    final date = DateTime.now().toIso8601String().substring(0, 10);
    final saved = await FilePicker.saveFile(
      dialogTitle: 'Save ATLAS export',
      fileName: 'ATLAS_${type}_$date.xlsx',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
      bytes: Uint8List.fromList(bytes),
    );
    return saved != null;
  }
}
