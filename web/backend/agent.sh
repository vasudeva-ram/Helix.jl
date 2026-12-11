#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# agent.sh — start the host agent (host_agent.jl) and drain it on SIGTERM
# (the drain is described in host_agent.jl).
#
# The host image's first process (Dockerfile, HELIX_ROLE=agent). Railway stops
# a host copy with SIGTERM to that process, then SIGKILL after the service's
# draining time (RAILWAY_DEPLOYMENT_DRAINING_SECONDS; Railway's default is 0).
# Julia itself ends on SIGTERM, so the signal is caught here: this script makes
# the agent's drain file and waits for the agent to finish its running solves
# and exit. A second SIGTERM or an INT ends the agent at once.
#
# Usage, from the repo root:  sh web/backend/agent.sh [julia options...]

HELIX_DRAIN_FILE="${HELIX_DRAIN_FILE:-$(mktemp -u /tmp/helix-agent-drain.XXXXXX)}"
export HELIX_DRAIN_FILE
rm -f "$HELIX_DRAIN_FILE"

julia --project=. "$@" web/backend/host_agent.jl &
agent=$!

draining=0
on_term() {
  if [ "$draining" = 1 ]; then
    kill -TERM "$agent" 2>/dev/null
  else
    draining=1
    echo "[agent.sh] SIGTERM: draining the host agent"
    : > "$HELIX_DRAIN_FILE"
  fi
}
trap on_term TERM
trap 'kill -TERM "$agent" 2>/dev/null' INT

# `wait` returns early when a trapped signal arrives; wait again until the
# agent has exited, and exit with its code.
while :; do
  wait "$agent"
  code=$?
  kill -0 "$agent" 2>/dev/null || break
done
rm -f "$HELIX_DRAIN_FILE"
exit "$code"
