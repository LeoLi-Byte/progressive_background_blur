# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project state

`progressive_background_blur` exposes a progressive (gradient/feathered) backdrop blur — the Figma **Effects → Background blur → Progressive** (Start/End) effect. Key facts:

- The blur is implemented as a **pure-Dart Flutter package**: `pubspec.yaml` has no `plugin:` section and there is no native code anywhere in the package. Do not reintroduce method-channel/native plumbing for blur features — extend the widget and fragment shader instead.
- The supported platform list (android/ios/linux/macos/windows, **web deliberately excluded**) is declared via the **top-level `platforms:` map in `pubspec.yaml`** — not via plugin registration. pana reads this field to assign pub.dev platform tags; do not add `web:` to it. Web builds still compile (pure Dart) and the widget then renders `child` unchanged via the `isShaderFilterSupported` degradation path.
- The only consumer-facing API is the `ProgressiveBlur` widget (`lib/widget/progressive_blur.dart`), rendered through the fragment shader `lib/shaders/progressive_blur.frag` registered under `flutter.shaders` in `pubspec.yaml`. The old `getPlatformVersion()` method-channel template and its platform-interface dependency/tests have been removed; do not restore them.
- The example app (`example/lib/main.dart`) is a `ProgressiveBlur` demo with a bottom blur toolbar and an End sigma slider. Example host runners exist under `example/{android,ios,linux,macos,windows}`; there are no native plugin dirs at the package root and none are expected.

## Commands

Run from the package root unless noted:

```bash
flutter pub get
flutter analyze                      # strict-casts + strict-inference; warnings treated seriously
flutter test                         # unit/widget tests in test/
flutter test test/progressive_blur_test.dart
flutter test --plain-name 'zero sigma renders child directly'
dart format .                        # page width is 120 (analysis_options.yaml: formatter.page_width)
flutter pub publish --dry-run        # validate the pub.dev archive before releasing

cd example
flutter pub get
flutter analyze                      # example/analysis_options.yaml includes the root options
flutter test                         # example smoke test: example/test/widget_test.dart
flutter run -d <device-id>           # manual shader/widget verification
flutter run --no-enable-impeller     # exercise the Skia/no-blur degradation path
```

Shader compilation happens at build time, not during `flutter analyze` or `flutter test`. The current widget tests all use zero sigma, so they cover only the direct-child/placeholder and sizing paths and never build `_ShaderBackdropBlur`. Verify shader and uniform changes with a device build of the example; a shader compile error surfaces as an asset-build failure.

## Release process

- Bump the package version in `pubspec.yaml` and the demo app version in `example/pubspec.yaml` (`X.Y.Z+build`) together. The README dependency snippets use `^1.0.0`, so they normally need no change for a patch/minor release.
- Turn the `Unreleased` section at the top of `CHANGELOG.md` into `## X.Y.Z`. Entries are English-only; never append translations inside the file.
- Commit and push a **bare-version tag** such as `1.0.2` (no `v` prefix). `.github/workflows/release.yml` triggers on tags matching `[0-9]+.[0-9]+.[0-9]+*`, extracts the matching `## X.Y.Z` section from `CHANGELOG.md`, and creates a GitHub Release. A `v`-prefixed tag does not match a CHANGELOG heading and produces a generic release body.
- pub.dev publication is manual (the workflow only creates the GitHub Release): run `flutter pub publish --dry-run`, then `flutter pub publish` from the package root.

## Architecture

Public entry point is the barrel `lib/progressive_background_blur.dart`, which exports `widget/progressive_blur.dart`.

### Blur rendering pipeline (all in `lib/widget/progressive_blur.dart`)

1. `ProgressiveBlur` (StatefulWidget) — public API: `begin`/`end` (`AlignmentGeometry`, default top→bottom), `sigmaStart`/`sigmaEnd` (passed to the shader unchanged in backdrop-texture/physical pixels; clamped to the Figma range 0–`ProgressiveBlur.maxSigma` (100), inclusive), optional `child`. Holds the static, lazily-loaded `ui.FragmentProgram` and an in-flight load Future so concurrent instances share it; `ProgressiveBlur.precache()` should be called before `runApp()` to precompile it. `precache()` rethrows load failures and clears the in-flight future so a later call can retry, while the widget's automatic load swallows the failure and stays on the unblurred path.
2. `build()` resolves `AlignmentDirectional` against `Directionality`, passes sigmas through unchanged (written to the shader as-is in backdrop-texture/physical pixels), and reads the logical view size from `MediaQuery.sizeOf(context)` (so rotation/window resize auto-rebuilds the node; an ancestor that overrides `MediaQuery.size` will skew the gradient mapping). Unsupported backends, pending shader loads, and zero sigma return the child (or a `SizedBox.shrink()` placeholder) directly.
3. `_ShaderBackdropBlur` (SingleChildRenderObjectWidget) → `_RenderShaderBackdropBlur` (RenderProxyBox, `alwaysNeedsCompositing`) pushes a `BackdropFilterLayer` in `paint()`. The widget's global position is read once per paint and mapped to normalized coordinates inside the full-screen backdrop snapshot; begin/end alignments are interpolated into that 0..1 space and clamped to the visible region.
4. The filter is one `ui.ImageFilter.compose` of two `ui.ImageFilter.shader` passes (horizontal then vertical) — a separable Gaussian. The two `FragmentShader` instances are constructed once per RenderObject and disposed in `RenderObject.dispose`; all render parameters are updated together by `_RenderShaderBackdropBlur.update()`, which marks paint once. The compose filter is **recreated on every paint, after uniforms are written**: the engine's `_FragmentShaderImageFilter.nativeFilter` is a `late final` whose `as_image_filter()` memcpys (snapshots) the current uniforms on first conversion, so reusing one `ImageFilter` freezes the parameters and property changes never reach the screen.

### Shader uniform contract (Dart ↔ GLSL — edit in lockstep)

In `progressive_blur.frag`, the engine auto-fills/binds the first two declarations: float index 0–1 = `u_size` (vec2, backdrop texture size), and the `u_texture` sampler. Dart (`_configureShader`) must set the rest by exact index:

| Index | Uniform | Meaning |
| --- | --- | --- |
| 2 | `u_sigma_start` | sigma at `u_begin`, physical pixels |
| 3 | `u_sigma_end` | sigma at `u_end`, physical pixels |
| 4 | `u_direction` | 0 = horizontal pass, 1 = vertical pass |
| 5–6 | `u_begin` | gradient start, normalized coords in the backdrop texture |
| 7–8 | `u_end` | gradient end, normalized coords (y top-down, matching `FlutterFragCoord`) |

Other shader facts: kernel radius is `3σ`, hard-capped at 127 (255 taps including center); the fragment loop is a fixed upper bound with `break` (GLSL requires constant loop bounds); symmetric ± taps share one Gaussian weight; gradient `t` is the projection onto the begin→end axis; under the OpenGLES Impeller backend the sample y is flipped (`IMPELLER_TARGET_OPENGLES`) while `FlutterFragCoord().y` stays top-down. Documented widget limitations (see the class doc comment) include: pure-compositor translation ancestors (`AnimatedSlide`, `FractionalTranslation`) don't repaint the node, non-translate ancestor transforms are unsupported, and partially off-screen widgets remap the gradient to the visible rect rather than the full Figma semantics.

## Code conventions (from analysis_options.yaml)

- Explicit types everywhere: `always_specify_types` and `type_annotate_public_apis` are on; no `var` / type-omitting `final` for locals, no untyped public signatures.
- `strict-casts` and `strict-inference` are enabled — no implicit `dynamic`; cast nullable to non-nullable explicitly.
- Single quotes, mandatory trailing commas in multi-line collections/arguments, ordered directives (`directives_ordering`), constructors before other members.
- Format with `dart format` at 120 columns, not 80.
- Doc comments for the package's own APIs (including the shader) are written in Chinese; match that language when extending existing documentation.
- In Dart files, use `///` for every comment, including implementation notes inside function and method bodies; do not use `//` line comments. GLSL (`*.frag`) is unaffected.
- `README.md` and `README-ZH.md` are parallel English and Chinese user docs; update both when public APIs, parameters, platform support, or limitations change.
