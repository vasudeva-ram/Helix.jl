# accented_names.jl — names with an accent, such as K̃ (Vasudeva, 2026-12-07).
#
# A user types `\tilde{K}` in the form and gets K̃: the letter K followed by
# the combining tilde U+0303. Julia reads K̃ as a name of its own. Julia also
# puts every name in its composed form (NFC) before it reads it: `a` followed
# by U+0303 is read as the one character ã (U+00E3). Helix reads the strings of
# the model file the same way (`_julia_chars`), so a name written in one form
# in one place and in the other form elsewhere is one name.
#
# What must hold: a model whose names carry accents builds, solves and saves,
# and its numbers are those of the same model with its own names. Earlier
# trouble with names (2026-07: Unicode household names made the build 3×
# slower; 2026-09: a Greek name changed the order in which ModelingToolkit
# solved a definition, test/name_independence.jl) is why every kind of name is
# renamed here: the household's policies, states and multipliers (the
# symbolic compile), the firm's variables, a market's variable, a lag, a
# STEADY() parameter with bounds, a defined variable, and the exogenous variable.

@testset "Accented names — characters" begin
    # Julia's parser reads a name in its composed form; so does Helix.
    @test Helix._julia_chars("a\u0303") == "\u00e3"
    @test Helix._julia_chars("K\u0303") == "K\u0303"           # no composed K̃
    @test Meta.parse("a\u0303 + K\u0303(-1)") == Meta.parse("\u00e3 + K\u0303(-1)")
    @test Base.isidentifier("K\u0303") && Base.isidentifier("β\u0304")

    # Saved results name every variable in ASCII: the accent becomes a word.
    bad = String[]
    @test Helix._try_slug("K\u0303", "sequences", bad) == "Ktilde"
    @test Helix._try_slug("\u00e3", "sequences", bad) == "atilde"
    @test Helix._try_slug("β\u0302", "sequences", bad) == "betahat"
    @test Helix._try_slug("x\u0304", "sequences", bad) == "xbar"
    @test Helix._try_slug("\u0175", "sequences", bad) == "what"      # ŵ, composed
    @test isempty(bad)

    # Text cut by its bytes, where a name of more than one byte stands
    # (found by this file, 2026-12-07; Greek names too).
    @test Helix._parse_state_var_name("ã(-1)") === Symbol("ã")
    @test Helix._parse_state_var_name("K̃(-1)") === Symbol("K̃")
    @test Helix._parse_state_var_name("β(-1)") === :β
    @test Helix._resolve_param_value("HETERO(1 + ã)", Dict{Symbol,Float64}(), :x)[2] ==
          (:hetero, "1 + ã")
    # A time shift after an accent is a time shift.
    @test Helix._has_time_shift("I = K̃ - K̃(-1)")
end

# Rename whole names only, in the text of a model file.
function _rename_names(text, renames)
    edge = "[\\p{L}\\p{M}\\p{N}_]"
    for (old, new) in renames
        text = replace(text, Regex("(?<!$edge)$(old)(?!$edge)") => new)
    end
    return text
end

@testset "Accented names — perfect foresight, a state with an accent (RBC)" begin
    file = joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml")
    # The tutorial writes `K̃` for capital services (since 2026-12-11); the plain
    # model takes the ASCII name `Ktil` back, so that `K̃` below is the state's.
    pf   = replace(read(file, String), "method: \"perturbation\"" => "method: \"perfect_foresight\"",
                   "K\u0303" => "Ktil")
    renames = [
        "K"  => "K̃",      # K̃: the endogenous state, K̃(-1), and its policy
        "C"  => "Ĉ",      # Ĉ: composed by NFC into one character (U+0108)
        "Vk" => "V̂k",     # V̂k: an accent inside a name, the envelope variable
        "λ"  => "λ̄",      # λ̄: a multiplier
        "δ"  => "δ̃",      # δ̃: a parameter
    ]
    dir = mktempdir()
    f_plain, f_acc = joinpath(dir, "plain.yaml"), joinpath(dir, "accented.yaml")
    write(f_plain, pf)
    write(f_acc, _rename_names(pf, renames))
    @test occursin("K̃(-1)", read(f_acc, String))

    plain    = solve_model(build_model(f_plain))
    accented = solve_model(build_model(f_acc))
    @test plain.method === accented.method === :perfect_foresight
    @test accented.diagnostics.converged
    names = Dict(Symbol(o) => Symbol(Base.Unicode.normalize(n, :NFC)) for (o, n) in renames)
    @test haskey(accented.sequences, Symbol("Ĉ"))       # Ĉ, one character
    for (k, v) in pairs(plain.sequences)
        @test accented.sequences[get(names, k, k)] == v
    end
end

@testset "Accented names — a model solves as with its own names" begin
    file = joinpath(@__DIR__, "..", "tutorials", "krusell_smith",
                    "KrusellSmith-Tutorial-Calibration.yaml")
    # The tutorial writes `K̃` (since 2026-12-11); the plain model takes the
    # ASCII name `Ktil` back, so that every name below starts plain.
    src  = replace(read(file, String), "K\u0303" => "Ktil")

    # Each name of the file, whole names only, and the name it becomes.
    renames = [
        "K"    => "K\u0302",          # K̂: an aggregate with a lag, K̂(-1)
        "Ktil" => "K\u0303",          # K̃: a firm's variable
        "c"    => "c\u0303",          # c̃: a household policy
        "a"    => "\u00e3",           # ã: the endogenous state and its policy
        "λ"    => "λ\u0302",          # λ̂: a multiplier
        "β"    => "β\u0304",          # β̄: a STEADY() parameter with bounds
        "w"    => "\u0175",           # ŵ: a market's variable
        "r"    => "r\u0304",          # r̄: a defined variable, pinned under fixed:
        "Z"    => "Z\u0304",          # Z̄: the exogenous variable
    ]
    text = _rename_names(src, renames)
    # The same names, written in the other form in some places: ã as a and a
    # combining tilde where the policy is declared, ŵ as w and a combining
    # circumflex where its market is declared.
    text = replace(text, "policy: \"\u00e3\"" => "policy: \"a\u0303\""; count = 1)
    text = replace(text, "clearing_var: \"\u0175\"" => "clearing_var: \"w\u0302\""; count = 1)
    @test occursin("a\u0303", text) && occursin("w\u0302", text)
    @test occursin("K\u0302(-1)", text)

    dir     = mktempdir()
    renamed = joinpath(dir, "accented.yaml")
    write(renamed, text)

    @test check_model(renamed).ok                              # the check before a solve
    plainf   = joinpath(dir, "plain.yaml")
    write(plainf, src)
    plain    = solve_model(build_model(plainf))
    accented = solve_model(build_model(renamed))
    @test accented.method === :perturbation

    # Every name of the solved model is the accented one.
    names = Dict(Symbol(o) => Symbol(Base.Unicode.normalize(n, :NFC)) for (o, n) in renames)
    for (o, n) in names
        o in (:c, :a, :λ, :β) && continue                      # not aggregates
        @test haskey(accented.sequences, n)
        @test !haskey(accented.sequences, o)
    end
    @test haskey(accented.model.params, names[:β])

    # The numbers: the steady states, the paths, the calibrated β.
    same(x, y) = isapprox(x, y; rtol = 1e-10, atol = 1e-12)
    for (k, v) in pairs(plain.sequences)
        @test same(accented.sequences[get(names, k, k)], v)
    end
    for which in (:initial, :ending)
        pv = plain.steady_states[which].vars
        av = accented.steady_states[which].vars
        for k in keys(pv)
            @test same(av[get(names, k, k)], pv[k])
        end
    end
    @test same(accented.model.params[names[:β]], plain.model.params[:β])
    # Whether the numbers are also identical to the last bit is recorded, not
    # required: the order of the names can change the order of sums.
    bitwise = all(accented.sequences[get(names, k, k)] == v for (k, v) in pairs(plain.sequences))
    @info "Accented names: paths bitwise identical to the plain model: $bitwise"

    # Saved and read back: the names, through their ASCII keys.
    out = joinpath(dir, "run")
    save_results(accented, out)
    L = load_results(out)
    @test haskey(L.sequences, names[:Ktil]) && haskey(L.sequences, names[:w])
    @test L.sequences[names[:K]] == accented.sequences[names[:K]]
    @test diff_results(accented, L).pass

    # A saved steady state, read back with `use:`: every accented name is
    # stored, and the calibrated β̄ comes back with it.
    save_steady_state(accented, joinpath(dir, "accented_ss"))
    reuse = replace(text, r"    initial:\n.*?\n(?=exogenous_vars:)"s =>
                          "    initial:\n      use: accented_ss\n\n")
    @test occursin("use: accented_ss", reuse) && !occursin("guesses:", reuse)
    f_use = joinpath(dir, "accented_use.yaml")
    write(f_use, reuse)
    again = solve_model(build_model(f_use))
    @test again.model.params[names[:β]] == accented.model.params[names[:β]]
    for (k, v) in pairs(accented.sequences)
        @test isapprox(again.sequences[k], v; rtol = 1e-10, atol = 1e-12)
    end
end

# A name with no ASCII spelling (Vasudeva, 2026-12-07). The saved files keep
# each name under an ASCII key; a character outside the table is written as its
# code point, Ж → "u0416", so every name can be saved. Before, such a name
# stopped save_results and save_steady_state (HX-RES-SAVE-BADNAME). Two names
# that give one key still stop the save, now in the steady-state file too,
# where one value function used to overwrite the other.
@testset "Accented names — names with no ASCII spelling (Ж), and two names with one key" begin
    bad = String[]
    @test Helix._try_slug("Ж", "sequences", bad) == "u0416"
    @test Helix._try_slug("Vж", "sequences", bad) == "Vu0436"
    @test Helix._try_slug("ж̃", "sequences", bad) == "u0436tilde"
    @test isempty(bad)

    # Two value functions with one key: the steady-state file is not written.
    m = zeros(2, 2); none = Dict{Symbol,Float64}()
    clash = (initial = (value = Dict(:Ktilde => m, Symbol("K̃") => m), vars = none, params = none),)
    where_ = joinpath(mktempdir(), "clash")
    @test_throws "HX-RES-SAVE-BADNAME" Helix._save_ss_store(where_, clash)
    @test_throws "both give the key 'Ktilde' (value functions)" Helix._save_ss_store(where_, clash)
    # The line printed above the message is the title: the headline does not
    # take the phrase of a variant (TODO.md, 2026-12-07).
    @test_throws "Two names give one key in the saved file" Helix._save_ss_store(where_, clash)
    @test !isfile(where_ * Helix.HELIXSS_SUFFIX)

    file = joinpath(@__DIR__, "..", "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml")
    src  = read(file, String)
    dir  = mktempdir()

    # Cyrillic names: a policy, the envelope variable (a value function), an aggregate.
    renames = ["c" => "ж", "Va" => "Vж", "K" => "Ж"]
    text = _rename_names(src, renames)
    f    = joinpath(dir, "cyrillic.yaml"); write(f, text)
    solved = solve_model(build_model(f))
    @test haskey(solved.sequences, Symbol("Ж"))
    out = joinpath(dir, "run")
    save_results(solved, out)
    L = load_results(out)
    @test L.sequences[Symbol("Ж")] == solved.sequences[Symbol("Ж")]
    @test diff_results(solved, L).pass
    save_steady_state(solved, joinpath(dir, "cyrillic_ss"))
    reuse = replace(text, r"    initial:\n.*?\n(?=exogenous_vars:)"s => "    initial:\n      use: cyrillic_ss\n\n")
    @test occursin("use: cyrillic_ss", reuse)
    f_use = joinpath(dir, "cyrillic_use.yaml"); write(f_use, reuse)
    again = solve_model(build_model(f_use))
    for (k, v) in pairs(solved.sequences)
        @test isapprox(again.sequences[k], v; rtol = 1e-10, atol = 1e-12)
    end

    # Two names with one key in save_results: `Ktilde` and `K̃`.
    f2 = joinpath(dir, "clash.yaml")
    write(f2, _rename_names(src, ["K\u0303" => "Ktilde", "Ld" => "K̃"]))
    clashing = solve_model(build_model(f2))
    @test_throws "HX-RES-SAVE-BADNAME" save_results(clashing, joinpath(dir, "clash_run"))
    @test_throws "both give the key 'Ktilde'" save_results(clashing, joinpath(dir, "clash_run2"))
end
