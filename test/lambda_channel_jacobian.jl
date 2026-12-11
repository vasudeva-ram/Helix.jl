# Exogenous-transition channel of the SS Jacobian (TODO.md §1, 2026-09-26).
#
# HISTORY: when a transition matrix reads endogenous variables — the labor-search
# HANK's employment matrix "[1-f f; s 1-s]" with f and s set by a matching block
# — J̄ carried no ∂Λ/∂variables term: the backward pass evaluated Π at Float64
# primals (households' expectations of future transitions), J̄ held Λ_exog at the
# SS (the distribution), and the Newton JVP stripped it too. Perturbation's
# answer IS one solve with J̄, so the IRF was wrong at first order (u exactly
# flat, output 14% short at 25 bp); perfect foresight converged anyway, slowly
# (24 Newton iterations), which is why earlier checks called it efficiency-only.
# Those checks ran on LaborSearchHank_compiled.yaml, where f and s are EXOGENOUS
# paths and the channel is genuinely absent from J̄.
#
# Assertions (small copy of the labor-search tutorial: 40 bond points, 3
# productivity states, T = 60):
#   (1) getLambdaJacobian finds exactly the variables the matrix reads (f, s);
#   (2) the full J̄ matches central FD of the residual on the f, s and Y columns
#       — the rows that failed before are the Σ rows (u, Ls, Ub via the
#       distribution; C, B via expectations);
#   (3) the Newton JVP carries the channel (matches FD in the f direction);
#   (4) a static-transition model gets no Λ term (its Jacobian is untouched).

@testset "Jacobian — exogenous-transition channel (labor search, Π(f, s))" begin
    src = read(joinpath(@__DIR__, "..", "tutorials", "labor-search-hank",
                        "LaborSearch-Tutorial.yaml"), String)
    small = src
    for (a, b) in ("(n = 500," => "(n = 40,", "(n = 7," => "(n = 3,", "value: 300" => "value: 60")
        @test count(a, small) == 1
        small = replace(small, a => b)
    end
    path = tempname() * ".yaml"
    write(path, small)

    spec = build_model_from_yaml(path)
    ss   = get_steady_state(spec)
    @test ss.diagnostics.initial.converged
    mod, ssi, sse = ss.model, ss.ss_initial, ss.ss_ending
    T1    = mod.compspec.T - 1
    endog = collect(Helix.vars_of_type(mod, :endogenous))
    exogk = collect(Helix.vars_of_type(mod, :exogenous))
    n     = length(endog)
    xss   = repeat(Float64[sse.vars[k] for k in endog], T1)
    flat  = NamedTuple{Tuple(exogk)}(Tuple(fill(Float64(sse.vars[k]), T1) for k in exogk))

    # (1) the term exists and its columns are exactly f and s
    JΛ = Helix.getLambdaJacobian(sse, xss, mod)
    @test JΛ !== nothing
    lam_cols = unique(sort((findnz(JΛ)[2] .- 1) .% n .+ 1))
    @test Set(endog[lam_cols]) == Set([:f, :s])

    # (2) full J̄ vs central FD of the true residual
    J = Helix.getSteadyStateJacobian(sse, mod)
    F = Helix.build_residual_fn(mod, ssi, sse; tr = nothing)
    fdcol(j, h) = begin
        xp = copy(xss); xp[j] += h; xm = copy(xss); xm[j] -= h
        (Vector{Float64}(F(xp, flat)) .- Vector{Float64}(F(xm, flat))) ./ (2h)
    end
    for k in (:f, :s, :Y), t in (3, 25)
        j  = (t - 1) * n + findfirst(==(k), endog)
        fd = fdcol(j, 1e-6 * max(1.0, abs(xss[j])))
        @test maximum(abs.(Vector(J[:, j]) .- fd)) < 1e-5 * max(1.0, maximum(abs, fd))
    end

    # (3) the Newton JVP carries it too (the f direction at t = 3)
    j  = 2 * n + findfirst(==(:f), endog)
    v  = zeros(length(xss)); v[j] = 1.0
    jv = Vector{Float64}(Helix.JVP(x -> F(x, flat), xss, v))
    fd = fdcol(j, 1e-6 * max(1.0, abs(xss[j])))
    @test norm(jv .- fd) / norm(fd) < 1e-5

    # (4) static transitions: no Λ term
    ks = build_model_from_yaml(joinpath(@__DIR__, "OneAsset_Test.yaml"))
    kss = get_steady_state(ks)
    kse = kss.ss_ending
    kx  = repeat(Float64[kse.vars[k] for k in Helix.vars_of_type(kss.model, :endogenous)],
                 kss.model.compspec.T - 1)
    @test Helix.getLambdaJacobian(kse, kx, kss.model) === nothing
end
