defmodule CliSubprocessCore.AgySchemaTest do
  use ExUnit.Case, async: true
  alias CliSubprocessCore.ProviderProfiles.Antigravity

  @schema %{"type" => "object"}
  test "only the terminal provider object satisfies the request" do
    state = Antigravity.init_parser_state(output_schema: @schema)
    frame = fn result -> Jason.encode!(%{event: "result", result: result}) end
    object = %{"answer" => 42}
    line = frame.(%{status: "SUCCESS", structured_output: object, response: "text"})

    assert {[%{kind: :result, payload: %{object: ^object}}], done} =
             Antigravity.decode_stdout(line, state)

    assert {[], _} = Antigravity.handle_exit(:normal, done)

    for result <- [
          %{status: "SUCCESS", response: "{}"},
          %{status: "ERROR", structured_output: object}
        ] do
      assert {[%{kind: :error}], _} = Antigravity.decode_stdout(frame.(result), state)
    end

    assert {[%{kind: :error}], _} = Antigravity.handle_exit(:normal, state)
    assert {:error, {:invalid_option, :output_schema}} = Antigravity.schema_args("bad")
  end
end
