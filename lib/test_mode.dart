/// True in the build the automatic tester runs (integration_test/,
/// `--dart-define=SONDA_TEST=true`, see the CI workflow): a library and
/// preferences of its own, no start-up animation, no news, no permission
/// prompts, and on PC the music plays into a silent output (the CI machines
/// have no sound card).
const sondaTestMode = bool.fromEnvironment('SONDA_TEST');
