# Dockerfile — the hosted Helix site (LAUNCH Track B2; Docs/hosting_plan.md
# §3, §8 step 3; the package image: Docs/precompile_workload.md). Images from
# one file:
#
#   front  the website and the server, with Helix compiled as a package but no
#          tutorial in its image. Small to build. The default.
#   host   Helix's package image with the tutorials solved while it
#          precompiled (the preference `precompile_tutorials`, default "all"
#          here): a fresh worker solves a tutorial with no compile. Started as
#          a single server, or with HELIX_ROLE=agent as the host agent
#          (web/backend/host_agent.jl), which starts the workers. Helix's
#          precompile: about 6.5 min and 6.9 GB on the Mac (all ten, small
#          grids; 26 min with HELIX_PRECOMPILE_GRIDS=full).
#   sysimage-host  the older host: started from a sysimage (web/sysimage/),
#          which needs about 36 GB of memory and swap to write.
#
# The last stage is the one named by the build argument HELIX_TARGET, because
# Railway builds a Dockerfile's last stage and has no setting for another
# (a Railway service passes its variable HELIX_TARGET=host as the argument).
#
#   docker build -t helix-front .
#   docker build --build-arg HELIX_TARGET=host -t helix-host .
#   docker build --build-arg HELIX_TARGET=host --build-arg HELIX_PRECOMPILE_WORKLOAD=light -t helix-host .
#   docker build --target sysimage-host -t helix-sysimage-host .
#   docker run --rm -p 2048:2048 helix-front      # then open http://127.0.0.1:2048
#
# The stages run from the rarest change to the most frequent, so a change
# rebuilds only what depends on it:
#   Project.toml, Manifest.toml        everything
#   src/*.jl, the tutorials' model     Helix's compile (with the workload), and
#   files                              what comes after
#   the message registry, web/,        the last copies only, in minutes
#   the tutorials' text
# The message registry is read when Helix starts (src/MessageRegistry.jl), so
# its wording is copied after Helix's compile, and an edit to it does not
# compile Helix again. Of the tutorials, only the model files (*-Tutorial.yaml)
# come before the compile; their text and the site come after.
#
# The images start the server WITHOUT --local, so it is hosted: function files
# and `use:` are refused and the limits apply (web/backend/hosting.jl). The
# limits are HELIX_* environment variables. Manifest.toml (in git since
# 2026-10-24) fixes every package version.

ARG HELIX_TARGET=front

# ── The website ──────────────────────────────────────────────────────────────
# The build reads the tutorials (tutorials/) and the message registry
# (src/message_registry.toml) as well as web/frontend.
FROM node:20-bookworm-slim AS site
WORKDIR /helix
COPY web/frontend/package.json web/frontend/package-lock.json web/frontend/
RUN cd web/frontend && npm ci --no-audit --no-fund
COPY web/frontend web/frontend
COPY tutorials tutorials
COPY src/message_registry.toml src/message_registry.toml
RUN cd web/frontend && npm run build

# ── Julia and the packages (Project.toml, Manifest.toml) ─────────────────────
FROM julia:1.12.7-bookworm AS packages

# curl for the health check; an unprivileged user that owns the install. The
# server writes only to its depot, Helix's household-plan cache
# (/helix/.helix_cache) and /tmp, where each job gets its own folder.
RUN apt-get update && apt-get install -y --no-install-recommends curl time \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home --uid 1000 helix \
    && mkdir /helix && chown helix:helix /helix

# Precompiled code is built for a CPU level, not for the build machine's own
# CPU, so an image built on one machine (a builder) runs on another (the host)
# without recompiling at start. x86-64-v3 (AVX2, every current server CPU) on
# Intel/AMD; generic on ARM (what Julia detects inside Docker on a Mac). One
# level only: compiling for several (Julia's release targets) took
# ModelingToolkit's precompile past 7.5 GB and the build was killed.
RUN case "$(uname -m)" in \
      x86_64) echo 'x86-64-v3' ;; \
      *)      echo 'generic' ;; \
    esac > /etc/julia-cpu-target

USER helix
WORKDIR /helix
# JULIA_NUM_PRECOMPILE_TASKS: ModelingToolkit alone needs several GB to
# precompile; fewer packages at once keeps the build within 8 GB.
ENV JULIA_DEPOT_PATH=/home/helix/.julia \
    JULIA_PKG_PRECOMPILE_AUTO=0 \
    JULIA_NUM_PRECOMPILE_TASKS=4 \
    GKSwstype=nul

# The packages Helix uses, installed and precompiled (Helix itself comes later).
COPY --chown=helix Project.toml Manifest.toml ./
RUN JULIA_CPU_TARGET="$(cat /etc/julia-cpu-target)" julia --project=. -e ' \
        using Pkg, TOML; Pkg.instantiate(); \
        Pkg.precompile(collect(keys(TOML.parsefile("Project.toml")["deps"])))'

# ── Helix's code without the message registry ────────────────────────────────
# A stage of its own so that a copy of it changes only when a .jl file does:
# an edit to the registry alone leaves every step that uses this copy cached.
FROM packages AS helix-src
COPY --chown=helix src /tmp/helix-src
RUN rm /tmp/helix-src/message_registry.toml

# ── The sysimage (src/*.jl and the packages) ─────────────────────────────────
# web/sysimage/build.jl: trace a workload (the solver warm-up, RBC and
# Krusell–Smith), drop the models' own generated functions, compile the rest.
# HELIX_SYSIMAGE=no skips it (a quick build that checks everything else).
FROM packages AS sysimage
USER root
# PackageCompiler links the image with the system C compiler.
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev \
    && rm -rf /var/lib/apt/lists/*
USER helix
COPY --chown=helix web/sysimage/Project.toml web/sysimage/Manifest.toml web/sysimage/
RUN julia --project=web/sysimage -e 'using Pkg; Pkg.instantiate()'
COPY --from=helix-src --chown=helix /tmp/helix-src src
# The workload's messages render without their wording; the real registry is
# copied into the images after this stage. Helix's own precompile workload is
# off here: the sysimage traces its own.
RUN echo '# empty while the sysimage is built' > src/message_registry.toml \
    && printf '[Helix]\nprecompile_tutorials = "none"\n' > LocalPreferences.toml
COPY --chown=helix tutorials/rbc/RBC-Tutorial.yaml tutorials/rbc/
COPY --chown=helix tutorials/krusell_smith/KrusellSmith-Tutorial.yaml tutorials/krusell_smith/
COPY --chown=helix web/sysimage/build.jl web/sysimage/trace_workload.jl web/sysimage/
ARG HELIX_SYSIMAGE=yes
# JULIA_IMAGE_THREADS: threads that compile the image (fewer did not lower the
# memory, 2026-10-17).
ARG JULIA_IMAGE_THREADS=4
RUN mkdir -p /helix/image \
    && if [ "$HELIX_SYSIMAGE" = yes ]; then \
         JULIA_IMAGE_THREADS="$JULIA_IMAGE_THREADS" julia --project=web/sysimage web/sysimage/build.jl \
             --output /helix/image/helix.so --cpu-target "$(cat /etc/julia-cpu-target)"; \
       else echo "no sysimage (HELIX_SYSIMAGE=$HELIX_SYSIMAGE)"; fi

# ── Helix's package image, with the tutorials compiled in ────────────────────
# Helix precompiles once, and while it does it solves the tutorials the
# preference names (src/PrecompileWorkload.jl). The native code of those solves
# is saved in Helix's package image. Only the tutorials' model files are copied
# before this step, and the registry is empty, so an edit to a tutorial's text
# or to the registry does not rebuild it.
#
# LocalPreferences.toml must stay in the final image unchanged: Julia keeps
# the package image only while the preference has the value it was compiled
# with, and would otherwise compile Helix again when a worker starts.
FROM packages AS helix-image
COPY --from=helix-src --chown=helix /tmp/helix-src src
RUN echo '# empty while Helix precompiles' > src/message_registry.toml
COPY --chown=helix tutorials/two-asset-hank/TwoAssetHANK-Tutorial.yaml tutorials/two-asset-hank/
COPY --chown=helix tutorials/labor-search-hank/LaborSearch-Tutorial.yaml tutorials/labor-search-hank/
COPY --chown=helix tutorials/rbc/RBC-Tutorial.yaml tutorials/rbc/
COPY --chown=helix tutorials/nk/NK-Tutorial.yaml tutorials/nk/
COPY --chown=helix tutorials/nk2/NK2-Tutorial.yaml tutorials/nk2/
COPY --chown=helix tutorials/krusell_smith/KrusellSmith-Tutorial.yaml tutorials/krusell_smith/
COPY --chown=helix tutorials/one-asset-hank/OneAssetHANK-Tutorial.yaml tutorials/one-asset-hank/
COPY --chown=helix tutorials/tank/TANK-Tutorial.yaml tutorials/tank/
COPY --chown=helix tutorials/two-beta/TwoBeta-Tutorial.yaml tutorials/two-beta/
COPY --chown=helix tutorials/olg/OLG-Tutorial.yaml tutorials/olg/
# "all", "light" (RBC and Krusell–Smith), "none", or model files under
# tutorials/, comma-separated. HELIX_PRECOMPILE_GRIDS: "small" (the
# workload solves on grids of at most 20 points, T = 61; the same code is
# compiled) or "full" (the tutorials as written). While it runs, the build log
# shows a line a minute (the workload's last line, memory and swap in use); at
# the end, each tutorial's time and the compile's peak memory.
ARG HELIX_PRECOMPILE_WORKLOAD=all
ARG HELIX_PRECOMPILE_GRIDS=small
RUN { printf '[Helix]\nprecompile_tutorials = "%s"\nprecompile_grids = "%s"\n' \
          "$HELIX_PRECOMPILE_WORKLOAD" "$HELIX_PRECOMPILE_GRIDS" > LocalPreferences.toml \
      && touch /tmp/workload.log || exit 1; }; \
    ( while sleep 60; do \
           echo "[$(date +%T)] $(tail -n 1 /tmp/workload.log | cut -c1-100) | used $(awk '/^MemTotal/{t=$2} /^MemAvailable/{a=$2} /^SwapTotal/{st=$2} /^SwapFree/{sf=$2} END{printf "%.1f GB, swap %.1f GB", (t-a)/1048576, (st-sf)/1048576}' /proc/meminfo)"; \
         done ) & progress=$!; \
    JULIA_CPU_TARGET="$(cat /etc/julia-cpu-target)" HELIX_PRECOMPILE_LOG=/tmp/workload.log \
       /usr/bin/time -v julia --project=. -e 'using Pkg; Pkg.precompile()' 2> /tmp/time.log \
    ; rc=$?; kill $progress; tail -n 60 /tmp/time.log; grep -E "^workload: " /tmp/workload.log; \
    ls -la /home/helix/.julia/compiled/v1.12/Helix/; exit $rc

# ── Helix's saved steady states (`use: saved`) ───────────────────────────────
# saved/build.jl solves the steady states of every tutorial and calibration
# variant with this image's Helix, saves each as saved/<model>.helixss, then
# checks that each model file finds its own and that it verifies (14 of 14).
# The collection is not in git (numerics change it), so it is built here, with
# the numerics it will be read by. Only the model files are copied first, so an
# edit to a tutorial's text does not rebuild it. ~8 min on the Mac (2026-11-07).
FROM helix-image AS saved
COPY --chown=helix tutorials/krusell_smith/KrusellSmith-Tutorial-Calibration.yaml tutorials/krusell_smith/
COPY --chown=helix tutorials/nk/NK-Tutorial-Calibration.yaml tutorials/nk/
COPY --chown=helix tutorials/one-asset-hank/OneAssetHANK-Tutorial-Calibration.yaml tutorials/one-asset-hank/
COPY --chown=helix tutorials/two-asset-hank/TwoAssetHANK-Tutorial-Calibration.yaml tutorials/two-asset-hank/
COPY --chown=helix saved/build.jl saved/
RUN JULIA_CPU_TARGET="$(cat /etc/julia-cpu-target)" julia --project=. --threads=4 saved/build.jl \
    && ls -la saved

# ── The host image (package image) ───────────────────────────────────────────
FROM helix-image AS host
COPY --chown=helix src/message_registry.toml src/
COPY --chown=helix LICENSE NOTICE ./
COPY --chown=helix tutorials tutorials
COPY --chown=helix web/backend web/backend
COPY --from=site --chown=helix /helix/web/frontend/dist web/frontend/dist
COPY --from=saved --chown=helix /helix/saved saved
# Helix is loaded from its package image by every process, so its __init__
# runs when the server starts; the server runs its own warm-up.
ENV HELIX_PREWARM=0 \
    HELIX_HOST=0.0.0.0
EXPOSE 2048
# Docker's own check (Railway does not use it; it runs its own at each deploy,
# Docs/hosting_plan.md §6): the agent's /host/health, or the server's.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10m \
    CMD if [ "$HELIX_ROLE" = agent ]; then curl -fs "http://127.0.0.1:${HELIX_PORT:-2050}/host/health"; \
        else curl -fs "http://127.0.0.1:${HELIX_PORT:-${PORT:-2048}}/api/health"; fi || exit 1
# HELIX_ROLE=agent: the host agent, started by web/backend/agent.sh, which
# drains it on SIGTERM (it reads HELIX_HOST, HELIX_PORT and the worker
# settings, web/backend/host_agent.jl); otherwise one server.
# HELIX_THREADS: the server's solver threads (default: every CPU the container
# sees); HELIX_HEAP_HINT: Julia's --heap-size-hint, e.g. 6G under an 8 GB limit.
CMD ["sh", "-c", "export JULIA_CPU_TARGET=\"$(cat /etc/julia-cpu-target)\"; if [ \"$HELIX_ROLE\" = agent ]; then exec sh web/backend/agent.sh; fi; export HELIX_PORT=\"${HELIX_PORT:-${PORT:-2048}}\"; exec julia --project=. --threads=${HELIX_THREADS:-auto},3 ${HELIX_HEAP_HINT:+--heap-size-hint=$HELIX_HEAP_HINT} web/backend/server.jl"]

# ── The older host image (sysimage) ──────────────────────────────────────────
FROM packages AS sysimage-host
COPY --from=helix-src --chown=helix /tmp/helix-src src
COPY --from=sysimage --chown=helix /helix/image /helix/image
# Helix compiled as a package too, for a build without the sysimage. Pkg's
# precompile runs no __init__, so it needs no registry.
RUN printf '[Helix]\nprecompile_tutorials = "none"\n' > LocalPreferences.toml \
    && if [ ! -f /helix/image/helix.so ]; then \
      JULIA_CPU_TARGET="$(cat /etc/julia-cpu-target)" julia --project=. -e 'using Pkg; Pkg.precompile()'; fi
COPY --chown=helix src/message_registry.toml src/
COPY --chown=helix LICENSE NOTICE ./
COPY --chown=helix tutorials tutorials
COPY --chown=helix web/backend web/backend
COPY --from=site --chown=helix /helix/web/frontend/dist web/frontend/dist
# Helix is in the image, so its __init__ runs when Julia starts — before
# server.jl can turn the using-time warm-up off. Turn it off here; the server
# still runs its own warm-up, in its own order.
ENV HELIX_PREWARM=0 \
    HELIX_HOST=0.0.0.0
EXPOSE 2048
HEALTHCHECK --interval=30s --timeout=5s --start-period=10m \
    CMD curl -fs "http://127.0.0.1:${HELIX_PORT:-${PORT:-2048}}/api/health" || exit 1
# HELIX_THREADS: the solver's threads (default: every CPU the container sees);
# HELIX_HEAP_HINT: Julia's --heap-size-hint, e.g. 6G under an 8 GB limit.
CMD ["sh", "-c", "export JULIA_CPU_TARGET=\"$(cat /etc/julia-cpu-target)\" HELIX_PORT=\"${HELIX_PORT:-${PORT:-2048}}\"; [ -f /helix/image/helix.so ] && SYS=--sysimage=/helix/image/helix.so; exec julia --project=. ${SYS:-} --threads=${HELIX_THREADS:-auto},3 ${HELIX_HEAP_HINT:+--heap-size-hint=$HELIX_HEAP_HINT} web/backend/server.jl"]

# ── The front image (the default target) ─────────────────────────────────────
FROM packages AS front
COPY --from=helix-src --chown=helix /tmp/helix-src src
RUN printf '[Helix]\nprecompile_tutorials = "none"\n' > LocalPreferences.toml \
    && JULIA_CPU_TARGET="$(cat /etc/julia-cpu-target)" julia --project=. -e 'using Pkg; Pkg.precompile()'
COPY --chown=helix src/message_registry.toml src/
COPY --chown=helix LICENSE NOTICE ./
COPY --chown=helix tutorials tutorials
COPY --chown=helix web/backend web/backend
COPY --from=site --chown=helix /helix/web/frontend/dist web/frontend/dist
# Hosted: listen on every interface of the container. Railway sets PORT.
ENV HELIX_HOST=0.0.0.0
EXPOSE 2048
HEALTHCHECK --interval=30s --timeout=5s --start-period=10m \
    CMD curl -fs "http://127.0.0.1:${HELIX_PORT:-${PORT:-2048}}/api/health" || exit 1
CMD ["sh", "-c", "export JULIA_CPU_TARGET=\"$(cat /etc/julia-cpu-target)\" HELIX_PORT=\"${HELIX_PORT:-${PORT:-2048}}\"; exec julia --project=. --threads=${HELIX_THREADS:-auto},3 ${HELIX_HEAP_HINT:+--heap-size-hint=$HELIX_HEAP_HINT} web/backend/server.jl"]

# ── The image built: the stage HELIX_TARGET names (front by default) ─────────
FROM ${HELIX_TARGET} AS final
