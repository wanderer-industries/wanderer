defmodule WandererAppWeb.MapsOrderTest do
  use ExUnit.Case, async: true

  alias Phoenix.LiveView.AsyncResult
  alias WandererAppWeb.MapsLive

  @maps Enum.map([{"beta", "Beta"}, {"gamma", "Gamma"}, {"alpha", "alpha"}], fn {slug, name} ->
          %{
            id: slug,
            slug: slug,
            name: name,
            owner_id: "owner",
            acls: [],
            description: "",
            characters_count: 0,
            scopes: [:wormholes]
          }
        end)

  for mode <- [:compact, :cards] do
    test "#{mode}: unvisited maps are alphabetical regardless of case" do
      assert order(unquote(mode), %{}) == ["alpha", "beta", "gamma"]
    end

    test "#{mode}: most recently visited map is first" do
      assert order(unquote(mode), %{"alpha" => 2000, "gamma" => 1000}) ==
               ["alpha", "gamma", "beta"]
    end

    test "#{mode}: an unvisited new map cannot displace the most recently opened map" do
      assert order(unquote(mode), %{"gamma" => 2000, "beta" => 1000}) ==
               ["gamma", "beta", "alpha"]
    end

    test "#{mode}: equal visit times use alphabetical order" do
      assert order(unquote(mode), %{"alpha" => 1000, "beta" => 1000, "gamma" => 1000}) ==
               ["alpha", "beta", "gamma"]
    end
  end

  test "client visit history only affects ordering and validates timestamps" do
    socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, map_visits: %{}}}

    assert {:noreply, socket} =
             MapsLive.handle_event(
               "set-map-recency",
               %{
                 "visits" => %{
                   "alpha" => 1000,
                   "unavailable" => 2000,
                   "beta" => "bad",
                   "gamma" => -1
                 }
               },
               socket
             )

    assert socket.assigns.map_visits == %{"alpha" => 1000, "unavailable" => 2000}
    assert order(:compact, socket.assigns.map_visits) == ["alpha", "beta", "gamma"]

    assert {:noreply, ^socket} =
             MapsLive.handle_event("set-map-recency", %{"visits" => []}, socket)
  end

  defp order(mode, visits) do
    assigns = %{
      __changed__: nil,
      map_view_mode: mode,
      map_visits: visits,
      maps: AsyncResult.ok(@maps),
      restrict_maps_creation?: false,
      is_connected?: false,
      live_action: :index,
      current_user: %{id: "user", characters: []}
    }

    html = assigns |> MapsLive.render() |> Phoenix.HTML.Safe.to_iodata() |> IO.iodata_to_binary()

    ~r/href="\/(alpha|beta|gamma)"/
    |> Regex.scan(html, capture: :all_but_first)
    |> List.flatten()
    |> Enum.uniq()
  end
end
