// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// helpTexts.ts — what the "?" beside each table's first heading says
// (Docs/form_redesign_spec.md §7.4). State, Policy, Multiplier, Clearing
// condition and Variable are Vasudeva's wording; the others are drafts listed
// in REVIEW.md §18. Two or three sentences each, then a link to the
// Reference. There is no Reference page of its own for markets or for
// exogenous variables, so those two link to their sections of the page on
// aggregate variables (form_redesign_changes.md).

export type HelpTopic =
  | 'state' | 'policy' | 'multiplier' | 'defines' | 'aggregate'
  | 'market' | 'exogenous' | 'parameter' | 'fixed' | 'guess'
  | 'entry' | 'mass' | 'growth'
  | 'vectors' | 'gridless'
  | 'specDoubleExp' | 'specGrid' | 'specRouwenhorst' | 'specProcessFn' | 'specManual'

export interface HelpText {
  /** The button's accessible name, "What is a state?". */
  question: string
  text: string
  href: string
}

export const HELP: Record<HelpTopic, HelpText> = {
  state: {
    question: 'What is a state?',
    text: 'A state describes the position of an agent at the start of a period. An endogenous state, such as bond holdings b(−1), was chosen by the agent in the previous period. An exogenous state, such as productivity, follows a user-defined process (e.g., a Markov process).',
    href: '/reference/agent-blocks',
  },
  policy: {
    question: 'What is a policy?',
    text: 'A policy is a variable that the agent chooses, such as consumption. Each policy is determined by one equation, usually a first-order condition or a rule.',
    href: '/reference/agent-blocks',
  },
  multiplier: {
    question: 'What is a constraint?',
    text: 'A constraint is an equality or an inequality that the choices of the agent must satisfy, such as the budget constraint or a borrowing limit. Each constraint is paired with a Lagrange multiplier, named in the Multiplier column. The multiplier can appear in the other equations of the agent.',
    href: '/reference/agent-blocks',
  },
  defines: {
    question: 'What is a definition?',
    text: 'A definition gives a name to an expression, such as dividends. The name can then be used in the other equations of the model.',
    href: '/reference/agent-blocks',
  },
  aggregate: {
    question: 'What is an aggregate?',
    text: 'An aggregate adds up a variable of the heterogeneous agent over the distribution. For example, Σ(b) is the total of bond holdings over all households.',
    href: '/reference/aggregates',
  },
  market: {
    question: 'What is a clearing condition?',
    text: 'Each market-clearing condition determines one variable, usually a price. By Walras’ law, one market can be left out.',
    href: '/reference/aggregates#markets',
  },
  exogenous: {
    question: 'What is an exogenous variable?',
    text: 'An exogenous variable is a path supplied by the user, not determined by the model.',
    href: '/reference/aggregates#exogenous-variables',
  },
  parameter: {
    question: 'What is a parameter?',
    text: 'A parameter is a number, an expression of other parameters, or one of three keywords. STEADY() asks Helix to find the value in the steady state; its guess and bounds are given under Steady state. STEADY(var) is the steady-state value of the variable var. HETERO(expr) is computed from the grids of the heterogeneous agent.',
    href: '/reference/parameters',
  },
  fixed: {
    question: 'What is a fixed value?',
    text: 'A variable whose value in the steady state is known, such as a shock at zero, or a calibration target. Helix does not search for it.',
    href: '/reference/steady-state',
  },
  // The Entry section of an agent (Docs/entry_form_spec.md §3): drafts,
  // listed in REVIEW.md §33. The texts of mass and growth follow the Reference
  // page "Population and scaling".
  entry: {
    question: 'What is the Entry section?',
    text: 'In some models, agents leave the distribution every period. In an OLG model, for example, households die. A state along which agents leave has a leaky transition matrix: at least one row of the matrix sums to less than 1. The Entry section says where new agents enter the distribution. For each state, it gives the shares of the new agents at each grid point.',
    href: '/reference/agent-blocks#entry',
  },
  mass: {
    question: 'What is mass?',
    text: 'This field gives the mass of the agents who enter the distribution each period. If it is left empty, the new agents replace exactly the agents who leave, and the total mass of the distribution stays 1. If it is given, the size of the population is an outcome of the model.',
    href: '/reference/population-and-scaling#three-ages',
  },
  growth: {
    question: 'What is growth?',
    text: 'This field gives the factor by which the population grows each period. For example, 1.02 is a population that grows by 2% each period. If it is left empty, it is 1, and the population does not grow. With growth, Helix measures the distribution in units of the growing population, so that the model can have a steady state.',
    href: '/reference/population-and-scaling#growth',
  },
  // The States section (Vasudeva's words, 2026-11-27 and 11-28; REVIEW.md §35).
  vectors: {
    question: 'What are grid vectors?',
    text: 'A single vector represents the values of the state. Several vectors represent attributes that share one index; provide each vector with the name by which they are referred to in the equations.',
    href: '/reference/agent-blocks#state_spec',
  },
  // The choices of a state's grid or set-up. The first sentences of
  // specDoubleExp, specGrid, specRouwenhorst and specManual are Vasudeva's
  // notes of 2026-11-27 and 11-28, moved here from under the fields
  // (2026-12-03); specProcessFn is a draft (REVIEW.md §40), after the ruling
  // of 2026-12-03 on what a function under `process:` returns.
  specDoubleExp: {
    question: 'What is a double-exponential grid?',
    text: 'An exponentially spaced grid, with more points near the borrowing constraint. This is the usual grid for assets. Each field takes a number, or an expression in parameters.',
    href: '/reference/agent-blocks#state_spec',
  },
  specGrid: {
    question: 'How is a grid written?',
    text: 'Enter the grid as a Julia array, for example [0.0, 0.5, 1.0], or as a call to a function in the function file that returns the array, for example my_grid(n = 200, a_max = 100.0).',
    href: '/reference/agent-blocks#state_spec',
  },
  specRouwenhorst: {
    question: 'What is the Rouwenhorst discretization?',
    text: 'The method of Rouwenhorst (1995), which approximates a continuous AR(1) process by a finite Markov chain. Each field takes a number, or an expression in parameters.',
    href: '/reference/agent-blocks#state_spec',
  },
  specProcessFn: {
    question: 'What does the function return?',
    text: 'A function in the function file returns the whole state as a named tuple: (grid = ..., transition = ...), and equilibrium_distribution as well when the transition is the identity matrix. The function is written as a call, for example my_tauchen(n = 7, ρ = 0.9). Helix calls it once, when it reads the model.',
    href: '/reference/agent-blocks#state_spec',
  },
  specManual: {
    question: 'How are a grid and a transition matrix written?',
    text: 'Enter the grid and the transition matrix as Julia arrays, for example [0.6, 1.0, 1.5] and [0.9 0.1; 0.1 0.9], or as calls to functions in the function file that return them. The rows of the matrix are this period, and the columns are the next period.',
    href: '/reference/agent-blocks#state_spec',
  },
  gridless: {
    question: 'What does no grid mean?',
    text: 'This is the typical choice for representative agents. If additional exogenous states are provided, (1) their transitions must be the identity matrix, and (2) the share of each state value must be given in the Equilibrium Distribution field.',
    href: '/reference/agent-blocks#gridless-agents',
  },
  guess: {
    question: 'What is a guess?',
    text: 'Helix searches for the steady-state values of the variables that are not fixed. A starting guess and bounds can be given for any of them. They are optional, but in larger models they help the search.',
    href: '/reference/steady-state',
  },
}
