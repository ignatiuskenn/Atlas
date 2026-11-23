import 'dart:async';
import 'package:firebase_core/firebase_core.dart';

/// Shared short wording for user-facing failures. Never relabel permission errors
/// or a slow server as proof that the phone has lost its connection.
class AtlasUserMessage {
  static const network =
      'Weak or no internet connection. Make sure you are connected to the internet.';
  static String error(Object error) {
    final code = error is FirebaseException ? error.code : '';
    final text = error is FirebaseException
        ? error.message ?? ''
        : error is StateError
        ? error.message.toString()
        : error.toString();
    final lower = text.toLowerCase();
    if (lower.contains('maintenance')) {
      return 'App is under maintenance. Please try again later.';
    }
    if (code == 'network-request-failed' ||
        lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('client is offline') ||
        lower.contains('weak or no internet') ||
        lower.contains('no internet connection') ||
        lower.contains('check your connection')) {
      return network;
    }
    if (error is TimeoutException || code == 'deadline-exceeded') {
      return 'This is taking longer than expected. Check the result before retrying.';
    }
    if (code == 'unavailable') {
      return 'The service is unavailable. Please try again shortly.';
    }
    if (code == 'permission-denied') {
      return 'You do not have permission for this action.';
    }
    if (code == 'unauthenticated') {
      return 'Please sign in again.';
    }
    final clean = text
        .replaceFirst(RegExp(r'^(Bad state: |StateError: |Exception: )'), '')
        .trim();
    return clean.isEmpty || clean.length > 240 || clean.contains('StackTrace')
        ? 'Could not finish. Please try again.'
        : clean;
  }
}
