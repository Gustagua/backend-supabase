# Procedencia de las skills de este repo

| Skill | Fuente oficial | Commit / versión al instalar | Licencia |
|---|---|---|---|
| `supabase` | [supabase/agent-skills](https://github.com/supabase/agent-skills) · `skills/supabase` | `c9be0e9` (2026-10-02), verificado el 2026-12-18 | MIT (Supabase) |
| `supabase-postgres-best-practices` | [supabase/agent-skills](https://github.com/supabase/agent-skills) · `skills/supabase-postgres-best-practices` | `c9be0e9` (2026-10-02), verificado el 2026-12-18 | MIT (Supabase) |

## Por qué estas y no otras

- `supabase`: uso correcto de Supabase (Auth, RLS, Edge Functions, CLI) para un backend que es 100 % Supabase.
- `supabase-postgres-best-practices`: índices, RLS y rendimiento en Postgres; el esquema tiene 7 schemas y más de 50 migraciones.
- El MCP oficial de Supabase ya está en `.mcp.json`.

## Cómo refrescarlas

```sh
git clone --depth 1 https://github.com/supabase/agent-skills /tmp/agent-skills
for s in supabase supabase-postgres-best-practices; do
  diff -rq /tmp/agent-skills/skills/$s .claude/skills/$s --exclude=LICENSE --exclude=CHANGELOG.md
done
# con diffs: rm -rf .claude/skills/<s> && cp -r /tmp/agent-skills/skills/<s> .claude/skills/<s> && cp /tmp/agent-skills/LICENSE .claude/skills/<s>/
```

`skills-lock.json` viene del monorepo (instalación con `npx skills`); sus hashes quedaron desactualizados tras esta actualización de contenido.
