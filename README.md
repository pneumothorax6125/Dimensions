# Dimensions

This project is a fork of the excellent SimplMaker by Atle Mo (https://simplmaker.com, source: https://github.com/atlemo/SimplMaker).
Please visit that project first: it is the original, and most people will want it rather than this fork. It is not affiliated
with or endorsed by the SimplMaker project.

---

<img src="docs/images/icon.png" width="110" align="right" alt="The Dimensions icon: a blue glass cube">

**Find out if your part will break before you print it.**

Dimensions is a Mac app for designing things you 3D print. Drawing the part is only the start. You can hang a weight on it, see where
it would snap, lay it out on the printer's bed, and look at a picture of the finished print, layer lines included. Nothing has been
printed yet.

![The Design workspace with a cube modelled on the NumPy logo](docs/images/screenshot.webp)

## Will it hold?

![A shelf bracket with 22 kg on it. Its top corner is red and the app says it may break](docs/images/strength.webp)

Click the face that's screwed to the wall. Click the face that carries the weight. Type 22 kg and press Run.

This bracket may break: the corner by the wall is red, and the app says it could give way at 94 % of that weight. **Show Weakest
Spot** takes you there, and **What Would Fix It** looks for a change that helps.

It knows this is a print and not a solid block. The walls, the infill, the filament and the direction of the layers all count, and so
does time, because plastic slowly gives when a weight stays on it. It can even check whether double-sided tape would let go first.

It's still an estimate. Don't hang anything over your head because an app said so.

## See it before it exists

<table>
<tr>
<td width="50%"><img src="docs/images/raytraced.webp" alt="The cube, ray traced, with smooth faces"></td>
<td width="50%"><img src="docs/images/raytraced-printed.webp" alt="The same cube close up, ray traced with the layer lines of a real print"></td>
</tr>
<tr>
<td align="center">Ray traced</td>
<td align="center">Ray traced, as it would print</td>
</tr>
</table>

Both pictures come straight out of the app. The lines on the right aren't a texture. Dimensions has Bambu Studio slice the part, then
builds every line of plastic and ray traces that. You need Bambu Studio installed for it.

## Get it off the screen

![The cube in pieces on the printer's bed, with one warning about a wide flat roof](docs/images/print.webp)

The Print workspace turns each piece the way it should print and sets it on your printer's bed. It warns you in plain words: this roof
is too wide to print in the air, these two pieces will be a tight fit. When you're happy, one button opens it all in Bambu Studio.

## And also

- **Does it move?** Slide a piece and see what it hits on the way.
- **Too big for the bed?** Split cuts the part up and adds the connectors that join it again.
- **Need ten of them?** Mold makes a printable mold, so you can cast copies. This one is still experimental.
- **Nuts and bolts.** Add a bolt and its hole comes with it. There are snap lids, hinges and Gridfinity bins too.
- **Copy a real object.** Photograph something flat on a sheet of paper and get its outline at the right size.
- **Ask Claude.** An AI assistant can build and change the part while you watch. It's off until you switch it on.
- **Change your mind.** Give a size a name, change the number later, and the whole part follows.

No account, no cloud, no price. Your parts are files on your own Mac, and your old `.simplmaker` files open too.

## Try it

There's no download yet, so for now you build it. You need an Apple silicon Mac with macOS 15 or later, and Xcode 26 or later.

```sh
brew install cmake ninja
git clone https://github.com/pneumothorax6125/Dimensions.git
cd Dimensions
scripts/build-occt.sh             # the geometry library. Slow, 30 to 60 minutes, but only once
scripts/build-netgen.sh           # the strength test's library, also once
scripts/bundle-app.sh --open      # makes dist/Dimensions.app and opens it
```

Prefer Xcode? Run the two library scripts first, then open `Dimensions.xcodeproj` and run **DimensionsApp**. The tests run with
`swift test`.

An app you build this way doesn't phone home: no statistics and no update checks.

## Looking inside

It's Swift, SwiftUI and Metal. The code is in `Sources`, from the bottom up:

- `CKernel` and `CADKernel` do the solid geometry, with OpenCASCADE underneath.
- `CADCore` holds the part itself: sketches, named sizes and the list of steps.
- `CADStress` and `CMesher` are the strength test. Netgen cuts the part into small pieces and Dimensions' own solver does the rest.
- `Dimensions` is the app: the windows, the drawing on screen and the ray tracer.

[docs/FEATURE-NOTES.md](docs/FEATURE-NOTES.md) goes into detail.

Found a bug or have an idea? [Open an issue](https://github.com/pneumothorax6125/Dimensions/issues), and have a quick look at
[CONTRIBUTING.md](CONTRIBUTING.md) first.

## License

Dimensions is under the [GNU GPL](LICENSE), version 3 or later. SimplMaker is © 2026 Atle Mo, and the changes made here are
© 2026 pneumothorax6125. The SimplMaker name and icon belong to that project and aren't part of the license, as
[TRADEMARK.md](TRADEMARK.md) explains.

It stands on other people's work:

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

OpenCASCADE and Netgen are separate library files inside the app, so you can swap in your own builds. The full license texts are in the
app, under **Dimensions → About Dimensions**. [CalculiX](http://www.calculix.de) (GPL-2) double-checks the strength test's answers in
the tests, and isn't part of the app.

The cube in the pictures is modelled on the [NumPy](https://numpy.org) logo. NumPy has nothing to do with this project.
