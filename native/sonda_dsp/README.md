# sonda_dsp

Native helpers for Sonda, loaded with `dart:ffi` (`lib/services/fusion/stretch.dart`).

- `sonda_stretch`: time-stretch and pitch-shift with
  [Signalsmith Stretch](https://github.com/Signalsmith-Audio/signalsmith-stretch) 1.3.2
  (MIT, `third_party/signalsmith-stretch`) on
  [Signalsmith Linear](https://github.com/Signalsmith-Audio/linear) 0.6.6
  (MIT, `third_party/signalsmith-linear`, only `fft.h` and `stft.h`).

Built by `linux/CMakeLists.txt`, `windows/CMakeLists.txt` and the Android
Gradle build (`android/app/build.gradle.kts`, `externalNativeBuild`).
To build it alone (tests):

```
cmake -S native/sonda_dsp -B build/sonda_dsp -DCMAKE_BUILD_TYPE=Release
cmake --build build/sonda_dsp
```
