import 'package:flutter_test/flutter_test.dart';
import 'package:fitness_app/services/calorie_calculator.dart';

void main() {
  group('computeCalories', () {
    test('documented test case: Male, 22, 187cm, 88kg, Extremely Active', () {
      final r = computeCalories(age: 22, gender: 'M', heightCm: 187, weightKg: 88, activity: 'Extremely Active');
      expect(r.bmr, 1943.75);
      expect(r.calorieRequirement, 3693.125);
    });

    test('female gender adjustment is -161, not +5', () {
      final r = computeCalories(age: 22, gender: 'F', heightCm: 187, weightKg: 88, activity: 'Sedentary');
      expect(r.bmr, (10 * 88) + (6.25 * 187) - (5 * 22) - 161);
    });

    test('gender match is case-insensitive and trims whitespace (both genders)', () {
      final m1 = computeCalories(age: 30, gender: ' m ', heightCm: 170, weightKg: 70, activity: 'Sedentary');
      final m2 = computeCalories(age: 30, gender: 'Male', heightCm: 170, weightKg: 70, activity: 'Sedentary');
      expect(m1.bmr, m2.bmr);
      final f1 = computeCalories(age: 30, gender: ' f ', heightCm: 170, weightKg: 70, activity: 'Sedentary');
      final f2 = computeCalories(age: 30, gender: 'Female', heightCm: 170, weightKg: 70, activity: 'Sedentary');
      expect(f1.bmr, f2.bmr);
    });

    test('all 5 activity factors match the sheet', () {
      const factors = {
        'Sedentary': 1.2, 'Lightly Active': 1.375, 'Moderately Active': 1.55,
        'Very Active': 1.725, 'Extremely Active': 1.9,
      };
      final bmr = computeCalories(age: 25, gender: 'M', heightCm: 180, weightKg: 75, activity: 'Sedentary').bmr;
      for (final entry in factors.entries) {
        final r = computeCalories(age: 25, gender: 'M', heightCm: 180, weightKg: 75, activity: entry.key);
        expect(r.calorieRequirement, bmr * entry.value, reason: entry.key);
      }
    });

    test('unrecognised / null / empty activity defaults to the Sedentary factor (1.2)', () {
      final sedentary = computeCalories(age: 25, gender: 'M', heightCm: 180, weightKg: 75, activity: 'Sedentary');
      final empty = computeCalories(age: 25, gender: 'M', heightCm: 180, weightKg: 75, activity: '');
      final nullActivity = computeCalories(age: 25, gender: 'M', heightCm: 180, weightKg: 75);
      final nonsense = computeCalories(age: 25, gender: 'M', heightCm: 180, weightKg: 75, activity: 'nonsense');
      expect(empty.calorieRequirement, sedentary.calorieRequirement);
      expect(nullActivity.calorieRequirement, sedentary.calorieRequirement);
      expect(nonsense.calorieRequirement, sedentary.calorieRequirement);
    });

    test('activity match is case-insensitive and trims whitespace', () {
      final a = computeCalories(age: 25, gender: 'M', heightCm: 180, weightKg: 75, activity: '  extremely active  ');
      final b = computeCalories(age: 25, gender: 'M', heightCm: 180, weightKg: 75, activity: 'Extremely Active');
      expect(a.calorieRequirement, b.calorieRequirement);
    });

    test('activity descriptions match exactly, and none-selected is empty', () {
      expect(kActivityDescriptions['Sedentary'], 'Desk job, little to no regular exercise');
      expect(kActivityDescriptions['Lightly Active'], 'Light exercise or sports 1–3 days/week');
      expect(kActivityDescriptions['Moderately Active'], 'Moderate exercise or sports 3–5 days/week');
      expect(kActivityDescriptions['Very Active'], 'Hard exercise or sports 6–7 days/week');
      expect(kActivityDescriptions['Extremely Active'], 'Very hard daily exercise/sports or physical job');
      expect(kActivityDescriptions[''], isNull);
    });
  });
}
