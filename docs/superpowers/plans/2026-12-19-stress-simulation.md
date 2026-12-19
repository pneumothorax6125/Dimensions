# Stress Test (built-in FEA) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Stress Test" built into Dimensions: hold some faces of a body, push on others with a weight, and see the part coloured by stress, its bend, and a safety margin for the chosen filament, with results proven against textbook answers, a NAFEMS benchmark and CalculiX.

**Architecture:** Netgen's nglib (LGPL-2.1, built from source as a replaceable dylib, exactly like OpenCascade) turns a body's surface into tetrahedra through its STL path; a small C++ shim (`CMesher`) wraps it. A new Swift library `CADStress` upgrades the tetrahedra to 10-node quadratic elements, assembles the stiffness matrix and solves it with Accelerate's sparse Cholesky. The app turns a body plus picked faces into a model, runs it off the main thread, and draws the result as a coloured overlay. CalculiX is built only on the developer's machine and used only by tests, as a referee on identical meshes.

**Tech Stack:** Swift 6.2, SwiftPM, Swift Testing, Accelerate (Sparse Solvers), Metal, Netgen v6.2.2608 (nglib, C++17), CalculiX ccx 2.24 (tests only), OpenCascade V8_0_1 (already in the app).

**Spec:** No separate spec file. This plan is argued from the conversation of 2026-12-19 (the user and Claude): built in, not a separate program; Netgen for meshing; own solver on Accelerate; four kinds of proof (textbook answers, NAFEMS, CalculiX referee, mesh convergence); a safety margin, with a warning about layer lines.

## Global Constraints

- Every new source file starts with the header `// <one line on what it is>` / `// Copyright © 2026 pneumothorax6125` / `// SPDX-License-Identifier: GPL-3.0-or-later`.
- Units inside CADStress: millimetres, newtons, megapascals (E in MPa). No other units cross a function boundary. Kilograms exist only in the UI and become newtons with g = 9.81 m/s².
- macOS deployment target stays 15.0; arm64 only, as `scripts/build-occt.sh` does.
- Netgen is linked as `libnglib.dylib`, copied into `Dimensions.app/Contents/Frameworks` by `scripts/bundle-app.sh`, never linked statically (LGPL-2.1, same rule as OCCT in PLAN.md).
- CalculiX never ships, is never linked, and is never needed to build or run the app. Tests that use it are skipped when it is missing.
- Solver-level types are not Codable and not UI-aware; only `StressSetup` (CADCore) is stored in documents.
- UI copy is plain words: "Hold", "Push", "weight", "bend", "safety margin"; never "boundary condition", "von Mises", "FEA" in labels (the help text may name von Mises once).
- Tests use Swift Testing (`@Test`, `#expect`), as the rest of the project does.
- Commit as pneumothorax6125; every commit ends with the session's Co-Authored-By and Claude-Session trailers.
- Red before green for every bug found while doing this work (the user's rule).

## Review Focus

1. A part that is not held, or held so it can still slide or spin (only one face held on its side, say): the user expects a plain message ("Hold at least one face" / "The part can still move: hold another face"), never a crash, a hang or meaningless colours. Pinned in Task 4.
2. Thin printed walls (1.2–2 mm) with the automatic element size: the user expects a sensible answer, not a wall one element thick that is far too stiff. Pinned in Task 7 (thin plate within 5 % of the formula).
3. A big or detailed part: the user expects either a result within about half a minute or a clear "too detailed, try Coarse", never a frozen app or a memory blow-up. Pinned in Task 2 (size estimate refuses before meshing) and Task 8 (runs off the main thread, can be cancelled).
4. The part is edited after a run: the user expects the old colours to go away or be marked out of date, never painted onto the new shape. Pinned in Task 9.
5. A weight given in kg pushing "Down" on a sloped or vertical face: the user expects that many kg of gravity straight down (kg × 9.81 N along −Z), not along the face. Pinned in Task 8. Same task: a filament printed with less than 100 % infill gets a line saying the real part is weaker than a solid one.

---

## Phase A: the engine and its proof (Tasks 1–6, no UI)

### Task 1: Build Netgen and mesh a cube

**Files:**
- Create: `scripts/build-netgen.sh`
- Create: `Sources/CMesher/DimensionsMesher.cpp`, `Sources/CMesher/include/DimensionsMesher.h`
- Modify: `Package.swift` (new target `CMesher`, new library target `CADStress`, new test target `CADStressTests`)
- Create: `Sources/CADStress/VolumeMesher.swift` (only the cube smoke path in this task)
- Test: `Tests/CADStressTests/VolumeMesherTests.swift`

**Interfaces:**
- Produces (C, `DimensionsMesher.h`):
  - `typedef struct SMTetMesh { uint32_t nodeCount; double *positions; uint32_t tetCount; uint32_t *tets; uint32_t triangleCount; uint32_t *triangles; } SMTetMesh;` (indices 0-based; `tets` 4 per tet, `triangles` 3 per boundary triangle, outward)
  - `SMTetMesh *sm_mesh_surface(const double *xyz, uint32_t triangleCount, double maxSize, double minSize, const double *refinePoints, const double *refineSizes, uint32_t refineCount, int closeEdges, char *error, size_t errorSize);` (`xyz` = 9 doubles per input triangle; returns NULL with a message on failure)
  - `void sm_tet_mesh_free(SMTetMesh *mesh);`
- Produces (Swift): `struct SurfaceMesh { var positions: [SIMD3<Double>]; var triangles: [SIMD3<UInt32>]; var triangleFace: [UInt32] }` in `Sources/CADStress/SurfaceMesh.swift`.

- [ ] **Step 1: Write `scripts/build-netgen.sh`** cloning tag `v6.2.2608` into `.build-netgen/src-v6.2.2608`, configuring with `-G Ninja -DCMAKE_BUILD_TYPE=Release -DUSE_GUI=OFF -DUSE_PYTHON=OFF -DUSE_OCC=OFF -DUSE_SUPERBUILD=OFF -DUSE_MPI=OFF -DUSE_NATIVE_ARCH=OFF -DNGLIB_LIBRARY_TYPE=SHARED -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0`, installing into `ThirdParty/netgen` (`lib/`, `include/`), and setting the dylib's install name to `@rpath/libnglib.dylib`; the libraries nglib links (libngcore, etc.) get the same treatment. Header comment says why it is a dylib (LGPL-2.1).
- [ ] **Step 2: Run it.** Run: `scripts/build-netgen.sh`. Expected: exit 0, `ThirdParty/netgen/lib/libnglib.dylib` exists, `otool -D` shows `@rpath/libnglib.dylib`. If the build fails on this SDK, stop and report the exact error to the user before patching Netgen.
- [ ] **Step 3: Write the failing test** `aCubeBecomesTetrahedra`: a 10 mm cube as 12 triangles goes through `VolumeMesher.tetrahedra(of:maxSize: 3)`; expect `tets.count > 50`, the summed tet volume `== 1000` within `1e-6` relative, every tet with positive volume, and every boundary triangle's corners on the cube's surface.
- [ ] **Step 4: Run it.** Run: `swift test --filter VolumeMesherTests`. Expected: fails to compile (`VolumeMesher` not found).
- [ ] **Step 5: Implement `sm_mesh_surface`** with `Ng_Init`, `Ng_STL_NewGeometry`, `Ng_STL_AddTriangle` per triangle, `Ng_STL_InitSTLGeometry`, `Ng_NewMesh`, `Ng_RestrictMeshSizePoint` per refine point, `Ng_STL_MakeEdges`, `Ng_STL_GenerateSurfaceMesh`, `Ng_GenerateVolumeMesh` (`maxh`, `minh`, `closeedgeenable`, `optvolmeshenable = 1`, `second_order = 0`), then copies points (1-based in Netgen, 0-based out), volume elements and surface elements; and `VolumeMesher.tetrahedra(of: SurfaceMesh, maxSize: Double) throws -> (positions: [SIMD3<Double>], tets: [SIMD4<UInt32>], boundary: [SIMD3<UInt32>])` calling it. Netgen keeps global state: serialise calls with one lock in the shim.
- [ ] **Step 6: Run it.** Expected: PASS.
- [ ] **Step 7: Commit** `Stress test: Netgen built as a dylib; a cube becomes tetrahedra`.

### Task 2: The tetrahedral mesh keeps the part's faces

**Files:**
- Create: `Sources/CADStress/TetMesh.swift`
- Modify: `Sources/CADStress/VolumeMesher.swift`
- Test: `Tests/CADStressTests/VolumeMesherTests.swift`

**Interfaces:**
- Consumes: `sm_mesh_surface`, `SurfaceMesh` (Task 1).
- Produces:
  - `struct TetMesh { var nodes: [SIMD3<Double>]; var elements: [Tet10]; var boundary: [BoundaryTriangle]; var faceNames: [String] }`
  - `struct Tet10 { var n: (UInt32 × 10) }` stored as `[UInt32]` of 10, node order = CalculiX/Abaqus C3D10: corners 1–4, then midpoints of edges 1-2, 2-3, 3-1, 1-4, 2-4, 3-4.
  - `struct BoundaryTriangle { var n: [UInt32] /* 6: 3 corners, then midpoints 1-2, 2-3, 3-1 */; var face: UInt32 }`
  - `enum MeshSize { case coarse, normal, fine }` with `func maxSize(diagonal: Double) -> Double` = diagonal / 15, / 30, / 60.
  - `enum StressError: Error, Equatable { case meshFailed(String), tooDetailed(estimated: Int), notHeld, unstable, noLoad, unsupportedMaterial(String) }`
  - `VolumeMesher.mesh(_ surface: SurfaceMesh, faceNames: [String], size: Double, refine: [(point: SIMD3<Double>, size: Double)] = []) throws -> TetMesh`
  - `static let maxElements = 150_000`

- [ ] **Step 1: Write the failing tests.** `everyBoundaryTriangleKnowsItsFace`: a 20 × 10 × 5 box whose six faces carry names "top", "bottom", "x-", "x+", "y-", "y+"; after `mesh`, every boundary triangle's `face` names the box face its corners lie on (check by coordinate), and all six names occur. `midpointsSitHalfway`: for every element, node 5 == (node 1 + node 2) / 2 within 1e-12, and so on for all six edges. `aShareMidpointIsOneNode`: node count == corners + unique edges (no duplicated midpoints). `aFarTooFineMeshIsRefusedBeforeMeshing`: a 100 mm cube with size 0.2 throws `.tooDetailed` in under 1 s.
- [ ] **Step 2: Run them.** Run: `swift test --filter VolumeMesherTests`. Expected: FAIL (`mesh`, `TetMesh` missing).
- [ ] **Step 3: Implement.** Face mapping: Netgen's STL path does not return a patch index, so each output boundary triangle takes the face of the input triangle nearest its centroid among those whose normal is within 30° of its own (a grid of input triangles by centroid for speed). Midpoints: one node per unique sorted edge key. Size check before meshing: estimated elements = mesh volume / (0.1178 × size³) (volume from the input surface by the divergence theorem); above `maxElements` throw `.tooDetailed(estimated:)`.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `Stress test: quadratic tetrahedra that remember which face of the part they lie on`.

### Task 3: Material and the 10-node element

**Files:**
- Create: `Sources/CADCore/PrintMaterial.swift`
- Create: `Sources/CADStress/Tet10Element.swift`
- Test: `Tests/CADCoreTests/PrintMaterialTests.swift`, `Tests/CADStressTests/Tet10ElementTests.swift`

**Interfaces:**
- Produces:
  - `struct PrintMaterial: Sendable, Equatable { var name: String; var youngsModulus: Double /* MPa */; var poisson: Double; var strength: Double /* MPa, along the layers */; var layerFactor: Double /* strength across layers ÷ along */ }`
  - `static func PrintMaterial.forFilament(line: String?) -> PrintMaterial?` using the same word-prefix match as `FilamentEstimate.density(line:)`; nil line → PLA; TPU → nil (too soft for a linear model).
  - Values: PLA 3500 / 0.36 / 50 / 0.5; PETG 2000 / 0.38 / 45 / 0.5; ABS 2100 / 0.35 / 38 / 0.5; ASA 2000 / 0.35 / 40 / 0.5; PC 2300 / 0.37 / 60 / 0.5; PA 1800 / 0.39 / 50 / 0.5; anything else → PLA with `name` "PLA (assumed)". Step 3 checks each against the maker's published datasheet (Bambu Lab TDS where one exists) and puts the source in a comment; a value off by more than 15 % is corrected, and the change is noted in the commit.
  - `static let steelForTests = PrintMaterial(name: "Steel", youngsModulus: 210_000, poisson: 0.3, strength: 250, layerFactor: 1)`
  - `enum Tet10Element { static func stiffness(_ x: [SIMD3<Double>] /* 10 */, _ m: PrintMaterial) -> [Double] /* 30×30 row-major */; static func strains(_ x: [SIMD3<Double>], _ u: [SIMD3<Double>], at xi: SIMD4<Double>) -> StressTensor /* strain as a tensor */; static func stress(_ x: [SIMD3<Double>], _ u: [SIMD3<Double>], at xi: SIMD4<Double>, _ m: PrintMaterial) -> StressTensor; static let gaussPoints: [SIMD4<Double>] /* 4-point rule, a = 0.5854101966249685, b = 0.1381966011250105, weight 1/24 each */; static let nodeCoordinates: [SIMD4<Double>] /* the 10 nodes in volume coordinates */ }`
  - `struct StressTensor: Equatable { var xx, yy, zz, xy, yz, zx: Double; var vonMises: Double { get } }`

- [ ] **Step 1: Write the failing tests.** `PrintMaterialTests`: `PLA basic` → PLA; `PETG HF` → PETG; `TPU 95A` → nil; nil → PLA; `Unknown Stuff` → name "PLA (assumed)". `Tet10ElementTests`: `theStiffnessIsSymmetric` (|K − Kᵀ| < 1e-9 × max|K|); `aRigidMoveMakesNoForce` (K·u ≈ 0, within 1e-9 × |K||u|, for three translations and three small rotations, on a skewed tet); `aConstantStrainIsReproducedExactly` (patch test: nodal displacements from u = (1e-3·x, −3e-4·y, 2e-4·z + 1e-4·x) give the same strain at all four Gauss points and at all ten nodes, equal to the analytic strain within 1e-12); `vonMisesOfPureTension` (σxx = 10, rest 0 → 10).
- [ ] **Step 2: Run them.** Run: `swift test --filter "PrintMaterialTests|Tet10ElementTests"`. Expected: FAIL (types missing).
- [ ] **Step 3: Implement** the element in volume coordinates (quadratic shape functions, isoparametric Jacobian, isotropic D matrix from E, ν). Check the material values as Step 1's interface says.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `Stress test: filament stiffness and strength; the 10-node element, patch-tested`.

### Task 4: Assemble and solve

**Files:**
- Create: `Sources/CADStress/StressModel.swift`, `Sources/CADStress/StressSolver.swift`
- Test: `Tests/CADStressTests/StressSolverTests.swift`

**Interfaces:**
- Consumes: `TetMesh`, `Tet10Element`, `PrintMaterial`, `StressError`.
- Produces:
  - `struct Axes: OptionSet { static let x, y, z; static let all: Axes = [.x, .y, .z] }`
  - `enum NodeSet { case faces([UInt32]); case nodes([UInt32]); case points((SIMD3<Double>) -> Bool) }`
  - `struct Hold { var nodes: NodeSet; var axes: Axes }`
  - `enum Push { case force(faces: [UInt32], total: SIMD3<Double>) /* N, spread by area */; case pressure(faces: [UInt32], mpa: Double) /* along the inward normal */ }`
  - `struct StressModel { var mesh: TetMesh; var material: PrintMaterial; var holds: [Hold]; var pushes: [Push] }`
  - `struct StressResult { var displacement: [SIMD3<Double>] /* per node */; var nodeStress: [StressTensor] /* averaged over elements */; var gaussVonMises: [Double] /* 4 per element, element order */; var reaction: SIMD3<Double>; var applied: SIMD3<Double>; var maxDisplacement: Double; var maxVonMises: Double }`
  - `enum StressSolver { static func solve(_ model: StressModel, progress: ((Double) -> Void)? = nil) throws -> StressResult }` (checks `Task.isCancelled` between assembly and factorisation and throws `CancellationError`)

- [ ] **Step 1: Write the failing tests** on a 10 × 10 × 100 bar along x, steel, size 4. `aBarPulledStretchesByTheFormula`: hold x on the x = 0 face, plus y and z at the node nearest (0,0,0) and z at the node nearest (0,10,0); push 1000 N along +x on the x = 100 face; expect tip displacement 1000·100 / (210000·100) = 0.0047619 mm within 0.5 %, and σxx = 10 MPa within 0.5 % at every node with 10 < x < 90. `theReactionsBalanceTheLoad`: |reaction + applied| < 1e-6 × |applied|. `nothingHeldIsRefused`: no holds → `.notHeld`, thrown before assembly. `heldOnlyAlongOneAxisIsUnstable`: hold only x on the x = 0 face → `.unstable` (from the factorisation status, not a NaN result). `noPushIsRefused`: holds but no pushes → `.noLoad`. `aPressureOnAFaceIsItsAreaTimesThePressure`: 2 MPa on the 10 × 10 end face → `applied` = 200 N along −x within 1e-9.
- [ ] **Step 2: Run them.** Run: `swift test --filter StressSolverTests`. Expected: FAIL (types missing).
- [ ] **Step 3: Implement.** Assemble the lower triangle into coordinate form, convert with `SparseConvertFromCoordinate` (`kind: SparseSymmetric, triangle: SparseLowerTriangle`), remove held degrees of freedom by elimination, factor with `SparseFactor(SparseFactorizationCholesky, …)`; a factor status other than `SparseStatusOK` maps to `.unstable`. Loads are consistent nodal forces from the 6-node boundary triangles (a uniform traction gives corner nodes 0 and midpoints 1/3 of the triangle's share; integrate with the 3-point triangle rule, not by hand-placing). A total force is turned into a traction = total ÷ summed area. Stress at a node: the element's stress at that node's volume coordinates, averaged over the elements sharing the node.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `Stress test: the solver, on Accelerate's sparse Cholesky; a pulled bar matches the formula`.

### Task 5: The proof — textbook answers, NAFEMS LE10, convergence

**Files:**
- Create: `Tests/CADStressTests/VerificationTests.swift`, `Tests/CADStressTests/TestShapes.swift`
- Modify: `Package.swift` (`CADStressTests` also depends on `CADKernel`, for the kernel-built shapes)

**Interfaces:**
- Consumes: `VolumeMesher.mesh`, `StressSolver.solve`, `PrintMaterial.steelForTests`, `Kernel` box and hole features plus `Mesh.triangleFace` / `faceNames` (existing).
- Produces (test helpers): `TestShapes.box(_ size: SIMD3<Double>) -> (SurfaceMesh, [String])`, `TestShapes.plateWithHole(length: 200, width: 100, thickness: 2, hole: 10)` (via the kernel), `TestShapes.le10Quarter(segments: 96) -> (SurfaceMesh, [String])` (analytic: the ring between the two ellipses, quarter, extruded).

Each test prints `formula X, solver Y, off Z %` so the numbers can be shown to the user.

- [ ] **Step 1: Write the failing tests.**
  - `aCantileverBendsByTheFormula`: 10 × 10 × 100 steel bar, whole x = 0 face held (all axes), 100 N along −z on the x = 100 face, size 2.5. Expect tip deflection (mean z at x = 100) 0.1920 mm (Euler–Bernoulli 0.19048 plus Timoshenko shear 0.00149) within 2 %; σxx on the top surface at x = 50 = 30 MPa within 3 %.
  - `aHoleTriplesTheStress`: the plate with a hole, x = −100 face held along x (plus two nodes for the rigid moves, as in Task 4), 10 MPa pulling on x = +100 (as `.pressure(…, mpa: -10)`), refine to 0.5 mm within 8 mm of the hole's middle. Expect σxx at the hole's edge (0, ±5, mid-thickness) = 30.3 MPa within 5 % (Heywood: Ktn = 2 + (1 − d/W)³ = 2.729, Ktg = Ktn / (1 − d/W) = 3.03), and 10 MPa within 2 % at (±80, 0).
  - `nafemsLE10`: NAFEMS LE10 thick plate, in mm: inner ellipse (x/2000)² + (y/1000)² = 1, outer (x/3250)² + (y/2750)² = 1, z from −300 to 300, steel, 1 MPa on the top face; holds: y on the y = 0 face, x on the x = 0 face, x and y on the outer curved face, z on the outer face's nodes with |z| < 1e-6; refine to 60 mm within 300 mm of D. Expect σyy at D (2000, 0, 300) = −5.38 MPa within 2 % (NAFEMS's own pass mark).
  - `theCantileverSettlesAsTheMeshGetsFiner`: the cantilever at size 5, 2.5, 1.25: the tip deflection's error against 0.1920 never grows from one size to the next, and is within 1 % at 1.25.
- [ ] **Step 2: Run them.** Run: `swift test --filter VerificationTests`. Expected: the helpers compile only after Step 3; if the solver is right the tests may pass at once, which is fine only after Step 4's check.
- [ ] **Step 3: Write the helpers** in `TestShapes.swift`.
- [ ] **Step 4: Prove the tests can fail.** Temporarily set the shear term in `Tet10Element`'s D matrix to half its value; run `swift test --filter VerificationTests`; expect the cantilever, hole and LE10 tests to FAIL with numbers off by more than their tolerance. Restore it.
- [ ] **Step 5: Run them.** Expected: PASS, with the printed numbers. Save the printed lines; they go in the commit message.
- [ ] **Step 6: Commit** `Stress test: proven against the beam formula, the plate with a hole, NAFEMS LE10 and mesh convergence` with the formula/solver/off lines in the body.

### Task 6: CalculiX as the referee

**Files:**
- Create: `scripts/build-calculix.sh` (into `.build-ccx/`, never into ThirdParty, never bundled)
- Create: `Sources/CADStress/CalculixExport.swift`
- Test: `Tests/CADStressTests/CalculixRefereeTests.swift`

**Interfaces:**
- Consumes: `StressModel`, `StressSolver`, the Task 5 shapes.
- Produces: `enum CalculixExport { static func input(_ model: StressModel, loads: [Double] /* the solver's consistent nodal forces, 3 per node */) -> String }` and `StressSolver.nodalForces(_ model: StressModel) throws -> [Double]` (made internal-visible for the export; same numbers the solver uses, so both programs get identical loads).

- [ ] **Step 1: Write `scripts/build-calculix.sh`**: `brew install gcc arpack` if missing; download `http://www.dhondt.de/ccx_2.24.src.tar.bz2` and SPOOLES 2.2 from netlib into `.build-ccx/`; build SPOOLES, then ccx with its Makefile pointed at them; result `.build-ccx/ccx`. Run it. Expected: `.build-ccx/ccx -v` prints 2.24. If it will not build, use conda-forge's `calculix` package instead and note that in the script; stop and tell the user if neither works.
- [ ] **Step 2: Write the failing tests**, enabled only when `.build-ccx/ccx` exists (`.enabled(if:)`). `calculixAgreesOnTheCantilever` and `calculixAgreesOnTheHole`: export the identical mesh (C3D10, same node order), `*MATERIAL`/`*ELASTIC`, `*BOUNDARY` from the holds, `*CLOAD` from `nodalForces`, `*STATIC`, `*NODE PRINT U`, `*EL PRINT S`; run `ccx -i job` in a temporary folder; parse the `.dat`. Expect every node's displacement within 0.1 % of the largest displacement, and the largest Gauss-point von Mises within 0.5 %.
- [ ] **Step 3: Run them.** Run: `swift test --filter CalculixRefereeTests`. Expected: FAIL (`CalculixExport` missing).
- [ ] **Step 4: Implement** the export.
- [ ] **Step 5: Run them.** Expected: PASS, printing both programs' largest displacement and stress.
- [ ] **Step 6: Commit** `Stress test: CalculiX, built only for the tests, agrees on identical meshes`.

**Phase A ends here.** Recommend /commit and a fresh session before Phase B.

---

## Phase B: in the app (Tasks 7–10)

### Task 7: From a body to a model

**Files:**
- Create: `Sources/CADCore/StressSetup.swift`
- Modify: `Sources/CADCore/Document.swift` (`CADDocument.stress: StressSetup?`, coded, kept out of `ignoringPresentation` comparisons the way `bodyFilaments` is; references to a deleted body dropped in `BasicOperations` as `bodyFilaments` is)
- Create: `Sources/Dimensions/StressRun.swift`
- Modify: `Package.swift` (`Dimensions` depends on `CADStress`)
- Test: `Tests/CADCoreTests/StressSetupTests.swift`, `Tests/DimensionsTests/StressRunTests.swift`

**Interfaces:**
- Consumes: `KBody.tessellate(linearDeflection:angularDeflection:)` returning `Mesh` with `triangleFace` and `faceNames`, `VolumeMesher`, `StressSolver`, `PrintMaterial.forFilament(line:)`, `CADDocument.bodyFilaments`.
- Produces:
  - `struct StressSetup: Codable, Equatable { var body: FeatureID; var held: [FaceRef]; var pushes: [StressPush]; var size: MeshSizeChoice }`
  - `struct StressPush: Codable, Equatable { var faces: [FaceRef]; var amount: Double; var unit: Unit /* .kilograms, .newtons */; var direction: Direction /* .down, .up, .intoFace, .plusX, .minusX, .plusY, .minusY */ }`
  - `enum MeshSizeChoice: String, Codable { case coarse, normal, fine }`
  - `StressPush.force(area: Double, inward: SIMD3<Double>) -> SIMD3<Double>` (kg × 9.81 = N; `.down` is −Z whatever the face; `.intoFace` follows the faces' average inward normal)
  - `struct StressRun { static func model(for setup: StressSetup, body: KBody, filament: String?) throws -> StressModel; static func run(_ setup: StressSetup, body: KBody, filament: String?) async throws -> StressOutcome }`
  - `struct StressOutcome { var result: StressResult; var mesh: TetMesh; var material: PrintMaterial; var margin: Double /* strength ÷ max von Mises */; var layerMargin: Double /* strength × layerFactor ÷ largest tensile σzz */; var bendsTooFar: Bool /* max displacement > 5 % of the body's diagonal */; var missingFaces: Int }`

- [ ] **Step 1: Write the failing tests.** `StressSetupTests`: a setup survives encode/decode; deleting its body clears `CADDocument.stress`. `StressRunTests` (kernel-built bodies, PLA): `aBoxBodyBendsByTheFormula`: 10 × 10 × 100 box, "x−" end face held, 1 kg down on the "x+" end face, Normal size: tip deflection = 9.81·100³ / (3·3500·833.33) within 3 % (plus the shear term as in Task 5). `aThinPlateIsNotTooStiff`: a 1.6 mm × 20 × 80 plate held at one end, 0.1 kg down at the other, Normal size: deflection within 5 % of the formula (Review Focus 2; the mesher's close-edge option must be on). `aKilogramDownOnASlopeIsStraightDown`: a push of 2 kg `.down` on a 45° face → applied force (0, 0, −19.62) N within 1e-9 (Review Focus 5). `tpuIsRefused`: filament "TPU 95A" → `.unsupportedMaterial("TPU 95A")`. `aMissingFaceIsCounted`: a setup naming a face the body no longer has runs with the others and reports `missingFaces == 1`. `theMarginsComeFromTheMaterial`: the box case gives `margin == 50 / maxVonMises` and `layerMargin == 25 / max tensile σzz` (or `.infinity` when no σzz is tensile).
- [ ] **Step 2: Run them.** Run: `swift test --filter "StressSetupTests|StressRunTests"`. Expected: FAIL (types missing).
- [ ] **Step 3: Implement.** Tessellate the body finer than the display (`linearDeflection` = size ÷ 10, angular 0.2) so Netgen gets a faithful surface; the face index of each input triangle is its `triangleFace`, its name from `faceNames`. Map `FaceRef.face` names to face indices; held faces → `Hold(.faces, .all)`; pushes → `Push.force`. Refine to size ÷ 3 within one size of every face that is held or pushed (re-entrant corners near holds are where parts break).
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `Stress test: a body, its held faces and its weights become a model, checked against the beam formula in PLA`.

### Task 8: The Stress Test panel

**Files:**
- Create: `Sources/Dimensions/StressPanel.swift`
- Modify: `Sources/Dimensions/DocumentModel.swift` (`stressOutcome: StressOutcome?`, `stressRunning: Bool`, `stressProgress: Double`, `@ObservationIgnored var stressTask: Task<Void, Never>?`, `func runStressTest()`, `func cancelStressTest()`), `Sources/Dimensions/DocumentPanels.swift` (the panel's entry, beside Print Check), the command palette's command list (a "Stress Test" command)
- Test: `Tests/DimensionsTests/StressPanelTests.swift`

**Interfaces:**
- Consumes: `StressSetup`, `StressRun.run`, `DocumentModel.selection` (face picks), `CADDocument.bodyFilaments`, `Preferences.bambuStudioProcess?.infill`.
- Produces: `DocumentModel.holdSelectedFaces()`, `DocumentModel.pushOnSelectedFaces(amount: Double, unit: StressPush.Unit, direction: StressPush.Direction)`, `DocumentModel.clearStressTest()`; panel copy below.

Panel copy (exact): title "Stress Test"; step 1 "Hold — pick the faces that are screwed, glued or clamped, then click Hold"; button "Hold"; step 2 "Push — pick the faces the weight presses on"; amount field with unit menu "kg" / "N"; direction menu "Down", "Up", "Into the face", "+X", "−X", "+Y", "−Y"; button "Push"; size menu "Coarse", "Normal", "Fine"; button "Run"; while running "Meshing…" then "Solving…", with "Stop". Messages for each `StressError`: `.notHeld` "Hold at least one face." `.unstable` "The part can still move. Hold another face." `.noLoad` "Push on at least one face." `.tooDetailed` "Too detailed for this size. Try Coarse." `.unsupportedMaterial(x)` "\(x) is too soft to simulate this way." `.meshFailed` "Couldn't fill this shape with elements: \(message)". Infill line when infill < 1: "Assumes a solid part. Printed at \(Int(infill × 100)) % infill it is weaker."

- [ ] **Step 1: Write the failing tests.** `holdTakesTheSelectedFaces` (two picked faces of one body → `held` has both FaceRefs); `aFaceOfAnotherBodyIsNotAdded` (picks across two bodies → only the setup's body's faces, and the panel says "Pick faces of one body"); `theRunHappensOffTheMainThread` (`runStressTest()` returns at once with `stressRunning == true`, then `stressOutcome != nil` after awaiting `stressTask`); `stopCancels` (`cancelStressTest()` during the run leaves `stressOutcome == nil` and `stressRunning == false`); `anErrorBecomesItsMessage` (no holds → the panel's message is "Hold at least one face."); `theInfillLineShowsBelowFull` (infill 0.15 → the line reads "…at 15 % infill…").
- [ ] **Step 2: Run them.** Run: `swift test --filter StressPanelTests`. Expected: FAIL.
- [ ] **Step 3: Implement** with native SwiftUI controls (Form, Picker, TextField with a number format, Button), the way PrintCheckPanel is built; the run in a detached task with the body handle and setup copied in, results set back on the main actor.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `Stress test: the panel — hold, push, run, stop, and plain messages`.

### Task 9: Colours, bend and margin on the part

**Files:**
- Modify: `Sources/Dimensions/Viewport/Renderer.swift` (a stress overlay: buffers, a pipeline, draw after the bodies, bodies of the tested part hidden while it shows)
- Modify: `Sources/Dimensions/Viewport/Shaders.swift` (`stressVertex`, `stressFragment`)
- Modify: `Sources/Dimensions/Viewport/ViewportView.swift` (hand the overlay to the renderer in `updateNSView`)
- Modify: `Sources/Dimensions/StressPanel.swift` (legend, margin sentence, "Show the bend" toggle)
- Test: `Tests/DimensionsTests/StressViewTests.swift`

**Interfaces:**
- Consumes: `StressOutcome` (Task 7), `DocumentModel.stressOutcome` (Task 8), the existing `pipeline(vertex:fragment:blend:writesID:)` and `FaceVertex`-style buffers.
- Produces: `struct StressVertex { var position: SIMD3<Float>; var normal: SIMD3<Float>; var displacement: SIMD3<Float>; var value: Float /* von Mises ÷ strength, 0…1+ */ }`; `Renderer.stressOverlay: [StressVertex]?`, `Renderer.stressBendScale: Float`; `DocumentModel.showStressBend: Bool`; `DocumentModel.stressStale: Bool` (true once the document changes after the run).

Decisions: colour ramp blue (0) → cyan → green → yellow → red (≥ 1, i.e. at the filament's strength), lit with the same key light as the faces; the bend shown with displacement scaled so the largest equals 5 % of the body's diagonal, label "Bend shown ×N" with N rounded to a readable number; margin sentence: "Safety margin 3.4× (about 3.4 times the weight before it breaks)". Margin ≥ 3 green "Comfortable"; 1.5–3 amber "Tight"; < 1.5 red "May break". When `layerMargin < margin` add "Across the layers only \(layerMargin)×: printed parts split along layer lines first." When `bendsTooFar`: "It bends a lot; the real part may behave differently." When stale: overlay hidden, panel says "The part changed. Run again."

- [ ] **Step 1: Write the failing tests** (render to a texture as `RenderViewTests` and `PrinterBedTests` do). `theHeldEndIsHotAndTheFreeEndIsCold`: the PLA cantilever from Task 7, picture from the side; the pixel by the held end is redder than it is blue, the pixel by the free end bluer than red. `theBendMovesTheFreeEndDown`: with "Show the bend" on, the free end's lowest coloured pixel is lower on screen than with it off. `anEditHidesTheColours` (Review Focus 4): after a run, changing the box's length sets `stressStale` and the overlay is gone from the renderer. `theMarginSentence`: margins 3.4 / 1.7 produce exactly the copy above, with the layer line.
- [ ] **Step 2: Run them.** Run: `swift test --filter StressViewTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** Overlay vertices from the tet mesh's boundary triangles (corner nodes, split along midpoints into 4 triangles each so the quadratic field shows), values from `nodeStress[i].vonMises ÷ strength`.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `Stress test: the part coloured by stress, its bend, and the safety margin with the layer warning`.

### Task 10: Ship it in the app bundle, with credit

**Files:**
- Modify: `scripts/bundle-app.sh` (copy `ThirdParty/netgen/lib/*.dylib` into `Contents/Frameworks`, sign them as the OCCT dylib is signed)
- Modify: `README.md` and the About panel's licence list (`Sources/Dimensions/AboutPanel.swift`): "Netgen mesh generator — LGPL-2.1, linked as a replaceable library"
- Test: `Tests/DimensionsTests/BundleTests.swift` (create if missing)

**Interfaces:**
- Consumes: `ThirdParty/netgen` from Task 1.

- [ ] **Step 1: Write the failing test** `theBundleCarriesNetgen`, enabled when `dist/Dimensions.app` exists: `Contents/Frameworks/libnglib.dylib` exists, and `otool -L` on the app binary lists `@rpath/libnglib.dylib`, not a path in ThirdParty.
- [ ] **Step 2: Run it.** Run: `scripts/bundle-app.sh --debug && swift test --filter BundleTests`. Expected: FAIL (dylib not copied).
- [ ] **Step 3: Implement** the copy, signing and credits.
- [ ] **Step 4: Run it.** Expected: PASS; `scripts/bundle-app.sh --debug` exit 0.
- [ ] **Step 5: Commit** `Stress test: Netgen in the app bundle, credited`.

**Phase B ends here.** The last check is the user's: open a real part (the MacBook holder bracket is a good first one), hold the screw faces, push with a weight, and look. A printed test bar with weights hung on it, in a later print order, is the only check of the plastic itself.
