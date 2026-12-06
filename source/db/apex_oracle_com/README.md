# Install files (any APEX 26.2 workspace)

These files install the app and its database objects with only App Builder and SQL Workshop. You don't need SQLcl, PowerShell or Python. They work in a self-managed APEX workspace and in a hosted one such as apex.oracle.com. **The steps are in [source/README.md → Install](../../README.md#install).**

| File | What it installs |
|---|---|
| `f102.sql` | The APEX application, including the static files `bd-app.css`, `bd-app.js` and `bd-upload.js`. Import it in App Builder. |
| `1_tables.sql` | All tables, indexes, audit triggers and views. |
| `2_packages_part1.sql`, `2_packages_part2.sql` | All 18 `BD_*` packages: every spec, then every body. They're split in two because SQL Scripts rejects scripts over 500,000 bytes. |
| `3_config_and_data.sql` | The `BD_CONFIG` defaults, the versioned LLM prompts and the bundled CSV templates. It also points HTTPS at the APEX instance wallet and stores the imported app's ID, then recompiles and lists any errors. |

Every object is prefixed `BD_`, and the scripts can be run again safely.

**For maintainers:** don't edit these files by hand. They're generated from the versioned sources in `source/db/` and `source/apex/`:
- `source/scripts/build_cloud_install.py` rebuilds the SQL scripts.
- `apex export -applicationid 102` rebuilds `f102.sql`.
