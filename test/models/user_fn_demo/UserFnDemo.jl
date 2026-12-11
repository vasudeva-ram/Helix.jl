# UserFnDemo.jl — companion function file for UserFnDemo.yaml.
#
# Demonstrates an inline user runtime function (Step 6 / OpaqueBlock of
# :user_runtime origin) used inside an aggregate `expression:`.
#
# Calling convention (see Docs/opaque_blocks_design.md §3–4):
#   • The function's FIRST argument is the injected `RuntimeScope`, giving
#     read-only access to the live per-iteration parameters (`scope.params.<name>`)
#     and heterogeneity grids (`scope.heterogeneity.<dim>.grid`). It is supplied
#     automatically — it is NOT declared in the YAML call.
#   • The remaining arguments are the declared inputs from the call site
#     (model variables, optionally lag/lead shifted; parameters; numeric literals).
#   • The function is scalar-per-period: Helix broadcasts it over the time path,
#     so write it for a single period's scalar inputs. It must be AD-clean
#     (ForwardDiff Duals flow through), so use generic arithmetic only.
#
# `nkpc_slope` reproduces the inline term `κ * Y` from the canonical NKPC. The
# model's dynamics are therefore identical to test/models/nk_rank/NK_RANK.yaml — the
# point is to exercise the user-function machinery, not to change the economics.
nkpc_slope(scope, Y) = scope.params.κ * Y
