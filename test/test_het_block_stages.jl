# ─────────────────────────────────────────────────────────────────────────────
# test/test_het_block_stages.jl
#
# Sanity test of the het-block Stage-4 (per-cell KKT branch selection) on the
# real TwoAsset model — the integration point that has never been bit-tested.
# Builds the model, arms the `_debug_branch_select` hook, runs one `get_xVals`
# (which exercises a full VFI of het-block backward steps), snapshots the first
# few Stage-4 selections, and checks:
#   (a) every cell got a feasible branch — `n_zero_cells == 0`;
#   (b) every branch's per-cell outputs (envelopes, policies, multipliers) are
#       finite and the right shape;
#   (c) the composed (selected) output is finite and the asset policies respect
#       their lower bounds;
#   (d) the per-cell selection is self-consistent — the chosen branch satisfies
#       its KKT predicates at that cell (binding k ⇒ μ_k ≥ −μ_tol; slack k ⇒
#       var_k ≥ bound_k − x_tol), and is the lowest-binding-count feasible one,
#       up to the `n_zero_cells` fallback exceptions; plus the snapshotted `feas`
#       mask matches an independent recompute;
#   (e) reports the branch census + the [b binds, a free] branch's interpolated
#       μb range (the multiplier that drives that branch's selection — using the
#       Stage-2-interpolated value, per fix #4).
#
# Depends on the `TEMP DIAGNOSTIC (jac-check)` hook `_debug_branch_select` in
# `src/HeterogeneousBlockCompiler.jl`. Remove with the rest of the scaffolding.
#
# Run:  julia --project test/test_het_block_stages.jl
# (or `using Helix; include("test/test_het_block_stages.jl")`)  — note: it runs a
# full `get_xVals` VFI, so it takes longer than the pure unit tests.
# ─────────────────────────────────────────────────────────────────────────────

using Helix
using Test
using Printf

const YAML_PATH = joinpath(@__DIR__, "models", "two-asset-hank", "TwoAsset_compiled.yaml")

# Resolve a comp-constraint bound (a literal Float64 or a parameter Symbol).
_resolve_bound(b, params) = b isa Symbol ? Float64(getfield(params, b)) : Float64(b)

@testset "het-block Stage-4 (KKT branch selection) on TwoAsset" begin

    Helix._debug_branch_select[] = Any[]
    spec = build_model(YAML_PATH)

    asm = Helix.SSAssembler(spec, spec.ss_initial)
    g   = spec.ss_initial.guesses
    p0  = Float64[get(g, k, 1.0) for k in asm.lm_endog_keys]
    up  = (; (k => Float64(get(g, k, 1.0)) for k in asm.unknown_param_keys)...)
    @info "running get_xVals to populate the Stage-4 snapshot (full VFI — give it a minute)…"
    xVals, _ = Helix.get_xVals(asm, p0, up)
    @test all(x -> all(isfinite, x), xVals)              # SS-residual inputs at least came out finite

    snaps = Helix._debug_branch_select[]
    @test !isempty(snaps)
    snap = first(snaps)                                  # the cold-start het-block backward step

    B        = length(snap.branch_results)
    n_a, n_e = size(snap.composed[snap.env_vars[1]])
    @test (n_a, n_e) == size(snap.chosen)
    println("\n  het block: $(n_a)×$(n_e) cells, $B branches; binding patterns = $(snap.binding_patterns)")
    println("  comp constraints: vars = $(snap.comp_var_for_k), multipliers = $(snap.comp_lag_syms), " *
            "bounds(raw) = $(snap.comp_bound_for_k)")

    bounds = [_resolve_bound(snap.comp_bound_for_k[k], snap.params) for k in 1:snap.M]
    μ_tol  = snap.μ_tol
    x_tol  = snap.x_tol

    # ── (a) every cell got a feasible branch ──────────────────────────────
    println("  n_zero_cells (no feasible branch ⇒ min-violation fallback) = $(snap.n_zero_cells)")
    @test snap.n_zero_cells == 0

    # ── (b) per-branch outputs finite + right shape ───────────────────────
    keys_per_branch = (snap.env_vars..., snap.policy_vars..., snap.comp_lag_syms...)
    for b in 1:B
        @test snap.branch_results[b] !== nothing          # all 2^M branches well-posed
        br = snap.branch_results[b]
        for key in keys_per_branch
            @test haskey(br, key)
            m = br[key]
            @test size(m) == (n_a, n_e)
            @test all(isfinite, m)
        end
    end

    # ── (c) composed output finite + asset policies respect their bounds ──
    for key in (snap.env_vars..., snap.policy_vars...)
        @test all(isfinite, snap.composed[key])
    end
    for k in 1:snap.M
        var_sym = snap.comp_var_for_k[k]
        if haskey(snap.composed, var_sym)
            @test minimum(snap.composed[var_sym]) >= bounds[k] - 1e-6
        end
    end

    # ── (d) per-cell selection self-consistency ───────────────────────────
    # The chosen branch must satisfy its own KKT predicates at the cell, and be
    # the lowest-binding-count feasible branch; the `n_zero_cells` min-violation
    # fallback cells are the only allowed exceptions.
    pred_fails    = 0      # chosen branch fails its predicates at this cell
    not_min_count = 0      # chosen branch isn't the lowest-binding-count feasible one
    feas_recompute = Array{Bool,3}(undef, n_a, n_e, B)
    bind_count     = [count(snap.binding_patterns[b]) for b in 1:B]
    for b in 1:B
        br = snap.branch_results[b]; pat = snap.binding_patterns[b]
        for j in 1:n_e, i in 1:n_a
            m = true
            for k in 1:snap.M
                m &= pat[k] ? (br[snap.comp_lag_syms[k]][i, j] >= -μ_tol) :
                              (br[snap.comp_var_for_k[k]][i, j] >= bounds[k] - x_tol)
            end
            feas_recompute[i, j, b] = m
        end
    end
    @test feas_recompute == snap.feas                     # independent recompute matches the snapshot

    for j in 1:n_e, i in 1:n_a
        cb       = snap.chosen[i, j]
        feasible = [b for b in 1:B if snap.feas[i, j, b]]
        if isempty(feasible)
            continue                                      # min-violation fallback cell
        end
        feas_recompute[i, j, cb] || (pred_fails += 1)
        (bind_count[cb] == minimum(bind_count[b] for b in feasible)) || (not_min_count += 1)
    end
    n_with_feasible = count(any(snap.feas[i, j, :]) for j in 1:n_e for i in 1:n_a)
    println("  cells with ≥1 feasible branch = $n_with_feasible / $(n_a*n_e)  " *
            "(⇒ $(n_a*n_e - n_with_feasible) fallback cells; n_zero_cells reported = $(snap.n_zero_cells))")
    @test pred_fails == 0
    @test not_min_count == 0

    # ── (e) branch census + the [0,1] branch's interpolated μb ────────────
    census = [count(==(b), snap.chosen) for b in 1:B]
    println("  branch census (cells selected per binding pattern):")
    for b in 1:B
        @printf("    %-14s : %6d cells\n", string(snap.binding_patterns[b]), census[b])
    end
    @test sum(census) == n_a * n_e

    b01 = findfirst(==([false, true]), snap.binding_patterns)   # [a slack, b binds]
    if b01 !== nothing
        # comp 2 is the b≥b_min constraint ⇒ multiplier μb = comp_lag_syms[2]
        μb_sym = snap.comp_lag_syms[2]
        μb     = snap.branch_results[b01][μb_sym]
        @printf("  branch %d ([a slack, b binds]): interpolated μb ∈ [%.4g, %.4g], frac ≥ 0 = %.3f; selected for %d cells\n",
                b01, minimum(μb), maximum(μb), count(>=(0.0), μb) / length(μb), census[b01])
        # cells selected into [0,1] must have μb ≥ −μ_tol (that's the selection criterion).
        sel_mask = snap.chosen .== b01
        @test all(μb[sel_mask] .>= -μ_tol)
    end
end
