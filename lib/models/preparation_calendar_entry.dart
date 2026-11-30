import '../services/preparation_calendar.dart' show PrepFormat;

/// One saved Preparation Calendar history record, for ONE format — mirrors
/// backend/models/PreparationCalendarEntry.js exactly. Immutable: the
/// weeksForPreparation/protocol/row snapshot here are frozen at save time
/// and never recomputed, even if the formula or tables ever change later.
class PreparationCalendarEntry {
  final String id;
  final PrepFormat format;
  final DateTime savedAt;
  final DateTime currentDate;
  final DateTime tournamentStart;
  final DateTime? tournamentEnd;
  final int week;
  final double weeksForPreparation;
  final String protocol;
  final String rowPhase;
  final String rowVolume;
  final String rowGymIntensity;
  final String rowFocus;
  final String idempotencyKey;

  const PreparationCalendarEntry({
    required this.id,
    required this.format,
    required this.savedAt,
    required this.currentDate,
    required this.tournamentStart,
    this.tournamentEnd,
    required this.week,
    required this.weeksForPreparation,
    required this.protocol,
    required this.rowPhase,
    required this.rowVolume,
    required this.rowGymIntensity,
    required this.rowFocus,
    required this.idempotencyKey,
  });

  factory PreparationCalendarEntry.fromJson(Map<String, dynamic> json) {
    final row = json['row'] as Map<String, dynamic>;
    return PreparationCalendarEntry(
      id: (json['_id'] ?? json['id']) as String,
      format: json['format'] == 't20' ? PrepFormat.t20 : PrepFormat.days,
      savedAt: DateTime.parse(json['savedAt'] as String),
      currentDate: DateTime.parse(json['currentDate'] as String),
      tournamentStart: DateTime.parse(json['tournamentStart'] as String),
      tournamentEnd: json['tournamentEnd'] != null ? DateTime.tryParse(json['tournamentEnd'] as String) : null,
      week: (json['week'] as num).toInt(),
      weeksForPreparation: (json['weeksForPreparation'] as num).toDouble(),
      protocol: json['protocol'] as String,
      rowPhase: row['phase'] as String,
      rowVolume: row['volume'] as String,
      rowGymIntensity: row['gymIntensity'] as String,
      rowFocus: row['focus'] as String,
      idempotencyKey: json['idempotencyKey'] as String,
    );
  }
}
