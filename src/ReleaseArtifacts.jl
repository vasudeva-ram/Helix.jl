# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ReleaseArtifacts.jl — where an installed copy of Helix finds the built website
# and the collection of saved steady states (Vasudeva, 2026-12-07).
#
# Neither is in the repository: the website is built with Node.js, and the
# steady states are solved from the tutorials (saved/build.jl). A release
# carries each as a Julia artifact, named in `Artifacts.toml` at the root of
# the package and downloaded by Julia when the package is installed
# (web/make_artifacts.jl makes them). A development checkout has no
# `Artifacts.toml` and uses its own folders, `web/frontend/dist` and `saved/`.
#
# The lookup is by function, not by the `artifact"…"` string macro: the macro
# reads `Artifacts.toml` when Helix is compiled, and stops when there is none.

import Artifacts

const SITE_ARTIFACT  = "helix_site"
const SAVED_ARTIFACT = "helix_saved"

"""
    release_artifact_dir(name; toml) -> Union{String, Nothing}

The folder of the release artifact `name` ("helix_site" or "helix_saved"), or
`nothing` when this copy of Helix has no `Artifacts.toml`, the file does not
list `name`, or the artifact is not installed.
"""
function release_artifact_dir(name::AbstractString;
                              toml::AbstractString = joinpath(pkgdir(@__MODULE__), "Artifacts.toml"))
    isfile(toml) || return nothing
    hash = Artifacts.artifact_hash(name, toml)
    hash === nothing && return nothing
    Artifacts.artifact_exists(hash) || return nothing
    return Artifacts.artifact_path(hash)
end
