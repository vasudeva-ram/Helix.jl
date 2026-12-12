# make_artifacts.jl — the two artifacts of a Helix release: the built website
# and the collection of saved steady states (LAUNCH v4 decision 6, Vasudeva
# 2026-12-07; Docs/chunk5_design.md §5).
#
# A user who installs Helix with `Pkg.add` has neither Node.js to build the
# website nor the time to solve every tutorial's steady state. A release
# therefore carries both as Julia artifacts: two compressed files attached to
# the release, and an `Artifacts.toml` at the root of the package that names
# each by its content hash and its address. Julia downloads them when the
# package is installed. `Helix.serve()` and `use: saved` find them through
# `Helix.release_artifact_dir`.
#
# Usage, from the repository root, for a release:
#
#   1. Build the website:              (cd web/frontend && npm ci && npm run build)
#   2. Build the saved steady states:  julia --project --threads=4 saved/build.jl
#   3. Pack both and write Artifacts.toml:
#        julia web/make_artifacts.jl <address of the folder the files will be served from>
#      for example
#        julia web/make_artifacts.jl https://github.com/vasudeva-ram/helix-artifacts/releases/download/v0.1.0
#   4. Upload the two files this prints (they are written to web/artifacts/)
#      to that address.
#   5. Commit Artifacts.toml. That commit is the one to tag: Artifacts.toml
#      changes no code, so the files built in steps 1 and 2 belong to it.
#
# An artifact is identified by its content. A release whose website changed
# and whose steady states did not gives the same hash for the steady states as
# the release before, and a user who updates downloads the website only.
#
# Options (for tests and trials):
#   --site=<folder>    the built website (default web/frontend/dist)
#   --saved=<folder>   the saved steady states (default saved/)
#   --out=<folder>     where the two files are written (default web/artifacts/)
#   --toml=<file>      the Artifacts.toml to write (default Artifacts.toml at the root)
#
# The functions are also used by test/release_artifacts.jl.

module MakeArtifacts

import Pkg
using Pkg.Artifacts: create_artifact, archive_artifact, bind_artifact!
using SHA: sha256

const ROOT = normpath(joinpath(@__DIR__, ".."))

"The names under which `Artifacts.toml` lists the two (read by `Helix.release_artifact_dir`)."
const SITE_NAME  = "helix_site"
const SAVED_NAME = "helix_saved"

"""
    pack(name, fill!, out, url_base, toml) -> (file, tree_hash)

Make the artifact `name`: `fill!(dir)` puts its content into `dir`; the content
is packed into `<out>/<name>-<first 12 characters of its hash>.tar.gz`, and
`toml` gets the entry (the content hash, the file's address under `url_base`,
the file's SHA-256).
"""
function pack(name::AbstractString, fill!, out::AbstractString, url_base::AbstractString,
              toml::AbstractString)
    hash = create_artifact(fill!)
    mkpath(out)
    file = joinpath(out, "$name-$(first(bytes2hex(hash.bytes), 12)).tar.gz")
    archive_artifact(hash, file)
    sha = bytes2hex(open(sha256, file))
    url = rstrip(url_base, '/') * "/" * basename(file)
    bind_artifact!(toml, name, hash; download_info = [(url, sha)], force = true)
    return file, hash
end

"Copy the content of `src` into `dir` (files and folders, hidden files left out)."
function copy_into(src::AbstractString, dir::AbstractString; keep = f -> true)
    for f in readdir(src)
        (startswith(f, ".") || !keep(f)) && continue
        cp(joinpath(src, f), joinpath(dir, f))
    end
end

"""
    make(url_base; site, saved, out, toml) -> NamedTuple

Pack the built website in `site` and the saved steady states in `saved`, and
write both entries into `toml`. Stops when either folder does not hold what a
release needs.
"""
function make(url_base::AbstractString;
              site::AbstractString  = joinpath(ROOT, "web", "frontend", "dist"),
              saved::AbstractString = joinpath(ROOT, "saved"),
              out::AbstractString   = joinpath(ROOT, "web", "artifacts"),
              toml::AbstractString  = joinpath(ROOT, "Artifacts.toml"))
    isfile(joinpath(site, "index.html")) ||
        error("No built website in $site (no index.html). Build it first: " *
              "`npm ci` and `npm run build` in web/frontend.")
    stores = filter(f -> endswith(f, ".helixss"), readdir(saved))
    isempty(stores) &&
        error("No saved steady states in $saved (no .helixss file). Build them first: " *
              "`julia --project --threads=4 saved/build.jl`.")
    site_file, site_hash   = pack(SITE_NAME,  dir -> copy_into(site, dir), out, url_base, toml)
    saved_file, saved_hash = pack(SAVED_NAME,
                                  dir -> copy_into(saved, dir; keep = f -> endswith(f, ".helixss")),
                                  out, url_base, toml)
    return (; site_file, site_hash, saved_file, saved_hash, n_saved = length(stores), toml)
end

function main(args)
    opt(name, default) = begin
        i = findfirst(a -> startswith(a, "--$name="), args)
        i === nothing ? default : String(split(args[i], "="; limit = 2)[2])
    end
    rest = filter(a -> !startswith(a, "--"), args)
    length(rest) == 1 ||
        error("Usage: julia web/make_artifacts.jl <address of the folder the files will be served from>")
    r = make(rest[1];
             site  = opt("site",  joinpath(ROOT, "web", "frontend", "dist")),
             saved = opt("saved", joinpath(ROOT, "saved")),
             out   = opt("out",   joinpath(ROOT, "web", "artifacts")),
             toml  = opt("toml",  joinpath(ROOT, "Artifacts.toml")))
    mb(f) = round(filesize(f) / 2^20; digits = 1)
    println("The website:              ", r.site_file, "  (", mb(r.site_file), " MB)")
    println("The saved steady states:  ", r.saved_file, "  (", mb(r.saved_file), " MB, ", r.n_saved, " files)")
    println("Written: ", r.toml)
    println("Upload the two files to ", rest[1], ", then commit Artifacts.toml.")
end

end # module MakeArtifacts

abspath(PROGRAM_FILE) == @__FILE__() && MakeArtifacts.main(ARGS)
