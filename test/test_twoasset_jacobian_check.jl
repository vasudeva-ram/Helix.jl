# ─────────────────────────────────────────────────────────────────────────────
# test/test_twoasset_jacobian_check.jl
#
# Offline check of the EGM Newton Jacobian for the TwoAsset HANK model — in
# particular branch [0,1] (b binds, a free), whose Stage-1 reduction is a
# `:block` strategy with a 2×2 SCC Newton (`{n, _egm_a_prev}` with the χ
# portfolio-adjustment-cost FOC, which carries `sign(·)` / `abs(·)^p` terms).
#
# What it does:
#   PART 1 (build_model only) — prints, for a chosen `:block`-strategy Stage-1
#     reduction: the post-substitution genuine equations, the analytic
#     seq_steps, and the *symbolic* Jacobian ∂Rᵢ/∂xⱼ of the 2×2 SCC,
#     reconstructed with the SAME AST machinery the compiler uses
#     (`_normalize_egm_ast` → `_simplify_expr` → `_diff_expr`).  Use this to
#     hand-derive and compare.
#   PART 2 (requires running get_xVals) — evaluates the *compiled* resid_fn /
#     jac_fn on a real cold-start `(x, θ)`, scans the full genuine Jacobian for
#     NaN / Inf, and finite-difference-cross-checks the symbolic Jacobian
#     against the residual function cell by cell.  Reports the distribution of
#     relative errors per (eq, unk), and dumps one representative 2×2 block.
#
# This file is scaffolding for diagnosing the branch-[0,1] non-convergence.
# It depends on the `TEMP DIAGNOSTIC (jac-check)` hooks in
# `src/HeterogeneousBlockCompiler.jl` (`_debug_stage_eqs`, `_debug_stage_solves`).
# Remove both together once the issue is resolved.
#
# Run from the package root:  julia --project test/test_twoasset_jacobian_check.jl
# (or `include` it after `using Helix`).
# ─────────────────────────────────────────────────────────────────────────────

using Helix
using Printf

const YAML_PATH = joinpath(@__DIR__, "models", "two-asset-hank", "TwoAsset_compiled.yaml")

# ── PART 1: build the model with the symbolic-equation hook armed ────────────

println("\n" * "="^78)
println("PART 1 — build_model + symbolic Jacobian of a :block Stage-1 reduction")
println("="^78)

Helix._debug_stage_eqs[] = Any[]
spec = build_model(YAML_PATH)

dbg      = Helix._debug_compiled_het[]
branches = dbg.branches

println("\n── Branch summary (", length(branches), " branches) ──")
for (i, br) in enumerate(branches)
    r1 = br.stage1
    @printf("  branch %d  binding=%s  stage1.strategy=%-15s  genuine_vars=%s\n",
            i, collect(br.binding_pattern), String(r1.solve_strategy), r1.genuine_vars)
    @printf("            stage1.block_order = %s\n", r1.block_order)
end

# Pick a `:block`-strategy Stage-1 reduction that contains a 2-element SCC.
# (For TwoAsset this is the d_free=1 mixed branch — typically binding=[false,true],
#  i.e. b≥b_min binds, a is the free EGM axis. The summary above lets you confirm.)
target_idx = findfirst(branches) do br
    br.stage1.solve_strategy === :block &&
        br.stage1.block_order isa Vector &&
        any(b -> length(b) == 2, br.stage1.block_order)
end

if target_idx === nothing
    error("""No Stage-1 reduction with strategy=:block and a 2×2 SCC was found.
             See the branch summary above. If the runaway branch uses
             :triangular (→ _sequential_egm_solve! with per-scalar fns), this
             test needs to be pointed at `red1.scalar_fns` instead — tell me
             the branch index and strategy and I'll adapt it.""")
end

br1  = branches[target_idx]
red1 = br1.stage1
println("\n── Target: branch $target_idx,  binding_pattern = ", collect(br1.binding_pattern), " ──")
@printf("  strategy        = %s\n",  red1.solve_strategy)
@printf("  unknowns        = %s\n",  red1.unknowns)
@printf("  genuine_vars    = %s\n",  red1.genuine_vars)
@printf("  genuine_eq_idxs = %s\n",  red1.genuine_eq_idxs)
@printf("  block_order     = %s\n",  red1.block_order)

scc       = first(filter(b -> length(b) == 2, red1.block_order))
eq_local  = [e for (e, _) in scc]       # indices into substituted_genuine
unk_local = [u for (_, u) in scc]       # indices into genuine_vars
scc_unks  = red1.genuine_vars[unk_local]
println("\n  2×2 SCC:  equations(local idx) = $eq_local   unknowns = $scc_unks")

# Match the captured equation strings to this reduction (by genuine_vars).
eqcands = filter(Helix._debug_stage_eqs[]) do e
    occursin("stage1", String(e.label)) && e.genuine_vars == red1.genuine_vars &&
        e.genuine_eq_indices == red1.genuine_eq_idxs
end
if isempty(eqcands)
    error("No matching _debug_stage_eqs entry. Captured (label, genuine_vars):\n" *
          join(["  ($(e.label), $(e.genuine_vars))" for e in Helix._debug_stage_eqs[]], "\n"))
end
eqe = first(eqcands)

println("\n── Post-substitution genuine equations for this Stage-1 reduction ──")
for (i, s) in enumerate(eqe.substituted_genuine)
    println("  [$i] ", s, i in eq_local ? "        <-- in the 2×2 SCC" : "")
end
if isempty(eqe.seq_steps)
    println("\n  (no analytic seq_steps before the Newton block)")
else
    println("\n  Analytic seq_steps evaluated BEFORE the Newton block (topological order):")
    for st in eqe.seq_steps
        println("    $(st.var)  :=  $(st.rhs_str)")
    end
end

# Reconstruct the symbolic residual + Jacobian of the 2×2 SCC, using exactly
# the same pipeline as `_compile_jacobian_fn`:
#   parse  → _normalize_egm_ast  → _simplify_expr  → _diff_expr (lifts sign·abs)  → _simplify_expr
println("\n── Symbolic residuals & Jacobian of the 2×2 SCC (∂Rᵢ/∂xⱼ) ──")
for ii in eq_local
    parts = split(eqe.substituted_genuine[ii], "="; limit = 2)
    lhs = Helix._normalize_egm_ast(Meta.parse(strip(String(parts[1]))), eqe.endog_states, eqe.env_vars)
    rhs = Helix._normalize_egm_ast(Meta.parse(strip(String(parts[2]))), eqe.endog_states, eqe.env_vars)
    Rn  = Helix._simplify_expr(Expr(:call, :-, lhs, rhs))
    println("\n  R[$ii] = ", Rn)
    for jj in unk_local
        d = Helix._simplify_expr(Helix._diff_expr(Rn, eqe.genuine_vars[jj]))
        println("    ∂R[$ii]/∂$(eqe.genuine_vars[jj]) = ", d)
    end
end

# ── PART 2: numeric Jacobian on a real cold-start, NaN scan, FD cross-check ──

println("\n\n" * "="^78)
println("PART 2 — numeric Jacobian on a real cold-start  (runs get_xVals)")
println("="^78)

Helix._debug_stage_solves[] = Any[]
asm = Helix.SSAssembler(spec, spec.ss_initial)
g   = spec.ss_initial.guesses
p0  = Float64[get(g, k, 1.0) for k in asm.lm_endog_keys]
up  = (; (k => Float64(get(g, k, 1.0)) for k in asm.unknown_param_keys)...)
@printf("  lm_endog_keys = %s\n  p0            = %s\n  unknown params= %s\n",
        asm.lm_endog_keys, p0, up)
println("\n  Running get_xVals(asm, p0, up) — this exercises the EGM backward iteration…")
xVals, cv = Helix.get_xVals(asm, p0, up)
println("  …get_xVals returned. Captured $(length(Helix._debug_stage_solves[])) stage solves.")

solvecands = filter(Helix._debug_stage_solves[]) do e
    e.stage === :stage1 && e.genuine_vars == red1.genuine_vars &&
        e.block_order == red1.block_order && e.strategy === red1.solve_strategy
end
if isempty(solvecands)
    error("No captured _solve_stage_reduction! invocation matched the target " *
          "reduction. Captured genuine_vars: " *
          join(unique(string(e.genuine_vars) for e in Helix._debug_stage_solves[]), ", "))
end
# Trajectory: `x_in` on the n-th call is the (cached) *result* of the (n−1)-th
# call — so the captured warm-starts trace how the genuine unknowns evolve as the
# VFI loop iterates `E_Va`. Watch whether `_egm_a_prev` settles or stays pinned at
# the divergence cap.
let ja = findfirst(==(:_egm_a_prev), red1.genuine_vars)
    if ja !== nothing
        println("\n  ── branch-$target_idx Stage-1 warm-start trajectory across $(length(solvecands)) captured solves ──")
        println("     (call k's warm-start = call k−1's result, via stage1_cache)")
        for (k, e) in enumerate(solvecands)
            m   = e.x_in[ja]
            fin = filter(isfinite, vec(m))
            @printf("     call %2d:  _egm_a_prev extrema = %-40s  n_nonfinite=%d\n",
                    k, isempty(fin) ? "(none)" : string(extrema(fin)), count(!isfinite, m))
        end
    end
end

sc  = first(solvecands)        # first invocation == the cold start (value_next ≡ 1)
x_g = sc.x_in                  # Vector{Matrix}, length == length(genuine_vars)
θ   = sc.θ
@printf("\n  Using the FIRST captured solve for this reduction. genuine x sizes: %s\n",
        [size(m) for m in x_g])
println("  genuine x cold-start extrema (per var):")
for (i, m) in enumerate(x_g)
    fin = filter(isfinite, vec(m))
    @printf("    %-14s  extrema=%s  n_nonfinite=%d\n",
            string(eqe.genuine_vars[i]), isempty(fin) ? "(none)" : string(extrema(fin)), count(!isfinite, m))
end

R = red1.resid_fn(x_g, θ)      # Vector{Matrix}, length == #genuine eqs
J = red1.jac_fn(x_g, θ)        # Matrix{Matrix}, (#genuine eq) × (#genuine var)
nrow, ncol = size(J)
@printf("\n  resid_fn → %d residual matrices;  jac_fn → %d×%d block matrix.\n", length(R), nrow, ncol)

println("\n── NaN / Inf scan over the full genuine Jacobian ──")
any_bad = Ref(false)
for i in 1:nrow, j in 1:ncol
    nnan = count(isnan, J[i, j]); ninf = count(isinf, J[i, j])
    fin  = filter(isfinite, vec(J[i, j]))
    any_bad[] |= (nnan + ninf > 0)
    @printf("  J[%d,%d]  n_nan=%-4d n_inf=%-4d  finite_extrema=%s\n",
            i, j, nnan, ninf, isempty(fin) ? "(none)" : string(extrema(fin)))
end
println("  residuals:")
for i in eachindex(R)
    fin = filter(isfinite, vec(R[i]))
    @printf("  R[%d]    n_nan=%-4d n_inf=%-4d  finite_extrema=%s\n",
            i, count(isnan, R[i]), count(isinf, R[i]), isempty(fin) ? "(none)" : string(extrema(fin)))
end
println(any_bad[] ? "  >>> Jacobian contains NaN/Inf cells." :
                    "  >>> Jacobian is finite everywhere on this cold-start.")

# Central finite-difference Jacobian column j (with one-sided fallback at
# boundary cells where resid_fn DomainErrors on a downward perturbation).
function _fd_jac_col(rf, x, j, θ)
    h  = @. max(1e-6, 1e-6 * abs(x[j]))            # ≈ cbrt(eps) scale for central FD
    xp = [copy(m) for m in x]; xp[j] = x[j] .+ h
    xm = [copy(m) for m in x]; xm[j] = x[j] .- h
    Rp = try rf(xp, θ) catch; nothing end
    Rm = try rf(xm, θ) catch; nothing end
    if Rp !== nothing && Rm !== nothing
        return ([@. (Rp[i] - Rm[i]) / (2 * h) for i in eachindex(Rp)], :central)
    end
    R0 = rf(x, θ)
    if Rp !== nothing
        return ([@. (Rp[i] - R0[i]) / h for i in eachindex(Rp)], :forward)
    elseif Rm !== nothing
        return ([@. (R0[i] - Rm[i]) / h for i in eachindex(Rm)], :backward)
    else
        return (nothing, :failed)
    end
end

println("\n── Symbolic vs. finite-difference Jacobian (per genuine eq × unk) ──")
println("  Buckets = # cells with relative error in [0,1e-6) / [1e-6,1e-3) / [1e-3,1e-1) / [1e-1,∞).")
println("  (FD is itself unreliable near the χ-FOC pole/kink, so a few high-error cells there are")
println("   expected; a *systematic* mismatch across most cells would indicate a real Jacobian bug.)")
worst = Ref((err = -1.0, i = 0, j = 0, cell = CartesianIndex(1, 1), sym = 0.0, fd = 0.0))
for j in 1:ncol
    Jfd_cols, mode = _fd_jac_col(red1.resid_fn, x_g, j, θ)
    if Jfd_cols === nothing
        @printf("  ∂R/∂%-14s : FD failed (resid_fn DomainErrors both directions)\n", string(eqe.genuine_vars[j]))
        continue
    end
    for i in 1:nrow
        Jsym = J[i, j]; Jfd = Jfd_cols[i]
        b = zeros(Int, 4)
        for c in CartesianIndices(Jsym)
            a, d = Jsym[c], Jfd[c]
            (isfinite(a) && isfinite(d)) || continue
            rel = abs(a - d) / max(1e-10, abs(a), abs(d))
            b[rel < 1e-6 ? 1 : rel < 1e-3 ? 2 : rel < 1e-1 ? 3 : 4] += 1
            if rel > worst[].err
                worst[] = (err = rel, i = i, j = j, cell = c, sym = a, fd = d)
            end
        end
        @printf("  ∂R[%d%s]/∂%-14s [%-8s]  buckets=%7d /%7d /%7d /%7d\n",
                i, (i in eq_local ? "*" : " "), string(eqe.genuine_vars[j]), mode,
                b[1], b[2], b[3], b[4])
    end
end
let w = worst[]
    @printf("\n  Worst disagreement: J[%d,%d]  (eq local idx %d, unk %s)  cell %s :\n",
            w.i, w.j, w.i, string(eqe.genuine_vars[w.j]), Tuple(w.cell))
    @printf("      symbolic = %.8g    FD = %.8g    relerr = %.3g\n", w.sym, w.fd, w.err)
end

# Dump one representative 2×2 block. Prefer the worst-disagreement cell if it
# falls inside the SCC rows/cols; otherwise just the first cell.
cstar = let w = worst[]
    (w.i in eq_local && w.j in unk_local) ? w.cell : CartesianIndex(1, 1)
end
println("\n── Representative cell ", Tuple(cstar), " ──")
println("  genuine unknowns x at this cell:")
for i in 1:ncol
    @printf("    %-14s = %.10g\n", string(eqe.genuine_vars[i]), x_g[i][cstar])
end
println("  scalar θ fields (params + scalar aggregates):")
for k in keys(θ)
    v = θ[k]
    v isa Number && @printf("    %-14s = %.10g\n", string(k), v)
end
println("  matrix θ fields (showing this cell's value):")
for k in keys(θ)
    v = θ[k]
    (v isa AbstractArray && size(v) == size(x_g[1])) && @printf("    %-14s[cell] = %.10g\n", string(k), v[cstar])
end
println("  genuine residuals R at this cell:  ", [R[i][cstar] for i in 1:nrow])
println("  full genuine Jacobian at this cell (rows=eqs, cols=", eqe.genuine_vars, "):")
for i in 1:nrow
    println("    ", [J[i, j][cstar] for j in 1:ncol])
end
println("  → the 2×2 SCC sub-block  (rows = local eqs $eq_local,  cols = $scc_unks):")
for i in eq_local
    println("    ", [J[i, j][cstar] for j in unk_local], "      |  R[$i] = ", R[i][cstar])
end

println("\n(Equations marked * are in the 2×2 SCC.)")
println("Done.")
