# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# server.jl — start the Helix server (the launcher).
#
# Usage:
#   julia --project=../.. --threads=auto,3 web/backend/server.jl [--local | --worker]
#
# The server itself is part of the package
# (src/server/, `Helix.Server`). This file names the mode and starts it:
#   (no flag)  hosted: a model that names a function file or `use:`s a path is
#              refused, and the request, queue, memory and run-time limits apply;
#   --worker   a hosted server for one session, started by host_agent.jl;
#   --local    the user's own machine: function files run, no limits
#              (web/start.sh; a user runs `Helix.serve()` instead).
# It listens on 127.0.0.1:2048 (HELIX_HOST / HELIX_PORT override). With a built
# website (web/frontend/dist, or HELIX_SITE_DIR) it serves the site on the same
# port.

("--local" in ARGS && "--worker" in ARGS) && error("--local and --worker exclude each other.")

import Pkg
Pkg.activate(joinpath(@__DIR__, "..", ".."); io = devnull)

# The server sequences its own warm-up, after its routes are compiled: turn
# off the one that `using Helix` starts in an interactive session.
ENV["HELIX_PREWARM"] = "0"

using Helix

Helix.Server.run(; mode = "--local" in ARGS ? :local : "--worker" in ARGS ? :worker : :hosted)
