# Map maintenance: implementation and review points

## Contract

- State lives in the supervised `:map_maintenance_cache` (RAM), with no schema changes.
- `Common → Maintenance mode` requires map administrator access. Maps remain listed with a Maintenance badge.
- Enabling pauses one map, unloads its graph/state/spatial index and temporary map cache entries, and disconnects its tracking consumer. Other maps keep running.
- Clients receive `map_event` with `type: "maintenance", body: {enabled: true}`. A paused map's `init` contains only `{maintenance: {enabled: true}}`.
- The mapper unmounts its providers/widgets/toasts and discards pending events. Ordinary commands and updates are blocked.
- Only the owning import process may write map data while paused. Import runs in one transaction; a failure rolls back. Imports from settings leave maintenance enabled after either success or failure.
- API import requires maintenance to be explicitly enabled and leaves it enabled after success or failure. It never changes maintenance automatically. The status, enable, disable and import endpoints remain available during maintenance; ordinary map API requests return 503. API-key authentication and subscription checks still apply.
- Disable is refused during import. Otherwise the existing MapPool loader rebuilds the map from DB, then publishes maintenance false and a fresh full init. A failed load leaves the map paused.
- Restarting the application clears maintenance status. An interrupted import's transaction rolls back.

## Explicit API workflow

All routes use `/api/maps/{map_identifier}` and the existing map API Bearer key. The identifier can be a map ID or slug. The three maintenance operations and their status schema are included in the existing OpenAPI documentation. `POST /import` also documents the explicit maintenance workflow, raw/wrapped export formats, transfer options, imported record counts and the HTTP 409 `maintenance_required` response.

| Method and path | Behavior |
| --- | --- |
| `GET /maintenance` | Returns `data: {enabled, busy, phase}` without starting the map. No process IDs or internal generation tokens are exposed. |
| `PUT /maintenance` | Enables maintenance and unloads runtime data. Repeating it on an already paused map is a no-op. |
| `POST /import` | Imports transactionally only while maintenance is enabled. Leaves maintenance enabled so the caller can inspect errors or run another import. |
| `DELETE /maintenance` | Reloads the map from DB and returns 200 only after maintenance is off. Repeating it on an active map is a no-op. |

Import on an active map returns HTTP 409 with `code: "maintenance_required"` and `error: "Enable maintenance mode before importing map data."`. Conflicting toggles/imports return 409. Failed transitions return 503; a reload that has not completed within the two-minute wait returns 503 with `code: "maintenance_reload_timeout"`. A timed-out loader may still finish, so the caller should check `GET /maintenance` before retrying. No successful response is sent merely because initialization was queued.

Example status response:

```json
{"data":{"enabled":true,"busy":false,"phase":"paused"}}
```

The control endpoints use the owner/map already resolved by API-key authentication. They do not invoke main-character/tracking resolution, which can write defaults and is inappropriate while paused. The import endpoint resolves its author from the same authenticated owner.

## Atomic boundary and late work

`lib/wanderer_app/map/maintenance.ex` contains the shared guards:

| Function | Purpose |
| --- | --- |
| `enable/1` | Takes the map's exclusive PostgreSQL transaction advisory lock before publishing enabled. Increments an in-memory generation. |
| `database_write/2` | Holds the corresponding shared advisory lock across a protected Ash action; rejects paused maps or obsolete task generations. |
| `runtime_write/2`, `cache_many_write/2` | Register cache commits in the local `RuntimeWrites` ETS table and recheck state/generation before committing. Active writers are not serialized. Bulk writes retain permitted entries. |
| `capture/2`, `with_operation/2`, task helpers | Capture the map generation before asynchronous work; old work remains invalid after maintenance is disabled. |
| `with_import/2` | Claims the import slot for one PID. Only this process may write the paused map's DB records. Dead owners do not permanently lock the slot. |
| `with_runtime/2` | Internal exception for unloading and loading; never used to hot-refresh an import. |
| `unload/1` | Stops this map in its shared pool, unregisters its tracker consumer, removes queued untracking, clears runtime and external backfill/config caches, and closes SSE clients. |

The SQL locks close the gap between checking a flag and committing SQL. An already executing transaction completes **before** maintenance is enabled; subsequent writes are rejected. Tasks are not otherwise awaited or replayed. A transaction wrapping several protected actions keeps its shared lock until the outer transaction ends.

After publishing the pause, `RuntimeWrites.drain/2` waits only for cache commits that already passed their check. New writes are rejected. Unloading then clears any result of those earlier commits. Dead writers' registrations are removed during draining; a live writer that does not finish produces a recoverable `runtime_busy` error after 10 seconds. The global lock remains only for infrequent lifecycle/import ownership mutations, never for individual cache writes.

Transitions record their owner PID. `RuntimeWrites` monitors this PID; its death invalidates the generation and broadcasts a status refresh so open settings regain an enabled toggle. Retrying enable completes unloading, and retrying disable starts a fresh generation. Restart ownership is handed to the actual MapPool process before the initiating request returns. Startup exits are caught, and late loaders cannot complete or cancel a newer transition.

## Every added backend guard location

### Database writes

`lib/wanderer_app/api/changes/require_map_available.ex` attaches an `around_transaction` guard for create/update/destroy. It also covers trusted internal calls that bypass Ash authorization.
Primary-key-only bulk records resolve their owning map from DB, so missing selected fields cannot skip the guard.

The resource-level change is installed in:

| File under `lib/wanderer_app/api/` | Map identity |
| --- | --- |
| `map.ex` | Record `id` |
| `map_system.ex` | `map_id` |
| `map_connection.ex` | `map_id`; destroy allows the guarded non-atomic Ash execution path |
| `map_system_signature.ex` | Parent MapSystem's `map_id`, resolved through `system_id` |
| `map_system_comment.ex` | Parent MapSystem's `map_id` |
| `map_system_structure.ex` | Parent MapSystem's `map_id` |
| `map_character_settings.ex` | `map_id` |
| `map_chain_passages.ex` | `map_id` |
| `map_ping.ex` | `map_id` |
| `map_state.ex` | `map_id` |
| `map_user_settings.ex` | `map_id` |
| `map_default_settings.ex` | `map_id` |
| `map_access_list.ex` | `map_id` |
| `map_invite.ex` | `map_id` |
| `map_webhook_subscription.ex` | `map_id` |
| `map_discord_notification.ex` | `map_id` |

`lib/wanderer_app/map/operations/transfer.ex`: `import/5` requires `with_import/2`; the previous cache refresh and `load_map` broadcast after import are removed. The map remains unloaded until maintenance is disabled.
Existing visible systems are no longer skipped by default: missing metadata, unset coordinates and unknown status are filled while populated values are preserved. Restoring a deleted (`visible: false`) system as visible instead takes the selected attributes and coordinates from the document, even without `overwrite_existing`; excluded sections and fields absent from the document remain unchanged. Explicit `overwrite_existing` still replaces selected values, including clearing them. Repeated imports remain idempotent.

### Graph, caches, and background work

| File | Guarded entry points |
| --- | --- |
| `lib/wanderer_app/map.ex` | `update_map/2`, `get_map_state/2` including auto-load/cache fill, `update_map_state/2` |
| `lib/wanderer_app/cache.ex` | Nebulex put/put_new/replace, bang variants, delete/take, expiry/touch, read-modify-write/counters, bulk puts |
| `lib/wanderer_app/map/runtime_writes.ex` | Local ETS registrations for in-flight cache commits, concurrent writers, dead-owner cleanup and bounded drain |
| `lib/wanderer_app/map/map_manager.ex` | Public start requests and queued `start_map_server/1` |
| `lib/wanderer_app/map/map_pool_dynamic_supervisor.ex` | `start_map/1`; only controlled resumption may start an enabled map |
| `lib/wanderer_app/map/map_pool.ex` | `do_initialize_map_server/1`; backup_state, cleanup_systems, cleanup_connections and cleanup_characters task streams |
| `lib/wanderer_app/map/server/map_server_impl.ex` | Timer callbacks (`with_current_timer_gen/3`), map broadcasts (`can_broadcast?/1`), completion of successful restart (`resumed/1`) |
| `lib/wanderer_app/map/server/map_server_settings_impl.ex` | Generation-scoped reload of settings from DB; delayed settings/options messages never restore their obsolete payload over imported values |
| `lib/wanderer_app/map/server/map_server_characters_impl.ex` | Invalidation/removal/addition tasks and permission/location update streams inherit generation |
| `lib/wanderer_app/map/server/map_server_acls_impl.ex` | Map ACL changes, ACL updates and deletion run in generation-scoped operations |
| `lib/wanderer_app/character/tracker_manager_impl.ex` | Reject paused-map tracking settings/consumer registration; queued untracking tasks inherit generation |
| `lib/wanderer_app/map/map_zkb_data_fetcher.ex` | Per-map kill update tasks inherit generation |
| `lib/wanderer_app/repositories/map_pings_repo.ex` | Expired/orphaned ping queries exclude paused maps |
| `lib/wanderer_app/map/map_manager.ex` | Ping deletion handles maintenance races without aborting cleanup for other maps |
| `lib/wanderer_app/map/map_garbage_collector.ex` | Signature/passage queries exclude paused maps; signature parent IDs are read directly because the primary system read is token-scoped. Bulk cleanup continues after individual write rejections. |

Recognized Nebulex namespaces: `map_<UUID>:…`, `map:<UUID>:…`, `map_characters-<UUID>`, `character:<id>:map:<UUID>:…`, `rtree:rtree_<UUID>:…`. `clear_runtime/1` uses the same parser. The two graph/state Cachex stores are cleared through the existing stop routine. The loader tolerates nullable saved activity/timer fields.

### HTTP API, LiveView and external delivery

| File | Check |
| --- | --- |
| `lib/wanderer_app_web/controllers/plugs/check_map_maintenance.ex` | Ordinary authenticated map requests return 503 (`map_maintenance`), including responses prepared before a transition; import and lifecycle routes retain authentication but bypass this availability response |
| `lib/wanderer_app_web/controllers/plugs/assign_map_owner.ex` | Import uses the actual owner already resolved by authentication; maintenance controls skip main-character resolution. Neither reads/creates tracking defaults while paused |
| `lib/wanderer_app_web/controllers/map_api_controller.ex` | API import uses the same `with_import/2` guard as UI import and returns 409 with an explicit maintenance requirement while active; never toggles maintenance |
| `lib/wanderer_app_web/controllers/map_maintenance_api_controller.ex` | GET returns public maintenance status; PUT pauses; DELETE waits for the DB reload or returns an explicit conflict/failure/timeout |
| `lib/wanderer_app_web/router.ex` | Plug follows authentication in `api_map`, `api_sse`, and `api_v1` pipelines |
| `lib/wanderer_app_web/live/map/map_event_handler.ex` | Reject normal UI commands/events; replace init with status-only body; suppress outgoing data; reject obsolete async task results and internal PubSub generations |
| `lib/wanderer_app_web/live/map/event_handlers/map_core_event_handler.ex` | Paused init checks access without setting up map data; skips start; maintenance off uses the normal load-map/full-init path |
| `lib/wanderer_app_web/live/map/event_handlers/map_routes_event_handler.ex` | Route tasks carry generation with their results |
| `lib/wanderer_app_web/live/map/event_handlers/map_activity_event_handler.ex` | Activity task carries generation with its result |
| `lib/wanderer_app_web/live/maps/maps_live.ex` | Toggle rechecks administrator access; starts imports as supervised background tasks; releases import ownership after task failure |
| `lib/wanderer_app_web/live/maps/components/map_settings/map_contents_transfer.ex` | Authoritative maintenance/busy checks on import confirmation, independently of disabled UI controls |
| `lib/wanderer_app/external_events.ex` | Suppress new external broadcasts from paused/obsolete operations |
| `lib/wanderer_app/external_events/event.ex` | Internal generation metadata; does not change serialized event JSON |
| `lib/wanderer_app/external_events/map_event_relay.ex` | Drop paused/obsolete events; guard ETS insertion; clear this map's backfill buffer |
| `lib/wanderer_app/external_events/webhook_dispatcher.ex` | Filter paused/obsolete events, guard config cache fill, generation-scope delivery tasks and retry entry points |
| `lib/wanderer_app/external_events/discord_dispatcher.ex` | Reject paused/obsolete queued events; guard config cache fill; unload invalidates config/stops its worker |
| `lib/wanderer_app/external_events/sse_stream_manager.ex` | Reject paused-map subscriptions/broadcasts; remove the map's active stream clients |
| `lib/wanderer_app_web/controllers/api/events_controller.ex` | Existing SSE stream receives a maintenance event and closes; a new request gets 503 through the plug |

## Deliberate scope

- This first version stores status on **one application node**. A multi-node deployment needs shared ephemeral ownership/state and cross-node unloading before this is safe to enable there. PostgreSQL locks alone do not replicate the RAM flag.
- Map identity, ACL definitions, user/account data and the DB are retained. Shared static EVE data, global character trackers used by other consumers, billing data, and delivery deduplication are not map graph caches and are retained.
- Export from administrator settings reads DB data and remains available. Normal map API reads are unavailable while paused.
- An HTTP webhook already sent before maintenance cannot be recalled. Its late map DB/cache updates are rejected. Maintenance does not promise cancellation of remote side effects.
- New map cache namespaces must be added to `map_id_for_key/1`; new map data resources must install the Ash change; new asynchronous map writers must inherit generation. Raw SQL writes do not pass through Ash automatically.

## Verification

- `test/wanderer_app/map/maintenance_test.exs`: unload, late writes, atomic DB boundary using separate DB connections, normal/paused deletion, bulk deletion/cache puts, import owner/busy/rollback, child records, API 503, minimal init, blocked startup, full DB reload, obsolete generations and external history.
- `test/wanderer_app_web/map_contents_transfer_permissions_test.exs`: administrator-only mode changes, import gating, persistent UI controls, background import completion.
- `test/integration/map/map_transfer_test.exs`: transfers now explicitly enter maintenance and resume through the production loader; round trips/filters/rollback and saved DB timer restoration.
- `assets/js/hooks/Mapper/maintenance.test.tsx`: init-first maintenance handling, discard queued updates, outgoing command gate, resume/full-init with provider remount.
- `test/wanderer_app/map/maintenance_review_test.exs`: dead transition owners, concurrent/killed writers, draining, obsolete loader completion, explicit HTTP import gating, conflict responses and failed startup recovery.
- `test/wanderer_app_web/controllers/map_maintenance_api_controller_test.exs`: status by ID/slug without startup, the explicit API lifecycle with a real imported system, idempotent toggles, rollback, busy conflicts, delayed/failed reload, API-key authentication, unknown maps and subscription checks.
- `test/wanderer_app/map/maintenance_cleanup_test.exs`: paused-map pings/signatures/passages survive cleanup while active-map records are removed.
- `test/unit/map/map_settings_update_test.exs`: uses a persisted map and verifies delayed event values cannot replace current DB settings.

Initial implementation validation: 179 selected ExUnit tests (including both JSON API authorization suites), 15 frontend tests, Vite production build, and headless Chrome checks of active/paused Common and locked/ready Import layouts. This is automated/component verification; the two-session smoke test below is a separate manual check.

PR #710 follow-up validation: the complete `mix test` run finished with 1,365 tests, zero failures, 66 excluded and 22 skipped. `mix format --check-formatted` passes for all Elixir/HEEX files changed by this follow-up. The repository-wide formatting check still reports pre-existing violations in unchanged files, including `test/wanderer_app_web/live/map_characters_live_test.exs` and `test/unit/map/map_context_helper_test.exs`. Restart the development application to start the new supervised `RuntimeWrites` process; hot recompilation alone does not add supervision children.

Explicit maintenance API revision validation: the complete `mix test` run finished with 1,374 tests, zero failures, 66 excluded and 22 skipped. The selected import/maintenance regression run passed 68 tests, and the API/OpenAPI run passed 14 tests. Formatting checks pass for every Elixir file changed by this revision.

Deleted-system restoration revision: the updated regression test failed against the old implementation because the saved name was retained instead of the changed document name. After the fix, the transfer and maintenance API suites pass 24 tests with zero failures. Coverage includes changed metadata/coordinates, clearing a selected field, repeated-import idempotency, and restoring visibility/position with metadata excluded. Formatting checks pass for the changed Elixir files.

Import OpenAPI follow-up validation: 15 OpenAPI and maintenance API tests pass with zero failures, including a check that the import operation exposes its maintenance steps, request formats and conflict response example. The PR description now explicitly calls out the import API workflow change for existing scripts.

### Cache microbenchmark for PR #710 follow-up

The same local script measured 10,000 writes per worker before and after removing `:global.trans` from the cache path:

| Workload | Before | After |
| --- | ---: | ---: |
| One worker, 10,000 guarded writes | 101.58 ms | 59.39 ms |
| Four workers on one map, 40,000 guarded writes total | 725.50 ms | 85.30 ms |
| Four workers, 40,000 unscoped writes total (reference) | 49.77 ms | 44.85 ms |

These are local throughput measurements, including scheduling, not production latency guarantees. Generation/flag checks and writer registrations remain; the improvement comes from avoiding global-server locking and same-map writer serialization.

Manual smoke test: open one map in two sessions; enable maintenance in its Common settings; both viewers show the placeholder and the Maps list shows the badge. Open a third session directly on that paused map; it must receive only status init. Import a file; try to disable during import. After import, keep maintenance on and verify no graph cache is recreated. Disable; all viewers must reload the imported DB state. Verify another map remains usable throughout.
