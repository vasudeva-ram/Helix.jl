# OneAssetUserFn.jl — companion function file for OneAssetUserFn.yaml.
#
# Defines a single trivial inline user runtime function used to test the
# :user_runtime OpaqueBlock machinery on a genuine heterogeneous-agent (EGM)
# model — as opposed to the log-linearized RANK demo (UserFnDemo).
#
# `labor_demand` reproduces the original aggregate "Labor demand" term `Y / Z`
# exactly (Z is a parameter, read live from the injected RuntimeScope). Because
# it reproduces Y/Z, every steady state, Jacobian, and IRF must match the
# unmodified OneAsset_compiled model to machine precision — this is the
# equivalence check for user functions on the HA path.
#
# Calling convention (see Docs/opaque_blocks_design.md): the leading argument is
# the injected RuntimeScope (read-only access to live params via scope.params.<p>
# and heterogeneity grids); it is supplied automatically, NOT declared in the
# YAML call. The remaining args are the declared call-site inputs. The function
# is scalar-per-period (Helix broadcasts it over the path) and must be AD-clean.
labor_demand(scope, Y) = Y / scope.params.Z

# `marginal_utility` reproduces the consumption FOC term `c^(-γ)` exactly (γ read
# live from the injected RuntimeScope). Used by OneAssetUserFn_het.yaml to test an
# inline user function INSIDE the heterogeneity (EGM) block — i.e. in a policy
# FOC rather than an aggregate equation. Per-CELL: Helix broadcasts it over the
# (n_a × n_e) state grid, so `c` arrives elementwise. Must be ForwardDiff-clean.
# Because it reproduces c^(-γ), the steady state / Jacobian / IRFs must match the
# unmodified OneAsset model to machine precision (the het-path equivalence check).
marginal_utility(scope, c) = c^(-scope.params.γ)

# `eff_labor` reproduces the effective-labor aggregation term `n * e` exactly.
# Used by OneAssetUserFn_agg.yaml to test an inline user function in an AGGREGATE
# target (`N = Σ(eff_labor(n, e))`) — i.e. the aux-var / aggregate POST-policy path,
# which is differentiated by ForwardDiff-through (no EGM symbolic Jacobian). Per-CELL:
# Helix broadcasts it over the (n_a × n_e) converged policy/grid matrices, so `n` and
# `e` arrive elementwise. Because it reproduces n*e, the steady state / Jacobian / IRFs
# must match the unmodified OneAsset model to machine precision.
eff_labor(scope, n, e) = n * e
