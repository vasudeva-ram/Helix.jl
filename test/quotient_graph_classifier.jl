# Standalone Stage-A test for the quotient-graph classifier (no Helix build needed).
#   julia --project test/quotient_graph_classifier.jl
#
# Validates the incidence → matching → orientation → SCC → sign-classification
# core (Docs/archive/quotient_graph_reduction_design.md §§2-5) on the micro-archetypes of
# Appendix A and on the real KS / RANK / two-asset aggregate equation lists.

using Graphs
using Test
include(joinpath(@__DIR__, "..", "src", "QuotientReduction.jl"))

# Classify and return: components, plus a var-name → block-type map (for singleton
# SCCs the var maps to its own type; for multi-var SCCs every member maps to the
# component type).
function classify(eq_strs::Vector{String}, vars::Vector{Symbol};
                  hh_inputs::Vector{Symbol} = Symbol[])
    g = build_quotient_graph(eq_strs, vars; hh_inputs = hh_inputs)
    m = qr_match(g)
    o = qr_orient(g, m)
    comps = qr_classify(g, m, o)
    btype_of = Dict{Symbol,QRBlockType}()
    for c in comps, vi in c.members
        btype_of[g.vars[vi]] = c.btype
    end
    return comps, btype_of, g, m
end

# Pretty-print a classification (for inspecting the real models).
function show_classification(name, eq_strs, vars; hh_inputs = Symbol[])
    comps, _, g, m = classify(eq_strs, vars; hh_inputs = hh_inputs)
    println("\n=== $name ===")
    for c in comps
        names = [String(g.vars[v]) for v in c.members]
        tag = c.btype == QR_DENSE ? "DENSE/outer" :
              c.btype == QR_SOLVED ? "SolvedBlock(k=$(length(c.members)))" :
              c.btype == QR_STATIC ? "StaticBlock(k=$(length(c.members)))" :
              string(c.btype)
        println("  ", rpad(tag, 24), " {", join(names, ", "), "}",
                c.btype == QR_SOLVED || c.btype == QR_BACKWARD || c.btype == QR_FORWARD ?
                "   [+:$(c.has_pos) −:$(c.has_neg)]" : "")
    end
end

@testset "micro-archetypes (Appendix A)" begin
    # NKPC: backward recursion (self-loop +1).
    _, bt = classify(["π = κ*mc + β*π(+1)"], [:π])
    @test bt[:π] == QR_BACKWARD

    # Capital accumulation: forward recursion (self-loop −1).
    _, bt = classify(["K = (1-δ)*K(-1) + I"], [:K])
    @test bt[:K] == QR_FORWARD

    # Second-order difference equation: SolvedBlock k=1 (self-loops −1 and +1).
    _, bt = classify(["y = 0.5*y(-1) + 0.5*y(+1)"], [:y])
    @test bt[:y] == QR_SOLVED

    # Two-variable zero-shift loop: StaticBlock k=2.
    comps, bt = classify(["x = 2*y", "y = 3 - x"], [:x, :y])
    @test bt[:x] == QR_STATIC && bt[:y] == QR_STATIC
    @test length(first(c for c in comps if c.btype == QR_STATIC).members) == 2

    # Pure sequential triangular chain: a = f(known); b = g(a).  No cycles.
    _, bt = classify(["a = 2*q", "b = a + 1"], [:a, :b])  # q is a known/exog
    @test bt[:a] == QR_SEQUENTIAL && bt[:b] == QR_SEQUENTIAL
end

@testset "Krusell–Smith" begin
    eqs = [
        "r + δ = α * Z * K(-1)^(α-1)",
        "w = (1-α) * Z * K(-1)^α",
        "K = KS",
        "KS = Σ(a)",
        "I = K - (δ * K(-1))",
        "Y = Z * K(-1)^α",
    ]
    vars = [:r, :w, :K, :KS, :I, :Y]
    comps, bt = classify(eqs, vars; hh_inputs = [:r, :w])
    show_classification("Krusell–Smith", eqs, vars; hh_inputs = [:r, :w])
    # GE loop KS→K→{r,w}→KS is the single dense SCC; I, Y are sequential.
    @test bt[:K] == QR_DENSE && bt[:KS] == QR_DENSE
    @test bt[:r] == QR_DENSE && bt[:w] == QR_DENSE
    @test bt[:I] == QR_SEQUENTIAL && bt[:Y] == QR_SEQUENTIAL
    @test count(c -> c.btype == QR_DENSE, comps) == 1
end

@testset "NK RANK" begin
    eqs = [
        "Y = Y(+1) - (1/σ) * (i - π(+1) - r_n)",
        "π = β * π(+1) + κ * Y",
        "i = ρ_i * i(-1) + (1 - ρ_i) * (r_n + φ_π * π + φ_y * Y) + ε_m",
    ]
    vars = [:Y, :π, :i]
    comps, bt = classify(eqs, vars)
    show_classification("NK RANK", eqs, vars)
    # No dense node; the Taylor lag i(-1) + the IS/NKPC leads make {Y,π,i} a
    # genuine mixed-sign two-boundary block (structural — value of ρ_i irrelevant).
    @test bt[:Y] == QR_SOLVED && bt[:π] == QR_SOLVED && bt[:i] == QR_SOLVED
    @test count(c -> c.btype == QR_SOLVED, comps) == 1
end

@testset "Two-asset HANK (structure)" begin
    eqs = [
        "log(1 + π) = (κ_p * (mc - (1/μ_p))) + ((Y(+1)/Y) * (log(1 + π(+1))/(1 + r(+1)))) + ε_μ",
        "div(+1) + p(+1) = p * (1 + r(+1))",
        "N = (Y / (Z * K(-1)^α))^(1/(1 - α))",
        "mc = (w * N) / ((1 - α) * Y)",
        "Q = ((K/K(-1)) - 1) / (δ * eI) + 1",
        "(α * Z(+1) * ((N(+1)/K)^(1 - α)) * mc(+1)) - ((K(+1)/K) - (1 - δ) + (((K(+1)/K) - 1)^2/(2*δ*eI))) + (K(+1)/K * Q(+1)) = (1 + r(+1) + ε_i) * Q",
        "ψ_p = (μ_p/(μ_p - 1)) * (1/(2 * κ_p)) * (log(1 + π)^2) * Y",
        "I = K - ((1 - δ)*K(-1)) + K(-1) * (((K/K(-1)) - 1)^2 / (2 * δ * eI))",
        "i = (φ_π * π) + r_ss + ε_r",
        "(r * Bg) + G = Tax * w * N",
        "r = rb + ω",
        "1 + ra = (Θp * (div + p)/p(-1)) + ((1 - Θp)*(1 + r))",
        "1 + i(-1) = (1 + r)*(1 + π)",
        "1 + π_w = (1 + π) * w / w(-1)",
        "ψ_w = (μ_w/(μ_w - 1)) * (1/(2 * κ_w)) * (log(1 + π_w)^2) * N",
        "log(1 + π_w) = κ_w * ((φ * N^(1 + ν)) - ((1 - Tax) * w * N * L / μ_w)) + (β * log(1 + π_w(+1))) + ε_μw",
        "S = B + A",
        "div = Y - (w * N) - I - ψ_p",
        "S = p + Bg",
        "Z = Z_ss + ε_Z",
        "G = G_ss + ε_G",
        # household Σ-aggregate definitions (dense nodes):
        "A = Σ(a_pol)",
        "B = Σ(b_pol)",
        "L = Σ(l_pol)",
    ]
    vars = [:π_w, :ψ_w, :rb, :ra, :Tax, :i, :ψ_p, :I, :Q, :w, :N, :K, :div,
            :p, :π, :mc, :r, :Y, :S, :Z, :G, :A, :B, :L]
    hh_inputs = [:rb, :ra, :w, :Tax, :r]
    comps, bt = classify(eqs, vars; hh_inputs = hh_inputs)
    show_classification("Two-asset HANK", eqs, vars; hh_inputs = hh_inputs)
    # PRE-CUT: the whole GE blob (HH outputs A,B,L coupled through all prices) is a
    # single dense SCC. The {K,Q} SolvedBlock and the π/p backward recursions only
    # emerge AFTER the Stage-6 outer cut removes the dense node + torn vars and the
    # residual graph is re-classified — validated in the Stage-C two-asset test.
    @test bt[:K] == QR_DENSE && bt[:Q] == QR_DENSE
    @test bt[:A] == QR_DENSE && bt[:B] == QR_DENSE && bt[:L] == QR_DENSE
    @test count(c -> c.btype == QR_DENSE, comps) == 1
    # The pure exogenous-driver identities sit outside the blob, as sequential.
    @test bt[:Z] == QR_SEQUENTIAL && bt[:G] == QR_SEQUENTIAL
end

# Outer cut + residual re-classification helper.
function cut_and_residual(eq_strs::Vector{String}, vars::Vector{Symbol}; hh_inputs)
    g = build_quotient_graph(eq_strs, vars; hh_inputs = hh_inputs)
    m = qr_match(g); o = qr_orient(g, m)
    cut, flow = qr_outer_cut(g, m, o)
    dense = Set{Int}(v for v in 1:length(vars) if m.dense_out[v])
    removed = union(dense, Set{Int}(cut))
    resid = qr_residual_classify(g, m, o, removed)
    rtype = Dict{Symbol,QRBlockType}()
    for c in resid, vi in c.members
        rtype[g.vars[vi]] = c.btype
    end
    return (cut = Symbol[g.vars[v] for v in cut], flow = flow, resid = resid,
            rtype = rtype, g = g)
end

@testset "Stage 6/7 — outer cut + residual structure" begin
    # Krusell–Smith: the GE loop tears at a single variable (K).
    ks_eqs = [
        "r + δ = α * Z * K(-1)^(α-1)", "w = (1-α) * Z * K(-1)^α",
        "K = KS", "KS = Σ(a)", "I = K - (δ * K(-1))", "Y = Z * K(-1)^α",
    ]
    ks = cut_and_residual(ks_eqs, [:r, :w, :K, :KS, :I, :Y]; hh_inputs = [:r, :w])
    println("\nKS cut = ", ks.cut, "  (flow=", ks.flow, ")")
    @test ks.flow == 1
    @test ks.cut == [:K]
    # Post-cut: r, w are forward recursions off K(-1); I, Y sequential.
    @test ks.rtype[:I] == QR_SEQUENTIAL && ks.rtype[:Y] == QR_SEQUENTIAL

    # Two-asset: the headline case. cut size 3; {K,Q} a SolvedBlock; the price
    # NKPC (π) and equity price (p) backward recursions once the loop is torn.
    ta_eqs = [
        "log(1 + π) = (κ_p * (mc - (1/μ_p))) + ((Y(+1)/Y) * (log(1 + π(+1))/(1 + r(+1)))) + ε_μ",
        "div(+1) + p(+1) = p * (1 + r(+1))",
        "N = (Y / (Z * K(-1)^α))^(1/(1 - α))",
        "mc = (w * N) / ((1 - α) * Y)",
        "Q = ((K/K(-1)) - 1) / (δ * eI) + 1",
        "(α * Z(+1) * ((N(+1)/K)^(1 - α)) * mc(+1)) - ((K(+1)/K) - (1 - δ) + (((K(+1)/K) - 1)^2/(2*δ*eI))) + (K(+1)/K * Q(+1)) = (1 + r(+1) + ε_i) * Q",
        "ψ_p = (μ_p/(μ_p - 1)) * (1/(2 * κ_p)) * (log(1 + π)^2) * Y",
        "I = K - ((1 - δ)*K(-1)) + K(-1) * (((K/K(-1)) - 1)^2 / (2 * δ * eI))",
        "i = (φ_π * π) + r_ss + ε_r",
        "(r * Bg) + G = Tax * w * N",
        "r = rb + ω",
        "1 + ra = (Θp * (div + p)/p(-1)) + ((1 - Θp)*(1 + r))",
        "1 + i(-1) = (1 + r)*(1 + π)",
        "1 + π_w = (1 + π) * w / w(-1)",
        "ψ_w = (μ_w/(μ_w - 1)) * (1/(2 * κ_w)) * (log(1 + π_w)^2) * N",
        "log(1 + π_w) = κ_w * ((φ * N^(1 + ν)) - ((1 - Tax) * w * N * L / μ_w)) + (β * log(1 + π_w(+1))) + ε_μw",
        "S = B + A", "div = Y - (w * N) - I - ψ_p", "S = p + Bg",
        "Z = Z_ss + ε_Z", "G = G_ss + ε_G",
        "A = Σ(a_pol)", "B = Σ(b_pol)", "L = Σ(l_pol)",
    ]
    ta_vars = [:π_w, :ψ_w, :rb, :ra, :Tax, :i, :ψ_p, :I, :Q, :w, :N, :K, :div,
               :p, :π, :mc, :r, :Y, :S, :Z, :G, :A, :B, :L]
    ta = cut_and_residual(ta_eqs, ta_vars; hh_inputs = [:rb, :ra, :w, :Tax, :r])
    println("Two-asset cut = ", ta.cut, "  (flow=", ta.flow, ")")
    println("Two-asset residual blocks:")
    for c in ta.resid
        c.btype == QR_SEQUENTIAL && continue
        println("  ", c.btype, "  {", join([String(ta.g.vars[v]) for v in c.members], ", "), "}")
    end
    # NOTE: this uses a hand-transcription of the YAML with GUESSED hh_inputs, so
    # the EXACT cut size (the doc's 3, which assumes separate liquid/illiquid market
    # clearing) and the isolation of {K,Q} into a k=2 block depend on the real parsed
    # equations + real hh_inputs — validated in the integration-stage two-asset test
    # (test/reduction_solution_equivalence.jl / the FD harness). Here we assert only
    # what is robust to the transcription: a non-trivial GE tear exists, and the
    # q-theory variables K and Q are solved jointly (mixed-sign two-boundary block).
    @test ta.flow ≥ 2
    @test ta.rtype[:K] == QR_SOLVED && ta.rtype[:Q] == QR_SOLVED
    kq = first(c for c in ta.resid if c.btype == QR_SOLVED && :K ∈ [ta.g.vars[v] for v in c.members])
    @test :Q ∈ [ta.g.vars[v] for v in kq.members]   # K and Q in the same SolvedBlock
end

@testset "Stage C — dissolution (single / multi-pivot / irreducible)" begin
    # Helper: classify, grab the one non-trivial block, dissolve it from scratch.
    function dissolve_block(eqs, vars; want)
        g = build_quotient_graph(eqs, vars)
        m = qr_match(g); o = qr_orient(g, m)
        comps = qr_classify(g, m, o)
        comp  = first(c for c in comps if c.btype == want)
        pivots, core = qr_dissolve(g, m, o, comp, Set{Int}())
        names(s) = sort!(Symbol[g.vars[v] for v in s])
        return (pivots = names(pivots), core = names(core),
                members = names(comp.members), g = g)
    end

    # SINGLE PIVOT — RANK {Y,π,i} dissolves to one genuine var (π), Y & i sequentialise.
    r = dissolve_block(
        ["Y = Y(+1) - (1/σ) * (i - π(+1) - r_n)",
         "π = β * π(+1) + κ * Y",
         "i = ρ_i * i(-1) + (1 - ρ_i) * (r_n + φ_π * π + φ_y * Y) + ε_m"],
        [:Y, :π, :i]; want = QR_SOLVED)
    @test length(r.pivots) == 1 && isempty(r.core)
    @test r.pivots == [:π]                      # the only pivot that fully dissolves
    println("\nRANK dissolution: pivots=", r.pivots, " core=", r.core)

    # MULTI-PIVOT — two interlocked same-period 2-cycles ({a,b} and {c,d}) joined
    # through a↔c into one block. No single pivot dissolves it: removing a leaves
    # {c,d} coupled, so a SECOND pivot (c) is needed. b and d sequentialise.
    mp = dissolve_block(
        ["a = b + c", "b = a", "c = d + a", "d = c"],
        [:a, :b, :c, :d]; want = QR_STATIC)
    @test mp.members == [:a, :b, :c, :d]
    @test length(mp.pivots) == 2 && isempty(mp.core)
    @test mp.pivots == [:a, :c]                 # b, d fall out as substitutions
    println("multi-pivot dissolution: pivots=", mp.pivots, " core=", mp.core)

    # IRREDUCIBLE — each var is the ONLY shift-0 candidate in its own equation (the
    # cross-coupling enters at +1), so the matching cannot cross and each var keeps
    # BOTH a +1 and a −1 self-loop. Removing either leaves the other a SOLVED singleton
    # (still a per-period two-boundary solve), so no pivot makes progress ⇒ the whole
    # block returns as `core`, kept genuine (the future nested-Newton home).
    ir = dissolve_block(
        ["x = x(+1) + x(-1) + y(+1)", "y = y(+1) + y(-1) + x(+1)"],
        [:x, :y]; want = QR_SOLVED)
    @test isempty(ir.pivots) && ir.core == [:x, :y]
    println("irreducible block: pivots=", ir.pivots, " core=", ir.core)
end

println("\nAll quotient-graph classifier tests passed.")
