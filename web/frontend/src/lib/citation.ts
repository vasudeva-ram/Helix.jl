// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The BibTeX entry for Helix, shown on the landing page and on About Helix.
// The DOI is the one Zenodo gives to Helix as a whole (every version); each
// archived release has its own DOI besides. A CITATION.cff file in the
// repository carries the same entry.
// The version is the one the server reports (/api/health): under
// `Helix.serve()` the installed package's, on Helix servers the deploy's.
// It left the top bar on 2026-12-13 and is shown here, so that the version
// that made a reader's results can still be cited.
export const bibtex = (version: string | null) => `@software{helix,
  author  = {Ramaswamy, Vasudeva},
  title   = {Helix},
  version = {${version ?? '0.1.2'}},
  year    = {2026},
  doi     = {10.5281/zenodo.25215930},
  url     = {https://www.helixmacro.org}
}`

export const AUTHOR_SITE = 'https://vasudeva-ram.github.io/'
