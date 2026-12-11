# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Description: Newton-Raphson algorithm for solving for the equilibrium of the model.
# The adaptive Richardson inner solver (`:richardson`) follows Boehl (2021).


# ─────────────────────────────────────────────────────────────────────────────
# Anderson acceleration (type-II) for vector fixed-point problems.
#
# Used inside y_Iteration to accelerate convergence of the Richardson update:
#   g(y) = y + Δy  where  Δy = α · J̄⁻¹ (f(x) − J(x)·y)
#
# At each step k we store the last m residuals F_k = y_k − g(y_k) and their
# differences ΔF, Δy.  The mixing coefficients c minimise ‖ΔF · c + F_k‖₂
# (normal equations, m×m).  The accelerated iterate is:
#   y_{k+1} = g(y_k) + (Δy_hist − ΔF_hist) · c
#
# All operations are plain BLAS-1/2 on Float64 vectors.  The (m×m) normal
# equations are solved with Julia's `\` (LAPACK dgesv on a tiny matrix).
# ─────────────────────────────────────────────────────────────────────────────

mutable struct AndersonStateVec
    m        :: Int                       # history window size
    ΔF_hist  :: Vector{Vector{Float64}}   # residual differences, oldest-first
    Δy_hist  :: Vector{Vector{Float64}}   # iterate differences, oldest-first
    F_prev   :: Union{Nothing, Vector{Float64}}
    y_prev   :: Union{Nothing, Vector{Float64}}
end

AndersonStateVec(m::Int) = AndersonStateVec(m, Vector{Float64}[], Vector{Float64}[], nothing, nothing)

"""
    anderson_step_vec!(state, y, g_y) -> y_new

Given the current iterate `y`, the plain fixed-point update `g_y = g(y)`, and
accumulated history in `state`, returns the Anderson-mixed next iterate.

On the first call (no history) returns `g_y` unchanged.  Subsequent calls mix
the last `state.m` steps.  Updates `state` in place for the next call.
"""
function anderson_step_vec!(state::AndersonStateVec,
                             y    ::Vector{Float64},
                             g_y  ::Vector{Float64})::Vector{Float64}
    F_k = y .- g_y      # residual of the fixed-point map: F(y) = y − g(y)

    m_k = length(state.ΔF_hist)   # number of history entries available

    y_new = if m_k == 0
        copy(g_y)        # first step: plain fixed-point
    else
        # Normal equations: (ΔFᵀ ΔF) c = −ΔFᵀ F_k  (m_k × m_k)
        M_aa = [dot(state.ΔF_hist[i], state.ΔF_hist[j]) for i in 1:m_k, j in 1:m_k]
        rhs  = [-dot(state.ΔF_hist[i], F_k) for i in 1:m_k]
        c    = M_aa \ rhs

        # y_{k+1} = g(y_k) + (Δy − ΔF) · c
        y_aa = copy(g_y)
        for i in 1:m_k
            @. y_aa += c[i] * (state.Δy_hist[i] - state.ΔF_hist[i])
        end
        y_aa
    end

    # Update history: append new (ΔF, Δy), trim to m entries
    if !isnothing(state.F_prev)
        push!(state.ΔF_hist, F_k .- state.F_prev)
        push!(state.Δy_hist, y  .- state.y_prev)
        if length(state.ΔF_hist) > state.m
            popfirst!(state.ΔF_hist)
            popfirst!(state.Δy_hist)
        end
    end
    state.F_prev = F_k
    state.y_prev = copy(y)

    return y_new
end


"""
    _flat_x0(mod, tr, ss) -> Vector{Float64}

The search vector held flat at the steady state `ss`: the genuine unknowns of
the transition reduction `tr` (all endogenous variables when `tr === nothing`),
replicated over the `T − 1` transition periods in the driver's layout
`x[(t − 1)·n + j]`. The perturbation solver linearizes around this vector; the
production perfect-foresight solve never starts from it (its starting path is
the perturbation path, see `_transition_x0`), but direct driver callers and
tests do.
"""
function _flat_x0(mod::SequenceModel, tr::Union{TransitionReduction, Nothing}, ss)
    keys_s = tr === nothing ? collect(vars_of_type(mod, :endogenous)) : tr.genuine_var_keys
    T1 = mod.compspec.T - 1
    n  = length(keys_s)
    x0 = Vector{Float64}(undef, n * T1)
    for t in 1:T1, j in 1:n
        x0[(t - 1) * n + j] = Float64(ss.vars[keys_s[j]])
    end
    return x0
end


"""
    JVPOperator{F, X}

Matrix-free linear operator implementing `v ↦ J(x)·v` via forward-mode AD
(JVP). Passed to `IterativeSolvers.gmres` as the system matrix so that no
dense Jacobian is ever formed.

Implements the `LinearAlgebra.mul!` interface required by IterativeSolvers.
"""
struct JVPOperator{F, X <: AbstractVector{Float64}}
    f :: F                  # fullFunction: x → f(x)
    x :: X                  # current outer iterate
    n :: Int                # problem dimension
end

Base.size(op::JVPOperator)         = (op.n, op.n)
Base.size(op::JVPOperator, i::Int) = op.n
Base.eltype(::JVPOperator)         = Float64

function LinearAlgebra.mul!(out::AbstractVector, op::JVPOperator, v::AbstractVector)
    _tr_hb_poke!()   # heartbeat fallback: every GMRES iteration passes through here
    out .= JVP(op.f, op.x, v)
    return out
end


"""
    _detect_null_dirs(J̄, lu_fact; rtol, kmax, iters, deflate_cols, seed_V) -> (V, U, σv, σu)

Detect numerically-exact oblique null directions of `J̄` via inverse power
iteration on `(J̄ᵀJ̄)⁻¹` (right side) and `(J̄J̄ᵀ)⁻¹` (left side), reusing the
existing LU factorization — O(iters) sparse triangular solves per candidate,
no SVD. A direction qualifies only when its singular-value estimate is below
`rtol·max|J̄|` (default 1e-10: machine-zero modes only — genuine-but-small
modes are never truncated). Right candidates are deflated against previously
found columns and against the axis-aligned `deflate_cols` (the zero-column
nulls already pinned by the caller). With an exact null the iteration
converges in one application (amplification (σ_min2/σ_min)² per pass), so
healthy models pay one probe and return empty.

`seed_V`: skip right-side detection and take these (orthonormal) columns as
the right basis (user-supplied `null_dirs`); only left partners are searched.
Left vectors are verified (`‖J̄ᵀu‖ < rtol·max|J̄|`) before acceptance — an
unverifiable left partner is dropped rather than used to project the RHS.

Returns orthonormal bases `V` (right, n×k) and `U` (left, n×kᵤ ≤ k) plus the
corresponding singular-value estimates.
"""
function _detect_null_dirs(J̄::SparseMatrixCSC, lu_fact;
                           rtol::Float64 = 1e-10,
                           kmax::Int = 4,
                           iters::Int = 3,
                           deflate_cols::Vector{Int} = Int[],
                           seed_V::Union{Nothing,Matrix{Float64}} = nothing)
    n      = size(J̄, 1)
    jscale = maximum(abs, J̄)
    tol    = rtol * jscale
    V  = Matrix{Float64}(undef, n, 0)
    U  = Matrix{Float64}(undef, n, 0)
    σv = Float64[]; σu = Float64[]

    # axis deflation block for the already-pinned zero columns
    E = zeros(n, length(deflate_cols))
    for (j, c) in enumerate(deflate_cols); E[c, j] = 1.0; end

    deflate!(w, D) = (size(D, 2) == 0 || (w .-= D * (D' * w)); w)

    # ── right side ──────────────────────────────────────────────────────────
    if seed_V === nothing
        for k in 1:kmax
            D = hcat(V, E)
            v = [sin(0.7k + 0.13i) + 0.3cos(1.9k + 0.41i) for i in 1:n]
            for _ in 1:iters
                deflate!(v, D); nv = norm(v); nv > 0 || break; v ./= nv
                v = lu_fact \ (lu_fact' \ v)          # ≈ (J̄ᵀJ̄)⁻¹ v
            end
            deflate!(v, D); nv = norm(v); nv > 0 || break; v ./= nv
            σ = norm(J̄ * v)
            σ < tol || break                          # next-smallest mode is healthy — done
            V = hcat(V, v); push!(σv, σ)
        end
    else
        V = seed_V
        append!(σv, [norm(J̄ * seed_V[:, j]) for j in 1:size(seed_V, 2)])
    end

    # ── left partners (span only; (u,v) pairing is irrelevant for projection) ─
    for k in 1:size(V, 2)
        u = [cos(1.3k + 0.29i) + 0.4sin(2.3k + 0.17i) for i in 1:n]
        for _ in 1:iters
            deflate!(u, U); nu = norm(u); nu > 0 || break; u ./= nu
            u = lu_fact' \ (lu_fact \ u)              # ≈ (J̄J̄ᵀ)⁻¹ u
        end
        deflate!(u, U); nu = norm(u); nu > 0 || break; u ./= nu
        σ = norm(J̄' * u)
        σ < tol || continue                           # not a verified left null — drop
        U = hcat(U, u); push!(σu, σ)
    end

    return V, U, σv, σu
end


"""
    _lm_augmented_qr(J̄, λ) -> SPQR factorization of [J̄; √λ·I]

Damped least-squares (Levenberg–Marquardt) step operator. The minimizer of
`‖J̄y − F‖² + λ‖y‖²` responds to each singular mode with `σ/(σ²+λ)` instead of
`1/σ`: healthy modes (σ ≫ √λ) are solved essentially exactly, while machine-
zero modes (σ ≪ √λ) map to ~0 instead of ~∞ — no 1/σ_min junk is ever
CREATED, so nothing has to be cancelled in Float64 afterwards. Computed
stably as ordinary least squares on the AUGMENTED stack `[J̄; √λI]·y ≈ [F; 0]`
(never forms J̄ᵀJ̄, whose conditioning is the SQUARE of J̄'s): the √λ·I block
guarantees every direction at least √λ of grip, so the sparse QR has no tiny
pivots. Factor once per J̄ (chord-style), reuse every iteration.
"""
_lm_augmented_qr(J̄::SparseMatrixCSC, λ::Float64) =
    qr([J̄; spdiagm(0 => fill(sqrt(λ), size(J̄, 2)))])

"""
    _lm_step(qr_aug, Fx, n) -> Vector{Float64}

One damped least-squares step: solve the augmented system for the RHS
`[Fx; 0ₙ]`. `n` is the column dimension of the original J̄.
"""
_lm_step(qr_aug, Fx::AbstractVector, n::Int) =
    Vector{Float64}(qr_aug \ vcat(Vector{Float64}(Fx), zeros(n)))


# ── Jacobian factorization: true partial pivoting + a verified back-solve ─────
# UMFPACK's default pivot tolerance (0.1) trades accuracy for sparsity, and on
# some sparsity patterns the factorization it returns is not a factorization
# of the matrix at all: on the NK2 tutorial model at T = 300 the relative residual of a
# back-solve through `lu(J̄)` was 1.46 (2026-09-17), which turned the
# first Newton step into garbage and was misread for a week as an economic
# instability of the model. Forcing the tolerance to 1.0 gave 3e-15. The
# perturbation solver had guarded against this since 2026-09-11; the Newton
# driver now factorizes the same way and verifies the factorization with one
# multiplication back through the matrix before using it.
function _lu_partial_pivot(J::SparseMatrixCSC)
    F = SparseArrays.UMFPACK.UmfpackLU(J)
    F.control[SparseArrays.UMFPACK.JL_UMFPACK_PIVOT_TOLERANCE] = 1.0
    SparseArrays.UMFPACK.umfpack_numeric!(F; reuse_numeric = false)
    LinearAlgebra.issuccess(F) || throw(LinearAlgebra.SingularException(0))
    return F
end

"Largest relative back-solve residual accepted from a Jacobian factorization."
const _LU_BACKSOLVE_RTOL = 1e-8

"""
    _lu_backsolve_relres(lu_fact, A, b) -> Float64

Relative residual `‖A·(lu_fact \\ b) − b‖ / ‖b‖` of one back-solve — the
verification both the perturbation solver and the Newton driver apply to a
fresh factorization.
"""
function _lu_backsolve_relres(lu_fact, A::SparseMatrixCSC, b::AbstractVector)
    nb = norm(b)
    nb == 0.0 && return 0.0
    return norm(A * (lu_fact \ b) .- b) / nb
end


"""
    NewtonRaphsonHANK(x_0, J̅_sparse, exog_paths, mod, ss_initial, ss_ending; ...) -> NamedTuple

Outer Newton-Raphson loop for the HANK sequence-space solver.

Finds `x` such that `f(x) = 0`, where `f` is the full model pipeline
(BackwardIteration → ForwardIteration → assemble_full_xMat → Residuals).

## Arguments

- `x_0::Vector{Float64}`: initial guess, length `n_endog × (T-1)` (endogenous
  variable sequence only; with `tr`, the genuine unknowns of `tr` only).
- `J̅_sparse::SparseMatrixCSC`: steady-state Jacobian. A sparse LU factorization
  (UMFPACK, partial pivoting) is computed from this once before the loop and
  used as the preconditioner inside the inner solver (and as the step operator
  of `:chord`).
- `exog_paths::NamedTuple`: exogenous variable sequences, generated once before
  the loop via `generate_exog_paths(mod, T-1)`. Fixed across iterations.
- `mod::SequenceModel`: the model.
- `ss_initial`: starting steady state (t=0); used as the left boundary in
  `assemble_full_xMat` and as the initial distribution for `ForwardIteration`.
- `ss_ending`: ending steady state (t=T); used as the right boundary and as
  the terminal policy condition for `BackwardIteration`. For a transitory shock
  pass the same `SteadyState` object for both.
- `ε`: convergence tolerance on `‖f(x)‖` (default `mod.compspec.ε`, the
  model's tolerance).
- `γ`: Rayleigh-quotient damping parameter in (1, 2) for the Richardson inner
  loop (default `1.5`); used only when `solver = :richardson`.
- `max_iter`: maximum outer Newton iterations (default `100`).
- `solver::Symbol`: inner linear solver. `:richardson` (default) uses the
  Boehl (2021) Richardson iteration; `:gmres` uses restarted GMRES from
  IterativeSolvers.jl with `lu_fact` as a left preconditioner; `:chord` takes
  the direct step `lu_fact \\ F`; `:lm` uses the
  damped least-squares step `qr([J̄; √λ_lm·I]) \\ [F; 0]` — the σ/(σ²+λ)
  spectral filter that sends machine-zero modes to 0 instead of ∞, the
  arithmetic of choice when J̄ carries a structural exact null (e.g. the
  terminal-truncation/transversality mode of long-window asset models). The
  augmented factorization is computed once and reused (chord-style; no JVP
  refresh). NOTE: when J̄ is detected to be numerically singular (oblique
  machine-zero kernel, or lu needing the SingularException retry), the other
  solvers AUTO-SWITCH to `:lm` with an `@info` notice — see the escape hatch
  in the source if you must force an lu-based solver on a singular system.
  Formulations that do NOT work on a (near-)exactly-singular J̄, measured
  during an earlier campaign — kept here so they are not re-tried: a direct
  shift `lu(J̄+λI)` amplifies the null component of F by 1/λ (nonsymmetric);
  SPQR's basic solution `qr(J̄)\\F` leaves ~1/σ_min in the kernel (pivot not
  truncated); damped normal equations `cholesky(J̄ᵀJ̄+λ²I)` square the
  conditioning and stagnate (~9% step error at cond² ≈ 2e15) even under PCG
  polish. The augmented QR has none of these failure modes: its smallest
  singular value is √λ by construction.
- `λ_lm::Union{Symbol,Float64}`: `:lm` damping, default `:auto` = (1e-6·max|J̄|)².
  Sets the σ-crossover √λ between "invert" (healthy modes, σ ≫ √λ, solved to
  relative error λ/σ²) and "zero out" (σ ≪ √λ). Keep √λ well below the
  smallest genuine singular value and well above machine zero.
- `restart::Int`: GMRES restart parameter (default `30`). Used only when
  `solver = :gmres`.
- `lb`, `ub`: lower and upper bounds, one per unknown of a period, repeated
  over the periods; every iterate is clamped into the box (default `nothing`,
  no bound).
- `armijo_c::Float64`: sufficient-decrease constant of the backtracking
  line search (default `1e-4`).
- `tr`: the transition reduction (default `nothing`). When given, `x` holds
  only its genuine unknowns and the residual is built on the reduced system.
- `warmstart::Symbol`: household warm-start policy, `:keep` (default) or
  `:reset`. `:keep` reinstates the state find_ss recorded at the steady state
  (or the entry state when none was recorded) before the first evaluation and
  after every throw / NaN trial; `:reset` goes cold (pre-2026-08-28
  behaviour; escape hatch `HELIX_TR_WARMSTART=reset`). See
  [`_restore_ss_warmstart!`](@ref) for why cold is wrong on two-asset.
- `λ_tikhonov::Union{Float64,Symbol}`: structural-null handling, default `:auto`.
  `:auto` scans J̄ for all-zero columns (a purely forward-looking variable whose
  period-1 impact column is structurally zero), and if any are found, adds an
  auto-sized Tikhonov shift `λI` (λ = ‖J̄‖∞·ε^¾) so `lu(J̄)` is well-posed *and*
  zeros those columns' Newton step each iteration so the predetermined jump holds
  at its SS value. No null columns ⇒ λ=0, J̄ untouched. A `Float64` forces that λ
  (pinning still applies if a null is present); `0.0` forces it fully off.
- `null_dirs::Union{Symbol,Nothing,AbstractMatrix}`: OBLIQUE kernel handling
  (kernel-projected Newton steps — the discrete transversality condition for
  truncated-window models whose J̄ carries a numerically-exact null that is a
  *combination* of columns rather than a single zero column). Default `:auto`:
  cheaply probe J̄ for machine-zero singular directions (inverse power iteration
  through the existing LU — no SVD; healthy models pay one probe, find nothing,
  and behave bit-identically). When a kernel is found: warn with its anatomy,
  then each iteration (a) project the RHS off the verified left-null span
  (`F − Nu·NuᵀF` — the component no step can reduce at this linearization) and
  (b) project the step off the right-null span (`y − Nv·Nvᵀy` — never move
  along the kernel). IMPORTANT: convergence is still certified on the FULL
  untruncated `‖f(x)‖`, so projection can never manufacture a spurious
  solution — it only changes the search path. A `Matrix` supplies the right
  basis directly (e.g. from `transition_jacobian_svd`); `nothing` disables.
- `strict_rank::Bool = false`: if `true`, error out (with anatomy) instead of
  projecting when ANY rank deficiency is detected (zero columns or oblique
  kernel) — for users who want a singular J̄ treated as a model error.
- `null_rtol::Float64 = 1e-10`: relative threshold below which a probed
  singular value counts as an exact null. Conservative by design: genuine-but-
  small modes (e.g. an unstabilized tracking recursion) are never truncated.

## Returns

NamedTuple `(x, y, converged, n_iterations, final_residual)` where:
- `x`: solution vector (or best iterate on early exit)
- `y`: last Newton step direction
- `converged::Bool`: whether `‖f(x)‖ < ε` was reached within `max_iter`
- `n_iterations::Int`: number of outer iterations that ran
- `final_residual::Float64`: `‖f(x*)‖` at termination
"""
function NewtonRaphsonHANK(x_0::Vector{Float64},
                            J̅_sparse::SparseMatrixCSC,
                            exog_paths::NamedTuple,
                            mod::SequenceModel,
                            ss_initial,
                            ss_ending;
                            ε        = mod.compspec.ε,      # outer convergence — from YAML
                            γ        = 1.5,
                            max_iter = 100,
                            solver   :: Symbol = :richardson,
                            restart  :: Int    = 30,
                            lb       :: Union{Vector{Float64}, Nothing} = nothing,
                            ub       :: Union{Vector{Float64}, Nothing} = nothing,
                            armijo_c :: Float64 = 1e-4,
                            λ_tikhonov :: Union{Float64, Symbol} = :auto,
                            null_dirs :: Union{Symbol, Nothing, AbstractMatrix} = :auto,
                            strict_rank :: Bool = false,
                            null_rtol :: Float64 = 1e-10,
                            λ_lm     :: Union{Symbol, Float64} = :auto,
                            tr       :: Union{TransitionReduction, Nothing} = nothing,
                            warmstart :: Symbol = Symbol(get(ENV, "HELIX_TR_WARMSTART", "keep")))

    # ── Structural-null detection + Tikhonov regularization (automatic) ──────────
    # A purely forward-looking variable (enters only as x(+1)) has a structurally
    # all-zero period-1 column in J̄: x_1 is a *predetermined* jump, pinned to its
    # SS value by the IRF boundary condition, not a free unknown. That zero column
    # (σ_min = 0) makes lu(J̄) throw SingularException — and J̄ is the shared
    # preconditioner/direct-solve for all three inner solvers. We repair it in two
    # automatic steps, both keyed off one zero-column scan (O(nnz), no user knob):
    #   (1) SHIFT  — add λI so the factorization is well-posed. λ is auto-sized to
    #                ‖J̄‖∞·ε^¾, decades below the smallest *genuine* singular value
    #                (in one model σ_min,genuine ≈ 6e-4) so genuine directions are
    #                essentially untouched.
    #   (2) PIN    — the shift alone hands the null direction a spurious step
    #                y_null ≈ F/λ (~1e7 in that model); we zero it after every inner
    #                solve so x_1 holds at its SS start value. The null column
    #                carries no residual information, so zeroing its step is exact,
    #                not an approximation (verified: pinned ≡ raw in ‖F‖).
    # Healthy models have no zero column ⇒ null_cols empty ⇒ λ=0, J̄ untouched,
    # bit-identical behavior. `λ_tikhonov=:auto` (default) does the above; a Float64
    # forces that λ (pin still applies if a null is present); 0.0 forces it fully
    # off (will throw on a genuinely singular J̄ — escape hatch for debugging).
    colmax    = vec(maximum(abs, J̅_sparse; dims = 1))
    jscale    = maximum(colmax)
    null_cols = findall(c -> c < 1e-10 * jscale, colmax)
    auto_λ    = jscale * eps(Float64)^0.75

    λ_eff = λ_tikhonov isa Symbol ? (isempty(null_cols) ? 0.0 : auto_λ) :
                                    Float64(λ_tikhonov)
    # A null column cannot be factored without a shift; bump a forced-0 up to auto.
    (!isempty(null_cols) && λ_eff == 0.0) && (λ_eff = auto_λ)

    if !isempty(null_cols)
        _keys = isnothing(tr) ? collect(vars_of_type(mod, :endogenous)) :
                                tr.genuine_var_keys
        _ng   = length(_keys)
        _lab  = ["$(_keys[(c - 1) % _ng + 1]) period $((c - 1) ÷ _ng + 1)"
                 for c in null_cols]
        helix_info(:HX_TR_NULLCOLS; n = length(null_cols),
                   pl = length(null_cols) == 1 ? "" : "s",
                   vars = _fmt_var_list(_lab), lambda = λ_eff)
        length(_lab) > 6 &&
            _log_line("(structural-null columns, full list: $(join(_lab, ", ")))")
    end

    J̅_shifted = λ_eff == 0.0 ? J̅_sparse : J̅_sparse + λ_eff * I

    # Exact sparse LU factorization (UMFPACK) — reused on every y_Iteration call.
    # Partial pivoting prevents the NaN/Inf factors that ILU(0) produced. A
    # STRUCTURALLY singular J̄ throws here — retry once with the auto shift so the
    # oblique-null machinery below can still analyze and (if legitimate) project.
    lu_was_singular = false
    lu_fact = try
        _lu_partial_pivot(J̅_shifted)
    catch e
        e isa LinearAlgebra.SingularException || rethrow(e)
        lu_was_singular = true
        λ_eff = max(λ_eff, auto_λ)
        J̅_shifted = J̅_sparse + λ_eff * I
        helix_warn(:HX_TR_LU_RETRY; lambda = λ_eff)   # surface log
        _lu_partial_pivot(J̅_shifted)
    end
    test_rhs = ones(size(J̅_sparse, 1))
    test_sol = lu_fact \ test_rhs
    any(!isfinite, test_sol) && helix_error(:HX_TR_LU_NONFINITE)
    # A finite step is not yet a correct one (see `_lu_partial_pivot`): verify
    # the factorization by multiplying the test solve back through the matrix.
    lu_relres = norm(J̅_shifted * test_sol .- test_rhs) / norm(test_rhs)
    lu_relres <= _LU_BACKSOLVE_RTOL ||
        helix_warn(:HX_TR_LU_UNVERIFIED; relres = _fmt_norm(lu_relres))

    # ── Oblique kernel detection + projection setup ───────────────────────────────
    # An oblique kernel (a null COMBINATION of columns/rows, e.g. the terminal-
    # truncation/transversality mode of long-window asset-pricing models) is
    # invisible to the zero-column scan above, and an unprojected step then carries
    # a ~‖F‖/σ_min-sized junk component along the kernel that no line search can
    # accept. We project it out. The convergence test below stays on the FULL
    # residual, so projection can never certify a spurious solution — the possible
    # outcomes are a genuine solution or an honest (well-diagnosed) stall.
    n_rows = size(J̅_sparse, 1)
    Nv = Matrix{Float64}(undef, n_rows, 0)   # right/kernel basis (step projection)
    Nu = Matrix{Float64}(undef, n_rows, 0)   # verified left basis (RHS projection)
    σv_est = Float64[]
    if null_dirs isa AbstractMatrix
        Q  = Matrix(qr(Matrix{Float64}(null_dirs)).Q)   # defensive orthonormalization
        Nv = Q[:, 1:size(null_dirs, 2)]
        _, Nu, σv_est, _ = _detect_null_dirs(J̅_sparse, lu_fact;
                                             rtol = null_rtol, seed_V = Nv,
                                             deflate_cols = null_cols)
    elseif null_dirs === :auto
        Nv, Nu, σv_est, _ = _detect_null_dirs(J̅_sparse, lu_fact;
                                              rtol = null_rtol,
                                              deflate_cols = null_cols)
    end
    has_vproj = size(Nv, 2) > 0
    has_uproj = size(Nu, 2) > 0

    if strict_rank && (has_vproj || !isempty(null_cols))
        helix_error(:HX_TR_RANK_DEFICIENT;
                    n_zero = length(null_cols),
                    pl = length(null_cols) == 1 ? "" : "s",
                    n_oblique = size(Nv, 2),
                    pl2 = size(Nv, 2) == 1 ? "" : "s",
                    sigma = round.(σv_est, sigdigits = 2))
    end

    # ── Singular J̄ ⇒ default to the :lm damped least-squares step ───────────────
    # When J̄ is numerically singular — an oblique machine-zero kernel, or an lu
    # that only factored after the SingularException retry — every lu-based inner
    # step manufactures a ~‖F‖/σ_min junk component along the kernel (the shifted
    # lu amplifies the null component of F by 1/λ; measured, not hypothetical),
    # which the line search must then reject. The :lm σ/(σ²+λ) filter sends those
    # modes to 0 instead of ∞, so it is the correct arithmetic here: auto-switch.
    # The kernel projections above still apply (they compose). Escape hatch to
    # force an lu-based solver on a singular system: pass `null_dirs = nothing`
    # (skips kernel detection) with a Float64 `λ_tikhonov` (pre-shifts J̄ so lu
    # cannot throw).
    if solver !== :lm && (has_vproj || lu_was_singular)
        helix_info(:HX_TR_LM_SWITCH;
                   reason = lu_was_singular ? :retry : :kernel,
                   solver = solver)
        solver = :lm
        # Fresh solver line, the SS LM-fallback re-print pattern,
        # as a sub-line of the transition's `Method:` header.
        _flow_println("Solver: LM (damped least-squares, auto), until ‖f‖ ≤ $(ε)"; level = 1)
    end

    # ── :lm damped least-squares operator (factored once, chord-style) ──────────
    qr_aug   = nothing
    λ_lm_eff = 0.0
    if solver === :lm
        λ_lm_eff = λ_lm isa Symbol ? (1e-6 * jscale)^2 : Float64(λ_lm)
        helix_info(:HX_TR_LM_INNER; lambda = λ_lm_eff,   # surface log
                   sqrt_lambda = sqrt(λ_lm_eff))
        qr_aug = _lm_augmented_qr(J̅_sparse, λ_lm_eff)
    end

    if has_vproj
        _keys = isnothing(tr) ? collect(vars_of_type(mod, :endogenous)) :
                                tr.genuine_var_keys
        _ng   = length(_keys)
        _vlab(r) = "$(_keys[(r - 1) % _ng + 1])@t=$((r - 1) ÷ _ng + 1)"
        anat = map(1:size(Nv, 2)) do j
            top = partialsortperm(vec(abs.(Nv[:, j])), 1:min(4, n_rows), rev = true)
            "dir $j (σ≈$(round(σv_est[j], sigdigits=2))): " *
                join(["$(_vlab(r)) $(round(Nv[r, j], digits=3))" for r in top], ", ")
        end
        helix_warn(:HX_TR_KERNEL; n = size(Nv, 2),
                   pl = size(Nv, 2) == 1 ? "" : "s")
        # Per-direction anatomy is LOG-ONLY (settled 2026-08-14).
        _log_line("(kernel anatomy: " * join(anat, "; ") * ")")
    end

    # Expand per-variable bounds to the full n_endog*(T-1) search vector.
    # Layout: x[(t-1)*n_endog + j] = var j at period t, so repeat(lb, T-1) gives
    # the correct bound for each position.
    n_full  = length(x_0)
    lb_full = isnothing(lb) ? fill(-Inf, n_full) : repeat(lb, div(n_full, length(lb)))
    ub_full = isnothing(ub) ? fill(+Inf, n_full) : repeat(ub, div(n_full, length(ub)))
    project(v) = clamp.(v, lb_full, ub_full)

    # Build the residual closure once. exog_paths is fixed across NR iterations,
    # so we partially apply it to get a single-arg closure for JVP/inner solvers.
    residual_fn  = build_residual_fn(mod, ss_initial, ss_ending; tr = tr)

    # ── Household warm start: a KNOWN state before every evaluation ──────────
    # The warm start is per-branch state on the compiled model, shared by every
    # residual closure built from `mod`; an evaluation that THREW mid-EGM leaves
    # it partially overwritten, and evaluating even a good x from that poisoned
    # state can throw too. The driver therefore reinstates a known state on
    # entry and after every throw / NaN trial.
    #
    # `warmstart = :keep` (default): the known state is the one find_ss recorded
    # at the steady state (`_restore_ss_warmstart!`), or — for a model driven
    # without find_ss (hand-built harnesses) — whatever the caches hold on
    # entry. `:reset` is the pre-2026-08-28 behaviour (cold caches) and is kept
    # only as an escape hatch (HELIX_TR_WARMSTART=reset): on two-asset a reset
    # turns the shocked-path residual from 2.7e-3 into 2.9e4 (9655/10,500 cells
    # in the KKT fallback), which is why the nonlinear two-asset transition had
    # never converged. Details in `_restore_ss_warmstart!`'s docstring.
    warmstart in (:keep, :reset) ||
        throw(ArgumentError("warmstart must be :keep or :reset, got $(repr(warmstart))"))
    _tr_keep_ws = warmstart === :keep
    _tr_ws_snap = if _tr_keep_ws
        _restore_ss_warmstart!(mod) ? mod.compiled_functions.ss_warmstart[] :
                                      mod.compiled_functions.snapshot_egm_warmstart()
    else
        nothing
    end
    _tr_clean_warmstart!() = _tr_keep_ws ?
        mod.compiled_functions.restore_egm_warmstart!(_tr_ws_snap) :
        mod.compiled_functions.reset_egm_warmstart!()
    _tr_keep_ws || mod.compiled_functions.reset_egm_warmstart!()

    # Every evaluation — each GMRES/Richardson JVP, each line-search trial —
    # starts its backward pass from that known state. The backward pass begins at
    # period T-1, next to the terminal steady state, so the SS warm start is its
    # natural seed; left to itself it began from the caches the PREVIOUS pass left
    # at period 1. That made the JVP operator depend on the call history: on the
    # two-asset model, with E[V'] read at the bound, a KKT branch's Stage-1 roots
    # sit next to the χ-cost pole and the left-over caches select other roots —
    # the same JVP at the first-order path came out 65% off the SS-seeded one
    # (which matches J̄ to 2e-4), and GMRES preconditioned by J̄ never finished
    # its first solve (2026-09-28). `:reset` keeps its cold behaviour.
    fullFunction = _tr_keep_ws ?
        (x_Vec::AbstractVector) -> (_tr_clean_warmstart!(); residual_fn(x_Vec, exog_paths)) :
        (x_Vec::AbstractVector) -> residual_fn(x_Vec, exog_paths)

    x         = project(copy(x_0))   # clamp initial guess into feasible box
    Fx        = fullFunction(x)
    y         = zeros(length(x))   # Newton step direction; carried across outer iterations
    n_iter    = 0
    converged = false
    hb        = TransitionHeartbeat()   # ephemeral searching/Armijo block
    _TR_HB_ACTIVE[] = hb                # compute-path pokes refresh it (ticker fallback)

    # The step's last inner solve, for the iteration row's tail (display only;
    # set by the iterative inner solvers, GMRES and adaptive Richardson).
    inner_last = Ref{Union{Nothing, Tuple{String, Int, Bool}}}(nothing)
    # The grind guard of the search monitor (SteadyState.jl), on this loop's own
    # iterations: every accepted step lowers ‖f‖ (Armijo), so the current path
    # is the best one, and the search grinds when ‖f‖ has fallen by less than
    # half over its last `_TR_GRIND_WINDOW` iterations (Vasudeva, 2026-11-30).
    # The slowest search on record that converged (two-beta tutorial, adaptive
    # Richardson, 67 iterations) never fell by less than a factor 4.8 over 20.
    norms_seen = Float64[]
    for i in 1:max_iter
        nrm = norm(Fx)
        # The search's first row: ‖f‖ at the starting path (2026-11-21).
        i == 1 && helix_print(:HX_RUN_TR_ITER0; level = 1, norm = _fmt_norm(nrm))
        if nrm < ε
            converged = true
            break
        end
        push!(norms_seen, nrm)
        if i > _TR_GRIND_WINDOW && !(nrm < _GRIND_FACTOR * norms_seen[i - _TR_GRIND_WINDOW])
            _tr_hb_close!(hb)
            helix_warn(:HX_TR_GRIND; i = n_iter, w = _TR_GRIND_WINDOW,
                       from = _fmt_norm(norms_seen[i - _TR_GRIND_WINDOW]), to = _fmt_norm(nrm))
            return (x=x, y=y, converged=false, n_iterations=n_iter, final_residual=nrm)
        end
        n_iter  = i
        t_iter0 = time()
        inner_last[] = nothing   # the row's tail reports this step's inner solve only
        _tr_hb_iter!(hb, i, nrm)

        # ── Inner solver (JVP path; NaNInValueFunction can propagate out) ──────
        # Kernel handling: deflate the RHS on the verified left-null span (that
        # residual component is invariant under ANY step at this linearization —
        # asking the solver for it only produces a 1/σ_min-sized junk step). The
        # full Fx is still what the line search and convergence test see.
        Fx_rhs = has_uproj ? Fx .- Nu * (Nu' * Fx) : Fx
        local nan_detected
        ε_inner = mod.compspec.ε_inner   # Eisenstat-Walker √ε inner tolerance
        # The starting path `x_0` is the perturbation path (the production
        # entry points compute it first; see `_transition_x0`), so Newton
        # begins where the first-order response ends and every iteration,
        # including the first, uses the inner solver the user chose. The
        # driver's own "first-order first step" (2026-08-28 to 2026-09-17)
        # duplicated that step with an unverified factorization and the raw
        # residual at the shocked path rather than a linearization; it is gone.
        try
            if solver === :gmres
                y, nan_detected = y_GMRES(lu_fact, Fx_rhs, x, y, fullFunction;
                                          restart, ε = ε_inner, inner = inner_last)
            elseif solver === :chord
                y            = lu_fact \ Vector{Float64}(Fx_rhs)
                nan_detected = any(isnan, y)
            elseif solver === :lm
                y            = _lm_step(qr_aug, Fx_rhs, n_rows)
                nan_detected = any(isnan, y)
            else
                y, nan_detected = y_Iteration(lu_fact, Fx_rhs, x, y, fullFunction;
                                              γ, ε = ε_inner, inner = inner_last)
            end
        catch e
            (e isa NaNInValueFunction || e isa DomainError) || rethrow(e)
            _tr_clean_warmstart!()   # a throw can poison the warm start
            _tr_hb_close!(hb)
            helix_warn(:HX_TR_JVP_FAIL; i = i, exception = nameof(typeof(e)),
                       nx = norm(x), ex = extrema(x))
            return (x=x, y=y, converged=false, n_iterations=n_iter, final_residual=norm(Fx))
        end

        # Pin the structural-null directions: their column is zero so the (shifted)
        # solve hands them a spurious y ≈ F/λ (~1e7) that, while invisible to ‖F‖,
        # bloats the step and wrecks the projected line search. Zero them so the
        # predetermined jump (e.g. re₁) holds at its SS start value. No-op when no
        # null columns were detected.
        isempty(null_cols) || (y[null_cols] .= 0.0)

        # Kernel-project the step: never move along the oblique null span — the
        # linearization carries no information there, and in a truncated window
        # this IS the no-bubble/transversality side condition. No-op when clean.
        has_vproj && (y .-= Nv * (Nv' * y))

        # if nan_detected
        #     @warn "NR iter $i: NaN in Λxy — returning (x, y)"
        #     return (x=x, y=y, converged=false, n_iterations=n_iter, final_residual=norm(Fx))
        # end

        # ── Line search ───────────────────────────────────────────────────────────
        # All inner solvers produce a (quasi-)Newton direction that is a descent
        # direction for Φ = ½‖F‖² when J̄ ≈ J(x): Armijo
        #   ‖F(x-αy)‖² ≤ ‖F(x)‖²·(1 - 2·armijo_c·α)
        # is then satisfiable for sufficiently small α, so halving terminates.
        # :chord's step y = (J̄+λI)⁻¹F(x) is the exact SS-Jacobian Newton step — a
        # descent direction near the SS (verified ⟨JᵀF,y⟩ = ‖F‖²) — so it too takes
        # the Armijo line search rather than an unconditional α=1 step. (The old
        # α=1-only chord path overshot on one model, 0.108→0.235; backtracking finds the
        # descent α.) If a later iterate's chord step is not descent, Armijo will
        # backtrack to exhaustion and return early — surfaced, not silently wrong.
        α_ls    = 1.0
        Φ0      = nrm^2
        x_new   = project(x .- y)
        Fx_new  = nothing
        step_ok = false
        n_bt    = 10
        for bt in 0:n_bt
            _tr_hb_poke!()   # heartbeat fallback: trials are full model evals
            trial_norm_s  = "n/a"                  # trial diagnostics for the
            trial_extra_s = ", evaluation threw"   # BACKTRACK log record
            try
                Fx_new   = fullFunction(x_new)
                armijo_ok = norm(Fx_new)^2 ≤ Φ0 * (1 - 2 * armijo_c * α_ls)
                if !any(isnan, Fx_new) && armijo_ok
                    step_ok = true
                    break
                end
                # A trial can write NaN into the EGM warm-start caches without
                # throwing; evaluate every subsequent (smaller-α) trial from a
                # clean start, mirroring the catch path below.
                n_nan = count(isnan, Fx_new)
                trial_norm_s  = string(round(norm(filter(isfinite, Fx_new)), sigdigits = 6))
                trial_extra_s = n_nan > 0 ? ", $(n_nan) non-finite" : ""
                n_nan > 0 && _tr_clean_warmstart!()
            catch e
                (e isa NaNInValueFunction || e isa DomainError) || rethrow(e)
                # A throw mid-evaluation can leave the EGM warm-start partially
                # overwritten; reset so the next (smaller-α) trial — and any
                # later accepted step — evaluates from a clean start, not garbage.
                _tr_clean_warmstart!()
            end
            bt == n_bt && break
            α_ls  /= 2
            x_new  = project(x .- α_ls .* y)
            # Durable record (log) + ephemeral sub-line (screen).
            helix_print(:HX_RUN_TR_BACKTRACK; i = i, alpha = α_ls,
                        norm = trial_norm_s, nonfinite = trial_extra_s)
            _tr_hb_armijo!(hb, α_ls)
        end

        if !step_ok
            _tr_hb_close!(hb)
            helix_warn(:HX_TR_BACKTRACK_EXHAUSTED; i = n_iter, n = n_bt + 1)
            return (x=x, y=y, converged=false, n_iterations=n_iter, final_residual=norm(Fx))
        end

        # Accept step; scale warm-start y proportionally for next iteration.
        y  = α_ls .* y
        x  = x_new
        Fx = Fx_new
        _tr_hb_hide!(hb)   # the permanent iter line replaces the ephemeral block
        helix_print(:HX_RUN_TR_ITER; level = 1, i = i, norm = _fmt_norm(norm(Fx)),
                    t = round(time() - t_iter0, digits = 1), tail = _tr_iter_tail(α_ls, inner_last[]))
        α_ls < 1.0 && _log_line("(iter $i accepted α = $α_ls)")
    end

    _tr_hb_close!(hb)
    final_residual = norm(Fx)
    # The non-convergence diagnosis (HX-TR-NOCONV) is emitted by the flow layer
    # beside the ✗ closer; no warning here.
    return (x=x, y=y, converged=converged, n_iterations=n_iter, final_residual=final_residual)
end


"""
    y_Iteration(lu_fact, Fx, x, y0, fullFunction; γ, max_iter, ε, k_div,
                anderson_m, inner) -> (Vector{Float64}, Bool)

Inner fixed-point iteration that recovers the Newton step `y ≈ J(x)⁻¹ f(x)`.

The update rule (Boehl 2021):

    y_{j+1} = y_j + α_j · J̄⁻¹ · (f(x) − J(x) y_j)

where `J̄⁻¹` is applied via the precomputed LU factorization and `α_j` is
the adaptive step-size from `alphaUpdate`. Convergence is declared when the
update magnitude `‖α_j R_j‖` falls below `ε`.

## Arguments

- `lu_fact`: precomputed LU factorization of the steady-state Jacobian J̄.
- `Fx::Vector{Float64}`: `f(x)` evaluated at the current outer iterate (passed
  in to avoid recomputation).
- `x::Vector{Float64}`: current outer iterate.
- `y0::Vector{Float64}`: warm-start direction from the previous outer step.
- `fullFunction`: the full model pipeline `x → f(x)`, used to compute JVPs.
- `γ`: Rayleigh-quotient damping bound (default `1.5`).
- `max_iter`: maximum inner iterations (default `500`).
- `ε`: convergence tolerance on `‖Δy‖` (default `1e-5`).
- `k_div`: number of consecutive iterations in which `‖Δy‖` must be
  increasing before α is halved (default `30`). Guards against divergence
  when the Rayleigh-quotient bound on α fails (e.g. complex or negative
  eigenvalues of J̄⁻¹J(x)).
- `anderson_m`: Anderson acceleration window (default `5`); the update above
  is mixed over the last `anderson_m` steps. `0` gives the plain Richardson
  update.
- `inner`: a `Ref` that receives `(solver name, iterations, converged)` for
  the iteration row (default `nothing`).

Returns `(y, nan_detected)`.
"""
function y_Iteration(lu_fact,
                     Fx::AbstractVector{Float64},
                     x::AbstractVector{Float64},
                     y0::AbstractVector{Float64},
                     fullFunction;
                     γ          = 1.5,
                     max_iter   = 500,
                     ε          = 1e-5,
                     k_div      = 30,
                     anderson_m = 5,
                     inner      = nothing)   # a Ref: (name, iterations, converged) for the row's tail

    n_dim        = length(Fx)
    y            = Vector{Float64}(y0)   # ensure dense throughout
    y_checkpoint = copy(y)               # last y where ‖Δy‖ was non-increasing
    α = 1.0

    # Pre-allocate inner-loop buffers once; reused every iteration via ldiv! / copyto!.
    # This eliminates ~5 allocations per inner iteration (up to 500 iters × n_endog*(T-1) elements).
    Λxy = Vector{Float64}(undef, n_dim)
    tmp = Vector{Float64}(undef, n_dim)   # scratch: Fx - Λxy
    R   = Vector{Float64}(undef, n_dim)
    M   = Vector{Float64}(undef, n_dim)
    Δy  = Vector{Float64}(undef, n_dim)

    prev_norm_Δy    = Inf   # ‖Δy‖ from the previous iteration
    consec_increases = 0    # consecutive iterations where ‖Δy‖ grew

    # Anderson acceleration state: mixes the last anderson_m plain update steps.
    # Disabled when anderson_m == 0 (falls back to pure Richardson).
    aa_state = anderson_m > 0 ? AndersonStateVec(anderson_m) : nothing

    for j in 1:max_iter
        _tr_hb_poke!()   # heartbeat fallback (works when the ticker is frozen / -t 1)
        # Normalize tangent before ForwardDiff to prevent Dual overflow in EGM.
        # JVP is linear in the tangent: JVP(f, x, v) = ‖v‖ · JVP(f, x, v/‖v‖).
        y_norm = norm(y)
        if iszero(y_norm)
            fill!(Λxy, 0.0)
        else
            copyto!(Λxy, JVP(fullFunction, x, y))
        end

        # NaN guard: if BackwardIteration produced NaN inside the JVP, Λxy will
        # contain NaN. Break immediately and signal the caller.
        if any(isnan, Λxy)
            n_nan = count(isnan, Λxy)
            helix_print(:HX_RUN_TR_NAN; j = j, n_nan = n_nan, n = length(Λxy),
                        ny = norm(y), nx = norm(x),
                        ex = extrema(x), ey = extrema(y))
            return (y, true)   # (current y, nan_detected)
        end

        @. tmp = Fx - Λxy                      # Fx − J(x)y  (in-place, no alloc)
        ldiv!(R, lu_fact, tmp)                  # J̄⁻¹ (f(x) − J(x)y), in-place
        ldiv!(M, lu_fact, Λxy)                  # J̄⁻¹ J(x) y  — for Rayleigh quotient
        α   = alphaUpdate(α, γ, y, M)
        @. Δy = α * R                           # in-place scale
        norm_Δy = norm(Δy)

        # Divergence guard: if ‖Δy‖ has grown for k_div consecutive iterations,
        # the Rayleigh-quotient bound on α is not tight enough (e.g. due to
        # complex eigenvalues). Halve α and revert y to the last checkpoint
        # (the most recent iterate where ‖Δy‖ was still non-increasing), then
        # restart the iteration from there with the reduced step size.
        if norm_Δy > prev_norm_Δy
            consec_increases += 1
            if consec_increases >= k_div
                α /= 2
                copyto!(y, y_checkpoint)         # revert to checkpoint (no alloc)
                # Anderson history built from diverging iterates is stale — flush it.
                if !isnothing(aa_state)
                    aa_state = AndersonStateVec(anderson_m)
                end
                consec_increases = 0
                prev_norm_Δy = Inf   # reset baseline; next step will always improve
                helix_print(:HX_RUN_TR_DIVGUARD; j = j, k = k_div,
                            alpha = round(α; digits = 6))
                continue   # recompute Λxy/R/M from the reverted y; do not apply old Δy
            end
        else
            consec_increases = 0
        end
        prev_norm_Δy = norm_Δy

        # Update y: Anderson-mixed step when aa_state is active, else plain Richardson.
        # g(y) = y + Δy is the plain fixed-point update; Anderson mixes the last
        # anderson_m such steps to accelerate convergence.
        g_y = y .+ Δy   # plain update (small alloc; needed as input to anderson_step_vec!)
        if !isnothing(aa_state)
            copyto!(y, anderson_step_vec!(aa_state, y, g_y))
        else
            copyto!(y, g_y)
        end

        # Advance checkpoint whenever we are in a non-increasing stretch.
        if consec_increases == 0
            copyto!(y_checkpoint, y)             # save checkpoint (no alloc)
        end

        if j % 10 == 0
            helix_print(:HX_RUN_TR_INNER_ITER; j = j, alpha = round(α; digits = 4),
                        norm = round(norm_Δy; digits = 6))
        end

        if norm_Δy < ε
            helix_print(:HX_RUN_TR_INNER_DONE; solver = "richardson",
                        outcome = :converged, n = j, pl = _pl(j))
            inner === nothing || (inner[] = (_tr_solver_display(:richardson), j, true))   # the row's tail
            return (y, false)
        end
    end

    inner === nothing || (inner[] = (_tr_solver_display(:richardson), max_iter, false))   # the row's tail
    helix_print(:HX_RUN_TR_INNER_DONE; solver = "richardson", outcome = :maxiter,
                n = max_iter, pl = _pl(max_iter),
                detail = "‖Δy‖ = $(round(prev_norm_Δy, sigdigits = 3))")
    return (y, false)
end


"""
    y_GMRES(lu_fact, Fx, x, y0, fullFunction; restart, max_iter, ε, inner) -> (Vector{Float64}, Bool)

Solves the Newton linear system `J(x)·y = f(x)` using restarted GMRES
(`IterativeSolvers.gmres!`) with `lu_fact` as a left preconditioner.

The Jacobian `J(x)` is never formed; matrix-vector products are computed via
`JVPOperator` (forward-mode AD through `fullFunction`). The previous Newton
step `y0` is used as the warm start.

Returns `(y, nan_detected)` matching the `y_Iteration` interface so that
the outer `NewtonRaphsonHANK` loop dispatches transparently.

## Arguments

- `restart::Int`: Krylov subspace size before restart (default `30`). With the
  exact LU preconditioner the preconditioned operator is near-identity near the
  solution, so convergence typically occurs in well under `restart` iterations.
- `max_iter::Int`: maximum number of GMRES restarts (default `20`).
- `ε`: relative residual tolerance (default `1e-6`).
- `inner`: a `Ref` that receives `(solver name, iterations, converged)` for
  the iteration row (default `nothing`).
"""
function y_GMRES(lu_fact,
                 Fx::AbstractVector{Float64},
                 x::AbstractVector{Float64},
                 y0::AbstractVector{Float64},
                 fullFunction;
                 restart  :: Int     = 30,
                 max_iter :: Int     = 20,
                 ε        :: Float64 = 1e-6,
                 inner               = nothing)   # a Ref: (name, iterations, converged) for the row's tail

    op  = JVPOperator(fullFunction, x, length(x))
    y   = copy(y0)   # warm start; gmres! modifies y in-place

    # maxiter is total iterations in IterativeSolvers (not number of restarts).
    y, history = gmres!(y, op, Fx;
                        Pl      = lu_fact,
                        restart = restart,
                        maxiter = max_iter * restart,
                        reltol  = ε,
                        log     = true)

    resnorms = history[:resnorm]
    inner === nothing ||
        (inner[] = (_tr_solver_display(:gmres), length(resnorms), history.isconverged))   # the row's tail
    if !history.isconverged
        helix_print(:HX_RUN_TR_INNER_DONE; solver = "gmres", outcome = :maxiter,
                    n = length(resnorms), pl = _pl(length(resnorms)),
                    detail = "residual = $(round(resnorms[end]; digits = 8))")
    else
        helix_print(:HX_RUN_TR_INNER_DONE; solver = "gmres", outcome = :converged,
                    n = length(resnorms), pl = _pl(length(resnorms)))
    end

    nan_detected = any(isnan, y)
    return (Vector{Float64}(y), nan_detected)
end


"""
    alphaUpdate(α, γ, y, M) -> Float64

Adaptive step-size rule for `y_Iteration` (Boehl 2021 §3).

Returns:

    α_new = min(α_prev,  γ / |R(J̄⁻¹ J(x), y)|)

where the Rayleigh quotient `R(J̄⁻¹ J(x), y) = dot(y, M) / dot(y, y)` and
`M = J̄⁻¹ J(x) y` is supplied by the caller (already computed in `y_Iteration`).

The bound `γ / |ray|` limits the effective spectral radius of the iteration
matrix, ensuring the inner loop is a contraction when `γ < 2`.
"""
function alphaUpdate(α::Float64, γ::Float64, y::AbstractVector{Float64}, M::AbstractVector{Float64})
    yy = dot(y, y)
    iszero(yy) && return α          # y = 0 on first call: Rayleigh quotient undefined, keep α
    ray = dot(y, M) / yy
    iszero(ray) && return α         # M = 0: no spectral info, keep α
    return min(α, γ / abs(ray))
end
