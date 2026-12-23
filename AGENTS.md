# Encore Desktop: notes for coding agents

The Linux and Windows app: a window shell around encore_core (d-safro/encore-core), where the screens, player and
server client live. Here: `lib/desktop/shell.dart` (sidebar that folds, top bar with centred search and
notifications, player bar, Now Playing/queue/lyrics panel), `shortcuts.dart`, `now_playing.dart`, `drag.dart`,
`notifications.dart`, `updater.dart`, `host.dart` (EncoreHost hooks), `lib/playback/desktop_audio.dart` (mpv
filters, volume, devices), `packages/just_audio_mpv` (just_audio on libmpv), `packages/audio_service_smtc`
(Windows media controls), `linux/` and `windows/` runners, `tools/` packaging. Read README.md.

## Hard rules
- Shared screens are changed in encore-core, not forked here.
- Mouse and keyboard first: right-click menus at the pointer, hover hints, focus rings, shortcuts listed in
  Settings › Desktop › Keyboard shortcuts and the README. Say "Click". Fit narrow windows (`test/shell_fit_test.dart`).
- `version:` in `pubspec.yaml` and `lib/version.dart` change together (`test/split_test.dart`).
- `encore_core` comes from git at a tag; remove a local `pubspec_overrides.yaml` and `flutter pub get` before
  committing.
- The application id `dev.safro.encore`, program name, desktop entry and Windows installer id never change (updates
  keep users' data).

## Checks
```bash
flutter pub get && flutter analyze && flutter test
flutter run -d linux
tools/linux/build.sh [--deb --arch]       # dist/
tools/flatpak/build.sh dist/encore-<v>-linux-x86_64.tar.gz
```
Fedora build deps: `clang cmake ninja-build gtk3-devel mpv-devel libsecret-devel libayatana-appindicator-gtk3-devel lld rpm-build inkscape`.

## Release
Push a `v*` tag: `.github/workflows/desktop.yml` builds and smoke-starts every package (tar.gz, rpm, deb, Arch,
Flatpak, Windows setup and zip) and attaches them to a draft release. A `ci-*` tag builds without releasing.

## Writing
Plain language; "Click". Commit as `d-safro <330074961+d-safro@users.noreply.github.com>`.
