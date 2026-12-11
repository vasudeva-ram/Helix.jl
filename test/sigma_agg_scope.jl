# sigma_agg_scope.jl — a Σ(…) target may read the period's AGGREGATE values and
# the beginning-of-period endogenous STATE `x(-1)` (WS-M, 2026-09-18). This is
# what the two-asset goods condition's Σ(Φ) needs: the portfolio-adjustment
# cost is a function of the choice `a`, the state `a(-1)` and the aggregate
# return `ra`. Design: Docs/agents_in_markets.md §9.3; TODO.md §1 (2026-08-03).
#
# Gate model: Krusell–Smith with two extra aggregates, R = Σ(r) and
# W = Σ((1 + r)·a(-1)). The distribution has unit mass and Young's lottery
# preserves the mean, so Σ D_t r_t = r_t and Σ D_t a(-1) = K_{t-1} exactly:
#     R_t = r_t,     W_t = (1 + r_t)·K_{t-1}
# hold identically — at the steady state, along a perfect-foresight path, and
# to first order on the perturbation path (dR = dr; dW = K·dr + (1 + r)·dK(-1)).
# The perturbation checks are the derivative gate: with the aggregate value
# missing from the backward-Jacobian AD pass, dR would be 0 and dW would lack
# K·dr — first-order errors, three to four orders above what the checks allow.
# The reported perturbation path is the linear core plus a NONLINEAR expansion
# of the sequential chain (r among it), so the linearised identities hold to
# O(ε²), not to roundoff; the tolerances are set against the missing-channel
# magnitude, not against zero (measured 2026-09-18: W residual 2.7e-7 against a
# K·dr term of 6.4e-3; R residual 8e-9 against dr of 8.5e-4).

using Test
using Helix

@testset "Σ targets: aggregate values and the beginning-of-period state" begin
    root = normpath(joinpath(@__DIR__, ".."))
    ks   = joinpath(root, "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml")
    src  = read(ks, String)
    tmp  = mktempdir()

    # ── Transform: the new symbol classes and the shift guard ───────────────
    P  = Set([:a, :c]); E = Set([:e]); Pn = Set([:β]); A = Set([:r, :K]); S = Set([:a])
    ua = Set{Symbol}(); us = Set{Symbol}()
    ex = Helix._transform_het_aux_ast(Meta.parse("(1 + r) * a(-1) - β * c"), P, E, Pn;
                                      agg_syms = A, state_syms = S,
                                      used_aggs = ua, used_states = us)
    @test ua == Set([:r]) && us == Set([:a])
    @test occursin("aggs.r", string(ex)) && occursin("sgrid.a", string(ex))
    @test occursin("result.c", string(ex))
    # Without the extension the same expression is still closed-world.
    @test_throws ErrorException Helix._transform_het_aux_ast(Meta.parse("(1 + r) * a"), P, E, Pn)
    for bad in ("K(-1)", "a(+1)", "c(-1)", "e(-1)", "a(-2)")
        err = try
            Helix._transform_het_aux_ast(Meta.parse(bad), P, E, Pn; agg_syms = A, state_syms = S)
            nothing
        catch e
            e
        end
        @test err isa ErrorException
        @test occursin("HX-BUILD-HET-AUX-SHIFT", sprint(showerror, err))
    end

    # ── End to end on KS ────────────────────────────────────────────────────
    anchor = "        expression: \"Ls = Σ(n*e)\"\n"
    @test occursin(anchor, src)
    extra  = anchor *
             "      - description: \"The real rate, aggregated (Σ-scope gate)\"\n" *
             "        aggregate_var: \"R\"\n" *
             "        expression: \"R = Σ(r)\"\n" *
             "      - description: \"Gross return on beginning-of-period wealth (Σ-scope gate)\"\n" *
             "        aggregate_var: \"W\"\n" *
             "        expression: \"W = Σ((1 + r) * a(-1))\"\n"
    with_W = replace(src, anchor => extra)
    p_pert = joinpath(tmp, "KS_W_pert.yaml"); write(p_pert, with_W)
    @test occursin("method: \"perturbation\"", with_W)
    p_pf   = joinpath(tmp, "KS_W_pf.yaml")
    write(p_pf, replace(with_W, "method: \"perturbation\"" => "method: \"perfect_foresight\""))

    spec = Helix.build_model(p_pert)
    ss   = Helix.get_steady_state(spec)
    v    = ss.ss_initial.vars
    @test ss.diagnostics.initial.converged
    @test isapprox(v[:W], (1 + v[:r]) * v[:K]; rtol = 1e-8)
    @test isapprox(v[:R], v[:r]; atol = 1e-10)

    # Perfect foresight: the identity holds period by period.
    pf  = Helix.solve_model(Helix.build_model(p_pf))
    W   = pf.sequences[:W]; r = pf.sequences[:r]; K = pf.sequences[:K]
    Kss = pf.steady_states.initial.vars[:K]
    Kprev = vcat(Kss, K[1:end-1])
    resid_pf = maximum(abs.(W .- (1 .+ r) .* Kprev))
    resid_pf_R = maximum(abs.(pf.sequences[:R] .- r))
    @info "Σ-scope gate (KS, perfect foresight)" resid_pf resid_pf_R
    @test resid_pf < 1e-7
    @test resid_pf_R < 1e-9

    # Perturbation: the linearised identity holds to first order, which needs
    # the ∂W/∂r channel (K·dr) as much as the ∂W/∂K(-1) one.
    pe  = Helix.solve_model(spec)
    vs  = pe.steady_states.initial.vars
    dW  = pe.sequences[:W] .- vs[:W]
    dr  = pe.sequences[:r] .- vs[:r]
    dK  = pe.sequences[:K] .- vs[:K]
    dKprev = vcat(0.0, dK[1:end-1])
    lin = vs[:K] .* dr .+ (1 + vs[:r]) .* dKprev
    amp = maximum(abs.(dW))
    Kdr = maximum(abs.(vs[:K] .* dr))           # the term a missing channel drops
    resid_lin = maximum(abs.(dW .- lin))
    dR  = pe.sequences[:R] .- vs[:R]
    resid_R = maximum(abs.(dR .- dr))
    @info "Σ-scope gate (KS, perturbation)" amp Kdr resid_lin resid_R
    @test amp > 0 && Kdr > 0
    @test resid_lin < 1e-3 * Kdr
    @test resid_R   < 1e-3 * maximum(abs.(dr))
end
