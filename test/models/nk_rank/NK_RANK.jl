# NK_RANK.jl — function file for the 3-equation NK representative-agent model.
#
# This model has no heterogeneity, so no household block / EGM functions are
# needed. The only callable referenced from NK_RANK.yaml is `ar1_path`, which
# is exported by Helix from HelperFunctions.jl. This file is therefore empty
# — it exists only to satisfy the YAML's `function_file:` slot and as a
# convenient place for users to add custom shock generators or auxiliary
# functions specific to this model.
