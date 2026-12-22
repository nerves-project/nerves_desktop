defmodule NervesDesktop.FakeTransport do
  @moduledoc """
  An MCP device link that always opens. A port named "answers" sends something
  back when written to, and any other stays silent.
  """

  @behaviour NervesMCP.Connection.Transport

  @impl true
  def open(config), do: {:ok, Keyword.fetch!(config, :port)}

  @impl true
  def write("answers", _data) do
    send(self(), {:fake_output, "login: "})
    :ok
  end

  def write(_port, _data), do: :ok

  @impl true
  def close(_port), do: :ok

  @impl true
  def handle_message(_port, {:fake_output, data}), do: {:data, data}
  def handle_message(_port, _message), do: :ignore

  @impl true
  def frame(text), do: text
end
