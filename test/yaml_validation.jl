# YAML structural validation (TODO.md close-out, 2026-07-07).
# Three checks that previously failed with cryptic KeyErrors deep in the parser
# (or not at all): a missing `steady_states:`/`initial:` section, a non-positive
# grid size `n`, and unordered grid bounds. Each mutated model must abort in the
# early parse — long before the expensive symbolic/EGM compile — with a clear,
# named error.

@testset "ModelParser — YAML structural validation" begin
    ks_yaml = joinpath(@__DIR__, "models", "krusell_smith",
                       "KrusellSmith_compiled.yaml")
    src = read(ks_yaml, String)
    # The parser resolves function_file relative to the yaml's directory, so the
    # mutated copies live next to the original.
    dir = dirname(ks_yaml)

    function with_mutated_yaml(f, mutated::AbstractString)
        path = joinpath(dir, "_validation_tmp_$(rand(UInt32)).yaml")
        write(path, mutated)
        try
            f(path)
        finally
            rm(path; force = true)
        end
    end

    @testset "missing steady_states section" begin
        # `steady_states:` is the last section under `calibration:`.
        mutated = replace(src, r"\n  steady_states:.*?(?=\nexogenous_vars:)"s => "")
        @assert mutated != src
        with_mutated_yaml(mutated) do path
            @test_throws "steady_states" build_model_from_yaml(path)
        end
    end

    @testset "non-positive grid n" begin
        mutated = replace(src, r"(\(n\s*=\s*)\d+" => s"\g<1>0"; count = 1)
        @assert mutated != src
        with_mutated_yaml(mutated) do path
            @test_throws "HX-PARSE-DIM-N" build_model_from_yaml(path)
            @test_throws "must be a positive whole number" build_model_from_yaml(path)
        end
    end

    @testset "unordered grid bounds" begin
        mutated = replace(src, r"grid_max\s*=\s*[0-9.eE+-]+" => "grid_max = -1.0"; count = 1)
        @assert mutated != src
        with_mutated_yaml(mutated) do path
            @test_throws "HX-PARSE-DIM-BOUNDS" build_model_from_yaml(path)
            @test_throws "ordered" build_model_from_yaml(path)
        end
    end
end
