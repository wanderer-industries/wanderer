defmodule WandererAppWeb.MapCoreEventHandler do
  use WandererAppWeb, :live_component
  use Phoenix.Component
  require Logger

  alias WandererAppWeb.{MapEventHandler, MapCharactersEventHandler, MapSystemsEventHandler}

  def handle_server_event(:update_permissions, socket) do
    DebounceAndThrottle.Debounce.apply(
      Process,
      :send_after,
      [self(), :refresh_permissions, 100],
      "update_permissions_#{inspect(self())}",
      1000
    )

    socket
  end

  def handle_server_event(%{event: :acl_members_changed, payload: _payload}, socket) do
    # ACL members have changed - notify frontend to refresh tracking data
    # This ensures users see newly added characters as available for tracking
    socket
    |> MapEventHandler.push_map_event("refresh_tracking_data", %{})
  end

  def handle_server_event(
        %{event: :maintenance, payload: %{enabled: enabled}},
        socket
      ) do
    socket =
      socket
      |> assign(:maintenance_enabled?, enabled)
      |> MapEventHandler.push_map_event("maintenance", %{enabled: enabled})

    if enabled do
      socket
    else
      handle_server_event(%{event: :load_map}, socket)
    end
  end

  def handle_server_event(
        :refresh_permissions,
        %{assigns: %{current_user: current_user, map_slug: map_slug}} = socket
      ) do
    try do
      # Load acls with members first to avoid lateral join conflicts
      {:ok, %{id: map_id, user_permissions: user_permissions, owner_id: owner_id}} =
        WandererApp.MapRepo.get_by_slug_with_permissions(map_slug, current_user)

      user_permissions =
        WandererApp.Permissions.get_map_permissions(
          user_permissions,
          owner_id,
          current_user.characters |> Enum.map(& &1.id)
        )

      case user_permissions do
        %{view_system: false} ->
          socket
          |> Phoenix.LiveView.put_flash(:error, "Your access to the map have been revoked.")
          |> Phoenix.LiveView.push_navigate(to: ~p"/maps")

        %{track_character: track_character} ->
          {:ok, map_characters} =
            case WandererApp.MapCharacterSettingsRepo.get_tracked_by_map_filtered(
                   map_id,
                   current_user.characters |> Enum.map(& &1.id)
                 ) do
              {:ok, settings} ->
                {:ok,
                 settings
                 |> Enum.map(fn s -> s |> Ash.load!(:character) |> Map.get(:character) end)}

              _ ->
                {:ok, []}
            end

          case track_character do
            false ->
              :ok = WandererApp.Character.TrackingUtils.untrack(map_characters, map_id, self())

            _ ->
              :ok =
                WandererApp.Character.TrackingUtils.track(
                  map_characters,
                  map_id,
                  true,
                  self()
                )
          end

          socket
          |> assign(user_permissions: user_permissions)
          |> MapEventHandler.push_map_event(
            "user_permissions",
            user_permissions
          )
      end
    rescue
      error in Ash.Error.Invalid.MultipleResults ->
        Logger.error("Multiple maps found with slug '#{map_slug}' during refresh_permissions",
          slug: map_slug,
          error: inspect(error)
        )

        # Emit telemetry for monitoring
        :telemetry.execute(
          [:wanderer_app, :map, :duplicate_slug_detected],
          %{count: 1},
          %{slug: map_slug, operation: :refresh_permissions}
        )

        # Return socket unchanged - permissions won't refresh but won't crash
        socket

      error ->
        Logger.error("Error refreshing permissions for map slug '#{map_slug}'",
          slug: map_slug,
          error: inspect(error)
        )

        socket
    end
  end

  def handle_server_event(
        %{
          event: :load_map
        },
        %{assigns: %{current_user: current_user, map_slug: map_slug}} = socket
      ) do
    ErrorTracker.set_context(%{user_id: current_user.id})

    map_slug
    |> WandererApp.MapRepo.get_by_slug_with_permissions(current_user)
    |> case do
      {:ok, %{deleted: false} = map} ->
        socket |> init_map(map)

      _ ->
        socket
        |> put_flash(
          :error,
          "Something went wrong. Please try one more time or submit an issue."
        )
        |> push_navigate(to: ~p"/maps")
    end
  end

  def handle_server_event(
        %{event: :map_server_started},
        socket
      ),
      do: socket |> handle_map_server_started()

  def handle_server_event(%{event: :update_map, payload: map_diff}, socket),
    do:
      socket
      |> MapEventHandler.push_map_event(
        "map_updated",
        map_diff
      )

  def handle_server_event(
        %{event: "presence_diff"},
        socket
      ),
      do: socket

  def handle_server_event({"show_topup", _map_slug}, socket) do
    socket
    |> assign(show_topup: true)
  end

  def handle_server_event(
        {_event, {:flash, type, message}},
        socket
      ) do
    socket |> put_flash(type, message)
  end

  def handle_server_event(event, socket) do
    Logger.warning(fn -> "unhandled map core event: #{inspect(event)}" end)
    socket
  end

  def handle_ui_event(
        "ui_loaded",
        %{"version" => version},
        %{assigns: %{map_slug: map_slug, app_version: app_version} = assigns} = socket
      ) do
    is_version_valid? = to_string(version) == to_string(app_version)

    if is_version_valid? do
      map_id = Map.get(assigns, :map_id)

      case map_id do
        map_id when not is_nil(map_id) ->
          maybe_start_map(map_id)

        _ ->
          WandererApp.Cache.insert("map_#{map_slug}:ui_loaded", true)
      end
    else
    end

    socket = assign(socket, :is_version_valid?, is_version_valid?)

    socket =
      if is_version_valid? and WandererApp.Map.Maintenance.enabled?(assigns[:map_id]) do
        MapEventHandler.push_map_event(socket, "init", %{maintenance: %{enabled: true}})
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_ui_event(
        "live_select_change",
        %{"id" => id, "text" => text},
        socket
      )
      when id == "_system_id_live_select_component" do
    options =
      WandererApp.Api.MapSolarSystem.find_by_name!(%{name: text})
      |> Enum.take(100)
      |> Enum.map(&MapSystemsEventHandler.map_system/1)

    send_update(LiveSelect.Component, options: options, id: id)

    {:noreply, socket}
  end

  # Map contents transfers require administrative access to the shared map.
  def handle_ui_event(
        "export_map_data",
        params,
        %{assigns: %{map_id: map_id, user_permissions: %{admin_map: true}}} = socket
      ) do
    case WandererApp.Map.Operations.Transfer.export(
           map_id,
           WandererApp.Map.Operations.Transfer.Options.normalize(params["options"] || params)
         ) do
      {:ok, data} ->
        {:reply, %{data: data}, socket}

      {:error, error} ->
        Logger.error(fn -> "Failed to export map #{map_id}: #{inspect(error)}" end)

        {:reply, %{error: "Failed to export map data"}, socket}
    end
  end

  def handle_ui_event("export_map_data", _params, socket),
    do: {:reply, %{error: "You don't have permission to export map data"}, socket}

  def handle_ui_event("import_map_data", _params, socket),
    do: {:reply, %{error: "Upload map files through Map Settings using HTTP."}, socket}

  def handle_ui_event(
        "get_user_settings",
        _,
        %{
          assigns: %{
            map_user_settings: map_user_settings
          }
        } = socket
      ) do
    {:ok, user_settings} =
      map_user_settings
      |> WandererApp.MapUserSettingsRepo.to_form_data()

    {:reply, %{user_settings: user_settings}, socket}
  end

  def handle_ui_event(
        "update_user_settings",
        user_settings_form,
        %{assigns: %{map_id: map_id, current_user: current_user}} = socket
      ) do
    settings =
      user_settings_form
      |> Map.take([
        "select_on_spash",
        "link_signature_on_splash",
        "delete_connection_with_sigs",
        "bookmark_name_format",
        "bookmark_custom_mapping",
        "bookmark_wormholes_start_at_zero",
        "bookmark_auto_copy",
        "bookmark_auto_temp_name",
        "system_auto_tag",
        "system_custom_label_name",
        "bookmark_return_hole_ignore",
        "bookmark_return_hole_symbol"
      ])
      |> Jason.encode!()

    {:ok, user_settings} =
      WandererApp.MapUserSettingsRepo.create_or_update(map_id, current_user.id, settings)

    {:noreply, socket |> assign(map_user_settings: user_settings)}
  end

  def handle_ui_event(
        "log_map_error",
        %{"componentStack" => component_stack, "error" => error},
        socket
      ) do
    Logger.error(fn -> "map_ui_error: #{error}  \n#{component_stack} " end)

    {:noreply,
     socket
     |> put_flash(:error, "Something went wrong. Please try refresh page or submit an issue.")
     |> push_event("js-exec", %{
       to: "#map-loader",
       attr: "data-loading",
       timeout: 100
     })}
  end

  def handle_ui_event(
        "save_default_settings",
        %{"settings" => settings},
        %{
          assigns: %{
            map_id: map_id,
            current_user: current_user,
            user_permissions: user_permissions
          }
        } = socket
      ) do
    # Check if user is map admin
    if user_permissions.admin_map do
      case save_default_settings(map_id, settings, current_user) do
        {:ok, _default_settings} ->
          {:reply, %{success: true}, socket}

        {:error, reason} ->
          Logger.error("Failed to save default settings: #{inspect(reason)}")

          error_message =
            case reason do
              %Ash.Error.Invalid{} = error ->
                errors = Ash.Error.to_error_class(error)
                "Validation error: #{inspect(errors)}"

              :no_character ->
                "No character found for user"

              _ ->
                "Failed to save default settings: #{inspect(reason)}"
            end

          {:reply, %{success: false, error: error_message},
           socket |> put_flash(:error, error_message)}
      end
    else
      {:reply, %{success: false, error: "unauthorized"}, socket}
    end
  end

  def handle_ui_event(
        "get_default_settings",
        _,
        %{assigns: %{map_id: map_id}} = socket
      ) do
    case WandererApp.Api.MapDefaultSettings.get_by_map_id(%{map_id: map_id}) do
      {:ok, [default_settings | _]} ->
        {:reply, %{default_settings: default_settings.settings}, socket}

      _ ->
        {:reply, %{default_settings: nil}, socket}
    end
  end

  def handle_ui_event("noop", _, socket), do: {:noreply, socket}

  def handle_ui_event(
        _event,
        _body,
        %{assigns: %{has_tracked_characters?: false, can_track?: true}} =
          socket
      ) do
    Process.send_after(self(), %{event: :show_tracking}, 10)

    {:noreply,
     socket
     |> put_flash(
       :error,
       "You should enable tracking for at least one character!"
     )}
  end

  def handle_ui_event(
        _event,
        _body,
        %{assigns: %{main_character_id: main_character_id, can_track?: true}} =
          socket
      )
      when is_nil(main_character_id) do
    Process.send_after(self(), :no_main_character_set, 100)

    {:noreply, socket}
  end

  def handle_ui_event(
        "get_intel_source_maps",
        _params,
        %{
          assigns: %{
            current_user: current_user,
            map_id: map_id,
            user_permissions: %{manage_map: true}
          }
        } = socket
      ) do
    if WandererApp.Env.intel_sharing_enabled?() do
      case WandererApp.Maps.get_available_maps(current_user) do
        {:ok, maps} ->
          character_ids = Enum.map(current_user.characters, & &1.id)

          candidates =
            Enum.filter(maps, fn m -> m.id != map_id and not m.deleted end)

          loaded_candidates =
            case Ash.load(candidates, :user_permissions, actor: current_user) do
              {:ok, loaded} -> loaded
              _ -> candidates
            end

          eligible_maps =
            loaded_candidates
            |> Enum.filter(fn m ->
              m.owner_id in character_ids or
                has_manage_access?(m, character_ids)
            end)
            |> Enum.map(fn m -> %{id: m.id, name: m.name, slug: m.slug} end)

          {:reply, %{maps: eligible_maps}, socket}

        _error ->
          {:reply, %{maps: []}, socket}
      end
    else
      {:reply, %{maps: []}, socket}
    end
  end

  def handle_ui_event("get_intel_source_maps", _params, socket) do
    {:reply, %{maps: []}, socket}
  end

  def handle_ui_event(
        "set_intel_source_map",
        %{"intel_source_map_id" => source_map_id},
        %{
          assigns: %{
            map_id: map_id,
            user_permissions: %{manage_map: true}
          }
        } = socket
      ) do
    if WandererApp.Env.intel_sharing_enabled?() do
      source_map_id = if source_map_id in [nil, ""], do: nil, else: source_map_id
      current_user = socket.assigns[:current_user]

      with {:ok, source_map} <- fetch_source_map(source_map_id),
           :ok <- validate_no_circular_ref(map_id, source_map),
           :ok <- validate_no_chain(map_id, source_map),
           :ok <- validate_source_access(current_user, source_map),
           {:ok, map} <- WandererApp.MapRepo.get(map_id),
           {:ok, _updated_map} <-
             WandererApp.MapRepo.set_intel_source_map(map, source_map_id) do
        # Update the %WandererApp.Map{} held in the map-state cache. Caching the
        # Ash resource here instead would replace the struct that
        # Impl.update_subscription_settings/2, Impl.update_options/2 and
        # AclsImpl all pattern-match on.
        WandererApp.Map.Server.update_intel_source_map(map_id, source_map_id)

        # The previous source's inherited records are no longer reachable by any
        # sync (delete_inherited/3 scopes to the *current* source), so clear them
        # before syncing the new source in.
        previous_source_id = Map.get(map, :intel_source_map_id)

        if previous_source_id && previous_source_id != source_map_id do
          WandererApp.Map.IntelSync.clear_inherited_from(map_id, previous_source_id)
        end

        if source_map_id do
          Task.Supervisor.start_child(WandererApp.TaskSupervisor, fn ->
            WandererApp.Map.IntelSync.sync_all_visible_systems(map_id, source_map_id)
          end)
        end

        {:reply,
         %{
           success: true,
           intel_source_map_id: source_map_id
         }, socket}
      else
        {:error, :circular_reference} ->
          {:reply, %{success: false, error: "circular_reference"}, socket}

        {:error, :source_is_subscriber} ->
          {:reply, %{success: false, error: "source_is_subscriber"}, socket}

        {:error, :map_is_a_source} ->
          {:reply, %{success: false, error: "map_is_a_source"}, socket}

        {:error, :unauthorized_source} ->
          {:reply, %{success: false, error: "unauthorized_source"}, socket}

        {:error, reason} ->
          Logger.error("Failed to set intel source map: #{inspect(reason)}")
          {:reply, %{success: false, error: "update_failed"}, socket}
      end
    else
      {:reply, %{success: false, error: "feature_disabled"}, socket}
    end
  end

  # Without this clause a caller lacking manage_map falls through to the generic
  # handle_ui_event/3 catch-all, which returns {:noreply, socket} — the client's
  # outCommand promise never resolves and the dropdown sticks in its optimistic
  # state. Matches the fallbacks on get_intel_source_maps and sync_intel.
  def handle_ui_event("set_intel_source_map", _params, socket) do
    {:reply, %{success: false, error: "forbidden"}, socket}
  end

  def handle_ui_event(event, body, socket) do
    Logger.debug(fn -> "unhandled map ui event: #{inspect(event)} #{inspect(body)}" end)
    {:noreply, socket}
  end

  defp maybe_add_intel_source_info(options, map_id) do
    if WandererApp.Env.intel_sharing_enabled?() do
      source_id =
        case WandererApp.Map.get_map_state(map_id, false) do
          {:ok, %{map: %{intel_source_map_id: id}}} -> id
          _ -> nil
        end

      options
      |> Map.put("intel_source_map_id", source_id)
      # Which systems are actually intel-inherited. Read-only gating keys off
      # membership here rather than off `intel_source_map_id` alone, so systems
      # the source map has no data for stay editable on the subscriber map.
      |> Map.put(
        "intel_inherited_system_ids",
        WandererApp.Map.IntelSync.inherited_solar_system_ids(map_id, source_id)
      )
    else
      options
    end
  end

  defp fetch_source_map(nil), do: {:ok, nil}

  defp fetch_source_map(source_map_id) do
    case WandererApp.MapRepo.get(source_map_id) do
      {:ok, source_map} -> {:ok, source_map}
      _ -> {:error, :source_not_found}
    end
  end

  defp validate_no_circular_ref(_map_id, nil), do: :ok

  defp validate_no_circular_ref(map_id, %{id: source_id} = source_map) do
    if source_id == map_id do
      {:error, :circular_reference}
    else
      # Start walking from the source map's own intel_source_map_id
      # (we already have the source map struct, no need to re-fetch it)
      next_id = Map.get(source_map, :intel_source_map_id)
      walk_intel_chain(next_id, MapSet.new([map_id, source_id]))
    end
  end

  defp walk_intel_chain(nil, _visited), do: :ok

  defp walk_intel_chain(current_id, visited) do
    if MapSet.member?(visited, current_id) do
      {:error, :circular_reference}
    else
      case WandererApp.MapRepo.get(current_id) do
        {:ok, %{intel_source_map_id: next_id}} ->
          walk_intel_chain(next_id, MapSet.put(visited, current_id))

        _ ->
          :ok
      end
    end
  end

  # Chains (A -> B -> C) are refused in both directions. The six system intel
  # fields are copied verbatim into MapSystem columns with no provenance marker
  # (unlike comments and structures, which carry inherited_from_map_id), so a
  # chain would propagate A's intel into C even though C's admin was never
  # authorised against A. validate_source_access/2 only authorises the immediate
  # source, and walk_intel_chain/2 only rejects cycles, so neither closes this.
  defp validate_no_chain(_map_id, nil), do: :ok

  defp validate_no_chain(map_id, source_map) do
    cond do
      # Forward: the map we are subscribing to is itself a subscriber.
      not is_nil(Map.get(source_map, :intel_source_map_id)) ->
        {:error, :source_is_subscriber}

      # Reverse: this map is already somebody else's source, so subscribing it
      # now would retroactively form a chain behind them.
      map_has_subscribers?(map_id) ->
        {:error, :map_is_a_source}

      true ->
        :ok
    end
  end

  defp map_has_subscribers?(map_id) do
    case WandererApp.Api.Map.intel_subscribers_of(map_id) do
      {:ok, []} -> false
      {:ok, _subscribers} -> true
      # Fail closed: if we cannot prove there are no subscribers, refuse rather
      # than risk forming an unauthorised chain.
      _ -> true
    end
  end

  defp validate_source_access(_current_user, nil), do: :ok

  defp validate_source_access(current_user, source_map) do
    case WandererApp.Maps.get_user_role_for_map(source_map, current_user) do
      role when role in [:admin, :manager] -> :ok
      _ -> {:error, :unauthorized_source}
    end
  end

  defp has_manage_access?(map, character_ids) do
    user_permissions =
      case Map.get(map, :user_permissions) do
        perms when is_list(perms) -> perms
        _ -> []
      end

    permissions =
      WandererApp.Permissions.get_map_permissions(
        user_permissions,
        map.owner_id,
        character_ids
      )

    permissions.admin_map or permissions.manage_map
  end

  defp save_default_settings(map_id, settings, current_user) do
    # Find the character to use as actor
    actor =
      case current_user.characters do
        [character | _] -> character
        _ -> nil
      end

    if actor do
      case WandererApp.Api.MapDefaultSettings.get_by_map_id(%{map_id: map_id}) do
        {:ok, [existing | _]} ->
          WandererApp.Api.MapDefaultSettings.update(existing, %{settings: settings}, actor: actor)

        _error ->
          WandererApp.Api.MapDefaultSettings.create(%{map_id: map_id, settings: settings},
            actor: actor
          )
      end
    else
      Logger.error("No character found for user #{current_user.id}")
      {:error, :no_character}
    end
  end

  defp maybe_start_map(map_id) do
    if not WandererApp.Map.Maintenance.enabled?(map_id) do
      do_maybe_start_map(map_id)
    end
  end

  defp do_maybe_start_map(map_id) do
    {:ok, map_server_started} = WandererApp.Cache.lookup("map_#{map_id}:started", false)

    if map_server_started do
      Process.send_after(self(), %{event: :map_server_started}, 50)
    else
      WandererApp.Map.Manager.start_map(map_id)
    end
  end

  defp init_map(%{assigns: %{current_user: user}} = socket, %{id: map_id} = map) do
    if WandererApp.Map.Maintenance.enabled?(map_id) do
      permissions =
        WandererApp.Permissions.get_map_permissions(
          map.user_permissions,
          map.owner_id,
          Enum.map(user.characters, & &1.id)
        )

      if permissions.view_system do
        Phoenix.PubSub.subscribe(WandererApp.PubSub, map_id)

        socket
        |> assign(
          map_id: map_id,
          user_permissions: permissions,
          maintenance_enabled?: true,
          page_title: map.name
        )
        |> MapEventHandler.push_map_event("init", %{maintenance: %{enabled: true}})
        |> push_event("js-exec", %{to: "#map-loader", attr: "data-loaded"})
      else
        Process.send_after(self(), :no_permissions, 10)
        socket
      end
    else
      init_active_map(socket, map)
    end
  end

  defp init_active_map(
         %{assigns: %{current_user: current_user, map_slug: map_slug}} = socket,
         %{
           id: map_id,
           only_tracked_characters: only_tracked_characters,
           user_permissions: user_permissions,
           name: map_name,
           owner_id: owner_id
         } = map
       ) do
    with {:ok, init_data} <- setup_map_data(map, current_user, user_permissions, owner_id),
         :ok <- check_map_access(init_data, only_tracked_characters) do
      Phoenix.PubSub.subscribe(WandererApp.PubSub, map_id)
      {:ok, ui_loaded} = WandererApp.Cache.get_and_remove("map_#{map_slug}:ui_loaded", false)

      if ui_loaded do
        maybe_start_map(map_id)
      end

      socket
      |> assign(
        map_id: map_id,
        maintenance_enabled?: false,
        map_user_settings: init_data.map_user_settings,
        page_title: map_name,
        user_permissions: init_data.user_permissions,
        main_character_id: init_data.main_character_id,
        main_character_eve_id: init_data.main_character_eve_id,
        following_character_eve_id: init_data.following_character_eve_id,
        tracked_characters: init_data.tracked_characters,
        has_tracked_characters?: init_data.has_tracked_characters?,
        needs_tracking_setup: init_data.needs_tracking_setup,
        only_tracked_characters: only_tracked_characters
      )
    else
      {:error, :not_all_tracked} ->
        Process.send_after(self(), :not_all_characters_tracked, 10)
        socket

      _ ->
        Process.send_after(self(), :no_permissions, 10)
        socket
    end
  end

  defp setup_map_data(
         %{
           id: map_id,
           only_tracked_characters: only_tracked_characters
         } = map,
         %{
           id: current_user_id,
           characters: current_user_characters
         } = _current_user,
         user_permissions,
         owner_id
       ) do
    user_permissions =
      WandererApp.Permissions.get_map_permissions(
        user_permissions,
        owner_id,
        current_user_characters |> Enum.map(& &1.id)
      )

    with {:ok, map_user_settings} <- WandererApp.MapUserSettingsRepo.get(map_id, current_user_id) do
      {:ok, %{characters: available_map_characters}} =
        WandererApp.Maps.load_characters(map, current_user_id)

      tracked_data =
        get_tracked_data(
          available_map_characters,
          user_permissions,
          only_tracked_characters
        )

      {main_character_id, main_character_eve_id} =
        WandererApp.Character.TrackingUtils.get_main_character(
          map_user_settings,
          current_user_characters,
          available_map_characters
        )
        |> case do
          {:ok, main_character} when not is_nil(main_character) ->
            {main_character.id, main_character.eve_id}

          _ ->
            {nil, nil}
        end

      following_character_eve_id =
        case map_user_settings do
          nil -> nil
          %{following_character_eve_id: following_character_eve_id} -> following_character_eve_id
        end

      {:ok,
       %{
         user_permissions: user_permissions,
         map_user_settings: map_user_settings,
         main_character_id: main_character_id,
         main_character_eve_id: main_character_eve_id,
         following_character_eve_id: following_character_eve_id,
         tracked_characters: tracked_data.tracked_characters,
         all_character_tracked?: tracked_data.all_tracked?,
         has_tracked_characters?: tracked_data.has_tracked_characters?,
         needs_tracking_setup: tracked_data.needs_tracking_setup,
         can_view?: user_permissions.view_system,
         can_track?: user_permissions.track_character
       }}
    end
  end

  defp get_tracked_data(
         available_map_characters,
         user_permissions,
         only_tracked_characters
       ) do
    tracked_characters =
      available_map_characters
      |> Enum.filter(fn char ->
        char.tracked
      end)

    all_tracked? =
      not Enum.empty?(available_map_characters) and
        Enum.count(available_map_characters) == Enum.count(tracked_characters)

    needs_tracking_setup =
      MapCharactersEventHandler.needs_tracking_setup?(
        only_tracked_characters,
        available_map_characters,
        user_permissions
      )

    %{
      tracked_characters: tracked_characters,
      all_tracked?: all_tracked?,
      needs_tracking_setup: needs_tracking_setup,
      has_tracked_characters?: tracked_characters |> Enum.empty?() |> Kernel.not()
    }
  end

  defp check_map_access(
         %{can_view?: true, can_track?: can_track?, all_character_tracked?: all_tracked?},
         only_tracked_characters
       ) do
    cond do
      only_tracked_characters and can_track? and all_tracked? -> :ok
      not only_tracked_characters -> :ok
      only_tracked_characters and can_track? -> {:error, :not_all_tracked}
      true -> {:error, :no_permissions}
    end
  end

  defp check_map_access(_, _), do: {:error, :no_permissions}

  defp handle_map_server_started(
         %{
           assigns: %{
             current_user: current_user,
             map_id: map_id,
             main_character_id: main_character_id,
             tracked_characters: tracked_characters,
             has_tracked_characters?: has_tracked_characters?,
             user_permissions:
               %{view_system: true, track_character: track_character} = user_permissions
           }
         } = socket
       ) do
    with {:ok, _} <- current_user |> WandererApp.Api.User.update_last_map(%{last_map_id: map_id}),
         {:ok, characters_limit} <- map_id |> WandererApp.Map.get_characters_limit(),
         {:ok, map_character_ids} <-
           WandererApp.Cache.lookup("map_#{map_id}:presence_character_ids", []) do
      events =
        case track_character && not has_tracked_characters? do
          true ->
            [:empty_tracked_characters]

          _ ->
            []
        end

      character_limit_reached? = map_character_ids |> Enum.count() >= characters_limit

      events =
        cond do
          # in case user has not tracked any character track his main character as viewer
          track_character && not has_tracked_characters? ->
            main_character = Enum.find(current_user.characters, &(&1.id == main_character_id))

            if main_character do
              events ++ [{:track_characters, [main_character], false}]
            else
              events
            end

          track_character && not character_limit_reached? ->
            events ++ [{:track_characters, tracked_characters, track_character}]

          track_character && character_limit_reached? ->
            events ++ [:map_character_limit]

          # in case user has view only permissions track his main character as viewer
          not track_character ->
            main_character = Enum.find(current_user.characters, &(&1.id == main_character_id))

            if main_character do
              events ++ [{:track_characters, [main_character], track_character}]
            else
              events
            end

          true ->
            events
        end

      # Load initial kill counts
      kills_data =
        case WandererApp.Map.get_map(map_id) do
          {:ok, %{systems: systems}} ->
            systems
            |> Enum.map(fn {solar_system_id, _system} ->
              kills_count =
                case WandererApp.Cache.get("zkb:kills:#{solar_system_id}") do
                  count when is_integer(count) and count >= 0 -> count
                  _ -> 0
                end

              %{solar_system_id: solar_system_id, kills: kills_count}
            end)

          _ ->
            nil
        end

      detailed_kills =
        case WandererApp.Map.is_subscription_active?(map_id) do
          {:ok, true} ->
            case WandererApp.Cache.get("map:#{map_id}:zkb:detailed_kills") do
              cached_kills when is_map(cached_kills) -> cached_kills
              _ -> %{}
            end

          _ ->
            %{}
        end

      expired_characters =
        tracked_characters |> Enum.filter(&(&1.access_token == nil)) |> Enum.map(& &1.eve_id)

      initial_data =
        %{
          kills: kills_data,
          detailed_kills: detailed_kills,
          present_characters:
            map_character_ids
            |> WandererApp.Character.get_character_eve_ids!(),
          user_characters: tracked_characters |> Enum.map(& &1.eve_id),
          expired_characters: expired_characters,
          system_static_infos: nil,
          wormholes: nil,
          effects: nil,
          classes: nil,
          reset: false
        }

      socket
      |> map_start(
        %{
          map_id: map_id,
          initial_data: initial_data,
          events: events
        },
        user_permissions
      )
    else
      error ->
        Logger.error(fn -> "map_start_error: #{error}" end)
        Process.send_after(self(), :no_access, 10)

        socket
    end
  end

  defp handle_map_server_started(socket) do
    Process.send_after(self(), :no_access, 10)
    socket
  end

  defp map_start(
         %{
           assigns: %{
             map_slug: map_slug,
             current_user: current_user,
             needs_tracking_setup: needs_tracking_setup,
             main_character_id: main_character_id,
             main_character_eve_id: main_character_eve_id,
             following_character_eve_id: following_character_eve_id
           }
         } = socket,
         %{
           map_id: map_id,
           initial_data: initial_data,
           events: events
         } = _started_data,
         user_permissions
       ) do
    socket =
      socket
      |> MapCharactersEventHandler.handle_tracking_events(map_id, events)

    {:ok, options} =
      map_id
      |> WandererApp.Map.get_options()

    options = maybe_add_intel_source_info(options, map_id)

    map_characters =
      map_id
      |> WandererApp.Map.list_characters()
      |> filter_map_characters(initial_data.user_characters, user_permissions, options)
      |> Enum.map(&MapCharactersEventHandler.map_ui_character/1)

    {:ok, is_subscription_active} = map_id |> WandererApp.Map.is_subscription_active?()

    map_data =
      map_id
      |> get_map_data(current_user.id, is_subscription_active)

    socket =
      socket
      |> assign(
        map_loaded?: true,
        is_subscription_active?: is_subscription_active
      )
      |> MapEventHandler.push_map_event(
        "init",
        initial_data
        |> Map.merge(map_data)
        |> Map.merge(%{
          map_slug: map_slug,
          maintenance: %{enabled: false},
          main_character_eve_id: main_character_eve_id,
          following_character_eve_id: following_character_eve_id,
          is_subscription_active: is_subscription_active,
          available_routes_by: WandererApp.RouteBuilderClient.available_routes_by(),
          system_custom_label_max_length: WandererApp.Env.system_custom_label_max_length(),
          user_permissions: user_permissions,
          characters: map_characters,
          options: options,
          client_env: WandererApp.Env.to_client_env(),
          classes: WandererApp.CachedInfo.get_wormhole_classes!(),
          wormholes: WandererApp.CachedInfo.get_wormhole_types!(),
          effects: WandererApp.CachedInfo.get_effects!(),
          reset: true
        })
      )
      |> push_event("js-exec", %{
        to: "#map-loader",
        attr: "data-loaded"
      })

    if is_nil(main_character_id) do
      Process.send_after(self(), :no_main_character_set, 100)
    end

    Process.send_after(self(), %{event: :load_map_pings}, 200)

    if needs_tracking_setup do
      Process.send_after(self(), %{event: :show_tracking}, 10)

      socket
    else
      socket
    end
  end

  defp get_map_data(map_id, current_user_id, is_subscription_active) do
    {:ok, hubs} = map_id |> WandererApp.Map.list_hubs()
    {:ok, hubs_limit} = map_id |> WandererApp.Map.get_hubs_limit()
    {:ok, connections} = map_id |> WandererApp.Map.list_connections()
    {:ok, systems} = map_id |> WandererApp.Map.list_systems()

    {:ok, user_hubs} =
      if is_subscription_active do
        WandererApp.MapUserSettingsRepo.get_hubs(map_id, current_user_id)
      else
        {:ok, []}
      end

    system_static_infos =
      systems
      |> Enum.map(&WandererApp.CachedInfo.get_system_static_info!(&1.solar_system_id))

    %{
      systems:
        systems
        |> Enum.map(fn system -> MapEventHandler.map_ui_system(system, false) end),
      system_static_infos:
        system_static_infos |> Enum.map(&MapEventHandler.map_ui_system_static_info/1),
      hubs: hubs,
      hubs_limit: hubs_limit,
      user_hubs: user_hubs,
      connections: connections |> Enum.map(&MapEventHandler.map_ui_connection/1)
    }
  end

  defp filter_map_characters(
         characters,
         user_character_eve_ids,
         %{
           manage_map: manage_map_permission
         } = _user_permissions,
         options
       ) do
    restrict_offline_showing =
      options |> Map.get("restrict_offline_showing", "false") |> String.to_existing_atom()

    show_offline? = not restrict_offline_showing or manage_map_permission

    characters
    |> Enum.filter(fn character ->
      show_offline? || character.online ||
        user_character_eve_ids |> Enum.member?(character.eve_id)
    end)
  end
end
