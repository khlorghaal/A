# A

Shared rules: `~/.codex/AGENTS.md`; skills: `~/cdx/skills/README.md`.
Queue: `docs/todo.txt`; project notes: `llm/`.

A is a small demo reduced from TI for attainability; A is the glyph of a ship.
Keep additions proportional to a coherent, finishable demo. TI supplies context;
`docs/todo.txt` governs work and deferrals. Scope: `docs/gameplay.txt`.
`src/a.nim` holds the game loop, `src/client.nim` the terminal UI,
`src/sync.nim` reconciliation; `src/p2p.nim` adapts blastd. Transport is external.
Keep compact data-oriented layout and aligned columns. Use shared visual
annealing guidance for important code. Use `make test` for project checks;
choose additional checks appropriate to affected behavior.

Docs use a human-readable topical tree; types and algorithms belong under
architecture. Keep generated builds, captures and uploaded references out of
Git. `llm/` contains historical material: compare claims against current source
and docs before acting. Authentication and identity work remain subject to
`docs/todo.txt` deferrals and user specification.
