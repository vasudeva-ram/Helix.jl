# release_artifacts.jl — the two artifacts of a release, from the script that
# makes them to the folders Helix reads (LAUNCH v4 decision 6; chunk 5).
#
# web/make_artifacts.jl packs a website and a collection of saved steady
# states and writes an Artifacts.toml. Here both are small stand-ins, and the
# packed files are "served" from a folder of this machine (a file:// address):
# the real files can only be downloaded once the public repository exists
# (Docs/chunk5_design.md §5.4). The test then removes the artifacts, lets Pkg
# install them again from that address as `Pkg.add` would, and checks that
# Helix finds the website and the steady states in them.
using Test
import Helix, Pkg
include(joinpath(@__DIR__, "..", "web", "make_artifacts.jl"))

@testset "release artifacts" begin
    work  = mktempdir()
    site  = mkpath(joinpath(work, "dist"));  saved = mkpath(joinpath(work, "saved"))
    out   = joinpath(work, "served");        toml  = joinpath(work, "Artifacts.toml")
    mkpath(joinpath(site, "assets"))
    write(joinpath(site, "index.html"), "<html>Helix test page $(rand(UInt))</html>")
    write(joinpath(site, "assets", "app.js"), "// stand-in")
    write(joinpath(saved, "RBC-Tutorial.helixss"), "stand-in $(rand(UInt))")
    write(joinpath(saved, "build.jl"), "# not a steady state: left out of the artifact")
    url = "file://" * (Sys.iswindows() ? "/" * replace(out, '\\' => '/') : out)

    @test_throws ErrorException MakeArtifacts.make(url; site = saved, saved, out, toml)   # no index.html
    @test_throws ErrorException MakeArtifacts.make(url; site, saved = site, out, toml)    # no .helixss

    r = MakeArtifacts.make(url; site, saved, out, toml)
    @test isfile(r.site_file) && isfile(r.saved_file) && isfile(toml) && r.n_saved == 1
    @test Helix.release_artifact_dir("helix_site"; toml) !== nothing      # made here, so installed

    # As after `Pkg.add` on another computer: not installed, then installed
    # from the address in Artifacts.toml. (No package server: it does not know
    # these two.)
    Pkg.Artifacts.remove_artifact(r.site_hash); Pkg.Artifacts.remove_artifact(r.saved_hash)
    @test Helix.release_artifact_dir("helix_site"; toml) === nothing
    @test Helix.release_artifact_dir("helix_saved"; toml) === nothing
    withenv("JULIA_PKG_SERVER" => "") do
        Pkg.Artifacts.ensure_artifact_installed("helix_site", toml; io = devnull)
        Pkg.Artifacts.ensure_artifact_installed("helix_saved", toml; io = devnull)
    end
    sdir = Helix.release_artifact_dir("helix_site"; toml)
    @test sdir !== nothing && read(joinpath(sdir, "index.html"), String) == read(joinpath(site, "index.html"), String)
    @test isfile(joinpath(sdir, "assets", "app.js"))
    vdir = Helix.release_artifact_dir("helix_saved"; toml)
    @test vdir !== nothing && readdir(vdir) == ["RBC-Tutorial.helixss"]

    # A release that changes only the website keeps the steady states' hash,
    # so an update downloads the website alone.
    write(joinpath(site, "index.html"), "<html>changed</html>")
    r2 = MakeArtifacts.make(url; site, saved, out, toml)
    @test r2.saved_hash == r.saved_hash && r2.site_hash != r.site_hash

    @test Helix.release_artifact_dir("helix_site"; toml = joinpath(work, "none.toml")) === nothing
    @test Helix.release_artifact_dir("no_such_artifact"; toml) === nothing

    foreach(h -> Pkg.Artifacts.remove_artifact(h), (r.site_hash, r.saved_hash, r2.site_hash))
end
