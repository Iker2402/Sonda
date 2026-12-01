import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonda/services/output_profiles.dart';
import 'package:sonda/services/settings_service.dart';
import 'package:sonda/services/sound_service.dart';

class FakeOutputs extends OutputSource {
  AudioOutput now = const AudioOutput(
    'altavoz',
    'Altavoz del móvil',
    'altavoz',
  );
  final _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<AudioOutput?> current() async => now;

  Future<void> plug(AudioOutput o) async {
    now = o;
    _changes.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const car = AudioOutput('bluetooth:Mi coche', 'Mi coche', 'bluetooth');
  const cable = AudioOutput('cable', 'Auriculares con cable', 'cable');

  late SettingsService settings;
  late SoundService sound;
  late FakeOutputs source;
  late OutputProfiles profiles;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = SettingsService();
    await settings.load();
    sound = SoundService(settings);
    source = FakeOutputs();
    profiles = OutputProfiles(settings, sound, source);
    await profiles.start();
  });

  test('each output gets back its own sound', () async {
    expect(profiles.current?.key, 'altavoz');
    // On the speaker: «Voz» and Realce.
    await sound.applyPreset('Voz');
    await sound.setRealce(true);

    // The car is new: it starts with what was on.
    await source.plug(car);
    expect(profiles.current?.name, 'Mi coche');
    expect(sound.preset, 'Voz');
    expect(sound.realceOn, isTrue);
    // Adjusted for the car: «Graves», no Realce.
    await sound.applyPreset('Graves');
    await sound.setRealce(false);

    // Headphones: new again, they start like the car.
    await source.plug(cable);
    expect(sound.preset, 'Graves');
    await sound.applyPreset('Plano');

    // Back on the speaker: its own settings come back.
    await source.plug(const AudioOutput('altavoz', 'Altavoz', 'altavoz'));
    expect(sound.preset, 'Voz');
    expect(sound.realceOn, isTrue);
    expect(sound.gains, SoundService.presets['Voz']);

    // And the car keeps «Graves» without Realce.
    await source.plug(car);
    expect(sound.preset, 'Graves');
    expect(sound.realceOn, isFalse);
    expect(sound.enabled, isTrue);

    // The headphones were left flat: the equalizer is off there.
    await source.plug(cable);
    expect(sound.enabled, isFalse);
  });

  test('with the switch off, the sound stays the same everywhere', () async {
    settings.soundByOutput = false;
    await sound.applyPreset('Rock');
    await source.plug(car);
    await sound.applyPreset('Pop');
    await source.plug(const AudioOutput('altavoz', 'Altavoz', 'altavoz'));
    expect(sound.preset, 'Pop');
    expect(profiles.current?.key, 'altavoz');
  });
}
