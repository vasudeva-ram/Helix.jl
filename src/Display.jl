# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Display.jl — what the REPL prints for the three objects a user holds:
# a `SteadyState`, a `SteadyStateResult` and a `SolvedModel`. Without these
# methods Julia prints every field, matrices included. Each display names the
# fields and says in a few words what each holds; none prints an array.
#
# Two forms, as Julia expects: the one-line form (`show(io, x)`), used when the
# object sits inside another one, and the form of several lines
# (`show(io, MIME"text/plain"(), x)`), used when the object is the answer at
# the REPL.

# Names of a NamedTuple that the user declared (compiler-internal names start
# with an underscore), cut after `limit` with the count of the rest.
function _show_names(nt; limit::Int = 8)
    names = [String(k) for k in keys(nt) if !startswith(String(k), "_")]
    isempty(names) && return "none"
    length(names) <= limit && return join(names, ", ")
    return join(names[1:limit], ", ") * ", … ($(length(names)) in all)"
end

_show_count(n::Int, one::String, many::String) = n == 1 ? "1 $one" : "$n $many"

_show_num(x::Real) = string(round(Float64(x); sigdigits = 3))

# ── SteadyState ──────────────────────────────────────────────────────────────

_has_agents(ss::SteadyState) = !isempty(ss.D)

function Base.show(io::IO, ss::SteadyState)
    n = count(k -> !startswith(String(k), "_"), keys(ss.vars))
    print(io, "SteadyState(", _show_count(n, "variable", "variables"))
    _has_agents(ss) && print(io, ", ", length(ss.D), " grid points")
    print(io, ")")
end

function Base.show(io::IO, ::MIME"text/plain", ss::SteadyState)
    n = count(k -> !startswith(String(k), "_"), keys(ss.vars))
    println(io, "SteadyState")
    print(io,   "  vars        ", _show_count(n, "variable", "variables"), ": ", _show_names(ss.vars))
    if _has_agents(ss)
        println(io)
        println(io, "  policies    ", _show_names(ss.policies), ", each on the grid of the agent")
        println(io, "  D           the distribution of the agents over ", length(ss.D), " grid points")
        println(io, "  Λ           the transition matrix of the distribution, ",
                size(ss.Λ, 1), " × ", size(ss.Λ, 2))
        print(io,   "  marg_value  the marginal values: ",
              ss.marg_value === nothing ? "none" : _show_names(ss.marg_value))
    end
end

# ── SteadyStateResult ────────────────────────────────────────────────────────

# "converged, error 3.1e-11" for one steady state's diagnostics; a result
# built by hand may hold `nothing` there.
function _show_ss_diag(d)
    (d === nothing || !hasproperty(d, :converged)) && return ""
    word = d.converged ? "converged" : "did NOT converge"
    hasproperty(d, :resid_norm) || return word
    return word * ", error " * _show_num(d.resid_norm)
end

_one_steady_state(r::SteadyStateResult) =
    r.initial === r.ending || _same_steady_state(r.model, r.initial, r.ending)

function Base.show(io::IO, r::SteadyStateResult)
    print(io, "SteadyStateResult(",
          _one_steady_state(r) ? "one steady state" : "initial and ending steady states", ")")
end

function Base.show(io::IO, ::MIME"text/plain", r::SteadyStateResult)
    di = hasproperty(r.diagnostics, :initial) ? _show_ss_diag(r.diagnostics.initial) : ""
    de = hasproperty(r.diagnostics, :ending)  ? _show_ss_diag(r.diagnostics.ending)  : ""
    println(io, "SteadyStateResult")
    println(io, "  initial      ", sprint(show, r.initial), isempty(di) ? "" : ": " * di)
    if _one_steady_state(r)
        println(io, "  ending       the same steady state as initial")
    else
        println(io, "  ending       ", sprint(show, r.ending), isempty(de) ? "" : ": " * de)
    end
    println(io, "  model        the model with every parameter resolved (model.params)")
    println(io, "  spec         the model as it was built")
    print(io,   "  diagnostics  how each search went (diagnostics.initial, diagnostics.ending)")
end

# ── SolvedModel ──────────────────────────────────────────────────────────────

_method_words(m::Symbol) = m === :perturbation ? "perturbation" :
                           m === :perfect_foresight ? "perfect foresight" : String(m)

function Base.show(io::IO, s::SolvedModel)
    n = count(k -> !startswith(String(k), "_"), keys(s.sequences))
    print(io, "SolvedModel(", _method_words(s.method), ", ",
          _show_count(n, "variable", "variables"), ", T = ", s.model.compspec.T, ")")
end

function Base.show(io::IO, ::MIME"text/plain", s::SolvedModel)
    T1   = s.model.compspec.T - 1
    n    = count(k -> !startswith(String(k), "_"), keys(s.sequences))
    pert = s.method === :perturbation
    same = _same_steady_state(s.model, s.steady_states.initial, s.steady_states.ending)

    println(io, "SolvedModel, solved by ", _method_words(s.method))
    println(io, "  sequences      the paths of ", _show_count(n, "variable", "variables"),
            " in levels, periods 1 to ", T1, ": ", _show_names(s.sequences))
    println(io, "  irfs           the paths as deviations from the initial steady state")
    println(io, "  irfs_by_shock  ",
            !pert ? "empty: the responses to each shock are separate under perturbation only" :
            isempty(s.irfs_by_shock) ? "empty: no exogenous variable moves away from its initial steady-state value" :
            "the response to each shock: " * _show_names(s.irfs_by_shock))
    println(io, "  steady_states  initial and ending",
            same ? " (the same steady state)" : " (two different steady states)")
    if isempty(s.distributions)
        println(io, "  policies       empty: the model has no agent on a grid")
        println(io, "  distributions  empty: the model has no agent on a grid")
    else
        println(io, "  policies       ",
                isempty(s.policies) ? "empty: stored after a perfect-foresight solve only" :
                "period by period: " * _show_names(s.policies))
        println(io, "  distributions  the distribution of the agents at the beginning of each period, over ",
                length(s.distributions[1]), " grid points")
    end
    println(io, "  jacobian       the sequence-space Jacobian at the ending steady state, ",
            size(s.jacobian, 1), " × ", size(s.jacobian, 2))
    println(io, "  model          the model that was solved")
    d = s.diagnostics
    print(io,   "  diagnostics    ")
    if pert && hasproperty(d, :linear_solve_residual)
        print(io, "largest relative error of the linear solves ", _show_num(d.linear_solve_residual))
    elseif !pert && hasproperty(d, :converged)
        print(io, d.converged ? "converged" : "did NOT converge: the paths are not a solution",
              " (", _show_count(Int(d.n_iterations), "iteration", "iterations"),
              ", error ", _show_num(d.final_residual), ")")
    else
        print(io, join(String.(keys(d)), ", "))
    end
end
