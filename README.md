<picture>
  <source media="(prefers-color-scheme: dark)" srcset="web/frontend/public/logo/helix-mark-dark.svg">
  <img src="web/frontend/public/logo/helix-mark.svg" width="64" height="64" alt="The Helix logo">
</picture>

# Helix

Helix is a free, open-source platform for solving dynamic stochastic general
equilibrium (DSGE) models with sequence-space methods. Its guiding philosophy
is simple: ***focus on the economics*** — the agents, their decisions, the
constraints they face, and the markets in which they interact.

Helix is built around a modular and composable architecture. Researchers can
start with a simple model and add complexity one step at a time, without
rebuilding the numerical machinery underneath. Helix brings modern advances
in macroeconomic modeling together in one sequence-space framework, which
accommodates a range of model structures, from representative-agent to
overlapping-generations economies.

Helix is written entirely in Julia, and combines flexibility with
computational speed. Models can be built and solved in the browser, on the
Helix website or on a local computer, or programmatically through the Helix
Julia package.

Helix is designed for teaching as much as for research. An extensive
collection of tutorials illustrates how different economic mechanisms and
model structures are written in Helix, which makes modern macroeconomic
modeling easier to learn, to experiment with, and to teach.

The Helix website, https://www.helixmacro.org, has the tutorials, the
reference for the model file, and a workspace in which a model can be written
and solved in the browser, with nothing to install.

## Installing Helix

Helix needs Julia 1.12. In Julia:

```julia
using Pkg
Pkg.add("Helix")
```

The first `using Helix` after the installation precompiles the package. The
installation page of the website says how long this takes and how much
memory it needs.

## Solving a first model

Start Julia with several threads, for example `julia --threads=auto`. The
tutorial models are installed with the package:

```julia
using Helix
file   = joinpath(pkgdir(Helix), "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml")
model  = build_model(file)
solved = solve_model(model)
plot_var_irfs(solved)
```

A model is written in a YAML file. A model can also name a Julia file with
functions that its equations call.

## Running the website on your own computer

The workspace of the website also runs on your own computer, with your own
files and no limit on the size of a model:

```julia
using Helix
Helix.serve()
```

This opens the website in the browser, served by the installed copy of Helix.
The installed copy of Helix carries the same tutorials, the same reference
for the model file and the same installation page as
https://www.helixmacro.org. The documentation can therefore be read on your
own computer, also when the website cannot be reached.

## The tutorials

The folder `tutorials/` has one folder for each tutorial. Each holds a
model file (`.yaml`) and a tutorial (`.md`) that explains the economics of the
model and how it is written. The same tutorials are on the website, where
each model opens in the workspace.

## What is in this repository

- `src/`: the Julia package, including the server behind `Helix.serve()`.
- `tutorials/`: the tutorials and their model files.
- `web/`: the website, and the programs that run it on a server.
- `test/`: the tests. `test/models/` holds the models that only the tests use.

## Contributing

Contributions are welcome, and a model is the most useful kind. A pull
request is welcome only for an issue in which the maintainer has said that he
would take one. The file `CONTRIBUTING.md` describes how to propose a model,
how to report a fault, and the contributor agreement.

## Citing Helix

If you use Helix in your research, please cite it. The file `CITATION.cff`
has the reference, and GitHub shows it under "Cite this repository". The DOI
of Helix is [10.5281/zenodo.25215930](https://doi.org/10.5281/zenodo.25215930).
It names Helix as a whole; each version has a DOI of its own on the same page.

## License

Helix is licensed under the GNU Affero General Public License, version 3. The
tutorial models are under the MIT License, so that a model which starts from
one of them can be used on any terms. The documentation text is under the
Creative Commons Attribution-ShareAlike 4.0 license. Your own model files,
function files and results are not covered by the license of Helix. The file
`NOTICE` has the details.

Copyright (C) 2024–2026 Vasudeva Ramaswamy.
