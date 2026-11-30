// Mifflin-St Jeor calorie calculator — exact mirror of
// backend/utils/calorieCalculator.js. Pure, unit-testable: no widget, no
// network, no rounding in the computation itself (display formatting is the
// caller's concern).

const Map<String, double> kActivityFactors = {
  'sedentary': 1.2,
  'lightly active': 1.375,
  'moderately active': 1.55,
  'very active': 1.725,
  'extremely active': 1.9,
};
const double kDefaultActivityFactor = 1.2;

/// The 5 activity labels, in display order, exactly as shown under the
/// dropdown.
const List<String> kActivityLabels = [
  'Sedentary',
  'Lightly Active',
  'Moderately Active',
  'Very Active',
  'Extremely Active',
];

const Map<String, String> kActivityDescriptions = {
  'Sedentary': 'Desk job, little to no regular exercise',
  'Lightly Active': 'Light exercise or sports 1–3 days/week',
  'Moderately Active': 'Moderate exercise or sports 3–5 days/week',
  'Very Active': 'Hard exercise or sports 6–7 days/week',
  'Extremely Active': 'Very hard daily exercise/sports or physical job',
};

double activityFactorFor(String? activity) {
  final key = (activity ?? '').trim().toLowerCase();
  return kActivityFactors[key] ?? kDefaultActivityFactor;
}

class CalorieResult {
  final double bmr;
  final double calorieRequirement;
  const CalorieResult({required this.bmr, required this.calorieRequirement});
}

/// [gender] is matched the same way the sheet does: trimmed, uppercased
/// first letter — "M"/"Male"/" m " all mean male; anything else (including
/// "F"/"Female"/empty) uses the female adjustment.
CalorieResult computeCalories({
  required num age,
  required String gender,
  required num heightCm,
  required num weightKg,
  String? activity,
}) {
  final genderAdj = gender.trim().toUpperCase().startsWith('M') ? 5 : -161;
  final bmr = (10 * weightKg) + (6.25 * heightCm) - (5 * age) + genderAdj;
  final calorieRequirement = bmr * activityFactorFor(activity);
  return CalorieResult(bmr: bmr.toDouble(), calorieRequirement: calorieRequirement.toDouble());
}
