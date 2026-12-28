# Dimensions

This project is a fork of the excellent SimplMaker by Atle Mo (https://simplmaker.com, source: https://github.com/atlemo/SimplMaker).
Please visit that project first: it is the original, and most people will want it rather than this fork. It is not affiliated
with or endorsed by the SimplMaker project.

---

<img src="docs/images/icon.png" width="128" alt="The Dimensions icon: a blue glass cube">

Dimensions is a native, **parametric** CAD app for the Mac, for people who design parts to 3D print. You sketch, extrude, fillet and
chamfer, and every size can use named parameters, so changing one number rebuilds the whole part. Then you test the part, get it
ready to print and make a picture of it, all in the same window. It is free and open source, with no account, no subscription and
no cloud: your parts are plain files on your Mac.

![Dimensions with a cube modelled on the NumPy logo open, and the browser, parameters, colours and timeline around it](docs/images/screenshot.webp)

It runs on macOS 15 or later on Apple silicon. There is no download yet, so you [build it yourself](#build-it-yourself).

## What it does

The app is divided into workspaces, one for each stage of the work:

- **Design:** draw the part with sketches, shapes and a timeline of steps you can go back and change. There are bolts with their holes,
  snap lids, hinges, screw posts and Gridfinity bins ready to use, and a drawing with sizes to print or save as a PDF.
- **Test:** see whether the part holds a weight and where it is weakest, and whether its moving pieces run without hitting anything.
  The results are estimates: don't trust them with anyone's safety.
- **Print:** lay the part on the bed, check it for printing problems, see its layers and weight, and open it in Bambu Studio.
- **Split:** cut a part that is too big for the bed into pieces, with connectors to join them.
- **Render:** show the part on a floor, in a light you set, and save a picture.
- **Mold** (experimental): make a printable mold of a part, to cast copies of it.

AI assistants such as Claude can also read and change the open part, if you turn that on in Settings. It is off until you do.

Dimensions opens SimplMaker's `.simplmaker` files, and saves its own as `.dimensions`.

## Build it yourself

You need a Mac with Apple silicon, Xcode 26 or later (Swift 6.2), and CMake and Ninja to build two libraries once:

```sh
brew install cmake ninja
git clone https://github.com/pneumothorax6125/Dimensions.git && cd Dimensions
scripts/build-occt.sh                  # once: builds OpenCASCADE 8.0.1 into ThirdParty/occt (30 to 60 minutes)
scripts/build-netgen.sh                # once: builds Netgen, for the strength test, into ThirdParty/netgen
scripts/bundle-app.sh --debug --open   # builds dist/Dimensions.app and launches it
```

Launch the bundle rather than using `swift run`: the bundle declares the `.dimensions` document type, which Open Recent, autosave and
versions depend on. You can also open `Dimensions.xcodeproj` in Xcode, choose the **DimensionsApp** scheme and press ⌘R.
`Sources/Dimensions` is a synchronized folder, so new Swift files there join the app without being added to the project.

```sh
swift test                 # unit and integration tests
scripts/test-kernel.sh     # the C-level kernel test (also runs on Linux)
scripts/bundle-app.sh      # a release build, ad-hoc signed, in dist/
```

A build you make yourself doesn't look for updates and sends no usage statistics.

The version comes from `VERSION`, and the build number from the commit count.

## Architecture

| Layer | What | Where |
|---|---|---|
| App | SwiftUI panels, AppKit + Metal viewport with GPU ID-buffer picking | `Sources/Dimensions` |
| Core | Expressions with units, parameters, sketch model, constraint solver, document model. Pure Swift with no dependencies. | `Sources/CADCore` |
| Kernel (Swift) | Wrappers and the timeline **regenerator** | `Sources/CADKernel` |
| Kernel (C API) | Plain C API over OpenCASCADE, with persistent face/edge naming | `Sources/CKernel` |
| OpenCASCADE 8 | Minimal build, linked as the replaceable `libDimensionsOCCT.dylib` | `ThirdParty/occt` (built by `scripts/build-occt.sh`) |
| Netgen 6.2 | The strength test's mesh generator, linked as replaceable libraries | `ThirdParty/netgen` (built by `scripts/build-netgen.sh`) |

Faces and edges have **persistent names** built from stable IDs and the kernel's history. For example, an extrusion's top face is `plate.end`, and the edge between two of its sides is `plate.side.L0|plate.side.L1`. Features refer to geometry by these names, so a fillet stays on the right edge when you change the dimensions upstream.

See [PLAN.md](PLAN.md) for the design notes and roadmap, and [docs/FEATURE-NOTES.md](docs/FEATURE-NOTES.md) for how each feature behaves.
Both began as SimplMaker's, and [SimplMaker's documentation](https://simplmaker.com/docs/) explains the basics the two apps share.

## Contributing

Dimensions is a personal project. If a bug is in SimplMaker too, or an idea would suit both apps, please take it to
[SimplMaker](https://github.com/atlemo/SimplMaker) first. Please don't send it bugs that only Dimensions has.

## License

Dimensions is free software: you can redistribute it and change it under the terms of the
[GNU General Public License](LICENSE), version 3 or later. SimplMaker is copyright © 2026 Atle Mo; the changes made in Dimensions are
copyright © 2026 pneumothorax6125.

The name **SimplMaker** and its app icon are not covered by the GPL and belong to the original project: see [TRADEMARK.md](TRADEMARK.md).
Dimensions has a name and an icon of its own.

Dimensions builds on other free software, whose licenses are shown under **Dimensions → About Dimensions** (the texts are in
`Sources/Dimensions/LicenseTexts.swift`):

- [OpenCASCADE Technology](https://dev.opencascade.org), the geometry kernel: LGPL-2.1 with the OCCT exception. It is built unmodified
  and linked as a separate library, `libDimensionsOCCT.dylib`, so you can replace it with your own build, made with
  `scripts/build-occt.sh`. The parts of OCCT that Dimensions uses include DelaBella (MIT) and flex's `FlexLexer.h` (BSD).
- [Netgen](https://ngsolve.org) 6.2.2608, the strength test's mesh generator: LGPL-2.1, linked as replaceable libraries
  (`libnglib.dylib`, `libngcore.dylib`). Built by `scripts/build-netgen.sh` with a few small changes, in `scripts/netgen-patches/`.
  The strength test's solver is Dimensions' own. CalculiX (GPL-2) is built by `scripts/build-calculix.sh` only to check that
  solver in the tests; it is never part of the app.
- [Sparkle](https://sparkle-project.org) for updates (MIT) and the [TelemetryDeck SDK](https://github.com/TelemetryDeck/SwiftSDK) (MIT).
- The small line icons are from [Lucide](https://lucide.dev) (ISC; parts from Feather, MIT).
- The letters of Drawing With Sizes are [Instrument Sans](https://github.com/Instrument/instrument-sans) (SIL Open Font License 1.1; the
  text is in `Sources/Dimensions/Resources/Fonts/OFL.txt`).
- The openGrid Snap (Mounts) follows the sizes of [openGrid](https://www.opengrid.world/guides/) by David D
  ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)); the shape is Dimensions' own.
