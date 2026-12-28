# Dimensions

This project is a fork of the excellent SimplMaker by Atle Mo (https://simplmaker.com, source: https://github.com/atlemo/SimplMaker).
Please visit that project first: it is the original, and most people will want it rather than this fork. It is not affiliated
with or endorsed by the SimplMaker project.

---

<img src="docs/images/icon.png" width="110" align="right" alt="The Dimensions icon: a blue glass cube">

Dimensions is a Mac app for designing parts for 3D printing. The modelling comes from SimplMaker. This fork mostly adds things around
it, like a strength test and ray traced pictures. I work on it as a hobby and I am still adding and
fixing things.

![The Design workspace with a headphone stand in blue and white](docs/images/screenshot.webp)

## Strength test

![A shelf bracket with 22 kg on it. Its top corner is red and the app says it may break](docs/images/strength.webp)

You pick the face that is fixed and the face that carries the weight, and the app estimates whether the part will hold. The red areas
are closest to breaking. The bracket in the picture has 22 kg on it, which is a little too much.

The estimate depends on the walls, infill, filament and layer direction, and on whether the weight stays there for a long time. Real
prints vary. Please don't rely on it for anything where a failure could hurt someone.

## Ray traced pictures

![A twisted vase in shiny blue filament, close enough to see every printed layer](docs/images/raytraced-printed.webp)

The app made this picture. To get the layer lines right it slices the part with Bambu Studio, which you need to have installed. Without
Bambu Studio you can still make pictures with a smooth surface, in plastic, metal or glass.

## Getting ready to print

![The stand's three pieces on the printer's bed, with two warnings about round undersides](docs/images/print.webp)

The Print workspace suggests which side each piece should lie on and arranges the pieces on the bed. It also warns about things that
may go wrong, like a round underside or a tight fit. These checks follow simple rules and can miss things. When you are done, you can
open the result in Bambu Studio and look at it there before printing.

## Other things it can do

- Move a piece and see what it bumps into
- Split a part that is too big for the bed, with connectors to join it again
- Make a simple mold for casting copies (experimental)
- Add bolts with their holes, snap lids, hinges and Gridfinity bins
- Trace the outline of a flat object from a photo on a sheet of paper
- Let an AI assistant such as Claude work on the open part (off by default)

It opens `.simplmaker` files, and your parts stay on your own Mac.

## Building it

There is no download yet. To build it yourself you need an Apple silicon Mac with macOS 15 or later, and Xcode 26 or later.

```sh
brew install cmake ninja
git clone https://github.com/pneumothorax6125/Dimensions.git
cd Dimensions
scripts/build-occt.sh             # the geometry library. Slow, 30 to 60 minutes, but only once
scripts/build-netgen.sh           # the strength test's library, also once
scripts/bundle-app.sh --open      # makes dist/Dimensions.app and opens it
```

To use Xcode, run the two library scripts first, then open `Dimensions.xcodeproj` and run **DimensionsApp**. The tests run with
`swift test`.

An app built this way sends no statistics and doesn't check for updates.

## The code

It is written in Swift, with SwiftUI and Metal. The main parts, all in `Sources`:

- `CKernel` and `CADKernel` do the solid geometry, using OpenCASCADE.
- `CADCore` stores the part, with its sketches, named sizes and list of steps.
- `CADStress` and `CMesher` are the strength test. Netgen cuts the part into small pieces, and a solver written for Dimensions
  calculates the stress in them.
- `Dimensions` is the app, including the windows, the 3D view and the ray tracer.

There is more in [docs/FEATURE-NOTES.md](docs/FEATURE-NOTES.md).

If you find a bug or have an idea, please [open an issue](https://github.com/pneumothorax6125/Dimensions/issues). There are a few notes
in [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Dimensions is under the [GNU GPL](LICENSE), version 3 or later. SimplMaker is © 2026 Atle Mo, and the changes made here are
© 2026 pneumothorax6125. The SimplMaker name and icon belong to that project and aren't part of the license, as
[TRADEMARK.md](TRADEMARK.md) explains.

Besides SimplMaker, it uses these projects:

| What | Used for | License |
|---|---|---|
| [OpenCASCADE](https://dev.opencascade.org) (with DelaBella and FlexLexer.h) | Solid geometry | LGPL-2.1 with the OCCT exception (MIT, BSD) |
| [Netgen](https://ngsolve.org), changed by `scripts/netgen-patches` | The strength test's mesh | LGPL-2.1 |
| [Sparkle](https://sparkle-project.org) | Updates | MIT |
| [TelemetryDeck](https://github.com/TelemetryDeck/SwiftSDK) | Statistics, unused in your own build | MIT |
| [Lucide](https://lucide.dev) and Feather | Small icons | ISC and MIT |
| [Instrument Sans](https://github.com/Instrument/instrument-sans) | Lettering in drawings | OFL 1.1 |
| [openGrid](https://www.opengrid.world/guides/) by David D | Sizes of the openGrid snap | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| [Poly Haven](https://polyhaven.com) | Rooms that light the ray traced pictures | CC0 |

OpenCASCADE and Netgen are separate library files inside the app, and you can replace them with your own builds. The full license texts
are in the app, under **Dimensions → About Dimensions**. The tests compare the strength test's answers with
[CalculiX](http://www.calculix.de) (GPL-2), which isn't part of the app.

You can open the headphone stand from the pictures yourself. It is in [docs/examples](docs/examples/headphone-stand.dimensions).
