# Workspaces by job: Design, Strength, Print, Render, Mold

The user's decisions, 2026-12-19.

**Why.** Useful features (printer bed, weight, Check for Printing, print preview, the stress test) are spread over the View
menu, the status bar and the command palette, and keep being missed. Workspaces should gather what one job needs.

**What a workspace is.** A focused view of the same part, not a stage you finish and leave. Each shows what is relevant to its
job; a control can appear in several (filament type and colour in Design, Strength and Print; colours in Design and Render).
Work moves back and forth between them, changing a few things at a time. Nothing is lost by switching.

**The floating workspace button** (bottom right; there is no top bar) offers, in the order of the usual flow:
Design, Sketch, Strength, Print, Render, Mold.

**Strength** — does the part hold up in use? Its own workspace, not part of printing. Hold faces, push with weights in
different directions, see the heat map, the bend and the safety margin. Several named tests per part ("3 kg straight down",
"pushed sideways"), switched between and compared; the weakest is pointed out. Reads each body's filament. Coming back after
a change runs the tests again.

**Print** — will it print, and send it. Bed always shown, weight and cost visible, Check for Printing, the FDM print preview,
filament, Lay on Floor, and the hand-off to Bambu Studio. Split (cutting a part too big for the bed) is entered from Print,
like Sketch from Design, and is no longer in the floating button.

**Render** and **Mold** stay as they are. Mold keeps its name.

**Names:** Design, Strength, Print, Render, Mold (and Split, from Print).

Mac only for Strength and Print, like Check for Printing. The layout moves away from upstream SimplMaker; merging Atle's
updates will take more care (accepted).
