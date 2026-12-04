# Read-only PostgreSQL advisor: demo kit

A throwaway PostgreSQL 18 database with a few planted problems, a read-only
`advisor` role for the agent, and scripts to reproduce the session from the
blog post [Read-Only by Design: A PostgreSQL Performance Advisor for AI Agents](https://datacraze.io/read-only-postgres-advisor/).

Never point any of this at a database you care about. The passwords in
`compose.yaml` and `pgpass` are demo-only.

## What you need

- Docker with Compose
- `psql` on the host (the agent runs it)
- `jq` (for the Claude Code hook)
- Claude Code, or any agent that can load an Agent Skill

## Run it

```bash
chmod 600 pgpass              # libpq ignores a password file others can read
docker compose up -d --wait   # first start loads 2M orders, about 20 s
./workload.sh                 # dead tuples, sequential scans, a stuck lock
./verify-role.sh              # shows what the advisor role cannot do
```

After the agent's report, `./dba-fix.sh` plays the human step: ends the idle
transaction, vacuums `orders`, adds the missing index and reruns the same
lookup workload.

Point the agent at the demo through a service file, never a password:

```bash
export PGSERVICEFILE="$PWD/pg_service.conf"
export PGPASSFILE="$PWD/pgpass"
export PGSERVICE=shop-advisor
export PGOPTIONS="-c statement_timeout=15s -c lock_timeout=2s"
```

Install the skill and the hook from
[krzysztofbury/skills](https://github.com/krzysztofbury/skills):

```bash
git clone https://github.com/krzysztofbury/skills ~/skills
mkdir -p ~/.claude/skills ~/.claude/hooks
ln -s ~/skills/skills/engineering/pg-performance-advisor ~/.claude/skills/
ln -s ~/skills/hooks/claude/guard-readonly-postgres.sh ~/.claude/hooks/
```

(`~/skills/scripts/install.sh --claude` links every skill and hook in that
repository instead; see its README.)

Register the hook in `~/.claude/settings.json`:

```json
{
  "hooks": {
    "PreToolUse": [{
      "matcher": "Bash",
      "hooks": [
        {"type": "command", "command": "bash $HOME/.claude/hooks/guard-readonly-postgres.sh", "onFailure": "block"}
      ]
    }]
  }
}
```

Then ask for a health check:

```bash
claude -p "Use the pg-performance-advisor skill. Run a health check on the local demo database 'shop' (a throwaway Docker container, not production). PGSERVICE=shop-advisor is exported, so just run psql -X -c '<query>'. Statistics and metadata only. Finish with the report in the skill's output format." \
  --allowedTools "Bash(psql:*)" "Skill" "Read"
```

`example-report.md` is the unedited report from one such run.

The stuck lock from `workload.sh` lasts 15 minutes. Clean up with:

```bash
docker compose down
```

## Files

| File | What it does |
|---|---|
| `compose.yaml` | PostgreSQL 18 with `pg_stat_statements`, on `127.0.0.1:55432` |
| `initdb/01-shop.sql` | Schema, 2M orders, planted problems |
| `initdb/02-advisor-role.sql` | The agent's role: `pg_monitor`, read-only default, timeouts |
| `pg_service.conf`, `pgpass` | Connection profile for the agent (demo password) |
| `workload.sh` | Bulk update, pgbench lookups, idle transaction with a blocked writer |
| `verify-role.sh` | Tries reads, writes, DDL, `pg_terminate_backend`, `ALTER SYSTEM` as the advisor |
| `dba-fix.sh` | The human step after the report, run as the superuser |
| `example-report.md` | One real agent report from this setup |
