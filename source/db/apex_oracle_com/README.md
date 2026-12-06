# Install on apex.oracle.com (or any hosted APEX workspace)

A hosted workspace gives you App Builder and SQL Workshop, but not SQLcl or DBA rights, so `install.ps1` cannot run there. These files install the same app and database objects through the browser.

| File | What it installs |
|---|---|
| `f102.sql` | The APEX application (pages, static files `bd-app.css`, `bd-app.js`, `bd-upload.js`). |
| `1_tables.sql` | All tables, indexes, audit triggers and views (`source/db/01_ddl.sql`). |
| `2_packages_part1.sql`, `2_packages_part2.sql` | All 18 `BD_*` packages: every spec, then every body. Split in two because SQL Scripts rejects a script over 500,000 bytes. |
| `3_config_and_data.sql` | `BD_CONFIG` defaults, the versioned LLM prompts, the bundled CSV templates, then the settings for a hosted workspace, a recompile, and an error report. |

Every object is prefixed `BD_`. The scripts are re-runnable. They are generated from the same files `install.ps1` runs, so don't edit them. Rebuild them after any change to `source/db/`:

```powershell
python -I source/scripts/build_cloud_install.py
Remove-Item source/db/apex_oracle_com/f102.sql   # SQLcl writes f102_1.sql instead of overwriting
./source/scripts/sql.ps1 -Cmd "apex export -applicationid 102 -dir source/db/apex_oracle_com -skipexportdate"
```

## Steps

1. **Import the app.** In App Builder > Import, upload `f102.sql` and choose **Auto Assign New Application ID** (application IDs are shared across the whole apex.oracle.com instance, so 102 is taken). Install it into the workspace schema. Skip "Install Supporting Objects".
2. **Create the tables.** In SQL Workshop > SQL Scripts > Upload, upload `1_tables.sql` and run it.
3. **Create the packages.** Upload and run `2_packages_part1.sql`, then `2_packages_part2.sql`. The run log shows each package as created. Some bodies may show as invalid until step 4 recompiles the schema.
4. **Load configuration and data.** Upload `3_config_and_data.sql` and run it. This also:
   - sets `HTTP_WALLET_PATH` to `INSTANCE`, so HTTPS calls use the APEX instance wallet;
   - tries to store the new application ID in `BD_CONFIG.APP_ID`. If it can't, the app stores its own ID the first time a bill is uploaded or a batch is started;
   - recompiles the schema and lists any errors. The error list should be empty.
5. **Add the API key.** In Workspace Utilities > Web Credentials > Create:
   - Name: `BD_GEMINI`
   - Static ID: type `BD_GEMINI` exactly, in capitals with an underscore. APEX suggests `bd-gemini` from the name, and the app would not find that.
   - Authentication Type: HTTP Header
   - Credential Name: `x-goog-api-key`
   - Credential Secret: your Gemini API key
   - Valid for URLs: `https://generativelanguage.googleapis.com/`

   To use Claude instead, create `BD_ANTHROPIC` with header `x-api-key` and URL `https://api.anthropic.com/`, then run `begin bd_llm.set_provider('anthropic'); end;` in SQL Commands.
6. **Check it.** In SQL Commands, run `select bd_llm.ping from dual`. It should return `OK: ... answered (HTTP 200 ...)`. Optionally run `begin bd_test.run_all; end;` for the 114 offline unit tests.
7. **Open the app.** Run it from App Builder. The URL looks like `https://oracleapex.com/ords/r/<workspace>/utility-bill-decoder/home`. The app has no login.

## Differences from the local install

- **Not installed:** `00_admin_prereqs.sql` (the hosted instance manages network access) and `03_ords_module.sql` (the REST API used only by the command-line `generate.ps1`). In the hosted app, generate the CSVs from the **Batch to CSV** page.
- **Background jobs:** the Batch page runs bills in a `DBMS_SCHEDULER` job. If the workspace schema cannot create jobs, the page shows the error.
- **Hashes:** without `EXECUTE` on `DBMS_CRYPTO`, `bd_core.sha256` falls back to a chained SHA-256 over 1000-character chunks. It is still stable for prompt and template checks, but its values differ from the local install's.
- **Data:** bills processed locally are not copied. Upload bills again in the hosted app.
- **Public and no login:** anyone with the URL can upload bills and use your API key's quota. Remove the Web Credential secret when the judging is over.
