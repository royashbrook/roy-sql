# roy-sql

My SQL house style, as an agent skill and a local SQL-like formatter with T-SQL awareness.
Lowercase keywords, leading commas, alias-first projections, expanded joins and CTEs.
Plain SQL, comments that explain why, no query redesign disguised as formatting.

The style is written for SQL Server. `[alias] = expression`, `top`, `outer apply` and the
session settings below are T-SQL and will not run on PostgreSQL or MySQL.
One rule is more than layout: the skill opens ad-hoc read queries with
`set transaction isolation level read uncommitted` and a low deadlock priority. That allows
dirty reads, so such a query can return uncommitted, missing or repeated rows. Leave the
guard out where that is not acceptable.
[The terms page](references/style-explained.md) says what it does and does not do.

- [See the style](references/worked-examples.md).
- [See actual formatter output](references/formatter-examples.md).
- [Read the terms in plain language](references/style-explained.md).
- [Read the full skill](SKILL.md).

## Use the skill

Place this repository's contents in a `roy-sql` directory inside your agent's skill
directory, or give an agent [SKILL.md](SKILL.md) and its linked references directly.
The instructions are agent-independent. They need no runtime or database connection.
Ask: "use roy-sql to format this query, preserving its identifiers and values."

## Run the formatter

Requires [PowerShell 7](https://learn.microsoft.com/en-us/powershell/scripting/install/installing-powershell).
From the repository directory:

```powershell
pwsh -NoProfile -File scripts/install-scriptdom.ps1
pwsh -NoProfile -File scripts/format-sql.ps1 -Path query.sql
pwsh -NoProfile -File scripts/format-sql.ps1 -Path query.sql -Strict
pwsh -NoProfile -File scripts/format-sql.ps1 -Path query.sql -Check
```

The first command downloads a hash-pinned Microsoft ScriptDOM dependency. The formatter
then runs locally, with no model, database, network call or input-file edit. Its implementation
is visible PowerShell and C# source; no separate .NET SDK is needed.

SQL goes to stdout. Diagnostics go to stderr. Omit `-Path` to pipe SQL on stdin.
Exit 0 means output produced, 1 means check-mode drift, 2 means strict refusal or an
operational failure. Save stdout to a different file, never the input path.
Input, from a file or a pipe, is read as UTF-8, or as UTF-16 when it starts with a byte
order mark. Malformed input in those encodings is refused with exit 2, never patched with
a replacement character. Other encodings are not detected: a code-page file is refused
only when its bytes are not valid UTF-8.

Recognized **T-SQL SELECTs** get structural formatting. Everything else (DML, DDL, procedures,
other dialects, incomplete SQL) gets a best-effort token layout with a warning, or unchanged
input if tokenization is unsafe. That layout only knows query clauses: it keeps every word in
order, but a procedure body or a run of statements is joined into long lines and loses its
indentation. `GO`, SQLCMD command and `#` comment lines keep their own line.
`-Strict` retains the original SELECT-focused refusal behavior and emits no partial SQL.
`-Check` only reports whether the formatter would change the text. It exits 0 on SQL it
could not read and returned unchanged; add `-Strict` if a check must fail on that.
Neither mode executes SQL or proves database validity. There is no dialect translation:
LIMIT stays LIMIT. Missing files/dependencies and write failures still report errors.
See [coverage, checks and limitations](references/formatter.md).

## License

[MIT](LICENSE). Microsoft ScriptDOM is a separate MIT-licensed dependency, downloaded
explicitly rather than bundled. Its notice is in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
