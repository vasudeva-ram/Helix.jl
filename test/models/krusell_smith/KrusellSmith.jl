# KrusellSmith.jl — model-specific functions for Krusell-Smith (1998).
#
# Auto-included by build_model_from_yaml. Contains:
#   exogenousZ           — AR(1) path generator for aggregate productivity Z
#   exogenousPermanentZ  — permanent shock path for Z

"""
    exogenousZ(T::Int; ρ::Float64 = 0.9, σ::Float64 = 0.1) -> Vector{Float64}

Deterministic MIT shock path for aggregate productivity Z. Z[1] = 1 (pre-shock
steady state), a shock of size σ hits at t=2, then AR(1) mean-reversion back
to 1 via Z[t] = 1 + ρ·(Z[t-1] - 1). Z[T] = 1 is enforced exactly.
"""
function exogenousZ(T::Int; ρ::Float64 = 0.9, σ::Float64 = 0.1)
    Z = ones(T)
    Z[1] = 1.0 + σ
    for t in 2:T-1
        Z[t] = 1.0 + ρ * (Z[t-1] - 1.0)
    end
    return Z
end


"""
    exogenousPermanentZ(T::Int; Z_start::Float64 = 1.0, Z_end::Float64 = 2.0, conv_rate::Float64 = 0.05) -> Vector{Float64}

Permanent shock path for aggregate productivity Z. Z rises monotonically from
`Z_start` to `Z_end` with convergence rate `conv_rate` per period:

    Z[t] = Z_end - (Z_end - Z_start) * (1 - conv_rate)^(t-1)

Z[1] = Z_start exactly; Z[T] is epsilon-close to Z_end.
"""
function exogenousPermanentZ(T::Int; Z_start::Float64 = 1.0, Z_end::Float64 = 2.0, conv_rate::Float64 = 0.05)
    Z = Vector{Float64}(undef, T)
    gap = Z_end - Z_start
    for t in 1:T
        Z[t] = Z_end - gap * (1.0 - conv_rate)^(t - 1)
    end
    return Z
end
