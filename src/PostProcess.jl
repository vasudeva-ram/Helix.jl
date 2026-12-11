# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# PostProcess.jl — diagnostics computed after a solve: the singular values of the
# steady-state and transition Jacobians. (Until 2026-12-04 this file also held
# the post-solve evaluation of auxiliary equations, which Helix no longer has.)


# ─────────────────────────────────────────────────────────────────────────────
# SVD diagnostics — localise weak identification / redundancy at a solved point
# ─────────────────────────────────────────────────────────────────────────────
#
# When a steady state (or transition) fails to converge to machine zero, the
# residual Jacobian's SVD says WHY:
#   • the smallest singular value's RIGHT vector names the weakly-identified
#     UNKNOWN direction (what the equations barely pin);
#   • its LEFT vector names the least-reachable EQUATION direction (the redundant
#     / inconsistent relation);
#   • the residual at the point shows which equations carry the floor.
# These tools CONSUME the diagnostics `find_ss` already captured (`SSDiagnostics`,
# carried on `SteadyStateResult.diagnostics`): the SAME residual the solver
# minimised, at the SAME floored/converged point — no re-solving, no residual
# duplication, and agnostic to which solver produced the point.


"""
    fd_jacobian(f, p; h=1e-6) -> Matrix{Float64}

Forward-difference Jacobian of a vector residual `f` at `p` (one extra `f` eval
per column). Pairs with [`SSDiagnostics`](@ref)'s NaN-safe `residual` closure.
"""
function fd_jacobian(f, p::AbstractVector; h::Float64 = 1e-6)
    F0 = f(p)
    J  = Matrix{Float64}(undef, length(F0), length(p))
    @inbounds for j in eachindex(p)
        pp = collect(float.(p)); pp[j] += h
        J[:, j] .= (f(pp) .- F0) ./ h
    end
    return J
end


"""
    svd_null_report(J; row_labels, col_labels, resid=nothing, k=6, io=stdout) -> SVD

Print the singular spectrum of `J` and, at the smallest singular value, the
top-`k` right (column) and left (row) singular-vector components — the
weakest-identified unknown direction and the least-reachable equation direction.
If `resid` is given, also lists the equations carrying the largest residual.
Returns the `SVD` object. Works for any labelled Jacobian (steady-state or the
stacked transition Jacobian).
"""
function svd_null_report(J; row_labels, col_labels, resid = nothing,
                         k::Int = 6, io = stdout)
    S = svd(Matrix(J))
    m, n = size(J)
    println(io, "SVD  $(m)×$(n)   σ_max=$(round(S.S[1], sigdigits=5))   " *
                "σ_min=$(round(S.S[end], sigdigits=4))   " *
                "σ_min2=$(round(S.S[max(1, end-1)], sigdigits=4))   " *
                "σ_min/σ_max=$(round(S.S[end] / S.S[1], sigdigits=4))")
    _topk(io, hdr, w, labels) = begin
        println(io, "\n", hdr)
        for j in first(sortperm(abs.(w), rev = true), min(k, length(w)))
            println(io, "  $(rpad(string(labels[j]), 24)) : $(round(w[j], sigdigits=4))")
        end
    end
    resid !== nothing &&
        _topk(io, "top residuals |F| (equations carrying the floor):", resid, row_labels)
    _topk(io, "right-null @ σ_min (weakly-identified unknown):", S.V[:, end], col_labels)
    _topk(io, "left-null @ σ_min (least-reachable / redundant equation):", S.U[:, end], row_labels)
    return S
end


"""
    ss_svd(ss::SteadyStateResult; steady_state=:initial, h=1e-6, k=6, verbose=true, io=stdout) -> NamedTuple

SVD analysis of the **steady-state residual Jacobian** at the point `find_ss`
reached — localises weak identification (a near-zero singular value whose right
vector names the unknown the equations barely pin) and redundancy / inconsistency
(the residual floor's equation support and the left-null direction).

Consumes the [`SSDiagnostics`](@ref) `find_ss` already captured
(`ss.diagnostics[steady_state]`): the finite-difference Jacobian is taken of the SAME
residual the solver minimised, at the SAME floored/converged point — no
re-solving, whichever solver produced it. Works whether or not the SS converged;
for a floored point, obtain `ss` via `get_steady_state(spec; strict=false)`.

`steady_state` picks the `:initial` or `:ending` steady state. Returns
`(; point, resid, J, S, unknowns, eq_labels, eq_indices, converged)`.

## Example
```julia
ss = get_steady_state(build_model("MyModel.yaml"); strict=false)
r  = ss_svd(ss)               # SVD + report at find_ss's floored point
r.S.S[end]                    # smallest singular value
```
"""
function ss_svd(ss; steady_state::Symbol = :initial, h::Float64 = 1e-6,
                k::Int = 6, verbose::Bool = true, io = stdout)
    d = ss.diagnostics[steady_state]::SSDiagnostics
    J = fd_jacobian(d.residual, d.point; h)
    if verbose
        println(io, "ss_svd [$steady_state]: ‖F‖ = $(round(d.resid_norm, sigdigits=5))  " *
                    "converged=$(d.converged)  " *
                    "(nres=$(length(d.eq_indices)), nunknowns=$(length(d.point)))\n")
    end
    S = verbose ?
        svd_null_report(J; row_labels = d.eq_labels, col_labels = d.unknowns,
                        resid = d.resid, k, io) :
        svd(J)
    return (; point = d.point, resid = d.resid, J, S, unknowns = d.unknowns,
            eq_labels = d.eq_labels, eq_indices = d.eq_indices, converged = d.converged)
end

"""
    ss_svd(spec::ModelSpec; strict=false, ss_reduction=nothing, steady_state=:initial, kw...) -> NamedTuple

Convenience: solve via `get_steady_state(spec; ss_reduction, strict)` (never throws by default),
then `ss_svd(result; steady_state, kw...)`.
"""
function ss_svd(spec::ModelSpec; strict::Bool = false,
                ss_reduction::Union{Nothing,Bool} = nothing,
                steady_state::Symbol = :initial, kw...)
    ss = get_steady_state(spec; ss_reduction = ss_reduction, strict = strict)
    return ss_svd(ss; steady_state = steady_state, kw...)
end


"""
    transition_jacobian_svd(ss; k=8, verbose=true, io=stdout) -> NamedTuple

SVD of the stacked perfect-foresight **transition Jacobian** `J̄` at the ending
steady state (`getSteadyStateJacobian`). Reports the singular spectrum and, at
`σ_min`, the right-null (free unknown, as `(var, period)`) and left-null
(redundant equation, as `(eq, period)`) — the standard rank-deficiency probe for
determinacy / closure diagnosis.

`ss` is a `SteadyStateResult` (has `.ss_ending` and `.model`). Returns
`(; J, S, right_null, left_null)` where the null entries are `(label, period, weight)`.
"""
function transition_jacobian_svd(ss; k::Int = 8, verbose::Bool = true, io = stdout)
    model = ss.model
    J   = getSteadyStateJacobian(ss.ss_ending, model)
    T   = model.compspec.T
    nv  = size(J, 1) ÷ (T - 1)
    # Column labels: J's unknowns are the :endogenous variables, in
    # vars_of_type order. Row labels: the equations, in model.equations order.
    # (var_names(model) would mislabel both — it also contains :heterogeneous
    # and :exogenous rows, which are not unknowns of the stacked system.)
    clabels = collect(vars_of_type(model, :endogenous))
    @assert length(clabels) == nv
    S = svd(Matrix(J))
    verbose && println(io, "transition SVD  $(size(J,1))²  T-1=$(T-1)  nv=$nv   " *
                           "σ_max=$(round(S.S[1],sigdigits=5))  " *
                           "σ_min=$(round(S.S[end],sigdigits=4))  " *
                           "σ_min2=$(round(S.S[end-1],sigdigits=4))")
    unpack(vec, label) = [ (label(1 + (idx-1) % nv), (idx-1) ÷ nv + 1, vec[idx])
                           for idx in first(sortperm(abs.(vec), rev = true), k) ]
    right_null = unpack(S.V[:, end], j -> clabels[j])
    left_null  = unpack(S.U[:, end], i -> _equation_label(model, i))
    if verbose
        println(io, "\nright-null @ σ_min (free unknown  var, period):")
        for (v, t, wt) in right_null; println(io, "  $(rpad(string(v),9)) t=$(rpad(t,4)): $(round(wt,sigdigits=4))"); end
        println(io, "\nleft-null @ σ_min (redundant equation, period):")
        for (v, t, wt) in left_null;  println(io, "  $(rpad(string(v),38)) t=$(rpad(t,4)): $(round(wt,sigdigits=4))"); end
    end
    return (; J, S, right_null, left_null)
end
