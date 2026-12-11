// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// store.ts — send a file the user chose to the server that solves the model
// (POST /api/store, web/backend/routes/store_route.jl). A browser hands the
// page a file's contents, never its location, so the file itself is sent; the
// server keeps it with the session and puts it beside the model when the model
// is solved. Local servers only: ours refuse it (403). Two kinds of file: a
// saved steady state (.helixss, for `use:`) and a function file (.jl).

// Resolves to the name the model file should give (`use:` or
// `function_file:`), or throws with the server's message.
export async function sendStore(file: File, sessionId: string): Promise<string> {
  const content = await new Promise<string>((ok, fail) => {
    const r = new FileReader()
    r.onload = () => ok(String(r.result).replace(/^data:[^,]*,/, ''))
    r.onerror = () => fail(new Error('The file could not be read.'))
    r.readAsDataURL(file)
  })
  const res = await fetch('/api/store', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Helix-Session': sessionId },
    body: JSON.stringify({ session_id: sessionId, name: file.name, content }),
  })
  const d = await res.json().catch(() => ({}))
  if (!res.ok) throw new Error(d.error ?? 'The file could not be sent.')
  return d.name as string
}
