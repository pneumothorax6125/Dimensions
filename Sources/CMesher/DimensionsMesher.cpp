// Netgen's STL path, wrapped: a closed surface in, tetrahedra out. Netgen keeps global state, so calls take turns.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#include "DimensionsMesher.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>

// The library defines these inside namespace nglib, though the header does not say so (Netgen's own code includes it the
// same way).
namespace nglib {
#include <nglib.h>
}
using namespace nglib;

namespace {
std::mutex netgenTurn;

void fail(char *error, size_t size, const char *what, int code) {
  if (error && size) std::snprintf(error, size, "%s (Netgen code %d)", what, code);
}
}  // namespace

extern "C" SMTetMesh *sm_mesh_surface(const double *xyz, uint32_t triangleCount, const double *edges, uint32_t edgeCount,
                                      double maxSize, double minSize,
                                      const double *refinePoints, const double *refineSizes, uint32_t refineCount,
                                      int closeEdges, char *error, size_t errorSize) {
  std::lock_guard<std::mutex> turn(netgenTurn);
  static bool started = false;
  if (!started) { Ng_Init(); started = true; }

  Ng_STL_Geometry *geometry = Ng_STL_NewGeometry();
  for (uint32_t i = 0; i < triangleCount; i++) {
    double a[3], b[3], c[3];
    std::memcpy(a, xyz + 9 * i, sizeof a);
    std::memcpy(b, xyz + 9 * i + 3, sizeof b);
    std::memcpy(c, xyz + 9 * i + 6, sizeof c);
    Ng_STL_AddTriangle(geometry, a, b, c);
  }
  for (uint32_t i = 0; i < edgeCount; i++) {
    double a[3], b[3];
    std::memcpy(a, edges + 6 * i, sizeof a);
    std::memcpy(b, edges + 6 * i + 3, sizeof b);
    Ng_STL_AddEdge(geometry, a, b);
  }
  struct Freed {
    Ng_STL_Geometry *g;
    ~Freed() { Ng_STL_DeleteGeometry(g); }
  } freed{geometry};
  Ng_Result r = Ng_STL_InitSTLGeometry(geometry);
  if (r != NG_OK) { fail(error, errorSize, "the surface is not closed or not valid", r); return nullptr; }

  Ng_Meshing_Parameters mp;
  mp.maxh = maxSize;
  mp.minh = minSize;
  mp.closeedgeenable = closeEdges;
  mp.optvolmeshenable = 1;
  mp.second_order = 0;
  Ng_Mesh *mesh = Ng_NewMesh();
  r = Ng_STL_MakeEdges(geometry, mesh, &mp);
  // MakeEdges starts the mesh's sizes afresh, so the finer spots are asked for after it.
  for (uint32_t i = 0; i < refineCount; i++) {
    double p[3] = {refinePoints[3 * i], refinePoints[3 * i + 1], refinePoints[3 * i + 2]};
    Ng_RestrictMeshSizePoint(mesh, p, refineSizes[i]);
  }
  if (r == NG_OK) r = Ng_STL_GenerateSurfaceMesh(geometry, mesh, &mp);
  if (r != NG_OK) { fail(error, errorSize, "couldn't mesh the surface", r); Ng_DeleteMesh(mesh); return nullptr; }
  r = Ng_GenerateVolumeMesh(mesh, &mp);
  if (r != NG_OK) { fail(error, errorSize, "couldn't fill the volume", r); Ng_DeleteMesh(mesh); return nullptr; }

  auto *out = static_cast<SMTetMesh *>(std::calloc(1, sizeof(SMTetMesh)));
  out->nodeCount = (uint32_t)Ng_GetNP(mesh);
  out->positions = static_cast<double *>(std::malloc(sizeof(double) * 3 * out->nodeCount));
  for (uint32_t i = 0; i < out->nodeCount; i++) Ng_GetPoint(mesh, (int)i + 1, out->positions + 3 * i);
  out->tetCount = (uint32_t)Ng_GetNE(mesh);
  out->tets = static_cast<uint32_t *>(std::malloc(sizeof(uint32_t) * 4 * out->tetCount));
  for (uint32_t i = 0; i < out->tetCount; i++) {
    int pi[10];
    Ng_GetVolumeElement(mesh, (int)i + 1, pi);
    for (int k = 0; k < 4; k++) out->tets[4 * i + k] = (uint32_t)(pi[k] - 1);
  }
  out->triangleCount = (uint32_t)Ng_GetNSE(mesh);
  out->triangles = static_cast<uint32_t *>(std::malloc(sizeof(uint32_t) * 3 * out->triangleCount));
  for (uint32_t i = 0; i < out->triangleCount; i++) {
    int pi[8];
    Ng_GetSurfaceElement(mesh, (int)i + 1, pi);
    for (int k = 0; k < 3; k++) out->triangles[3 * i + k] = (uint32_t)(pi[k] - 1);
  }
  Ng_DeleteMesh(mesh);
  return out;
}

extern "C" void sm_tet_mesh_free(SMTetMesh *mesh) {
  if (!mesh) return;
  std::free(mesh->positions);
  std::free(mesh->tets);
  std::free(mesh->triangles);
  std::free(mesh);
}
