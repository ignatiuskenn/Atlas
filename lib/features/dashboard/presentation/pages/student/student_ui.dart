import '../../../../../core/theme/atlas_design.dart';

import 'package:flutter/material.dart';

/// Keeps the operating system navigation area below ATLAS navigation.
/// Its inset follows the phone's actual button/gesture navigation setting.
class StudentNavigationInset extends StatelessWidget {
  const StudentNavigationInset({required this.child, super.key});
  final Widget child;
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.white,
    child: SafeArea(top: false, child: AtlasNavigationSurface(child: child)),
  );
}

class StudentEventHeading extends StatelessWidget {
  const StudentEventHeading({
    required this.name,
    required this.date,
    required this.time,
    required this.color,
    required this.badge,
    this.eventCode,
    super.key,
  });
  final String name, date, time;
  final String? eventCode;
  final Color color;
  final Widget badge;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 43,
        height: 43,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AtlasColors.fill(color),
          borderRadius: BorderRadius.circular(12),
        ),
        child: AtlasIcon(
          AtlasIcons.calendar_month_outlined,
          color: color,
          size: 22,
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AtlasText.outfit(
                color: AtlasColors.text,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              eventCode == null
                  ? '$date · $time'
                  : 'ID: ${eventCode!.isEmpty ? "Not assigned" : eventCode}',
              style: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 10.5,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(width: 7),
      badge,
    ],
  );
}

/// Details are built on expansion, avoiding event reads for hidden requests.
class StudentExpandableCard extends StatefulWidget {
  const StudentExpandableCard({
    required this.header,
    required this.detailsBuilder,
    this.headerAction,
    super.key,
  });
  final Widget header;
  final WidgetBuilder detailsBuilder;
  final Widget? headerAction;
  @override
  State<StudentExpandableCard> createState() => _StudentExpandableCardState();
}

class _StudentExpandableCardState extends State<StudentExpandableCard> {
  bool _expanded = false;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        button: true,
        expanded: _expanded,
        child: InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(child: widget.header),
                if (widget.headerAction != null) widget.headerAction!,
                const SizedBox(width: 4),
                AtlasIcon(
                  _expanded
                      ? AtlasIcons.expand_less_rounded
                      : AtlasIcons.expand_more_rounded,
                  color: AtlasColors.primary,
                ),
              ],
            ),
          ),
        ),
      ),
      if (_expanded) widget.detailsBuilder(context),
    ],
  );
}
