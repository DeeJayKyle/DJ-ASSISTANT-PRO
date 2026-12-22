# Third-party licences

DJ Assistant 3.x is a Flutter app (`dj_assistant_flutter/`). This lists the Dart packages in `pubspec.lock` that can be compiled into it (direct and transitive; test-only packages left out), generated from each package's licence file. The Flutter SDK and Dart SDK are BSD-3-Clause.

Bundled binaries and assets:

| Component | Licence | Notes |
|---|---|---|
| FFmpeg (`assets/bin/ffmpeg.exe`) | LGPL-2.1-or-later | The LGPL Windows x64 build from [BtbN/FFmpeg-Builds](https://github.com/BtbN/FFmpeg-Builds), fetched and SHA-256-verified by `scripts/fetch_ffmpeg.ps1`, run as a separate program. Its licence ships beside it as `FFMPEG-LICENSE.txt`; source: [ffmpeg.org](https://ffmpeg.org/download.html) and the BtbN build scripts. |
| SQLite (via `sqlite3`) | Public domain | |
| Inter typeface | SIL Open Font License 1.1 | `assets/fonts/Inter-OFL.txt` |

Methods adapted from other projects (rewritten in Dart; no code is bundled from them):

| Project | Licence | What DJ Assistant uses |
|---|---|---|
| [CrateMate](https://github.com/zarrebarre/CrateMate), © 2026 Zack Lagerstrom | MIT | The Google Search, YouTube Music and YouTube lookups with their matching rules and race (`lib/online/youtube_music.dart`, `lib/services/cloud/tag_match.dart`, `tag_race.dart`), the DJ genre list (`lib/core/genres.dart`), the file tools and file-name rules (`lib/services/files/file_tools.dart`, `lib/core/file_names.dart`), the look (`lib/ui/theme.dart`), cover art (`lib/services/cloud/cover_art.dart`), the fake-bitrate check's method and thresholds (`lib/core/transcode.dart`) and the two-pass duplicates by name (`lib/core/name_duplicates.dart`). |
| [ytmusicapi](https://github.com/sigma67/ytmusicapi), © sigma67 | MIT | How YouTube Music's web replies are laid out (`lib/online/youtube_music.dart`). |
| CrateLoom | Apache-2.0 | The DJ-mix tracklist patterns (timestamps, "ID - ID", remix credits) in `lib/services/cloud/mix_tracklist.dart`. Changed: rewritten in Dart, with a description-or-comments choice. Licence text: <https://www.apache.org/licenses/LICENSE-2.0>. |

CrateMate's licence:

```
MIT License

Copyright (c) 2026 Zack Lagerstrom

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

| Package | Version | Licence |
|---|---|---|
| archive | 4.6.0 | MIT |
| args | 2.7.0 | BSD-3-Clause |
| async | 2.13.1 | BSD-3-Clause |
| boolean_selector | 2.1.2 | BSD-3-Clause |
| characters | 1.4.1 | BSD-3-Clause |
| clock | 1.1.3 | Apache-2.0 |
| cnativeapi | 0.5.9 | MIT |
| code_assets | 2.1.0 | BSD-3-Clause |
| collection | 1.19.1 | BSD-3-Clause |
| cross_file | 0.3.5+5 | BSD-3-Clause |
| crypto | 3.0.8 | BSD-3-Clause |
| cryptography | 2.9.0 | Apache-2.0 |
| cupertino_icons | 1.0.9 | MIT |
| dbus | 0.7.15 | MPL-2.0 |
| desktop_drop | 0.8.4 | Apache-2.0 |
| fake_async | 1.3.3 | Apache-2.0 |
| ffi | 2.2.0 | BSD-3-Clause |
| file | 7.0.1 | BSD-3-Clause |
| file_selector | 1.1.0 | BSD-3-Clause |
| file_selector_android | 0.5.2+11 | Apache-2.0 |
| file_selector_ios | 0.5.3+7 | BSD-3-Clause |
| file_selector_linux | 0.9.4+1 | BSD-3-Clause |
| file_selector_macos | 0.9.5+2 | BSD-3-Clause |
| file_selector_platform_interface | 2.7.0 | BSD-3-Clause |
| file_selector_web | 0.9.5 | BSD-3-Clause |
| file_selector_windows | 0.9.3+6 | BSD-3-Clause |
| fixnum | 1.1.1 | BSD-3-Clause |
| flutter_riverpod | 3.4.3 | MIT |
| flutter_soloud | 5.2.2 | MIT |
| glob | 2.2.0 | BSD-3-Clause |
| hooks | 2.2.0 | BSD-3-Clause |
| http | 1.6.0 | BSD-3-Clause |
| http_parser | 4.1.2 | BSD-3-Clause |
| intl | 0.20.3 | BSD-3-Clause |
| jni | 1.1.2 | BSD-3-Clause |
| jni_flutter | 1.0.4+1 | BSD-3-Clause |
| jni_util | 1.0.0 | BSD-3-Clause |
| leak_tracker | 11.0.2 | BSD-3-Clause |
| leak_tracker_flutter_testing | 3.0.10 | BSD-3-Clause |
| leak_tracker_testing | 3.0.2 | BSD-3-Clause |
| lints | 6.1.0 | BSD-3-Clause |
| listen | 1.0.1 | BSD-3-Clause |
| logging | 1.3.0 | BSD-3-Clause |
| matcher | 0.12.20 | BSD-3-Clause |
| material_color_utilities | 0.13.0 | Apache-2.0 |
| meta | 1.19.0 | BSD-3-Clause |
| native_toolchain_c | 0.19.5 | BSD-3-Clause |
| nativeapi | 0.5.9 | MIT |
| nativeapi_flutter | 0.5.9 | MIT |
| objective_c | 9.6.2 | BSD-3-Clause |
| package_config | 3.0.0 | BSD-3-Clause |
| path | 1.9.1 | BSD-3-Clause |
| path_provider | 2.1.6 | BSD-3-Clause |
| path_provider_android | 2.3.1 | BSD-3-Clause |
| path_provider_foundation | 2.6.0 | BSD-3-Clause |
| path_provider_linux | 2.2.2 | BSD-3-Clause |
| path_provider_platform_interface | 2.1.3 | BSD-3-Clause |
| path_provider_windows | 2.3.0 | BSD-3-Clause |
| petitparser | 7.1.0 | MIT |
| platform | 3.2.0 | BSD-3-Clause |
| plugin_platform_interface | 2.1.8 | BSD-3-Clause |
| posix | 6.5.4 | MIT |
| process | 5.0.6 | BSD-3-Clause |
| pub_semver | 2.2.1 | BSD-3-Clause |
| record_use | 1.1.1 | BSD-3-Clause |
| riverpod | 3.4.3 | MIT |
| source_span | 1.10.2 | BSD-3-Clause |
| sqlite3 | 3.8.0 | MIT |
| stack_trace | 1.12.2 | BSD-3-Clause |
| state_notifier | 1.0.0 | MIT |
| stream_channel | 2.1.4 | BSD-3-Clause |
| string_scanner | 1.4.1 | BSD-3-Clause |
| sync_http | 0.3.1 | BSD-3-Clause |
| term_glyph | 1.2.2 | BSD-3-Clause |
| test_api | 0.7.12 | BSD-3-Clause |
| typed_data | 1.4.0 | BSD-3-Clause |
| universal_platform | 1.1.0 | MIT |
| unorm_dart | 0.3.3 | MIT |
| uuid | 4.6.0 | MIT |
| vector_math | 2.4.4 | BSD-3-Clause |
| vm_service | 15.4.0 | BSD-3-Clause |
| web | 1.1.2 | BSD-3-Clause |
| webdriver | 3.2.0 | Apache-2.0 |
| window_manager | 0.6.0 | MIT |
| xdg_directories | 1.1.0 | BSD-3-Clause |
| xml | 7.1.0 | MIT |
| yaml | 3.1.4 | MIT |
