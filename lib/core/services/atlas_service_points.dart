/// Service points remain numeric in Firestore. Duration is display-only.
class AtlasServicePoints {
  static num read(Object? value) {
    final number = value is num ? value : num.tryParse('$value');
    return number != null && number.isFinite && number >= 0 ? number : 0;
  }

  static num forStatus(String status, num perSignature, bool noSignOut) {
    if (status == 'present' || (noSignOut && status == 'inOnly')) {
      return 0;
    }
    if (status == 'excused') {
      return (noSignOut ? perSignature / 2 : perSignature).round();
    }
    if (status == 'inOnly' || status == 'outOnly' || noSignOut) {
      return perSignature;
    }
    return perSignature * 2;
  }

  static String number(Object? value) {
    final points = read(value);
    return points == points.roundToDouble()
        ? points.toInt().toString()
        : points.toString();
  }

  /// One point equals one minute; half a point is thirty seconds.
  static String duration(Object? value) {
    final totalSeconds = (read(value) * 60).round();
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final parts = <String>[
      if (hours > 0) '$hours ${hours == 1 ? "Hour" : "Hours"}',
      if (minutes > 0 || (hours == 0 && seconds == 0))
        '$minutes ${minutes == 1 ? "min" : "mins"}',
      if (seconds > 0) '$seconds secs',
    ];
    return parts.join(' ');
  }
}
