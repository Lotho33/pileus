import 'dart:math' as math;

/// The app's volume cursors and mpv's `volume` property, both in percent.
///
/// mpv already cubes its own (15 is 0.3% of the amplitude, -49 dB), so the
/// bottom of a cursor passed on as it is was silence. Under 100 the cursor is
/// mapped so that the amplitude goes as its power of 1.5: 15% is -25 dB, 5%
/// -39 dB. 0 stays mute, 100 the sound as it is; the boost over it, mpv's.
double mpvVolume(double percent) =>
    percent <= 0 || percent >= 100 ? percent : 10 * math.sqrt(percent);

/// The cursor for what mpv says.
double volumeFromMpv(double mpv) =>
    mpv <= 0 || mpv >= 100 ? mpv : mpv * mpv / 100;
