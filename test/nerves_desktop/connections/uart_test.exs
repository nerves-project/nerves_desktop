defmodule NervesDesktop.Connections.UARTTest do
  use ExUnit.Case, async: false

  alias NervesDesktop.Connection
  alias NervesDesktop.Connections.UART
  alias NervesDesktop.MCP

  @moduletag capture_log: true

  # A serial port that does not exist: it cannot be opened directly, while the
  # MCP server takes it on and keeps retrying.
  @target "/dev/nerves-desktop-uart-test"
  @device %{type: :uart, target: @target}

  setup do
    on_exit(fn ->
      MCP.disconnect(@target)
      MCP.stop()
    end)

    Phoenix.PubSub.subscribe(NervesDesktop.PubSub, Connection.topic(@target))
    %{console: start_supervised!({UART, target: @target})}
  end

  defp worker, do: NervesMCP.Connection.whereis(MCP.server_id(), @target)
  defp worker_state, do: :sys.get_state(worker())

  defp attached_again?(_console, 0), do: false

  defp attached_again?(console, tries) do
    with pid when is_pid(pid) <- worker(),
         %{console: {^console, _ref}} <- :sys.get_state(pid) do
      true
    else
      _not_yet -> retry_attached(console, tries)
    end
  catch
    :exit, _gone -> retry_attached(console, tries)
  end

  defp retry_attached(console, tries) do
    receive do
    after
      50 -> attached_again?(console, tries - 1)
    end
  end

  test "fails to connect when nothing holds the port", %{console: console} do
    assert {:error, _reason} = UART.connect(console, @target, "root", nil)
  end

  test "goes through the MCP server when it holds the port", %{console: console} do
    {:ok, _link} = MCP.connect(@device)

    assert UART.connect(console, @target, "root", nil) == :ok
    assert {^console, _ref} = worker_state().console

    send(console, {:console_data, "iex(1)> "})
    assert_receive {:connection_output, @target, "iex(1)> "}
    assert UART.get_history(console) == "iex(1)> "
  end

  test "finds the server's connection again after it restarts", %{console: console} do
    {:ok, _link} = MCP.connect(@device)
    :ok = UART.connect(console, @target, "root", nil)

    worker = worker()
    ref = Process.monitor(worker)
    Process.exit(worker, :kill)
    assert_receive {:DOWN, ^ref, :process, ^worker, :killed}

    assert attached_again?(console, 50)
  end

  test "closes when the MCP server lets go and the port cannot be opened", context do
    %{console: console} = context
    {:ok, _link} = MCP.connect(@device)
    :ok = UART.connect(console, @target, "root", nil)
    ref = Process.monitor(console)

    MCP.disconnect(@target)

    assert_receive {:connection_closed, @target}
    assert_receive {:DOWN, ^ref, :process, ^console, :normal}
  end
end
