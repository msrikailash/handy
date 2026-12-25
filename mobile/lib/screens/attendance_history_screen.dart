import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../main.dart';

/// Shows the student's attendance-change history — what changed when, how many
/// classes were added or removed, and whether each entry came from a portal
/// sync or was auto-marked as absent.
///
/// Entries are kept for 72 hours and capped at 500 per roll number; older
/// entries are pruned automatically on every sync.
///
/// If [subjectId] is provided, only changes for that subject are shown.
class AttendanceHistoryScreen extends StatefulWidget {
  const AttendanceHistoryScreen({super.key, this.subjectId});

  final String? subjectId;

  @override
  State<AttendanceHistoryScreen> createState() => _AttendanceHistoryScreenState();
}

class _AttendanceHistoryScreenState extends State<AttendanceHistoryScreen> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Attendance History')),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: repository.watchAttendanceChanges(),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          var changes = snap.data ?? [];
          // Filter by subjectId when opened from a subject detail screen.
          if (widget.subjectId != null) {
            changes = changes.where((c) => c['subjectId'] == widget.subjectId).toList();
          }
          if (changes.isEmpty) {
            return const Center(
              child: Text(
                'No attendance changes yet.\n'
                'Changes appear here after your first portal sync.',
                textAlign: TextAlign.center,
              ),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: changes.length,
            itemBuilder: (context, i) {
              final c = changes[i];
              final subjectName = c['subjectName'] as String? ?? 'Subject';
              final prevAttended = (c['previousAttended'] as num?)?.toInt() ?? 0;
              final prevHeld = (c['previousHeld'] as num?)?.toInt() ?? 0;
              final currAttended = (c['currentAttended'] as num?)?.toInt() ?? 0;
              final currHeld = (c['currentHeld'] as num?)?.toInt() ?? 0;
              final attendedDelta = (c['attendedDelta'] as num?)?.toInt() ?? 0;
              final pctDelta = (c['percentageDelta'] as num?)?.toDouble() ?? 0.0;
              final source = c['source'] as String? ?? '';
              final recordedAt = c['recordedAt'] as String? ?? '';

              final recordedTime = DateTime.tryParse(recordedAt ?? '');
              final recordedStr =
                  recordedTime != null
                      ? DateFormat('dd MMM HH:mm').format(recordedTime.toLocal())
                      : '';

              final isAdded = attendedDelta > 0;
              final isAbsent = source == 'autoAbsent';

              final color = isAbsent
                  ? theme.colorScheme.error
                  : (isAdded ? theme.colorScheme.primary : theme.colorScheme.secondary);

              final deltaStr = attendedDelta > 0
                  ? '+$attendedDelta'
                  : attendedDelta < 0
                      ? attendedDelta.toString()
                      : '';

              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              subjectName,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              isAbsent
                                  ? 'Auto-absent'
                                  : (isAdded
                                      ? 'Attended +$attendedDelta'
                                      : attendedDelta < 0
                                          ? 'Attended $attendedDelta'
                                          : 'No change'),
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: color,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _StatChip(
                              label: 'Was',
                              value: '$prevAttended / $prevHeld',
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Expanded(
                            child: _StatChip(
                              label: 'Now',
                              value: '$currAttended / $currHeld',
                              color: color,
                            ),
                          ),
                        ],
                      ),
                      if (attendedDelta != 0 || pctDelta != 0) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: _StatChip(
                                label: 'Delta',
                                value: '$deltaStr${pctDelta != 0 ? ' (${pctDelta.toStringAsFixed(1)}%)' : ''}',
                                color: color,
                              ),
                            ),
                            Expanded(
                              child: _StatChip(
                                label: 'Source',
                                value: source == 'collegePortal' ? 'Portal' : 'Auto',
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 8),
                      Text(
                        'Recorded $recordedStr',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  const _StatChip({required this.label, required this.value, this.color});

  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }
}
