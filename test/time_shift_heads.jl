# time_shift_heads.jl — `v(n)` of a model variable is a time shift whatever
# else is called `v` (TODO §1, user-function namespace follow-up (4)).
#
# The envelope-lead substitution of gridless household blocks shifts an
# envelope's right-hand side forward (`_shift_time`, ModelParser.jl). It read
# `h(n)` as a function call, not a shift, whenever `h` named a function of Base
# or of `Main`: a variable called `div` or `inv`, or one the session happened
# to define as a function, kept its timing when shifted. A model file can call
# only the arithmetic, the allowed mathematical functions, Helix's own and its
# function file's (b1c411d), so those alone are calls.
using Test
import Helix

@testset "a variable named like a Base or Main function is still shifted" begin
    sh(ex, k) = Helix._shift_time(ex, k, Set{Symbol}())
    @test sh(:(div(-1) + w), 1) == :(div + w(1))
    @test sh(:(inv(-1) * c), 2) == :(inv(1) * c(2))
    @test sh(:(log(c(-1))), 1) == :(log(c))          # a mathematical function stays a call
    @test sh(:(exp(2)), 1) == :(exp(2))
    Core.eval(Main, :(helix_shift_probe(x) = x))     # what a REPL session might define
    @test sh(:(helix_shift_probe(-1)), 1) == :helix_shift_probe
end
