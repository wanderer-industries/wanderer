defmodule WandererApp.Map.RuntimeWrites do
  @moduledoc "Tracks in-flight cache commits without serializing a map's writers."
  use GenServer

  @table :map_runtime_writes
  @drain_timeout :timer.seconds(10)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    {:ok, %{}}
  end

  def track_transition(map_id, pid, generation),
    do: GenServer.cast(__MODULE__, {:transition, map_id, pid, generation})

  @impl true
  def handle_cast({:transition, map_id, pid, generation}, state) do
    current = WandererApp.Map.Maintenance.status(map_id)

    if current.generation == generation and current.transition == pid do
      if previous = state[map_id], do: Process.demonitor(elem(previous, 0), [:flush])

      state =
        if is_pid(pid),
          do: Map.put(state, map_id, {Process.monitor(pid), pid, generation}),
          else: Map.delete(state, map_id)

      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Enum.find(state, fn {_id, {tracked_ref, _, _}} -> tracked_ref == ref end) do
      {map_id, {_, ^pid, generation}} ->
        WandererApp.Map.Maintenance.transition_down(map_id, pid, generation)
        {:noreply, Map.delete(state, map_id)}

      nil ->
        {:noreply, state}
    end
  end

  def run(map_id, allowed?, operation) do
    if allowed?.() do
      key = {map_id, self(), make_ref()}
      :ets.insert(@table, {key, true})

      try do
        # A transition between the first check and registration must reject this write.
        if allowed?.(), do: operation.(), else: {:error, :maintenance}
      after
        :ets.delete(@table, key)
      end
    else
      {:error, :maintenance}
    end
  end

  def drain(map_id, timeout \\ @drain_timeout) do
    drain_until(map_id, System.monotonic_time(:millisecond) + timeout)
  end

  defp drain_until(map_id, deadline) do
    alive? =
      :ets.match_object(@table, {{map_id, :_, :_}, :_})
      |> Enum.reduce(false, fn {{_id, pid, _ref} = key, _}, alive? ->
        if Process.alive?(pid) do
          true
        else
          :ets.delete(@table, key)
          alive?
        end
      end)

    cond do
      not alive? ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        {:error, :runtime_busy}

      true ->
        Process.sleep(1)
        drain_until(map_id, deadline)
    end
  end
end
