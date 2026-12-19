defmodule WandererAppWeb.Maps.MapSettings.ImportExportTab do
  use WandererAppWeb, :html

  attr :map_slug, :string, required: true
  attr :current_user, :any, required: true
  attr :operation, :atom, required: true, values: [:import, :export]

  def content(assigns) do
    ~H"""
    <div class="flex flex-col gap-6 pb-2">
      <.live_component
        module={WandererAppWeb.Maps.MapSettings.MapContentsTransfer}
        id={"map-contents-#{@operation}-#{@map_slug}"}
        map_slug={@map_slug}
        current_user={@current_user}
        operation={@operation}
      />
    </div>
    """
  end
end
