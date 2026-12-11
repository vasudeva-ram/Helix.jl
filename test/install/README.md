# The install tests

These scripts are run by `.github/workflows/Install.yml` on Linux, macOS and
Windows, in a new environment into which Helix was installed with `Pkg.add`
from the repository. They are not part of the fast suite (`test/runtests.jl`
does not include them).

| Script | What it checks |
|---|---|
| `precompile_timed.jl` | Precompiles the environment, as `Pkg.add` does, and reports the time and the rise of the machine's used memory |
| `solve_rbc.jl` | Solves the RBC tutorial from a script and compares the result with `rbc_reference.json`, recorded on the Mac |
| `use_saved.jl` | Solves tutorials with `use: saved`, reading saved steady states that another machine built |
| `serve_check.jl` | Starts `Helix.serve(browser = false)`, fetches the website's first page, solves RBC through the server, and stops it |

`rbc_reference.json` is written by `solve_rbc.jl --record`.
