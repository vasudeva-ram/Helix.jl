# A model file is read the way Julia reads identifiers (src/ModelParser.jl,
# `_julia_chars`, 2026-11-07). The micro sign µ (U+00B5, Option-m on a Mac) in
# a multiplier's name used to stop the build with "`μ` is not declared",
# because Julia's parser reads µ in an equation as the Greek μ (U+03BC).

@testset "Look-alike characters read as Julia reads them" begin
    # The table agrees with Julia's own identifier normalization, so a change
    # in a future Julia shows up here.
    for (c, _) in Helix._JULIA_CHARS
        @test Helix._julia_chars(string(c)) ==
              Base.JuliaSyntax.normalize_identifier(string(c))
    end
    @test Helix._julia_chars("Va(+1) + µ = λ") == "Va(+1) + μ = λ"

    # Keys and values are normalized; display text is left as written.
    d = Dict{Any,Any}("description" => "µ − the multiplier",
                      "fixed" => Dict{Any,Any}("µ" => 1.0),
                      "multiplier" => "µ", "n" => 7)
    nd = Helix._julia_chars(d)
    @test nd["description"] == "µ − the multiplier"
    @test haskey(nd["fixed"], "μ")
    @test nd["multiplier"] == "μ"
    @test nd["n"] == 7

    # The Krusell–Smith tutorial with its borrowing multiplier written µ:
    # everywhere, and only in the declaration.
    ks = read(joinpath(@__DIR__, "..", "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml"), String)
    occursin("multiplier: \"μ\"", ks) || error("the KS tutorial no longer declares μ")
    for variant in (replace(ks, "μ" => "µ"),
                    replace(ks, "multiplier: \"μ\"" => "multiplier: \"µ\""))
        f = joinpath(mktempdir(), "ks_micro.yaml")   # (no function file, no relative paths)
        write(f, variant)
        @test build_model_from_yaml(f; skip_compilation = true) isa Any
    end
end
