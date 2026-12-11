// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// calls.ts — a function call as a field of the model file writes it
// (decision 13: a function is always called with its parentheses, and the
// arguments of a built-in function are written with their names).

export interface CallArg { name: string; value: string }   // name '' = positional
export interface Call { fn: string; args: CallArg[] }

const NAME = /^[\p{L}_][\p{L}\p{M}\p{N}_!]*$/u

/** The pieces of `text` between the commas that are not inside brackets. */
export function splitTop(text: string, sep = ','): string[] {
  const out: string[] = []
  let depth = 0, start = 0
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (c === '(' || c === '[' || c === '{') depth++
    else if (c === ')' || c === ']' || c === '}') depth--
    else if (c === sep && depth === 0) { out.push(text.slice(start, i)); start = i + 1 }
  }
  out.push(text.slice(start))
  return out.map(x => x.trim()).filter(x => x !== '')
}

/** `f(a = 1, b = x/2)` → { fn: 'f', args: [...] }; null for anything that is
    not one call with its parentheses (a bare name is not a call). */
export function parseCall(raw: string | undefined): Call | null {
  const v = (raw ?? '').trim()
  const open = v.indexOf('(')
  if (open <= 0 || !v.endsWith(')')) return null
  const fn = v.slice(0, open).trim()
  if (!NAME.test(fn)) return null
  // the closing parenthesis must close the opening one: `f(1) + g(2)` is not a call
  let depth = 0
  for (let i = open; i < v.length; i++) {
    if (v[i] === '(') depth++
    else if (v[i] === ')' && --depth === 0 && i !== v.length - 1) return null
  }
  if (depth !== 0) return null
  const inner = v.slice(open + 1, -1).replace(/^\s*;/, '')
  const args = splitTop(inner).map(a => {
    const m = /^([\p{L}_][\p{L}\p{M}\p{N}_]*)\s*=(?!=)\s*([\s\S]*)$/u.exec(a)
    return m ? { name: m[1], value: m[2].trim() } : { name: '', value: a }
  })
  return { fn, args }
}

/** The call text of a built-in function from its fields; an empty field is
    left out. */
export function writeCall(fn: string, fields: [string, string | undefined][]): string {
  const args = fields.filter(([, v]) => (v ?? '').trim() !== '').map(([k, v]) => `${k} = ${v!.trim()}`)
  return `${fn}(${args.join(', ')})`
}

/** The fields of a built-in function's call, by argument name. It throws, in
    the words of Helix's parser (HX-PARSE-DIM-FIELD), for a call the fields
    cannot hold: an argument without its name, a name the function does not
    take, a name given twice. */
export function builtinFields(call: Call, allowed: string[], owner: string): Record<string, string> {
  const list = allowed.map(a => `\`${a}\``).join(', ')
  if (call.args.some(a => !a.name)) {
    throw new Error(`${owner}: the arguments of \`${call.fn}\` are written with their names, as \`name = value\`. Its arguments are ${list}.`)
  }
  const unknown = call.args.map(a => a.name).filter(n => !allowed.includes(n))
  if (unknown.length) {
    throw new Error(`${owner}: \`${call.fn}\` does not take the argument(s) ${unknown.map(u => `\`${u}\``).join(', ')}. Its arguments are ${list}.`)
  }
  const out: Record<string, string> = {}
  for (const a of call.args) {
    if (a.name in out) throw new Error(`${owner}: the argument \`${a.name}\` of \`${call.fn}\` is given twice.`)
    out[a.name] = a.value
  }
  return out
}
