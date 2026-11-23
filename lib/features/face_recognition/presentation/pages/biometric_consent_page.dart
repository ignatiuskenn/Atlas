import '../../../../core/services/atlas_operation.dart';
import '../../../../core/theme/atlas_design.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/entities/face_enrollment.dart';
import 'face_enrollment_page.dart';

class BiometricConsentPage extends StatefulWidget {
  const BiometricConsentPage({super.key});

  @override
  State<BiometricConsentPage> createState() => _BiometricConsentPageState();
}

class _BiometricConsentPageState extends State<BiometricConsentPage> {
  static const Color _primary = AtlasColors.primary;

  bool _accepted = false;

  Future<void> _continue() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!_accepted) {
        return;
      }

      final result = await Navigator.push<FaceEnrollment>(
        context,
        MaterialPageRoute(builder: (_) => const FaceEnrollmentPage()),
      );
      atlasAttempt?.check();

      if (!mounted || result == null) {
        return;
      }

      Navigator.pop<FaceEnrollment>(context, result);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: AtlasColors.background,
        body: Column(
          children: [
            Container(
              width: double.infinity,
              padding: EdgeInsets.fromLTRB(
                8,
                MediaQuery.paddingOf(context).top + 10,
                20,
                16,
              ),
              color: _primary,
              child: Row(
                children: [
                  IconButton(
                    onPressed: () {
                      Navigator.pop(context);
                    },
                    color: Colors.white,
                    icon: const AtlasIcon(AtlasIcons.arrow_back_rounded),
                  ),
                  Text(
                    'BIOMETRIC CONSENT',
                    style: AtlasText.outfit(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [AtlasShadows.surface],
                  ),
                  child: Column(
                    children: [
                      Container(
                        width: 76,
                        height: 76,
                        decoration: const BoxDecoration(
                          color: AtlasColors.primaryFill,
                          shape: BoxShape.circle,
                        ),
                        child: const AtlasIcon(
                          AtlasIcons.face_retouching_natural_rounded,
                          color: _primary,
                          size: 40,
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        'Facial Enrollment',
                        textAlign: TextAlign.center,
                        style: AtlasText.outfit(
                          color: _primary,
                          fontSize: 23,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'ATLAS uses a mathematical facial embedding to verify your identity during attendance.',
                        textAlign: TextAlign.center,
                        style: AtlasText.poppins(
                          color: AtlasColors.greyInk,
                          fontSize: 12.5,
                          height: 1.55,
                        ),
                      ),
                      const SizedBox(height: 22),
                      const _PrivacyItem(
                        icon: AtlasIcons.calculate_outlined,
                        title: 'Mathematical representation',
                        message:
                            'Your face is converted into numerical values used for identity comparison.',
                      ),
                      const _PrivacyItem(
                        icon: AtlasIcons.image_not_supported_outlined,
                        title: 'No photograph stored',
                        message:
                            'Temporary camera images are deleted after the embedding is generated.',
                      ),
                      const _PrivacyItem(
                        icon: AtlasIcons.lock_outline_rounded,
                        title: 'Restricted storage',
                        message:
                            'Your embedding is kept in a private Firestore document and encrypted device storage.',
                      ),
                      const _PrivacyItem(
                        icon: AtlasIcons.fact_check_outlined,
                        title: 'Attendance verification only',
                        message:
                            'The embedding is used only for authorized ATLAS attendance verification.',
                      ),
                      const SizedBox(height: 12),
                      CheckboxListTile(
                        value: _accepted,
                        activeColor: _primary,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        onChanged: (value) {
                          setState(() {
                            _accepted = value ?? false;
                          });
                        },
                        title: Text(
                          'I understand and consent to the collection and processing of my facial embedding for attendance verification.',
                          style: AtlasText.poppins(
                            color: AtlasColors.text,
                            fontSize: 11.5,
                            height: 1.45,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: AtlasActionShell(
                          child: FilledButton.icon(
                            onPressed: _accepted ? _continue : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: _primary,
                              disabledBackgroundColor: AtlasColors.disabled,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            icon: const AtlasIcon(
                              AtlasIcons.camera_alt_outlined,
                              size: 20,
                            ),
                            label: Text(
                              'CONTINUE TO FACE SCAN',
                              style: AtlasText.outfit(
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacyItem extends StatelessWidget {
  const _PrivacyItem({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AtlasColors.primaryFill,
              borderRadius: BorderRadius.circular(10),
            ),
            child: AtlasIcon(icon, color: AtlasColors.primary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AtlasText.outfit(
                    color: AtlasColors.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: AtlasText.poppins(
                    color: AtlasColors.muted,
                    fontSize: 10.5,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
