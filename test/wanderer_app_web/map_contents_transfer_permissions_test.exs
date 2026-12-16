defmodule WandererAppWeb.MapContentsTransferPermissionsTest do
  use WandererApp.DataCase, async: false

  alias WandererAppWeb.MapCoreEventHandler
  alias WandererAppWeb.Maps.MapSettings.MapContentsTransfer

  @document %{"version" => 1, "systems" => [], "connections" => [], "signatures" => []}

  setup do
    owner_user = insert(:user)
    owner = insert(:character, %{user_id: owner_user.id})
    map = insert(:map, %{owner_id: owner.id})
    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    acl = insert(:access_list, %{owner_id: owner.id})
    insert(:map_access_list, %{map_id: map.id, access_list_id: acl.id})

    member =
      insert(:access_list_member, %{
        access_list_id: acl.id,
        eve_character_id: character.eve_id,
        role: :admin
      })

    {:ok, user} = WandererApp.Api.User.by_id(user.id, load: :characters)
    {:ok, socket} = MapContentsTransfer.mount(%Phoenix.LiveView.Socket{})

    {:ok, socket} =
      MapContentsTransfer.update(
        %{id: "map-transfer-test", map_slug: map.slug, current_user: user},
        socket
      )

    %{socket: socket, member: member, map: map, user: user, character: character}
  end

  for role <- [:viewer, :member, :manager] do
    test "#{role} cannot transfer map contents through either entry point", context do
      role = unquote(role)
      {:ok, _} = WandererApp.Api.AccessListMember.update_role(context.member, %{role: role})

      for {event, params} <- [
            {"export-map", %{}},
            {"preview-import", %{"data" => @document}},
            {"confirm-import", %{}}
          ] do
        assert {:noreply, socket} =
                 MapContentsTransfer.handle_event(event, params, context.socket)

        assert socket.assigns.error == "Map administrator access is required."
        assert socket.assigns.pending_import == nil
        assert get_in(socket.private, [:live_temp, :push_events]) in [nil, []]
      end

      permissions =
        role |> WandererApp.Permissions.role_mask() |> WandererApp.Permissions.get_permissions()

      legacy_socket =
        Phoenix.Component.assign(%Phoenix.LiveView.Socket{}, %{
          map_id: context.map.id,
          current_user: context.user,
          has_tracked_characters?: true,
          main_character_id: context.character.id,
          user_permissions: permissions
        })

      assert {:reply, %{error: _}, ^legacy_socket} =
               MapCoreEventHandler.handle_ui_event("export_map_data", %{}, legacy_socket)

      assert {:reply, %{error: _}, ^legacy_socket} =
               MapCoreEventHandler.handle_ui_event(
                 "import_map_data",
                 %{"data" => @document},
                 legacy_socket
               )
    end
  end

  test "admin can export and preview a contents file", %{socket: socket} do
    assert {:noreply, exported} = MapContentsTransfer.handle_event("export-map", %{}, socket)
    assert exported.assigns.error == nil
    assert exported.private.live_temp[:push_events] != nil

    assert {:noreply, preview} =
             MapContentsTransfer.handle_event("preview-import", %{"data" => @document}, socket)

    assert preview.assigns.pending_import == @document
  end

  test "revoking admin access after preview blocks confirmation", %{
    socket: socket,
    member: member
  } do
    {:noreply, socket} =
      MapContentsTransfer.handle_event("preview-import", %{"data" => @document}, socket)

    {:ok, _} = WandererApp.Api.AccessListMember.update_role(member, %{role: :member})

    assert {:noreply, denied} = MapContentsTransfer.handle_event("confirm-import", %{}, socket)
    assert denied.assigns.error == "Map administrator access is required."
    assert denied.assigns.pending_import == nil
  end

  test "admin can confirm an import from settings without opening the mapper", %{socket: socket} do
    {:noreply, socket} =
      MapContentsTransfer.handle_event("preview-import", %{"data" => @document}, socket)

    assert {:noreply, imported} = MapContentsTransfer.handle_event("confirm-import", %{}, socket)
    assert imported.assigns.error == nil
    assert imported.assigns.pending_import == nil
    assert imported.assigns.message == "Added 0 systems, 0 connections and 0 signatures."
  end

  test "admin receives a validation error for a settings file", %{socket: socket} do
    assert {:noreply, result} =
             MapContentsTransfer.handle_event(
               "preview-import",
               %{"data" => %{"widgets" => []}},
               socket
             )

    assert result.assigns.pending_import == nil
    assert result.assigns.error == "Select a valid map contents export (version 1)."
  end
end
