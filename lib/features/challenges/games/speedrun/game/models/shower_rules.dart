enum ShowerTier {
  tooShort(0, 0, 0, '🚫', 'Ducha no válida', 'Menos de 4 minutos'),
  optimal(200, 2, 3, '🏆', '¡Ganaste el Speedrun!', 'Óptima (4:00–5:00)'),
  intermediate(100, 1, 2, '🥈', '¡Buen Tiempo!', 'Intermedia (5:01–8:00)'),
  extended(50, 0, 1, '🥉', '¡Ducha Completada!', 'Extendida (8:01–10:00)'),
  tooLong(0, 0, 0, '🚿⚠️', 'Ducha Excesiva', 'Superó 10 minutos');

  const ShowerTier(
    this.xp,
    this.coins,
    this.stars,
    this.badge,
    this.title,
    this.label,
  );

  final int xp;
  final int coins;
  final int stars;
  final String badge;
  final String title;
  final String label;

  bool get isValid => stars > 0;
}

abstract final class ShowerRules {
  static const minSeconds = 240;
  static const optimalMaxSeconds = 300;
  static const intermediateMaxSeconds = 480;
  static const maxSeconds = 600;

  static int elapsedSeconds(double elapsed) {
    // Normalize frame accumulation at microsecond resolution. Within the
    // window, display and classify by completed seconds. Any overflow at
    // this resolution maps above 600, including the first fractional second.
    final micros = (elapsed * Duration.microsecondsPerSecond).round();
    final wholeSeconds = micros ~/ Duration.microsecondsPerSecond;
    if (micros > maxSeconds * Duration.microsecondsPerSecond &&
        wholeSeconds == maxSeconds) {
      return maxSeconds + 1;
    }
    return wholeSeconds;
  }

  static ShowerTier classify(int seconds) {
    if (seconds < minSeconds) return ShowerTier.tooShort;
    if (seconds <= optimalMaxSeconds) return ShowerTier.optimal;
    if (seconds <= intermediateMaxSeconds) return ShowerTier.intermediate;
    if (seconds <= maxSeconds) return ShowerTier.extended;
    return ShowerTier.tooLong;
  }
}
