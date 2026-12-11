# A model file is data, not code (src/ModelExpressions.jl).
#
# Before 2026-10-01 a parameter value was handed to `Core.eval`, function names
# resolved through `Main`, and an equation could call any function Julia knows:
# `value: "(println(…); 1.0)"` printed, `Float64(length(readdir(homedir())))`
# read the file system, and an undeclared `π` silently meant 3.14159. These
# tests pin the closed vocabulary: what a model may say passes, everything else
# stops the build before anything runs.

using YAML

const _SB = Helix

# A small lowered model: one parameter `α`, variables `Y`, `K`, `C`, a
# household with state `a(-1)`, policy `c`, and a bundled exogenous state.
function _sb_model(; params = Any[], equations = Any[], fixed = Dict{Any,Any}(),
                   policies = Any[], grids = nothing, transition = nothing)
    st = Any[Dict{Any,Any}("state" => "a(-1)", "type" => "endogenous",
                           "grid" => "double_exponential(n = 10, grid_min = 0.0, grid_max = 10.0)",
                           "envelope_var" => "Va",
                           "envelope_condition" => "Va = (1 + r)*λ")]
    if grids !== nothing || transition !== nothing
        p = Dict{Any,Any}("state" => "j", "type" => "exogenous")
        grids === nothing || (p["grid"] = grids)
        transition === nothing || (p["transition"] = transition)
        push!(st, p)
    end
    Dict{Any,Any}(
        "parameters" => Any[Dict{Any,Any}("param" => "α", "value" => 0.33),
                            Dict{Any,Any}("param" => "β", "value" => 0.99), params...],
        "aggregate_block" => Dict{Any,Any}(
            "endogenous_vars" => Any[Dict{Any,Any}("variable" => v) for v in ("Y", "K", "C", "r")],
            "exogenous_vars"  => Any[Dict{Any,Any}("variable" => "Z",
                                                    "path" => "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)")],
            "equations"       => Any[Dict{Any,Any}("expression" => e) for e in equations]),
        "heterogeneous_blocks" => Any[Dict{Any,Any}(
            "agent_name" => "Household", "state_spec" => st,
            "policies"    => Any[Dict{Any,Any}("policy" => "c", "expression" => "λ = c^(-1)"),
                                 policies...],
            "constraints" => Any[Dict{Any,Any}("multiplier" => "λ",
                                               "expression" => "c + a = (1 + r)*a(-1)"),
                                 Dict{Any,Any}("multiplier" => "μ", "expression" => "a >= 0")],
            "aggregates"  => Any[Dict{Any,Any}("aggregate_var" => "C", "expression" => "C = Σ(c)")])],
        "steady_states" => Dict{Any,Any}("initial" => Dict{Any,Any}(
            "fixed" => fixed, "guesses" => Dict{Any,Any}("K" => "1.0, (0.0, Inf)"))),
        "solution" => Dict{Any,Any}("method" => "perturbation"))
end

_sb_check(y) = _SB.check_model_expressions(y, nothing)
# The registry id a failed check raised.
function _sb_id(f)
    try
        f(); return :passed
    catch e
        m = match(r"error code: (HX-[A-Z0-9-]+)", sprint(showerror, e))
        return m === nothing ? Symbol(sprint(showerror, e)) : Symbol(m.captures[1])
    end
end

@testset "model expressions — what a model may say" begin
    @test _sb_check(_sb_model(equations = ["Y = Z * K(-1)^α", "K = β*K(-1) + Y - C",
                                          "r = α*Y/K(-1) - 0.08"])) === nothing
    # Allowed functions, markers, constraints, time shifts, Inf/NaN.
    @test _sb_check(_sb_model(equations = ["Y = exp(log(Z)) + abs(sign(K)) + sqrt(C) + cbrt(ln(C))",
                                          "K = log10(K(+1)) + log2(Inf)"],
                              params = [Dict{Any,Any}("param" => "γ", "value" => "STEADY()"),
                                        Dict{Any,Any}("param" => "Kss", "value" => "STEADY(K)"),
                                        Dict{Any,Any}("param" => "na", "value" => "HETERO(a.n)"),
                                        Dict{Any,Any}("param" => "amax", "value" => "HETERO(maximum(a.grid))")],
                              fixed = Dict{Any,Any}("K" => "β / (1 - β)", "Y" => 1.0))) === nothing
    # Named vectors of one state and a symbolic transition matrix.
    @test _sb_check(_sb_model(grids = Dict{Any,Any}("ηj" => "[0.6, 1.4]", "ret" => "[0.0, α]"),
                              transition = "[1-α α; 0.0 1.0]")) === nothing
end

@testset "model expressions — names Julia defines are not the model's" begin
    for g in ("π", "pi", "ℯ", "I", "im", "ENV", "Main", "Base", "stdout", "nothing")
        @test _sb_id(() -> _sb_check(_sb_model(equations = ["Y = $g * K"]))) === Symbol("HX-PARSE-EXPR-UNKNOWN")
    end
    # Declared, they are ordinary names.
    y = _sb_model(params = [Dict{Any,Any}("param" => "π", "value" => 0.02)],
                  equations = ["Y = π * K"])
    @test _sb_check(y) === nothing
    # A typo'd variable.
    # An undeclared name with a time shift is a missing name, not a function.
    @test _sb_id(() -> _sb_check(_sb_model(equations = ["Y = Kk(-1)"]))) === Symbol("HX-PARSE-EXPR-UNKNOWN")
    @test _sb_id(() -> _sb_check(_sb_model(equations = ["Y = Kk"]))) === Symbol("HX-PARSE-EXPR-UNKNOWN")
end

@testset "model expressions — no function outside the list" begin
    for call in ("max(K, C)", "sin(K)", "readdir()", "rand()", "run(x)", "println(1)", "exit(0)", "eval(1)",
                 "include(1)", "Float64(K)", "sum(K)", "ccall(1)", "getfield(K, 1)")
        # A call with one whole-number argument reads as a time shift of an
        # undeclared name (`exit(0)` → "`exit` is not declared"); either way
        # it is refused before anything runs.
        expected = occursin(r"^\w+\(-?\d+\)$", call) ? Symbol("HX-PARSE-EXPR-UNKNOWN") :
                                                         Symbol("HX-PARSE-EXPR-FN")
        @test _sb_id(() -> _sb_check(_sb_model(equations = ["Y = K + $call"]))) === expected
    end
    # The proof-of-concept of 2026-10-01, as parameter values.
    @test _sb_id(() -> _sb_check(_sb_model(params = [Dict{Any,Any}("param" => "x",
              "value" => "Float64(length(readdir(homedir())))")]))) === Symbol("HX-PARSE-EXPR-FN")
    @test _sb_id(() -> _sb_check(_sb_model(params = [Dict{Any,Any}("param" => "x",
              "value" => "(println(\"ran\"); 1.0)")]))) === Symbol("HX-PARSE-EXPR-SYNTAX")
    # In a `fixed:` entry, a policy, a grid, a transition matrix.
    @test _sb_id(() -> _sb_check(_sb_model(fixed = Dict{Any,Any}("K" => "readdir()")))) ===
          Symbol("HX-PARSE-EXPR-FN")
    @test _sb_id(() -> _sb_check(_sb_model(policies = [Dict{Any,Any}("policy" => "n",
              "expression" => "n = run(c)")]))) === Symbol("HX-PARSE-EXPR-FN")
    @test _sb_id(() -> _sb_check(_sb_model(grids = Dict{Any,Any}("ηj" => "[readdir(), 1.0]", "ret" => "[0.0, 1.0]")))) ===
          Symbol("HX-PARSE-EXPR-FN")
    @test _sb_id(() -> _sb_check(_sb_model(transition = "[run(α) 0.0; 0.0 1.0]"))) ===
          Symbol("HX-PARSE-EXPR-FN")
    # A parameter cannot be "shifted": `exit(1)` with a parameter named `exit`
    # would otherwise compile to a call of Base.exit.
    y = _sb_model(params = [Dict{Any,Any}("param" => "exit", "value" => 1.0)],
                  equations = ["Y = exit(1)"])
    @test _sb_id(() -> _sb_check(y)) === Symbol("HX-PARSE-EXPR-SYNTAX")
    # A variable may be shifted, even one whose name Base also uses.
    y = _sb_model(equations = ["Y = div(+1)"])
    push!(y["aggregate_block"]["endogenous_vars"], Dict{Any,Any}("variable" => "div"))
    @test _sb_check(y) === nothing
end

@testset "model expressions — no other Julia syntax" begin
    cases = [
        "Base.exit(1)"          => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "Core.eval(Main, 1)"    => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "`ls`"                  => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "@time K"               => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "\"text\""              => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "K[1]"                  => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "(x -> x)(K)"           => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "K > 0 ? K : 0"         => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "[K for i in 1:2]"      => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "K; C"                  => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "exp.(K)"               => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "K.x"                   => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "\$(K)"                 => Symbol("HX-PARSE-EXPR-SYNTAX"),
        "(K = 1) + C"           => Symbol("HX-PARSE-EXPR-SYNTAX"),
    ]
    for (rhs, id) in cases
        @test _sb_id(() -> _sb_check(_sb_model(equations = ["Y = $rhs"]))) === id
    end
    # Fields only inside HETERO, only `.n` and `.grid`, only of a state.
    @test _sb_id(() -> _sb_check(_sb_model(params = [Dict{Any,Any}("param" => "x",
              "value" => "HETERO(a.trans_fn)")]))) === Symbol("HX-PARSE-EXPR-SYNTAX")
    @test _sb_id(() -> _sb_check(_sb_model(params = [Dict{Any,Any}("param" => "x",
              "value" => "HETERO(Main.x)")]))) === Symbol("HX-PARSE-EXPR-SYNTAX")
    # A path is a number or a call (2026-12-03; until then one identifier): a
    # call to anything but a function of the function file or a built-in is
    # refused as in an equation, and so is any other syntax.
    y = _sb_model(); y["aggregate_block"]["exogenous_vars"][1]["path"] = "run(`ls`)"
    @test _sb_id(() -> _sb_check(y)) === Symbol("HX-PARSE-EXPR-FN")
    for (bad, id) in ("`ls`" => "HX-PARSE-EXPR-SYNTAX", "Base.exit(1)" => "HX-PARSE-EXPR-SYNTAX",
                      "ar1_path(z_0 = readdir(), z_1 = 0.9, σ_e = 0.01)" => "HX-PARSE-EXPR-FN",
                      "ar1_path(z_0 = `ls`, z_1 = 0.9, σ_e = 0.01)" => "HX-PARSE-EXPR-SYNTAX")
        y = _sb_model(); y["aggregate_block"]["exogenous_vars"][1]["path"] = bad
        @test _sb_id(() -> _sb_check(y)) === Symbol(id)
    end
end

@testset "function names resolve to the model's file or Helix's built-ins only" begin
    @test _SB._lookup_fn("ar1_path") === _SB.ar1_path
    @test _SB._lookup_fn("double_exponential") === _SB.double_exponential
    for name in ("readdir", "run", "exit", "solve_model", "save_results", "include", "eval")
        @test _sb_id(() -> _SB._lookup_fn(name)) === Symbol("HX-PARSE-FN-RESOLVE")
    end
    # Built-ins are not reachable where a function of the model's own file is meant.
    @test _sb_id(() -> _SB._lookup_fn("ar1_path"; builtins = false)) === Symbol("HX-PARSE-FN-RESOLVE")
    # A function file's own definitions resolve; what its module merely sees does not.
    dir = mktempdir()
    write(joinpath(dir, "fns.jl"), "my_path(T) = zeros(T)\nconst my_const = 2.5\n")
    ns = _SB._new_model_namespace("fns.jl", dir)
    Base.ScopedValues.with(_SB._BUILD_NS => ns) do
        @test Base.invokelatest(_SB._lookup_fn, "my_path") isa Function
        @test _sb_id(() -> Base.invokelatest(_SB._lookup_fn, "readdir")) === Symbol("HX-PARSE-FN-RESOLVE")
        @test _SB._eval_expr_with_context("2 * my_const", Dict{Symbol,Float64}()) == 5.0
        fns, consts = _SB._model_own_bindings(ns)
        @test :my_path in fns && :my_const in consts && !(:readdir in fns)
    end
end

@testset "the evaluator calls only its own tables" begin
    ev = _SB._eval_expr_with_context
    @test ev("α / (1 - β)", Dict(:α => 0.5, :β => 0.5)) == 1.0
    @test ev("2^3 + exp(0) + abs(-2)", Dict{Symbol,Float64}()) == 11.0
    @test ev("1/3", Dict{Symbol,Float64}()) == 1/3
    @test_throws Exception ev("readdir()", Dict{Symbol,Float64}())
    @test_throws Exception ev("Base.exit(1)", Dict{Symbol,Float64}())
    @test_throws UndefVarError ev("π", Dict{Symbol,Float64}())
end

@testset "a hostile model file stops the build, and its code never runs" begin
    src  = read(joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml"), String)
    dir  = mktempdir()
    flag = joinpath(dir, "ran")
    function build_with(edit)
        text = edit(src)
        @assert text != src "the edit did not apply"
        path = joinpath(dir, "m.yaml"); write(path, text)
        return _sb_id(() -> _SB.build_model_from_yaml(path; skip_compilation = true))
    end
    # A parameter value that would create a file.
    id = build_with(s -> replace(s, r"value: 0\.33\b" =>
                                     "value: \"(touch(\\\"$(escape_string(flag))\\\"); 0.33)\""; count = 1))
    @test id === Symbol("HX-PARSE-EXPR-SYNTAX")
    @test !isfile(flag)
    id = build_with(s -> replace(s, r"value: 0\.33\b" =>
                                     "value: \"0.33 + Float64(length(touch(\\\"$(escape_string(flag))\\\")))\""; count = 1))
    @test id === Symbol("HX-PARSE-EXPR-FN")
    @test !isfile(flag)
    # A path function that is not the model's or a built-in.
    # (A path is a call since 2026-12-03: a call to a function that is neither is
    # refused where the path is read, and the bare name, which is no function
    # of the model's, is not a path.)
    arp = "path: \"ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)\""
    id = build_with(s -> replace(s, arp => "path: \"readdir()\""; count = 1))
    @test id === Symbol("HX-PARSE-DIMFN-CALL")
    id = build_with(s -> replace(s, arp => "path: \"touch(\\\"$(escape_string(flag))\\\")\""; count = 1))
    @test id === Symbol("HX-PARSE-DIMFN-CALL")
    @test !isfile(flag)
    id = build_with(s -> replace(s, arp => "path: \"readdir\""; count = 1))
    @test id === Symbol("HX-PARSE-EXOGPATH")
end

@testset "asking whether a call is the model's own function reports nothing" begin
    # detect_user_functions asks, for every call in an equation, whether the
    # model's function file defines it. The question must not reach the log or
    # the Monitor: every borrowing constraint `a >= 0` used to feed a false
    # HX-PARSE-FN-RESOLVE error to the Monitor of a solve that then succeeded.
    path = joinpath(@__DIR__, "..", "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml")
    evs  = Any[]
    Base.ScopedValues.with(_SB.FLOW_EVENT_SINK => ev -> push!(evs, ev)) do
        redirect_stdout(devnull) do
            _SB.build_model_from_yaml(path)
        end
    end
    msgs = filter(ev -> get(ev, :kind, nothing) === :message, evs)
    @test !isempty(msgs)                        # the sink did see the build
    @test !any(ev -> get(ev, :id, nothing) == "HX-PARSE-FN-RESOLVE", msgs)
    @test !any(ev -> get(ev, :class, nothing) === :error, msgs)
end
