# Graph Report - atlas  (2026-11-23)

## Corpus Check
- 228 files · ~275,557 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 76 file(s) not represented in the graph (top: (none) 24, .xml 11, .xcconfig 8)
- WARNING: 76 of 304 files seen (25%) have no supported extractor and are missing from this graph entirely. It may look complete while representing only part of the codebase.

## Summary
- 5186 nodes · 7216 edges · 205 communities (144 shown, 61 thin omitted)
- Extraction: 99% EXTRACTED · 1% INFERRED · 0% AMBIGUOUS · INFERRED: 57 edges (avg confidence: 0.87)
- Token cost: 0 input · 0 output

## Community Hubs (Navigation)
- Admin Event Details
- Student Account Page
- Atlas Icon System
- Admin Student Details
- Offline Attendance Flow
- Facial Recognition Attendance
- Student Events Page
- Admin Events List
- Admin Add Students
- Student Dashboard Shell
- GPS Location Check
- Admin Create Event
- Student Attendance History
- Admin Excuse Management
- Admin Home Dashboard
- Admin Account Details
- Student Registration Page
- Admin AI Analytics UI
- Face Capture Guide
- Student Excuse Management
- Admin Analytics Dashboard
- AI Analytics Cloud Function
- Face Enrollment Page
- Admin Students Directory
- Email Change Flow
- Face Change Request Pages
- Cloud Trash & Maintenance
- Admin Accounts Management
- Submit Excuse Letter
- Password Recovery Flow
- Student Roster Update
- Student Change Password
- Feedback Notification Service
- Feedback UI Widgets
- Admin Profile Page
- Admin Page Shell
- Main
- Admin Maintainance
- Mobile Facenet Service
- Admin Login Page
- Student Login Page
- Atlas Maintenance Import Page
- Atlas Design
- Student Page Shell
- Atlas Recovery UI
- Attendance Functions
- Student Dashboard Page
- Atlas Student History
- Atlas Event Finalizer
- Atlas Load Test Common
- Package
- Package Before Audit
- My Application
- Admin Logs Page
- Pubspec
- Atlas Operation
- Atlas Audit
- Atlas Direct Registration Service
- Student Email Verification Page
- Atlas Excuse Service
- Atlas Direct Import Service
- Win32 Window
- Atlas Face Change Service
- Atlas Direct Roster Service
- Atlas Firestore Cache
- Student Face Embedding Store
- Utils
- Atlas Password Reset Return
- Atlas Trash Service
- Atlas Field Shell
- Atlas GPS Policy
- Recovery Test
- Atlas Face Policy
- Atlas Pending Registration Store
- Student UI
- Atlas Closure Lease
- Flutter Window
- Atlas Attendance Reservation
- Facenet Preprocessing Smoke
- Atlas Attendance Submission
- Atlas Current Behavior And
- Atlas Event Codes
- Registration Controller
- Admin Login Function
- Atlas Face Model
- Admin Login Page
- Biometric Consent Page
- Registration Repository
- Atlas Admin Recovery
- Counters Integration
- Package
- Atlas Import
- Atlas GPS Sampling
- Admin Management Function
- Win32 Window
- Generatedpluginregistrant
- Atlas Maintenance Export
- Atlas Liveness Service
- Atlas Enrollment Preview Test
- Atlas Attendance Submission
- Tsconfig
- Generated Plugin Registrant
- Face Enrollment
- Registration Remote Data Source
- Atlas Event Pager
- Student Events
- Atlas Student Records
- Admin Details
- Scenedelegate
- Admin Event Management
- Atlas Reservations Oct17
- Atlas Loading Overlay
- Pubspec
- Manifest
- Atlas Feedback
- Register Page
- Atlas Cleanup Old Test
- Cmakelists
- Pubspec
- Atlas Import Hash
- Delete Student
- Student Login Function
- Appdelegate
- Facenet128 Rules
- Atlas Current Behavior And
- Mainflutterwindow
- Manage Eligible Student
- Password Reset Function
- Optimization Test
- Pubspec
- Atlas Email Regression Oct17
- Atlas Registration Regression Oct17
- Facenet128 Registration
- Analysis Options
- Facenet Preprocessing
- Appdelegate
- Atlas Service Points
- Atlas GPS Sampling Test
- Pubspec
- Preview Face Lighting
- Mainflutterwindow
- Tsconfig Dev
- Atlas GPS Policy Test
- Facenet Model Source
- Atlas Current Behavior And
- Atlas Email Action
- Win32 Window
- Win32 Window
- Mainactivity
- Atlas Current Behavior And
- Atlas Feedback
- Atlas Roster Update Parser
- Atlas Face Change Pages
- Read This First
- Pubspec Facenet Assets Snippet
- Atlas Current Behavior And
- Atlas Current Behavior And
- Atlas Face Change Pages
- Atlas Face Change Pages
- Admin Management
- Admin Management
- Admin Analytics Page
- AI Analytics Page
- Admin Home Page
- Admin Maintainance
- Admin Event Details
- Admin Event Details
- Admin Event Details
- Admin Event Details
- Admin Events Page
- Create Event Page
- Add Students Page
- Admin Student Details
- Admin Student Details
- Admin Student Details
- Admin Student Details
- Admin Students Page
- Student Account
- Student Account
- Check Location
- Student Attendance
- Student Dashboard Page
- Student Excuse Letter Management
- Offline Attendance
- Admin Page Shell
- Admin Page Shell
- Main
- Main
- Pubspec
- Atlas Update Notes
- Readme
- Readme
- Readme Optimization
- Readme Optimization
- Readme
- Index

## God Nodes (most connected - your core abstractions)
1. `StatelessWidget` - 60 edges
2. `dependencies` - 32 edges
3. `assertMaintenanceAvailable()` - 27 edges
4. `Win32Window` - 21 edges
5. `db()` - 20 edges
6. `runTrashOperation()` - 20 edges
7. `runMaintenance()` - 14 edges
8. `fenced()` - 14 edges
9. `restore()` - 14 edges
10. `askAiAnalytics` - 13 edges

## Surprising Connections (you probably didn't know these)
- `Linux CMake Root Configuration (atlas)` --semantically_similar_to--> `Windows CMake Root Configuration (atlas)`  [INFERRED] [semantically similar]
  linux/CMakeLists.txt → windows/CMakeLists.txt
- `Linux flutter_assemble Target` --semantically_similar_to--> `Windows flutter_assemble Target`  [INFERRED] [semantically similar]
  linux/flutter/CMakeLists.txt → windows/flutter/CMakeLists.txt
- `set()` --indirect_call--> `ref()`  [INFERRED]
  functions/test/attendance_counters.test.cjs → validation/atlas-reservations-oct17.cjs
- `FaceNet-128 TFLite Model (facenet.tflite)` --references--> `Apache License 2.0 (MobileFaceNet Third-Party License)`  [INFERRED]
  assets/models/FACENET_MODEL_SOURCE.md → third_party_licenses/mobilefacenet_LICENSE.txt
- `AtlasActionShell` --inherits--> `StatelessWidget`  [EXTRACTED]
  lib/core/widgets/atlas_field_shell.dart → lib/features/face_recognition/presentation/widgets/face_capture_guide.dart

## Import Cycles
- None detected.

## Hyperedges (group relationships)
- **On-Device Biometric Verification and Enrollment Pipeline** — atlas_facenet128_migration_facenet128_model, atlas_face_outline_update_head_contour_guide, atlas_face_policy_update_enrollment_quality_gates, atlas_current_behavior_and_setup_face_policy, atlas_update_guide_passive_liveness [INFERRED 0.85]
- **High-Concurrency Attendance Submission and Closure Coordination** — atlas_current_behavior_and_setup_online_attendance, atlas_update_guide_attendance_reservation, maintenance_update_readme_closure_lease, maintenance_update_readme_no_shared_event_writes [INFERRED 0.95]
- **Client-First Firestore Migration and Minimal Cloud Functions Surface** — atlas_current_behavior_and_setup_cloud_functions_surface, functions_migration_client_sdk_shift, atlas_update_notes_direct_import_transactions, atlas_update_notes_retired_functions [INFERRED 0.85]
- **Linux Desktop CMake Build Pipeline** — linux_cmakelists_project_config, linux_flutter_cmakelists_flutter_library, linux_flutter_cmakelists_flutter_assemble, linux_runner_cmakelists_runner_executable [EXTRACTED 1.00]
- **Windows Desktop CMake Build Pipeline** — windows_cmakelists_project_config, windows_flutter_cmakelists_flutter_library, windows_flutter_cmakelists_flutter_assemble, windows_runner_cmakelists_runner_executable [EXTRACTED 1.00]
- **ATLAS Auth Email Web-to-App Return Flow** — public_atlas_email_action_handler, public_atlas_email_action_intent_return, public_atlas_registration_return_page, public_atlas_registration_return_flow_router [INFERRED 0.95]

## Communities (205 total, 61 thin omitted)

### Community 0 - "Admin Event Details"
Cohesion: 0.01
Nodes (148): _appResumed, _attendanceChanges, attendanceData, attendanceDocumentId, _attendancePages, _attendancePageSize, _attendanceRefreshTimer, _attendanceSearch (+140 more)

### Community 1 - "Student Account Page"
Cohesion: 0.01
Nodes (143): attendance, _attendanceCard, _attendanceEmpty, _attendanceError, _AttendanceFilter, _attendanceFutures, _AttendanceRecord, _attendanceSearch (+135 more)

### Community 2 - "Atlas Icon System"
Cohesion: 0.01
Nodes (139): account_circle_outlined, add_circle_outline_rounded, add_rounded, admin_panel_settings_outlined, alternate_email_rounded, analytics_outlined, arrow_back_rounded, arrow_forward_rounded (+131 more)

### Community 3 - "Admin Student Details"
Cohesion: 0.01
Nodes (136): _applyLatestStudent, _appResumed, _attendanceAuditOperations, attendanceData, attendanceDocumentId, _attendanceHistory, _attendancePages, _attendancePageSize (+128 more)

### Community 4 - "Offline Attendance Flow"
Cohesion: 0.02
Nodes (124): accuracyMeters, _Action, _actionFocusNode, actionLabel, _actionValue, _activeCachedRequest, attendanceAction, _auth (+116 more)

### Community 5 - "Facial Recognition Attendance"
Cohesion: 0.02
Nodes (109): attendanceAction, _attendanceAlreadyRecorded, _AttendanceWriteResult, _auth, _awaitingRescan, build, _camera, _cameraMessage (+101 more)

### Community 6 - "Student Events Page"
Cohesion: 0.02
Nodes (102): action, _actionForPhase, attendance, _attendancePhase, _attendancePhaseLabel, build, _buildDescriptionSection, _buildDetailSection (+94 more)

### Community 7 - "Admin Events List"
Cohesion: 0.02
Nodes (97): AdminEventsPage, _AdminEventsPageState, _attendancePhase, _attendancePhaseLabel, build, _buildEmptyState, _buildErrorState, _buildEventCard (+89 more)

### Community 8 - "Admin Add Students"
Cohesion: 0.02
Nodes (96): _AddStudentsDraft, _auth, build, _buildContent, _buildImportCard, _buildLoadingOverlay, _buildManualCard, _cellText (+88 more)

### Community 9 - "Student Dashboard Shell"
Cohesion: 0.02
Nodes (89): action, _actionForPhase, _activeEventCard, attendance, attendanceLoading, _attendanceOverview, _auth, _background (+81 more)

### Community 10 - "GPS Location Check"
Cohesion: 0.02
Nodes (80): attendanceAction, _auth, _background, _blue, _bottomNavigationItem, build, _buildActionButton, _buildBackButton (+72 more)

### Community 11 - "Admin Create Event"
Cohesion: 0.02
Nodes (82): _auth, build, _buildContent, _buildEventCard, _buildLoadingOverlay, _clearForm, color, _combineDateAndTime (+74 more)

### Community 12 - "Student Attendance History"
Cohesion: 0.02
Nodes (81): attendance, _AttendanceFilter, attendanceId, _auth, build, _buildAttendanceCard, _buildEmptyState, _buildErrorState (+73 more)

### Community 13 - "Admin Excuse Management"
Cohesion: 0.02
Nodes (82): AdminExcuseLetterManagementPage, _AdminExcuseLetterManagementPageState, _atlasBlue, _auth, build, _buildEmptyState, _buildLoading, _buildManagementHeading (+74 more)

### Community 14 - "Admin Home Dashboard"
Cohesion: 0.03
Nodes (74): _ActionConfirmation, _actionIcon, _actionIsAvailable, _actionLabel, _attendancePhase, _auth, build, _buildConditionalEventsSection (+66 more)

### Community 15 - "Admin Account Details"
Cohesion: 0.03
Nodes (77): _activityKey, _admin, _adminChanges, AdminDetailsPage, _AdminDetailsPageState, adminId, adminName, adminUid (+69 more)

### Community 16 - "Student Registration Page"
Cohesion: 0.03
Nodes (72): _accent, _acceptedTerms, _background, body, _buildFloatingErrorOverlay, _buildHeader, _buildRegistrationContainer, _buildRegistrationForm (+64 more)

### Community 17 - "Admin AI Analytics UI"
Cohesion: 0.03
Nodes (70): _accessError, _accessReady, _accessState, _addWelcomeMessage, _AnalyticsMessage, _AnalyticsTable, _authSubscription, build (+62 more)

### Community 18 - "Face Capture Guide"
Cohesion: 0.03
Nodes (66): accepted, aligned, _anchor, angleIssue, assess, bottom, build, camera (+58 more)

### Community 19 - "Student Excuse Management"
Cohesion: 0.03
Nodes (68): _auth, _background, _bottomItem, build, _buildBottomNavigation, _buildHeaderBackground, _buildHeaderBranding, _buildLetterStream (+60 more)

### Community 20 - "Admin Analytics Dashboard"
Cohesion: 0.03
Nodes (66): _absent, _analyticsBar, _blue, build, _buildAiButton, _buildAnalyticsContent, _buildAttendanceDistribution, _buildAttendanceRateCard (+58 more)

### Community 21 - "AI Analytics Cloud Function"
Cohesion: 0.06
Nodes (66): add(), AnalyticsDataPlan, AnalyticsDataset, ATTENDANCE_BASE, buildAnalyticsContext(), COUNTERS, dateOf(), distribution() (+58 more)

### Community 22 - "Face Enrollment Page"
Cohesion: 0.03
Nodes (57): _appActive, build, _camera, _cameraMessage, _canLowerPhone, _captureNotice, _captureQueued, _checkPreview (+49 more)

### Community 23 - "Admin Students Directory"
Cohesion: 0.03
Nodes (61): _addStudentAction, _breadcrumbArrow, _breadcrumbItem, build, _buildAvatar, _buildBreadcrumb, _buildDirectoryTabs, _buildEligibleStudents (+53 more)

### Community 24 - "Email Change Flow"
Cohesion: 0.03
Nodes (61): adminOnly, _auth, _background, build, _busy, ChangeEmailPage, _ChangeEmailPageState, _ChangeEmailSurface (+53 more)

### Community 25 - "Face Change Request Pages"
Cohesion: 0.03
Nodes (54): _attempt, _available, build, _busy, _cachePending, _cancelRequest, _capture, _captureRequest (+46 more)

### Community 26 - "Cloud Trash & Maintenance"
Cohesion: 0.11
Nodes (59): cleanupEntityFiles(), Data, db(), deleteTree(), lockRef(), manageAtlasMaintenance, now(), protectedAdmins() (+51 more)

### Community 27 - "Admin Accounts Management"
Cohesion: 0.03
Nodes (53): _addAdminAction, _adminCard, _adminId, _adminList, _appResumed, build, _cardDecoration, _content (+45 more)

### Community 28 - "Submit Excuse Letter"
Cohesion: 0.04
Nodes (54): _alreadySubmitted, _atlasBlue, _auth, _background, _bottomNavigationItem, build, _buildBottomNavigation, _buildEventCard (+46 more)

### Community 29 - "Password Recovery Flow"
Cohesion: 0.04
Nodes (53): adminOnly, _authMessage, _background, build, busy, child, color, _completed (+45 more)

### Community 30 - "Student Roster Update"
Cohesion: 0.04
Nodes (51): _allowed, _apply, AtlasStudentRosterUpdatePage, _AtlasStudentRosterUpdatePageState, _body, build, _busy, _call (+43 more)

### Community 31 - "Student Change Password"
Cohesion: 0.04
Nodes (49): _background, build, _buildBottomNavigation, _buildHeader, _buildHeaderBackground, _buildPasswordCard, _buildPasswordField, _buildSideMenu (+41 more)

### Community 32 - "Feedback Notification Service"
Cohesion: 0.04
Nodes (46): accent, actions, actionsAlignment, actionsPadding, AtlasFeedbackPresentation, atlasSnackBar, build, _cancel (+38 more)

### Community 33 - "Feedback UI Widgets"
Cohesion: 0.04
Nodes (47): accent, actions, actionsAlignment, actionsPadding, AtlasFeedbackPresentation, atlasSnackBar, build, _cancel (+39 more)

### Community 34 - "Admin Profile Page"
Cohesion: 0.04
Nodes (50): _activeAdmin, AdminAccountPage, _AdminAccountPageState, _atlasBlue, _AtlasMessageDialog, _auth, build, _buildMainContainer (+42 more)

### Community 35 - "Admin Page Shell"
Cohesion: 0.04
Nodes (51): _addEventItem, AdminPrimaryPage, _auth, _background, _bottomNavigation, build, _buildDrawer, child (+43 more)

### Community 36 - "Main"
Cohesion: 0.04
Nodes (31): AtlasApp, _atlasBlue, _AtlasStartupErrorPage, _AtlasStartupLoadingPage, _backgroundValidationRunning, build, _cachedStudentUid, _cacheStudentFaceEmbedding (+23 more)

### Community 37 - "Admin Maintainance"
Cohesion: 0.04
Nodes (44): _actionButton, _adminStream, build, _busy, _cancelImport, _cancelProgress, _card, _confirmPermanent (+36 more)

### Community 38 - "Mobile Facenet Service"
Cohesion: 0.04
Nodes (44): accepted, averageBrightness, averageEmbeddings, averageSimilarity, brightness, checkEnrollmentConsistency, cosineSimilarity, createEmbedding (+36 more)

### Community 39 - "Admin Login Page"
Cohesion: 0.04
Nodes (45): _accent, AdminLoginPage, _AdminLoginPageState, _animationController, _atlasBlue, _background, build, _buildErrorMessage (+37 more)

### Community 40 - "Student Login Page"
Cohesion: 0.04
Nodes (40): _accent, _animationController, _atlasBlue, _background, build, _buildErrorMessage, _buildInputField, _buildLoginContainer (+32 more)

### Community 41 - "Atlas Maintenance Import Page"
Cohesion: 0.04
Nodes (42): _apply, _AtlasImportDraft, AtlasMaintenanceImportPage, _AtlasMaintenanceImportPageState, _attempt, attendanceFields, build, _busy (+34 more)

### Community 42 - "Atlas Design"
Cohesion: 0.04
Nodes (40): accent, amber, AtlasColors, AtlasShadows, AtlasText, AtlasTheme, background, blue (+32 more)

### Community 43 - "Student Page Shell"
Cohesion: 0.05
Nodes (39): _AtlasMessageDialog, _auth, _background, build, _buildBottomNavigation, _buildHeader, _buildHeaderBranding, _buildSideMenu (+31 more)

### Community 44 - "Atlas Recovery UI"
Cohesion: 0.05
Nodes (38): AtlasRecoveryButton, AtlasRecoveryField, _AtlasRecoveryFieldState, AtlasRecoveryNotice, AtlasRecoveryPage, _AtlasRecoveryPageState, _border, build (+30 more)

### Community 45 - "Attendance Functions"
Cohesion: 0.11
Nodes (37): aggregateDirtyAttendanceCounters(), counterFields, ensureEventCounters(), flushEventCounters(), replaceCounterBaseline(), shardCount, shardId(), sumCounters() (+29 more)

### Community 46 - "Student Dashboard Page"
Cohesion: 0.05
Nodes (41): AtlasAlertDialog, AtlasDialog, AtlasMessageClose, AtlasIcon, _FaceDetail, _FaceStatus, AtlasAlertDialog, AtlasDialog (+33 more)

### Community 47 - "Atlas Student History"
Cohesion: 0.05
Nodes (40): AtlasHistoryEvents, atlasHistoryFingerprint, AtlasHistoryRecord, AtlasStudentHistory, attendance, attendanceId, batch, _batches (+32 more)

### Community 48 - "Atlas Event Finalizer"
Cohesion: 0.05
Nodes (32): AtlasEventFinalizer, attendanceStatusOf, _auth, _calculatedStatus, closeEvent, _counterUpdates, _db, _distanceMeters (+24 more)

### Community 49 - "Atlas Load Test Common"
Cohesion: 0.16
Nodes (29): main(), connect(), crypto, delay(), fields, fs, {getAuth}, {getFirestore} (+21 more)

### Community 50 - "Package"
Cohesion: 0.07
Nodes (35): dependencies, firebase-admin@^13.6.0, firebase-functions@^7.0.0, devDependencies, eslint@^8.57.0, eslint-config-google@^0.14.0, eslint-plugin-import@^2.25.4, firebase-functions-test@^3.4.1 (+27 more)

### Community 51 - "Package Before Audit"
Cohesion: 0.07
Nodes (35): dependencies, firebase-admin@^13.6.0, firebase-functions@^7.0.0, devDependencies, eslint@^8.57.0, eslint-config-google@^0.14.0, eslint-plugin-import@^2.25.4, firebase-functions-test@^3.4.1 (+27 more)

### Community 52 - "My Application"
Cohesion: 0.08
Nodes (14): fl_register_plugins(), main(), first_frame_cb(), my_application_activate(), my_application_class_init(), my_application_dispose(), my_application_init(), my_application_local_command_line() (+6 more)

### Community 53 - "Admin Logs Page"
Cohesion: 0.06
Nodes (31): _action, _actor, AdminLogsPage, _AdminLogsPageState, _allowed, _blue, build, _busy (+23 more)

### Community 54 - "Pubspec"
Cohesion: 0.06
Nodes (31): dependencies, app_links, camera, cloud_firestore, cloud_functions, crypto, csv, cupertino_icons (+23 more)

### Community 55 - "Atlas Operation"
Cohesion: 0.07
Nodes (24): _active, AtlasAttempt, AtlasOperation, AtlasProgress, cancel, cancelAll, _cancelled, check (+16 more)

### Community 56 - "Atlas Audit"
Cohesion: 0.08
Nodes (20): AtlasAccountEmailService, synchronize, actor, AtlasAudit, changes, name, phase, value (+12 more)

### Community 57 - "Atlas Direct Registration Service"
Cohesion: 0.08
Nodes (20): AtlasDirectRegistrationService, auth, complete, firestore, _name, _official, prepare, _RegistrationChanged (+12 more)

### Community 58 - "Student Email Verification Page"
Cohesion: 0.07
Nodes (26): _auth, _authMessage, build, _busy, _checking, _checkVerification, _completed, _countdown (+18 more)

### Community 59 - "Atlas Excuse Service"
Cohesion: 0.08
Nodes (17): AtlasExcuseService, _auth, _checkPdf, _cleanup, _db, deletePending, maximumBytes, replacePendingFile (+9 more)

### Community 60 - "Atlas Direct Import Service"
Cohesion: 0.07
Nodes (24): _actor, _actorPending, _actorUntil, AtlasDirectImportService, _attendance, auth, beginPass, _bool (+16 more)

### Community 61 - "Win32 Window"
Cohesion: 0.15
Nodes (6): EnableFullDpiSupportIfAvailable(), EnableNonClientDpiScaling, Win32Window, child_content_, quit_on_close_, window_handle_

### Community 62 - "Atlas Face Change Service"
Cohesion: 0.08
Nodes (21): AtlasFaceChangeService, AtlasFaceDuplicates, auth, cancel, canEnrollFirst, check, db, enrollFirst (+13 more)

### Community 63 - "Atlas Direct Roster Service"
Cohesion: 0.08
Nodes (25): _actor, apply, AtlasDirectRosterService, auth, _canonical, _children, _cleanStorage, db (+17 more)

### Community 64 - "Atlas Firestore Cache"
Cohesion: 0.09
Nodes (20): AtlasFirestoreCache, AtlasQueryCache, atlasSnapshots, close, _closed, _createListenerStream, _entries, entry (+12 more)

### Community 65 - "Student Face Embedding Store"
Cohesion: 0.08
Nodes (20): clearCurrentStudent, clearForUid, _currentUidKey, embedding, instance, isCurrent, message, modelName (+12 more)

### Community 66 - "Utils"
Cohesion: 0.12
Nodes (4): wWinMain(), CreateAndAttachConsole(), GetCommandLineArguments(), Utf8FromUtf16()

### Community 67 - "Atlas Password Reset Return"
Cohesion: 0.08
Nodes (22): AtlasPasswordResetReceipt, AtlasPasswordResetReturnService, _capture, consumeCompletedReturn, email, _enqueue, hasCompletedReturn, initialize (+14 more)

### Community 68 - "Atlas Trash Service"
Cohesion: 0.09
Nodes (17): AtlasStudentDeletionService, deleteStudent, _trash, act, AtlasTrashService, _call, _db, _functions (+9 more)

### Community 69 - "Atlas Field Shell"
Cohesion: 0.09
Nodes (17): AtlasActionShell, AtlasFieldShell, _AtlasFieldShellState, _AtlasNavigationShadowClipper, AtlasNavigationSurface, build, child, createState (+9 more)

### Community 70 - "Atlas GPS Policy"
Cohesion: 0.09
Nodes (17): AtlasGpsPolicy, _cacheKey, defaults, futureTolerance, _integer, isRecent, maximumAccuracyMeters, maximumAge (+9 more)

### Community 71 - "Recovery Test"
Cohesion: 0.10
Nodes (13): assert, fs, path, test, vm, assert, fixture(), fs (+5 more)

### Community 72 - "Atlas Face Policy"
Cohesion: 0.10
Nodes (17): AtlasFacePolicy, attendance, _cacheKey, defaults, duplicate, enrollmentConsistency, instance, liveness (+9 more)

### Community 73 - "Atlas Pending Registration Store"
Cohesion: 0.10
Nodes (17): AtlasPendingRegistrationStore, clear, instance, _key, lastEmailSentAt, PendingAtlasRegistration, read, registration (+9 more)

### Community 74 - "Student UI"
Cohesion: 0.11
Nodes (15): badge, build, child, color, createState, detailsBuilder, eventCode, _expanded (+7 more)

### Community 75 - "Atlas Closure Lease"
Cohesion: 0.10
Nodes (16): acquire, AtlasClosureLease, check, checkpoint, db, finish, lifetime, _lost (+8 more)

### Community 76 - "Flutter Window"
Cohesion: 0.11
Nodes (4): FlutterWindow, flutter_controller_, FlutterWindow::FlutterWindow(), project_

### Community 77 - "Atlas Attendance Reservation"
Cohesion: 0.10
Nodes (19): _admissionReleases, AtlasAttendanceReservation, begin, cancel, _cancelAndForget, _forgetOnlineToken, lease, live (+11 more)

### Community 78 - "Facenet Preprocessing Smoke"
Cohesion: 0.11
Nodes (15): FaceEmbeddingException, main, channels, check, crop, current, flat, image (+7 more)

### Community 79 - "Atlas Attendance Submission"
Cohesion: 0.11
Nodes (15): AtlasAttendanceSubmission, discardRejected, _inFlight, _key, _number, pending, pendingForOnlineRetry, _pointsForStatus (+7 more)

### Community 80 - "Atlas Current Behavior And"
Cohesion: 0.13
Nodes (13): October 17 Changed and Added Files Manifest, ATLAS Current Behavior and Setup Guide, Firestore Face Policy (atlas_settings/face_policy), Firestore Location Policy (atlas_settings/location_policy), Offline Attendance Queue, Online Attendance Flow, Head-Shaped Contour Face Guide, Enrollment Preview Quality Gates (+5 more)

### Community 81 - "Atlas Event Codes"
Cohesion: 0.11
Nodes (12): AtlasEventCodes, create, label, normalize, resolve, valid, acquire, AtlasGpsAcquisition (+4 more)

### Community 82 - "Registration Controller"
Cohesion: 0.12
Nodes (14): build, clearFeedback, hasError, isLoading, isSuccess, message, registerStudent, RegistrationController (+6 more)

### Community 83 - "Admin Login Function"
Cohesion: 0.18
Nodes (13): {getFirestore, Timestamp}, {initializeApp}, AdminLoginData, firebaseWebApiKey, isAdminRole(), loginAdminWithId, loginError(), normalizeId() (+5 more)

### Community 84 - "Atlas Face Model"
Cohesion: 0.11
Nodes (14): asset, AtlasFaceModel, dimension, inputSize, isCurrent, migrationMessage, name, readable (+6 more)

### Community 85 - "Admin Login Page"
Cohesion: 0.12
Nodes (16): _BottomLeftHoneycombPainter, _HoneycombPatternPainter, _ChangeEmailHeaderPainter, _ForgotHeaderPainter, _BottomLeftHoneycombPainter, _HoneycombPatternPainter, _HeaderHoneycombPainter, _LocationHeaderHoneycombPainter (+8 more)

### Community 86 - "Biometric Consent Page"
Cohesion: 0.12
Nodes (11): _accepted, BiometricConsentPage, _BiometricConsentPageState, build, _continue, createState, icon, message (+3 more)

### Community 87 - "Registration Repository"
Cohesion: 0.12
Nodes (13): FirebaseRegistrationRepository, code, message, registerStudent, RegistrationException, RegistrationRepository, RegistrationResult, studentId (+5 more)

### Community 88 - "Atlas Admin Recovery"
Cohesion: 0.12
Nodes (13): _allowed, AtlasAdminRecoveryActions, _AtlasAdminRecoveryActionsState, build, _busy, createState, didUpdateWidget, initState (+5 more)

### Community 89 - "Counters Integration"
Cohesion: 0.14
Nodes (9): {getFirestore}, {initializeApp, applicationDefault}, assert, {initializeApp, getApps}, test, assert, {getFirestore, Timestamp}, {initializeApp} (+1 more)

### Community 90 - "Package"
Cohesion: 0.14
Nodes (14): firebase, @firebase/rules-unit-testing, assert, {doc,setDoc,getDoc,updateDoc,runTransaction,serverTimestamp,Timestamp,deleteField}, fields, fs, {initializeTestEnvironment,assertSucceeds,assertFails}, devDependencies (+6 more)

### Community 91 - "Atlas Import"
Cohesion: 0.25
Nodes (13): db(), eventInput(), importAttendance(), importEvent(), manageAtlasImport, number(), numeric(), Row (+5 more)

### Community 92 - "Atlas GPS Sampling"
Cohesion: 0.12
Nodes (15): accuracy, add, AtlasGpsBoundary, AtlasGpsReading, AtlasGpsSampling, boundary, distance, latitude (+7 more)

### Community 93 - "Admin Management Function"
Cohesion: 0.26
Nodes (10): createAdminAccount, CreateAdminData, deleteAdminAccount, DeleteAdminData, requiredPassword(), requiredText(), verifySuperAdmin(), withMaintenanceWrite() (+2 more)

### Community 94 - "Win32 Window"
Cohesion: 0.16
Nodes (7): Scale(), Win32Window::Win32Window(), WindowClassRegistrar, class_registered_, WindowClassRegistrar::GetWindowClass(), instance_, WindowClassRegistrar::UnregisterWindowClass()

### Community 95 - "Generatedpluginregistrant"
Cohesion: 0.14
Nodes (13): app_links, cloud_firestore, cloud_functions, device_info_plus, file_picker_darwin, firebase_auth, firebase_core, firebase_storage (+5 more)

### Community 96 - "Atlas Maintenance Export"
Cohesion: 0.14
Nodes (10): _all, AtlasMaintenanceExport, _cell, _db, download, _eventFields, _logFields, _studentFields (+2 more)

### Community 97 - "Atlas Liveness Service"
Cohesion: 0.14
Nodes (7): AtlasLivenessService, _detector, dispose, enabled, minimumLiveScore, _ready, verify

### Community 98 - "Atlas Enrollment Preview Test"
Cohesion: 0.16
Nodes (4): main, sharpness, main, main

### Community 99 - "Atlas Attendance Submission"
Cohesion: 0.14
Nodes (13): AttendanceUnconfirmed, AtlasCancelled, AdminLoginException, _StudentLoginException, _AttendanceUpdateException, _ImportException, _StatusUpdateException, _AccountException (+5 more)

### Community 100 - "Tsconfig"
Cohesion: 0.14
Nodes (13): compileOnSave, compilerOptions, esModuleInterop, module, moduleResolution, noImplicitReturns, noUnusedLocals, outDir (+5 more)

### Community 102 - "Face Enrollment"
Cohesion: 0.17
Nodes (7): consentAt, dimension, embedding, FaceEnrollment, isValid, modelName, modelVersion

### Community 103 - "Registration Remote Data Source"
Cohesion: 0.21
Nodes (5): FirebaseRegistrationRemoteDataSource, registerStudent, RegistrationRemoteDataSource, registerStudent, _remoteDataSource

### Community 104 - "Atlas Event Pager"
Cohesion: 0.18
Nodes (9): AtlasEventPage, AtlasEventPager, clear, _counts, _cursors, _generation, snapshot, total (+1 more)

### Community 105 - "Student Events"
Cohesion: 0.17
Nodes (11): _openForgotPassword, _openAdmin, _openAiAnalytics, _openStudentDetails, _openEventDetails, _openEventDetails, _openStudentDetails, _openForgotPassword (+3 more)

### Community 106 - "Atlas Student Records"
Cohesion: 0.18
Nodes (8): AtlasStudentRecords, cachedSnapshots, _key, _links, reference, registered, remember, snapshots

### Community 107 - "Admin Details"
Cohesion: 0.20
Nodes (9): AtlasDismissibleLayer, AtlasFeedback, AtlasDismissibleLayer, AtlasFeedback, _AdminActivityLogs, _AdminActivityLogsState, _AdminFormField, _AdminFormField (+1 more)

### Community 108 - "Scenedelegate"
Cohesion: 0.22
Nodes (5): Flutter, SceneDelegate, RunnerTests, UIKit, XCTest

### Community 109 - "Admin Event Management"
Cohesion: 0.47
Nodes (10): deleteEvent, documentId(), readable(), requiredText(), statusKey(), statusLabel(), updateAttendanceStatusWithAudit, updateEventDetails (+2 more)

### Community 110 - "Atlas Reservations Oct17"
Cohesion: 0.22
Nodes (9): set(), assert, begin(), buckets, commit(), {doc,setDoc,getDoc,getDocs,updateDoc,deleteDoc,collection,query,where,runTransaction,serverTimestamp,Timestamp}, fs, {initializeTestEnvironment,assertSucceeds,assertFails} (+1 more)

### Community 111 - "Atlas Loading Overlay"
Cohesion: 0.20
Nodes (9): AtlasLoadingOverlay, _AtlasLoadingOverlayState, build, child, createState, didUpdateWidget, _hidden, isLoading (+1 more)

### Community 112 - "Pubspec"
Cohesion: 0.18
Nodes (11): color, icon_background_color, image, flutter_native_splash, android, android_12, color, fullscreen (+3 more)

### Community 113 - "Manifest"
Cohesion: 0.18
Nodes (10): background_color, description, display, icons, name, orientation, prefer_related_applications, short_name (+2 more)

### Community 114 - "Atlas Feedback"
Cohesion: 0.27
Nodes (6): _AtlasDismissibleLayerState, _AtlasFeedbackState, _AtlasDismissibleLayerState, _AtlasFeedbackState, _AdminFormFieldState, _AdminFormFieldState

### Community 115 - "Register Page"
Cohesion: 0.20
Nodes (7): registrationControllerProvider, build, _closeSuccessMessage, _goToLogin, RegisterPage, _RegisterPageState, _submit

### Community 116 - "Atlas Cleanup Old Test"
Cohesion: 0.24
Nodes (9): fs, {getAuth}, {getFirestore}, hasProfile(), {initializeApp, applicationDefault}, isTest(), main(), path (+1 more)

### Community 117 - "Cmakelists"
Cohesion: 0.33
Nodes (10): APPLY_STANDARD_SETTINGS (Linux), Linux CMake Root Configuration (atlas), Linux flutter_assemble Target, Linux Flutter Interface Library, Linux Runner Executable Target, APPLY_STANDARD_SETTINGS (Windows), Windows CMake Root Configuration (atlas), Windows flutter_assemble Target (+2 more)

### Community 118 - "Pubspec"
Cohesion: 0.20
Nodes (9): description, environment, sdk, flutter, assets, uses-material-design, name, publish_to (+1 more)

### Community 119 - "Atlas Import Hash"
Cohesion: 0.22
Nodes (7): atlasImportHash, bits, bytes, h, k, map, rotate

### Community 120 - "Delete Student"
Cohesion: 0.58
Nodes (8): accountId(), authorize(), deleteStudentAccount, name(), profileFields(), text(), updateEligibleStudentDetails, updateStudentDetails

### Community 121 - "Student Login Function"
Cohesion: 0.31
Nodes (8): FirebaseRestError, firebaseWebApiKey, loginFailure(), loginStudentWithId, PasswordSignInResponse, requiredPassword(), requiredStudentId(), StudentLoginData

### Community 123 - "Facenet128 Rules"
Cohesion: 0.25
Nodes (5): assert, {doc,setDoc,getDoc,getDocs,collection,updateDoc,writeBatch,Timestamp,serverTimestamp}, fs, {initializeTestEnvironment,assertSucceeds,assertFails}, rules

### Community 124 - "Atlas Current Behavior And"
Cohesion: 0.29
Nodes (4): AI Analytics (askAiAnalytics), Retired Legacy Cloud Functions, Live Roster Update Callable (updateStudentRoster), Super-Admin Trash and Bulk Maintenance (manageAtlasTrash, manageAtlasMaintenance)

### Community 125 - "Mainflutterwindow"
Cohesion: 0.38
Nodes (3): Cocoa, FlutterMacOS, RunnerTests

### Community 126 - "Manage Eligible Student"
Cohesion: 0.48
Nodes (6): EligibleStudentValues, manageEligibleStudent, ManageEligibleStudentData, requiredString(), requiredValues(), verifyAdministrator()

### Community 127 - "Password Reset Function"
Cohesion: 0.48
Nodes (6): createStudentInternalEmail(), genericResetResponse(), normalizeRecoveryEmail(), normalizeStudentId(), PasswordResetData, requestStudentPasswordReset

### Community 128 - "Optimization Test"
Cohesion: 0.29
Nodes (5): after, assert, before, test, {Timestamp}

### Community 129 - "Pubspec"
Cohesion: 0.29
Nodes (7): flutter_launcher_icons, adaptive_icon_background, adaptive_icon_foreground, android, image_path, ios, min_sdk_android

### Community 130 - "Atlas Email Regression Oct17"
Cohesion: 0.29
Nodes (4): assert, {doc,setDoc,getDoc,writeBatch,serverTimestamp}, fs, {initializeTestEnvironment,assertSucceeds,assertFails}

### Community 131 - "Atlas Registration Regression Oct17"
Cohesion: 0.29
Nodes (5): assert, {doc,setDoc,getDoc,getDocs,collection,writeBatch,serverTimestamp,updateDoc,deleteDoc}, fs, {initializeTestEnvironment,assertSucceeds,assertFails}, vector

### Community 132 - "Facenet128 Registration"
Cohesion: 0.29
Nodes (5): assert, {doc,setDoc,getDoc,getDocs,collection,writeBatch,serverTimestamp,updateDoc,deleteDoc}, fs, {initializeTestEnvironment,assertSucceeds,assertFails}, vector

### Community 133 - "Analysis Options"
Cohesion: 0.33
Nodes (5): analyzer, exclude, include, linter, rules

### Community 135 - "Facenet Preprocessing"
Cohesion: 0.33
Nodes (3): crop, FaceNetPreprocessing, input

### Community 137 - "Atlas Service Points"
Cohesion: 0.33
Nodes (5): AtlasServicePoints, duration, forStatus, number, read

### Community 138 - "Atlas GPS Sampling Test"
Cohesion: 0.33
Nodes (4): main, reading, select, start

### Community 139 - "Pubspec"
Cohesion: 0.33
Nodes (6): dev_dependencies, flutter_launcher_icons, flutter_lints, flutter_native_splash, flutter_test, sdk

### Community 140 - "Preview Face Lighting"
Cohesion: 0.40
Nodes (3): meanLuminance, PreviewFaceLighting, sharpness

### Community 142 - "Tsconfig Dev"
Cohesion: 0.40
Nodes (4): compilerOptions, allowJs, noEmit, include

### Community 143 - "Atlas GPS Policy Test"
Cohesion: 0.40
Nodes (3): check, main, now

### Community 144 - "Facenet Model Source"
Cohesion: 0.50
Nodes (4): FaceNet-128 TFLite Model (facenet.tflite), FaceNet StandardizeOp Preprocessing, OnDevice-Face-Recognition-Android Upstream Repository, Apache License 2.0 (MobileFaceNet Third-Party License)

### Community 145 - "Atlas Current Behavior And"
Cohesion: 0.50
Nodes (4): Excuse Letter Workflow, Service Points and Servicing Duration Policy, Mandatory Excuse Rejection Reason (reviewNote), Student Servicing Points Clearance Toggle

### Community 146 - "Atlas Email Action"
Cohesion: 0.67
Nodes (4): ATLAS Email Verification Action Handler, Android App Return Intent (atlas://registration-verified), Return Page Flow Parameter Router, ATLAS Registration & Account Action Return Page

### Community 147 - "Win32 Window"
Cohesion: 0.50
Nodes (3): Point, x, y

### Community 148 - "Win32 Window"
Cohesion: 0.50
Nodes (3): Size, height, width

## Knowledge Gaps
- **3674 isolated node(s):** `AtlasAccountEmailService`, `synchronize`, `AtlasAttendanceReservation`, `lease`, `_tokenStorage` (+3669 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 4136 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **61 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `StatelessWidget` connect `Student Dashboard Page` to `Admin Profile Page`, `Main`, `Atlas Field Shell`, `Admin Login Page`, `Student Login Page`, `Student UI`, `Student Page Shell`, `Atlas Recovery UI`, `Admin Details`, `Face Capture Guide`, `Biometric Consent Page`, `Submit Excuse Letter`, `Password Recovery Flow`, `Student Roster Update`?**
  _High betweenness centrality (0.002) - this node is a cross-community bridge._
- **What connects `AtlasAccountEmailService`, `synchronize`, `AtlasAttendanceReservation` to the rest of the system?**
  _3674 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `Admin Event Details` be split into smaller, more focused modules?**
  _Cohesion score 0.013157894736842105 - nodes in this community are weakly interconnected._
- **Why does `RegistrationRepository` connect `Registration Repository` to `Atlas Excuse Service`?**
  _High betweenness centrality (0.001) - this node is a cross-community bridge._
- **Should `Student Account Page` be split into smaller, more focused modules?**
  _Cohesion score 0.0136986301369863 - nodes in this community are weakly interconnected._
- **Should `Atlas Icon System` be split into smaller, more focused modules?**
  _Cohesion score 0.014184397163120567 - nodes in this community are weakly interconnected._
- **Should `Admin Student Details` be split into smaller, more focused modules?**
  _Cohesion score 0.014285714285714285 - nodes in this community are weakly interconnected._