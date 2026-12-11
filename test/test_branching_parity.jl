# test/test_branching_parity.jl — fast-path ↔ branching-path parity.
#
# Run standalone:
#   julia --project=. test/test_branching_parity.jl
#
# Validates that for every shipped model, the branching path
# (`Helix._force_branching[] = true`, full 2^M enumeration + Stage 4 KKT
# selection) produces results bit-exact with the fast path
# (`Helix._force_branching[] = false`, single slack branch + Stage 2 clamp).
# This invariant was established at the end of Phase 3 and verified by hand
# in the REPL; this script formalizes it as a regression net for any change
# to the branching machinery (e.g. Phase 4 ENGINE wiring).
#
# For each model:
#   1. Build + solve with `_force_branching[] = false`.
#   2. Build + solve with `_force_branching[] = true`.
#   3. `diff_results(...; atol=0.0, rtol=0.0)` — exact equality.
#
# Coverage:
#   • KS              — N=1 het block, M=1 comp constraint (a' ≥ 0).
#   • OneAsset        — N=1 het block, M=1, with eq-constraint Lagrangian.
#   • LaborSearchHank — N=1 het block; documented MTK-fragile in memory but
#                       validated bit-exact at Phase 3 close.
#   • NK_RANK         — RA model, no het block; `_force_branching[]` is a
#                       no-op for RA (no `compile_het_block` call). Included
#                       so flipping the flag never breaks RA-path solves.

using Test
using Helix

const MODELS = [
    (label = "KS",              yaml = "test/models/krusell_smith/KrusellSmith_compiled.yaml"),
    (label = "OneAsset",        yaml = "test/models/one-asset-hank/OneAsset_compiled.yaml"),
    (label = "LaborSearchHank", yaml = "test/models/labor-search-hank/LaborSearchHank_compiled.yaml"),
    (label = "NK_RANK",         yaml = "test/models/nk_rank/NK_RANK.yaml"),
]


"""Build + solve `yaml_path` with `_force_branching[]` set to `flag`."""
function solve_with_branching(yaml_path::AbstractString, flag::Bool)
    Helix._force_branching[] = flag
    spec   = build_model(yaml_path)
    solved = solve_model(spec)
    return solved
end

"""Worst absolute diff across all FieldDiff entries (NaN-safe)."""
function worst_max_abs(diff::ResultsDiff)
    finite_diffs = Float64[f.max_abs_diff for f in diff.fields if isfinite(f.max_abs_diff)]
    return isempty(finite_diffs) ? 0.0 : maximum(finite_diffs)
end


# Tolerance choice: 1e-15 is ≈ 5 ULPs at unit magnitude. Today's branching
# path uses `_egm_interpolate!` (Interpolations.jl) for d_free=1, identical
# to the fast path, so the diff should be exactly 0.0 — but we leave a small
# absolute floor so this script doesn't trip on sub-ULP dust if we later
# swap the d_free=1 arm to `_engine_1d!` (different arithmetic ordering, but
# same algorithm). If a real regression appears it will exceed 1e-15 by many
# orders of magnitude. rtol=0 keeps the bar tight at large magnitudes too.
const PARITY_ATOL = 1e-15
const PARITY_RTOL = 0.0


@testset "Fast-path ↔ branching parity (bit-exact)" begin
    initial_flag = Helix._force_branching[]
    try
        for m in MODELS
            @testset "$(m.label)" begin
                yaml_path = joinpath(@__DIR__, "..", m.yaml)
                @assert isfile(yaml_path) "YAML not found: $yaml_path"

                @info "Solving $(m.label) — fast path…"
                solved_fast = solve_with_branching(yaml_path, false)

                @info "Solving $(m.label) — branching path…"
                solved_branch = solve_with_branching(yaml_path, true)

                diff = diff_results(solved_fast, solved_branch;
                                     atol=PARITY_ATOL, rtol=PARITY_RTOL)
                @test diff.pass

                if diff.pass
                    println("  $(m.label): worst max_abs_diff = $(worst_max_abs(diff))")
                else
                    println("\n  ── $(m.label) FAIL detail ──")
                    show(stdout, MIME"text/plain"(), diff)
                    println()
                end
            end
        end
    finally
        Helix._force_branching[] = initial_flag
    end
end
