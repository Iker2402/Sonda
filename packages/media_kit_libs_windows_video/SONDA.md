# media_kit_libs_windows_video 1.0.11, patched for Sonda

Only `windows/CMakeLists.txt` changes: it bundles the full libmpv from
shinchiro's mpv-winbuild-cmake (SourceForge, `mpv-player-windows/libmpv`)
instead of media-kit's 2023 build.

media-kit's build was compiled with `--disable-filters`: its ffmpeg only has
`equalizer`, `volume`, `aresample`, `join`, `anull`, `abuffer` and
`abuffersink`. Sonda's 360° sound and Realce need `pan`, `afir`, `amovie`,
`aeval`, `asplit`, `amix`, `highpass`, `alimiter` and the soxr resampler.

The archive is the plain x86_64 build (not `-v3`), so it runs on old CPUs
without AVX2. The DLL is bigger (about 120 MB, ~32 MB compressed); Windows
only loads the pages it uses.

To update it: put the new archive name and its MD5 in `LIBMPV` and
`LIBMPV_MD5`, and the same name in `.github/workflows/build.yml`
(`LIBMPV_ARCHIVE`). CI checks the result with `test/libmpv_test.dart`.
