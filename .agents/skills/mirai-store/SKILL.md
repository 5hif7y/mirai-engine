---
name: mirai-store
description: Content-addressed store of Mirai (package `store`) - chunks, packs, objects, refs,
  commits, sweep, scrub, leases, machine caches. Use when storing or sharing heavy content, building
  a cache or version control on it, or when the store is corrupt, missing data, slow or growing.
---

# Mirai store

`store` (layer 1) imports only `base`, `core` and `std` (including `std/compressor/data`), so game
binaries may link it. It stores BLAKE3-addressed chunks, object trees and refs without interpreting
their payloads; higher layers (Kai, caches, transport) define ref meaning and liveness.

## Map

- Store contracts: [packs & commits](references/store.md#packs-frames-and-commits),
  [locking & reads](references/store.md#root-locking-reads-and-open-files),
  [sweep, leases & scrub](references/store.md#sweep-compaction-leases-and-scrub),
  [cache expiry](references/store.md#caches), and
  [chunking & nodes](references/store.md#chunking-nodes-and-hostile-input).
- Code: one file per topic in `store/`; OS locks and mmap in `store/system_*.odin`. The sweep of
  assets is `asset/collect.odin`.
- Users of the store: [asset containers](../mirai-assets/references/formats.md#compression),
  [Kai sync](../mirai-kai/references/sync.md#push),
  [live collaboration](../mirai-editor/references/collaboration.md#what-travels) and
  [Kai](../mirai-kai/SKILL.md) (version control, org server).

## Workflow

1. Open one `Store` per process and share `^Store` across threads (each `Put` and `Object` handle
   is single-threaded).
2. Writers put objects and refs in a batch, then commit once; large streams hash and append on
   worker jobs.
3. Readers open objects by root address and read by group and offset; use `read_index` for bulk
   lookups and an `Object_Scratch` for sequential opens.
4. Long-running owners run `sweep` with their live roots and a budgeted `scrub`. Holders of
   unreferenced addresses past `GRACE` keep them alive with leases.

## Invariants

- **Layout.** `LAYOUT` fixes the pack, frame, generation, node and FastCDC formats; a root of
  another layout is refused. If the default `Mirai/store` has another layout, `default_root`
  selects `Mirai/store/v<layout>` and leaves the original in place; `machine_root` keeps the
  machine files that are not packs at the shared root. An explicit `--store` path is used as is.
  A project's `.mirai/store` cache rotates to a sibling `store.incompatible-*` and starts fresh.
- **Durability.** A commit is durable on success and flushes once; torn tails are ignored.
- **Borrowing.** `read_index` ends before the store closes; an `Object_Scratch` is lent from
  `object_open` until `object_close`.
- **Liveness.** `store` never invents liveness: only refs, OS-locked leases, caller roots and
  `GRACE` keep chunks alive. Ref namespaces and names are lowercase ASCII (`a-z0-9._-`).
- **Safety.** Hostile, truncated or corrupt data returns `Error` without crashing; a full volume
  reports `No_Space`.

## Verification

- `mirai check store` (runs the allocation lint) and `mirai test store --no-gpu`.
