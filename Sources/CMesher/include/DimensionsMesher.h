// C API over Netgen's mesher: fills a closed triangulated surface with tetrahedra, for the Stress Test.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef DIMENSIONS_MESHER_H
#define DIMENSIONS_MESHER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// A tetrahedral mesh. All indices are 0-based. Boundary triangles face outward.
typedef struct SMTetMesh {
  uint32_t nodeCount;
  double *positions;       // xyz * nodeCount
  uint32_t tetCount;
  uint32_t *tets;          // 4 * tetCount
  uint32_t triangleCount;
  uint32_t *triangles;     // 3 * triangleCount
} SMTetMesh;

/// Meshes the closed surface given as triangles (`xyz`: 9 doubles per triangle). `maxSize` and `minSize` bound the element
/// size (mm); each refine point i asks for size `refineSizes[i]` around point `refinePoints[3i…]`. `closeEdges` refines where
/// two surfaces come close (thin walls). `edges` (6 doubles each: two points) are lines the mesh must keep, such as where two
/// faces of the part meet without a crease. Returns NULL and writes a message into `error` when Netgen fails.
SMTetMesh *sm_mesh_surface(const double *xyz, uint32_t triangleCount, const double *edges, uint32_t edgeCount,
                           double maxSize, double minSize,
                           const double *refinePoints, const double *refineSizes, uint32_t refineCount, int closeEdges,
                           char *error, size_t errorSize);
void sm_tet_mesh_free(SMTetMesh *mesh);

#ifdef __cplusplus
}
#endif

#endif
