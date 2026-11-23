import 'dart:async';
import 'dart:io';
import 'package:geolocator/geolocator.dart';
import 'atlas_gps_policy.dart';
import 'atlas_operation.dart';

class AtlasGpsException implements Exception {
  const AtlasGpsException(this.message, {this.mocked = false});
  final String message;
  final bool mocked;
  @override
  String toString() => message;
}

/// One new foreground reading per call. Callers decide whether to retry.
class AtlasGpsAcquisition {
  static Future<Position> acquire({
    AtlasAttempt? attempt,
    bool Function(Position)? isInside,
    void Function(String)? onProgress,
    bool offline = false,
    bool useFallbackProvider = false,
  }) async {
    attempt?.check();
    final started = DateTime.now();
    final done = Completer<Position>();
    StreamSubscription<Position>? subscription;
    Timer? timer;
    void fail(Object error, [StackTrace? stack]) {
      if (!done.isCompleted) {
        done.completeError(error, stack);
      }
    }

    try {
      final LocationSettings settings = Platform.isAndroid
          ? AndroidSettings(
              forceLocationManager: useFallbackProvider,
              accuracy: LocationAccuracy.high,
              distanceFilter: 0,
              intervalDuration: const Duration(seconds: 1),
            )
          : const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 0,
            );
      onProgress?.call('Getting a fresh GPS reading…');
      timer = Timer(
        const Duration(seconds: 20),
        () => fail(
          const AtlasGpsException(
            'No fresh GPS reading arrived. Move to an open area and retry.',
          ),
        ),
      );
      subscription = Geolocator.getPositionStream(locationSettings: settings)
          .listen(
            (p) {
              if (done.isCompleted) {
                return;
              }
              if (p.isMocked) {
                fail(
                  const AtlasGpsException(
                    'Mock location detected. Turn off fake-GPS apps and retry.',
                    mocked: true,
                  ),
                );
                return;
              }
              if (p.timestamp.isBefore(started) ||
                  p.timestamp.isAfter(DateTime.now())) {
                return;
              }
              final issue = AtlasGpsPolicy.rejection(
                latitude: p.latitude,
                longitude: p.longitude,
                accuracy: p.accuracy,
                timestamp: p.timestamp,
                mocked: p.isMocked,
                maximumAcceptedAccuracyMeters: offline
                    ? AtlasGpsPolicy.offlineMaximumAccuracyMeters
                    : null,
              );
              if (issue != null) {
                fail(AtlasGpsException(issue));
              } else if (isInside != null && !isInside(p)) {
                fail(
                  const AtlasGpsException('You are outside the event area.'),
                );
              } else {
                done.complete(p);
              }
            },
            onError: (Object e, StackTrace s) => fail(e, s),
            onDone: () =>
                fail(const AtlasGpsException('GPS stopped. Please retry.')),
          );
      return await AtlasOperation.wait(done.future, attempt);
    } finally {
      timer?.cancel();
      await subscription?.cancel();
    }
  }
}
