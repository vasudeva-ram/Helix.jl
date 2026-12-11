# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Server.jl — Helix's web server, as a part of the package.
#
# `Helix.serve()` runs it on the user's own computer, and our servers run the
# same code through the launcher web/backend/server.jl (started by the host
# agent, web/backend/host_agent.jl).
#
# One rule for every file here: nothing is read from the command line or the
# environment, and nothing is opened or started, while Helix is loaded. A
# value read then would be the build machine's, kept in the package image.
# `run` (app.jl) reads the settings and starts everything.
module Server

using ..Helix
using HTTP, JSON3, YAML

include("jobs.jl")       # the job model: one runner, events, the raw log
include("hosting.jl")    # the settings; what a hosted server refuses; retention
include(joinpath("routes", "store_route.jl"))
include(joinpath("routes", "solve_route.jl"))
include(joinpath("routes", "build_route.jl"))
include(joinpath("routes", "download_route.jl"))
include(joinpath("routes", "figures_route.jl"))
include("app.jl")        # sessions, the router, the website's files, `run`

end # module Server
