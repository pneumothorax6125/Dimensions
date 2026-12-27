// Netgen's STL path, wrapped: a closed surface in, tetrahedra out. Netgen keeps global state, so calls take turns.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#include "DimensionsMesher.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <condition_variable>
#include <exception>
#include <mutex>
#include <set>

// The library defines these inside namespace nglib, though the header does not say so (Netgen's own code includes it the
// same way).
namespace nglib {
#include <nglib.h>
// In the library but not in its header: the flag Netgen's meshing loops look at to give up early.
extern "C" {
void Ng_SetTerminate(void);
void Ng_UnSetTerminate(void);
}
}
using namespace nglib;

namespace {
// Netgen meshes one part at a time: `busy` is the turn, and a call waits on `turnFree` for it. A cancel wakes the waiters,
// so a cancelled call leaves the queue at once. `tickets` guards all of this and is only held briefly (never while Netgen
// works), so a cancel never waits for a mesh.
std::mutex tickets;
std::condition_variable turnFree;
bool busy = false;
uint64_t lastTicket = 0;
uint64_t meshingNow = 0;
bool meshingNowCancelled = false;
std::set<uint64_t> cancelledWaiting;

void fail(char *error, size_t size, const char *what, int code) {
  if (error && size) std::snprintf(error, size, "%s (Netgen code %d)", what, code);
}
}  // namespace

extern "C" SMTetMesh *sm_mesh_surface(const double *xyz, uint32_t triangleCount, const double *edges, uint32_t edgeCount,
                                      double maxSize, double minSize,
                                      const double *refinePoints, const double *refineSizes, uint32_t refineCount,
                                      int closeEdges, uint64_t ticket, char *error, size_t errorSize) {
  {
    std::unique_lock<std::mutex> t(tickets);
    turnFree.wait(t, [&] { return !busy || cancelledWaiting.count(ticket); });
    if (cancelledWaiting.erase(ticket)) { fail(error, errorSize, "cancelled", 0); return nullptr; }
    busy = true;
    meshingNow = ticket;
    meshingNowCancelled = false;
    Ng_UnSetTerminate();
  }
  // Declared first, so it runs last: the turn is given up once Netgen's geometry and mesh are freed.
  struct Done {
    ~Done() {
      {
        std::lock_guard<std::mutex> t(tickets);
        busy = false;
        meshingNow = 0;
        Ng_UnSetTerminate();
      }
      turnFree.notify_all();
    }
  } done;
  auto cancelled = [] {
    std::lock_guard<std::mutex> t(tickets);
    return meshingNowCancelled;
  };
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
  // A stopped Netgen throws "Meshing stopped" from some of its steps, and it throws when it loses its way on a surface
  // (scripts/netgen-patches/0002); uncaught, that ends the whole app. Any error it throws becomes a failed step here.
  bool threw = false;
  auto run = [&](auto step) -> Ng_Result {
    try {
      return step();
    } catch (const std::exception &e) {
      threw = true;
      fail(error, errorSize, e.what(), NG_ERROR);
    } catch (...) {
      threw = true;
      fail(error, errorSize, "Netgen failed", NG_ERROR);
    }
    return NG_ERROR;
  };
  Ng_Result r = run([&] { return Ng_STL_InitSTLGeometry(geometry); });
  if (threw) return nullptr;
  if (r != NG_OK) { fail(error, errorSize, "the surface is not closed or not valid", r); return nullptr; }

  Ng_Meshing_Parameters mp;
  mp.maxh = maxSize;
  mp.minh = minSize;
  mp.closeedgeenable = closeEdges;
  mp.optvolmeshenable = 1;
  mp.second_order = 0;
  Ng_Mesh *mesh = Ng_NewMesh();
  r = run([&] { return Ng_STL_MakeEdges(geometry, mesh, &mp); });
  // MakeEdges starts the mesh's sizes afresh, so the finer spots are asked for after it.
  for (uint32_t i = 0; i < refineCount; i++) {
    double p[3] = {refinePoints[3 * i], refinePoints[3 * i + 1], refinePoints[3 * i + 2]};
    Ng_RestrictMeshSizePoint(mesh, p, refineSizes[i]);
  }
  if (r == NG_OK && !cancelled()) r = run([&] { return Ng_STL_GenerateSurfaceMesh(geometry, mesh, &mp); });
  // A cancelled Netgen gives up partway and may still answer OK: what it made is thrown away.
  if (cancelled()) { fail(error, errorSize, "cancelled", 0); Ng_DeleteMesh(mesh); return nullptr; }
  if (threw) { Ng_DeleteMesh(mesh); return nullptr; }
  if (r != NG_OK) { fail(error, errorSize, "couldn't mesh the surface", r); Ng_DeleteMesh(mesh); return nullptr; }
  r = run([&] { return Ng_GenerateVolumeMesh(mesh, &mp); });
  if (cancelled()) { fail(error, errorSize, "cancelled", 0); Ng_DeleteMesh(mesh); return nullptr; }
  if (threw) { Ng_DeleteMesh(mesh); return nullptr; }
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

extern "C" uint64_t sm_new_ticket(void) {
  std::lock_guard<std::mutex> t(tickets);
  return ++lastTicket;
}

extern "C" void sm_cancel(uint64_t ticket) {
  {
    std::lock_guard<std::mutex> t(tickets);
    if (ticket == meshingNow) {
      meshingNowCancelled = true;
      Ng_SetTerminate();
    } else {
      cancelledWaiting.insert(ticket);
    }
  }
  turnFree.notify_all();
}

extern "C" void sm_hold_turn(uint64_t ticket) {
  std::unique_lock<std::mutex> t(tickets);
  turnFree.wait(t, [&] { return !busy; });
  busy = true;
  meshingNow = ticket;
  meshingNowCancelled = false;
}

extern "C" void sm_release_turn(uint64_t ticket) {
  {
    std::lock_guard<std::mutex> t(tickets);
    if (meshingNow != ticket) return;
    busy = false;
    meshingNow = 0;
  }
  turnFree.notify_all();
}

extern "C" int sm_is_meshing(uint64_t ticket) {
  std::lock_guard<std::mutex> t(tickets);
  return ticket == meshingNow;
}

extern "C" void sm_ticket_done(uint64_t ticket) {
  std::lock_guard<std::mutex> t(tickets);
  cancelledWaiting.erase(ticket);
}

extern "C" void sm_tet_mesh_free(SMTetMesh *mesh) {
  if (!mesh) return;
  std::free(mesh->positions);
  std::free(mesh->tets);
  std::free(mesh->triangles);
  std::free(mesh);
}
