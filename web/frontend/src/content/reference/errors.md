---
title: Errors and messages
standfirst: This page lists every message that Helix prints. The messages are grouped by the stage of the solve that prints them, and each entry explains what the message means and what to do about it.
registry: true
---

## How to read a message

When something needs your attention, Helix prints a short message with an id, such as `HX-SS-NOCONV`.
On the screen, the id is on the last line of the message, as in `warning code: HX-SS-NOCONV`.
In the log file, it is in brackets at the start of the message, as in `[HX-SS-NOCONV]`.
The id is the same in the Julia REPL, in the log file, and in the Monitor of the workspace.
Every id has an entry on this page.
Searching the page for the id finds its entry.

Each entry states how serious the message is:

- **Stops the solve.** Helix cannot continue. The message says why, and the entry says what to change.
- **Result not usable.** Helix continues and returns a result, but the result is not a solution. The result is kept only so that you can look at what went wrong.
- **Advisory.** Helix continues, and the result is fine. The message reports something that Helix did, or something that you may want to check.
- **Progress.** The line reports how the solve is going. These lines are printed without an id.

Some messages are written only to the log file, and not to the screen.
Their entries say so.

The log file has the full record of a run.
From Julia, it is written next to the model file, and its name ends in `.helix.log`.
The function `solve_log_path()` returns the path of the most recent log file.

## Finding an entry from Julia

The same explanations are available in Julia:

```julia
MESSAGE_REGISTRY["HX-SS-NOCONV"]["means"]     # what the message means
MESSAGE_REGISTRY["HX-SS-NOCONV"]["do"]        # what you can do about it
```

Not every message has these two entries.
A message that already says what to do has neither.
In the text of each message below, the parts in braces, such as `{norm}`, are filled in with the values from the run.
