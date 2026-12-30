# Contributing to Dimensions

Thank you for wanting to help. Dimensions is a personal project and a fork of [SimplMaker](https://github.com/atlemo/SimplMaker) by
Atle Mo. It is free software (GPL-3.0-or-later).

## Here or at SimplMaker?

- If the bug is in SimplMaker too, or the idea would suit both apps, please take it to
  [SimplMaker](https://github.com/atlemo/SimplMaker/issues), so that everyone gets it. Read its own contributing guide first.
- If it is only in Dimensions, it belongs here. Please don't send it to SimplMaker, which has nothing to do with this fork.

## Before you start

- **Bugs:** open an issue with what you did, what you expected, what happened, your macOS version and the Dimensions version
  (Dimensions → About Dimensions). A `.dimensions` file that shows the problem is worth a thousand words; you can attach it.
- **Features and larger changes:** open an issue first, so we can agree on the idea before you spend a weekend on it. Some good
  ideas will not fit.
- **Questions:** [SimplMaker's documentation](https://simplmaker.com/docs/) explains the basics the two apps share; for the rest, open
  an issue here.

## Building and testing

The build steps are in the [README](README.md). Before you open a pull request:

```sh
scripts/test.py quick      # after a change: most of the tests, in about a minute; opens no windows
scripts/test.py slow       # once at the end: the slow ones, and those that open windows
swift test                 # or all Swift tests in one go
scripts/test-kernel.sh     # the C kernel test, if you touched Sources/CKernel
```

A change in behaviour comes with a test. A change in how a feature behaves is also noted in `docs/FEATURE-NOTES.md`.

## Code

- Match the code around yours: naming, comment density and idiom. Comments say why, not what.
- `Sources/CADCore` is pure Swift with no UI and no kernel; keep it that way. Geometry that needs OpenCASCADE goes through
  `Sources/CKernel` and `Sources/CADKernel`.
- Keep dependencies out unless they are really needed, and only ones whose license works with the GPL.
- Anything that sends data over the network needs a good reason, and the pull request has to say what is sent and where.
- Your copyright line and the SPDX identifier go at the top of new source files. Leave the lines in existing files as they are:

  ```swift
  // Copyright © <year> <your name>
  // SPDX-License-Identifier: GPL-3.0-or-later
  ```

## License of your contribution

Dimensions is licensed under the GPL, version 3 or later, and your contribution is too. By sending a pull request you certify the
[Developer Certificate of Origin](https://developercertificate.org): that you wrote the change or have the right to submit it under
this license. Say so by signing off your commits (`git commit -s`), which adds a `Signed-off-by:` line.

## Name and icon

The SimplMaker name and icon belong to the original project, so please don't use them for a modified version: see
[TRADEMARK.md](TRADEMARK.md).
