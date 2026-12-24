defmodule WandererApp.Map.Operations.Transfer.Options do
  @moduledoc "Options shared by map transfer UI and API callers."

  @sections [
    {:include_system_metadata, "System names, labels, descriptions and status"},
    {:include_connections, "Connections"},
    {:include_signatures, "Signatures (including deleted records)"},
    {:include_comments, "System comments"},
    {:include_structures, "Structures"},
    {:include_hubs, "Route hubs"},
    {:include_map_settings, "Map configuration"},
    {:include_default_settings, "Default user settings"}
  ]
  @defaults Map.new(@sections, fn {key, _label} -> {key, true} end)
            |> Map.merge(%{system_visibility: "all", overwrite_existing: false})
  @visibility ["all", "visible", "invisible"]

  def sections, do: @sections
  def defaults, do: @defaults

  def normalize(opts) when is_list(opts), do: opts |> Map.new() |> normalize()

  def normalize(opts) when is_map(opts) do
    Map.new(@defaults, fn {key, default} ->
      value = Map.get(opts, key, Map.get(opts, Atom.to_string(key), default))

      value =
        case key do
          :system_visibility -> if value in @visibility, do: value, else: default
          _ -> value in [true, "true", "1", 1]
        end

      {key, value}
    end)
  end

  def matches_visibility?(_system, "all"), do: true

  def matches_visibility?(system, "visible"),
    do: Map.get(system, :visible, Map.get(system, "visible", true)) != false

  def matches_visibility?(system, "invisible"),
    do: Map.get(system, :visible, Map.get(system, "visible", true)) == false
end
