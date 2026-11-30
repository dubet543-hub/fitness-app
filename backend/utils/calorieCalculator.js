// Mifflin-St Jeor calorie calculator — exact mirror of
// lib/services/calorie_calculator.dart (the Dart client computes the same
// formula for live display; this is the server's authoritative copy, used to
// compute what actually gets stored, so a modified or buggy client can never
// persist a mismatched result).

const ACTIVITY_FACTORS = {
  'sedentary': 1.2,
  'lightly active': 1.375,
  'moderately active': 1.55,
  'very active': 1.725,
  'extremely active': 1.9,
};
const DEFAULT_ACTIVITY_FACTOR = 1.2;

function activityFactorFor(activity) {
  const key = (activity ?? '').trim().toLowerCase();
  return ACTIVITY_FACTORS[key] ?? DEFAULT_ACTIVITY_FACTOR;
}

/**
 * @param {{age:number, gender:string, heightCm:number, weightKg:number, activity:string}} input
 * @returns {{bmr:number, calorieRequirement:number}}
 */
function computeCalories({ age, gender, heightCm, weightKg, activity }) {
  const genderAdj = (gender ?? '').trim().toUpperCase().startsWith('M') ? 5 : -161;
  const bmr = (10 * weightKg) + (6.25 * heightCm) - (5 * age) + genderAdj;
  const calorieRequirement = bmr * activityFactorFor(activity);
  return { bmr, calorieRequirement };
}

module.exports = { computeCalories, activityFactorFor, ACTIVITY_FACTORS, DEFAULT_ACTIVITY_FACTOR };
