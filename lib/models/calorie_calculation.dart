/// One saved Calorie Calculator history record — mirrors
/// backend/models/CalorieCalculation.js exactly. Immutable: the bmr/
/// calorieRequirement here are frozen at save time and never recomputed.
class CalorieCalculation {
  final String id;
  final DateTime savedAt;
  final String name;
  final num age;
  final String gender;
  final num heightCm;
  final num weightKg;
  final String activity;
  final double bmr;
  final double calorieRequirement;
  final String idempotencyKey;

  const CalorieCalculation({
    required this.id,
    required this.savedAt,
    required this.name,
    required this.age,
    required this.gender,
    required this.heightCm,
    required this.weightKg,
    required this.activity,
    required this.bmr,
    required this.calorieRequirement,
    required this.idempotencyKey,
  });

  factory CalorieCalculation.fromJson(Map<String, dynamic> json) {
    return CalorieCalculation(
      id: (json['_id'] ?? json['id']) as String,
      savedAt: DateTime.parse(json['savedAt'] as String),
      name: json['name'] as String? ?? '',
      age: json['age'] as num,
      gender: json['gender'] as String,
      heightCm: json['heightCm'] as num,
      weightKg: json['weightKg'] as num,
      activity: json['activity'] as String? ?? '',
      bmr: (json['bmr'] as num).toDouble(),
      calorieRequirement: (json['calorieRequirement'] as num).toDouble(),
      idempotencyKey: json['idempotencyKey'] as String,
    );
  }
}
