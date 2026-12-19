defmodule NervesDesktop.DeviceScanner do
  use GenServer
  require Logger

  alias NervesDesktop.Device
  alias NervesDesktop.Sightings
  alias NervesDesktop.StaticDevices
  alias NervesDesktop.Tray

  @topic "discovery"
  @scan_interval :timer.seconds(10)

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def scan_now do
    GenServer.cast(__MODULE__, :scan)
  end

  def get_devices do
    GenServer.call(__MODULE__, :get_devices)
  end

  @doc """
  Applies a change to the static devices without waiting for the next scan.
  """
  def refresh do
    GenServer.call(__MODULE__, :refresh)
  end

  @impl true
  def init(_opts) do
    state = %{
      devices: with_static([]),
      discovered: [],
      sightings: Sightings.new(),
      scanning: false,
      timer: nil
    }

    {:ok, schedule_scan(state, 0)}
  end

  @impl true
  def handle_call(:get_devices, _from, state) do
    {:reply, state.devices, state}
  end

  @impl true
  def handle_call(:refresh, _from, state) do
    {:reply, :ok, publish(state, state.discovered)}
  end

  @impl true
  def handle_cast(:scan, state) do
    {:noreply, perform_scan(state)}
  end

  @impl true
  def handle_info(:scan, state) do
    {:noreply, perform_scan(state)}
  end

  @impl true
  def handle_info({ref, devices}, state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])

    {devices, sightings} = Sightings.stamp(state.sightings, devices)

    state =
      publish(%{state | sightings: sightings, scanning: false}, Sightings.newest_first(devices))

    {:noreply, schedule_scan(state)}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, _pid, reason}, state) do
    Logger.error("Discovery scan failed: #{inspect(reason)}")
    {:noreply, %{state | scanning: false} |> schedule_scan()}
  end

  defp perform_scan(state) do
    if state.timer, do: Process.cancel_timer(state.timer)

    if state.scanning do
      # If already scanning, ensure a new one is scheduled after this one finishes
      %{state | timer: nil}
    else
      start_scan(state)
    end
  end

  defp start_scan(state) do
    Task.Supervisor.async_nolink(NervesDesktop.TaskSupervisor, fn ->
      network_devices = NervesDiscovery.discover(filter: nil) |> Enum.map(&Device.from_network/1)
      uart_devices = Circuits.UART.enumerate() |> Device.from_uart()

      Device.nerves_first(network_devices ++ uart_devices)
    end)

    %{state | scanning: true, timer: nil}
  end

  defp schedule_scan(state, ms \\ @scan_interval) do
    if state.timer, do: Process.cancel_timer(state.timer)
    timer = Process.send_after(self(), :scan, ms)
    %{state | timer: timer}
  end

  defp publish(state, discovered) do
    devices = with_static(discovered)
    Tray.update(devices)
    broadcast_devices(devices)

    %{state | devices: devices, discovered: discovered}
  end

  defp with_static(discovered), do: StaticDevices.merge(discovered, StaticDevices.list())

  defp broadcast_devices(devices) do
    Phoenix.PubSub.broadcast(NervesDesktop.PubSub, @topic, {:devices_updated, devices})
  end
end
