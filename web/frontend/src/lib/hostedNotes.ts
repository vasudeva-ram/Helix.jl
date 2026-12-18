// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// hostedNotes.ts — sentences the site shows only on our servers, kept in one
// place because more than one page shows them.

// Every solve on our servers runs on a fresh solver (Docs/worker_per_solve_plan.md,
// D8): the tutorials' code comes compiled in the package image; a model of
// one's own is compiled at each solve (about 8–15 s measured, 2026-11-02).
export const CUSTOM_WARM_NOTE =
  'On Helix servers, user models are compiled during each solve.'
