# `definitions:` on the branching EGM path (merge blocker #5 close-out, 2026-07-08).
#
# HISTORY: the `definitions:` het-block slot (in-system intermediate equations)
# was wired into the N=1 fast path only; the branching path — mandatory for
# leaky/OLG models and N≥2 — had a compile-time guard, so a lifecycle
# models had to INLINE their intermediates (Ω, T_ℓ, R̃). This test locks in the
# branching-path wiring: definition vars join the Stage-1/Stage-3 unknown sets
# per branch, their Stage-3 slots warm-start from the Stage-2-interpolated
# Stage-1 outputs, and the compiled system stays square.
#
# Method: build OLG_3period (leaky ⇒ branching path, no flag needed) twice —
# (A) the shipped yaml with intermediates inlined, (B) a variant with the
# after-tax wage `wnet` and gross return `R` de-inlined into `definitions:`
# (one def used in FOC+budget, one in budget+envelope — both stage systems
# exercised). The two models are mathematically identical, so their converged
# steady states must agree to solver tolerance.

@testset "definitions: — branching EGM path (OLG_3period de-inline)" begin
    olg_yaml = joinpath(@__DIR__, "models", "olg", "OLG_3period.yaml")
    txt = read(olg_yaml, String)

    txt2 = replace(txt,
        "expression: \"λ * (1 - τ_w) * w * e = η * (n^φ)\"" =>
        "expression: \"λ * wnet = η * (n^φ)\"",
        "expression: \"c + a = (1 + r)*a(-1) + (1 - τ_w)*(w*e*n) + Tax\"" =>
        "expression: \"c + a = R*a(-1) + wnet*n + Tax\"",
        "envelope_condition: \"Va = λ * (1 + r)\"" =>
        "envelope_condition: \"Va = λ * R\"",
        "    aggregates:\n      - aggregate_var: \"KS\"" =>
        ("    definitions:\n" *
         "      - defined_var: \"wnet\"\n" *
         "        expression: \"wnet = (1 - τ_w) * w * e\"\n" *
         "      - defined_var: \"R\"\n" *
         "        expression: \"R = 1 + r\"\n" *
         "    aggregates:\n      - aggregate_var: \"KS\""))
    @assert txt2 != txt "OLG_3period.yaml no longer matches the de-inline surgery — update this test"
    @assert occursin("defined_var: \"wnet\"", txt2) ("the definitions: splice no-op'd — " *
        "OLG_3period.yaml's aggregates: indentation changed; update the pattern above")

    variant = joinpath(mktempdir(), "OLG_3period_defs.yaml")
    write(variant, txt2)

    specA = build_model_from_yaml(olg_yaml)      # inlined baseline
    specB = build_model_from_yaml(variant)       # definitions variant (branching)

    ssA = get_steady_state(specA; ss_reduction = false)
    ssB = get_steady_state(specB; ss_reduction = false)
    @test ssA.diagnostics.initial.converged
    @test ssB.diagnostics.initial.converged

    # Identical economics ⇒ identical steady state (both solves stop at ‖F‖ ≤ ε;
    # 1e-6 leaves headroom over the ε = 1e-8 stopping rule + EGM inner tolerance).
    vA, vB = ssA.ss_initial.vars, ssB.ss_initial.vars
    shared = intersect(keys(vA), keys(vB))
    @test !isempty(shared)
    for k in shared
        @test isapprox(vA[k], vB[k]; atol = 1e-6, rtol = 1e-6)
    end
end
