# Contributing to Helix

Helix is developed in the open, and contributions are welcome. This file
describes the kinds of contribution, the rule for pull requests, and the
contributor agreement.

## Contributing a model

The most useful contribution at this stage is a model. Helix has been tested
on the models in the tutorials. Its design allows a wider range of models
than these, and some of its features have not yet been used in any model.

To propose a model, please open an issue with the form "A model to share".
The issue should describe the model and give a result to compare against.
This can be a table or a figure from a paper, or output from your own code.
A published model is especially useful, because its results are known. If
the model needs something that Helix does not support yet, we will work with
you to add it. With your agreement, the model can then be included as a
tutorial, with appropriate credit to you.

## Reporting a fault

If Helix stops with an error, or a model solves but gives a result you do not
believe, please open an issue with the form "A fault". Please include the
model file, the function file if the model has one, what Helix printed, and
the result you expected. A result that looks wrong is worth reporting even
when you are not sure that it is wrong.

## Proposing a change

To propose a new feature or a change to Helix, please open an issue with the
form "A proposal" before writing any code. The issue should say what you want
to do with Helix that you cannot do today.

## Pull requests

A pull request is welcome only for an issue in which the maintainer has said
that he would take one. A pull request without such an issue is closed with a
pointer to this rule. The reason is practical: Helix has one maintainer, and
every change to the solver has to be checked against all the models. An issue
first means that nobody writes code that either cannot be merged, or is duplicative of work already underway, or inconsistent with the general philosophical approach of Helix.

For an accepted issue:

1. Make the change on a branch of your own fork, and open the pull request
   against `main`.
2. Run the fast test suite before you open it (the command is below). The
   same suite runs on GitHub for every pull request.
3. Please submit only work that you have read and that you understand. How
   you wrote it, and with which tools, is up to you.

The fast test suite takes about 15 minutes. From the root of the repository:

```
julia --project=. -t 4 test/runtests.jl --exclude-tags=slow
```

## The contributor agreement

Before your first pull request is merged, you are asked to agree to the
Helix Contributor Agreement, which is the file `CONTRIBUTOR_AGREEMENT.md`.
You agree once, with one tick of a box on the pull request, and the agreement
then covers your later contributions. If the text of the agreement changes,
you are asked again.

In short: you keep the copyright in your work. You give the maintainer the
rights needed to publish Helix, to keep it going, and to pass it on to an
organisation that maintains it later. The maintainer promises that your
contribution stays available under an open-source licence as part of Helix.
The agreement itself is the full statement.

## The licences

Helix is licensed under the GNU Affero General Public License, version 3. The
tutorial models are under the MIT License, and the documentation text is
under the Creative Commons Attribution-ShareAlike 4.0 licence. A contribution
is published under the licence of the part of Helix that it joins. The file
`NOTICE` has the details.

## Credit

Every contributor is credited in the record of contributions. A contributed
model that becomes a tutorial will be credited to its author.
