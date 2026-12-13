defmodule WandererAppWeb.Nav do
  @moduledoc false

  import Phoenix.LiveView
  use Phoenix.Component

  alias WandererAppWeb.{
    AccessListsLive,
    CharacterProfileLive,
    CharactersPageLive,
    MapLive,
    MapsLive,
    CharactersLive,
    CharactersTrackingLive
  }

  def on_mount(_scope, _params, _session, socket) do
    show_admin =
      socket.assigns.current_user_role == :admin

    latest_post = WandererApp.Blog.recent_posts(1) |> List.first()
    ui_scale = extract_ui_scale(socket.assigns[:current_user])

    socket =
      if connected?(socket) do
        user_id =
          case socket.assigns[:current_user] do
            %{id: id} -> id
            _ -> nil
          end

        push_event(socket, "ui_scale_updated", %{ui_scale: ui_scale, user_id: user_id})
      else
        socket
      end

    {:cont,
     socket
     |> attach_hook(:active_tab, :handle_params, &set_active_tab/3)
     |> attach_hook(:ping, :handle_event, &handle_event/3)
     |> assign(
       rtt_class: rtt_class(),
       show_admin: show_admin,
       show_sidebar: true,
       ui_scale: ui_scale,
       map_subscriptions_enabled?: WandererApp.Env.map_subscriptions_enabled?(),
       legacy_characters_page_enabled?: WandererApp.Env.legacy_characters_page_enabled?(),
       app_version: WandererApp.Env.vsn(),
       latest_post: latest_post
     )}
  end

  defp handle_event("ping", %{"rtt" => rtt}, socket) do
    {:halt,
     socket
     |> rate_limited_ping_broadcast(socket.assigns.current_user, rtt)
     |> push_event("pong", %{})
     |> assign(:rtt_class, rtt_class(rtt))}
  end

  defp handle_event("toggle_sidebar", _, socket) do
    {:halt, socket |> assign(:show_sidebar, not socket.assigns.show_sidebar)}
  end

  defp handle_event("update_user_ui_scale", %{"ui_scale" => raw_scale}, socket) do
    scale = normalize_ui_scale(raw_scale)

    case socket.assigns[:current_user] do
      %WandererApp.Api.User{} = user ->
        case WandererApp.Api.User.update_ui_scale(user, %{ui_scale: scale}) do
          {:ok, updated_user} ->
            merged_user = %{user | ui_scale: updated_user.ui_scale}

            {:halt, %{ui_scale: updated_user.ui_scale},
             socket
             |> assign(:current_user, merged_user)
             |> assign(:ui_scale, updated_user.ui_scale)
             |> push_event("ui_scale_updated", %{
               ui_scale: updated_user.ui_scale,
               user_id: user.id
             })}

          {:error, _reason} ->
            current_scale = extract_ui_scale(user)
            {:halt, %{ui_scale: current_scale}, socket}
        end

      _ ->
        {:halt, %{ui_scale: 100}, socket}
    end
  end

  defp handle_event(_, _, socket), do: {:cont, socket}

  defp set_active_tab(_params, _url, socket) do
    active_tab =
      case {socket.view, socket.assigns.live_action} do
        {AccessListsLive, _} ->
          :access_lists

        {MapLive, _} ->
          :map

        {MapsLive, _} ->
          :maps

        {MapAuditLive, _} ->
          :maps

        {CharactersLive, _} ->
          :characters

        {CharactersPageLive, _} ->
          :characters

        {CharacterProfileLive, _} ->
          :characters

        {CharactersTrackingLive, _} ->
          :characters_tracking

        {_, _} ->
          nil
      end

    {:cont, socket |> assign(active_tab: active_tab)}
  end

  defp rate_limited_ping_broadcast(socket, %{} = _user, rtt) when is_integer(rtt) do
    now = System.system_time(:millisecond)
    last_ping_at = socket.assigns[:last_ping_at]

    if is_nil(last_ping_at) || now - last_ping_at > 1000 do
      socket |> assign(:last_ping_at, now)
    else
      socket
    end
  end

  defp rate_limited_ping_broadcast(socket, _user, _rtt), do: socket

  defp rtt_class(rtt \\ 0)

  defp rtt_class(rtt) when is_integer(rtt) do
    cond do
      rtt < 100 -> ""
      rtt < 200 -> "text-yellow-500"
      true -> "text-red-500"
    end
  end

  defp rtt_class(_), do: ""

  defp extract_ui_scale(%{ui_scale: scale}) when is_integer(scale), do: normalize_ui_scale(scale)
  defp extract_ui_scale(_), do: 100

  defp normalize_ui_scale(value) when is_integer(value), do: value |> max(50) |> min(200)

  defp normalize_ui_scale(value) when is_float(value),
    do: value |> round() |> normalize_ui_scale()

  defp normalize_ui_scale(value) when is_binary(value) do
    case Float.parse(value) do
      {num, _} -> normalize_ui_scale(num)
      :error -> 100
    end
  end

  defp normalize_ui_scale(_), do: 100
end
