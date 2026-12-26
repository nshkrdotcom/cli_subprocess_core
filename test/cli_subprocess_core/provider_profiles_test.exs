defmodule CliSubprocessCore.ProviderProfilesTest do
  use ExUnit.Case, async: true

  alias CliSubprocessCore.Command
  alias CliSubprocessCore.Payload
  alias CliSubprocessCore.ProviderProfile
  alias CliSubprocessCore.ProviderProfiles.{Amp, Antigravity, Claude, Codex, Grok}
  alias CliSubprocessCore.ProviderProfiles.Shared

  describe "build_invocation/1" do
    test "Claude builds the expected CLI invocation" do
      assert {:ok, %Command{} = command} =
               Claude.build_invocation(
                 command: "claude-bin",
                 prompt: "solve this",
                 cwd: "/tmp/claude",
                 env: %{"CLAUDE_ENV" => "1"},
                 model_payload: %{
                   provider: :claude,
                   requested_model: "haiku",
                   resolved_model: "llama3.2",
                   resolution_source: :explicit,
                   reasoning: nil,
                   reasoning_effort: nil,
                   normalized_reasoning_effort: nil,
                   model_family: "llama",
                   catalog_version: "2026-03-25",
                   visibility: :public,
                   provider_backend: :ollama,
                   model_source: :external,
                   env_overrides: %{
                     "ANTHROPIC_AUTH_TOKEN" => "ollama",
                     "ANTHROPIC_API_KEY" => "",
                     "ANTHROPIC_BASE_URL" => "http://127.0.0.1:11434"
                   },
                   settings_patch: %{},
                   backend_metadata: %{"external_model" => "llama3.2"},
                   errors: []
                 },
                 max_turns: 5,
                 append_system_prompt: "stay terse",
                 permission_mode: :accept_edits,
                 include_thinking: true,
                 resume: "session-123"
               )

      assert command.command == "claude-bin"

      assert command.args == [
               "--output-format",
               "stream-json",
               "--verbose",
               "--print",
               "--resume=session-123",
               "--model",
               "llama3.2",
               "--max-turns",
               "5",
               "--append-system-prompt",
               "stay terse",
               "--permission-mode",
               "acceptEdits",
               "--thinking",
               "solve this"
             ]

      assert command.cwd == "/tmp/claude"

      assert command.env == %{
               "CLAUDE_ENV" => "1",
               "ANTHROPIC_AUTH_TOKEN" => "ollama",
               "ANTHROPIC_API_KEY" => "",
               "ANTHROPIC_BASE_URL" => "http://127.0.0.1:11434"
             }
    end

    test "Claude builds the effort flag from the normalized model payload" do
      assert {:ok, %Command{} = command} =
               Claude.build_invocation(
                 command: "claude-bin",
                 prompt: "solve this",
                 model_payload: %{
                   provider: :claude,
                   requested_model: "opus",
                   resolved_model: "opus",
                   reasoning: "xhigh"
                 }
               )

      assert command.args == [
               "--output-format",
               "stream-json",
               "--verbose",
               "--print",
               "--model",
               "opus",
               "--effort",
               "xhigh",
               "--permission-mode",
               "default",
               "solve this"
             ]
    end

    test "Codex builds the expected CLI invocation" do
      schema = %{"type" => "object", "properties" => %{"answer" => %{"type" => "string"}}}

      # `codex exec` types --output-schema as a path, so an invocation carrying
      # a schema also carries the teardown that removes the file it wrote.
      assert {:ok, %Command{} = command, teardown} =
               Codex.build_invocation(
                 command: "codex-bin",
                 prompt: "review this diff",
                 cwd: "/tmp/codex",
                 model_payload: %{
                   provider: :codex,
                   requested_model: "gpt-5.3-codex",
                   resolved_model: "gpt-5.3-codex",
                   resolution_source: :explicit,
                   reasoning: "high",
                   reasoning_effort: 1.2,
                   normalized_reasoning_effort: 1.2,
                   model_family: "gpt-5",
                   catalog_version: "2026-03-25",
                   visibility: :public,
                   errors: []
                 },
                 output_schema: schema,
                 skip_git_repo_check: true,
                 permission_mode: :yolo
               )

      assert command.command == "codex-bin"

      schema_path = Enum.at(command.args, 8)
      assert Jason.decode!(File.read!(schema_path)) == schema

      assert command.args == [
               "exec",
               "--json",
               "--model",
               "gpt-5.3-codex",
               "--config",
               ~s(model_reasoning_effort="high"),
               "--skip-git-repo-check",
               "--output-schema",
               schema_path,
               "--dangerously-bypass-approvals-and-sandbox",
               "review this diff"
             ]

      assert command.cwd == "/tmp/codex"
      assert teardown.() == :ok
    end

    test "Codex resumes one exact session with fail-closed argv ordering" do
      prompt = "continue this; printf must-not-be-a-command"
      resume_target = "thread name with argv-safe spaces"

      assert {:ok, %Command{} = command} =
               Codex.build_invocation(
                 command: "codex-bin",
                 prompt: prompt,
                 resume: resume_target,
                 model_payload: %{
                   resolved_model: "gpt-5.3-codex",
                   reasoning: "high"
                 },
                 skip_git_repo_check: true,
                 permission_mode: :yolo
               )

      assert command.command == "codex-bin"

      assert command.args == [
               "exec",
               "resume",
               "--json",
               "--model",
               "gpt-5.3-codex",
               "--config",
               ~s(model_reasoning_effort="high"),
               "--skip-git-repo-check",
               "--dangerously-bypass-approvals-and-sandbox",
               resume_target,
               prompt
             ]

      assert Enum.at(command.args, -2) == resume_target
      assert List.last(command.args) == prompt
    end

    test "Codex rejects ambiguous or malformed resume targets" do
      for invalid <- ["", "  ", "--last", "line\nbreak", :last, 42] do
        assert {:error, {:invalid_option, :resume}} =
                 Codex.build_invocation(
                   command: "codex-bin",
                   prompt: "continue",
                   resume: invalid
                 )
      end

      assert {:error, {:invalid_option, :resume}} =
               Codex.build_invocation(
                 command: "codex-bin",
                 prompt: "continue",
                 resume: "thread-one",
                 resume: "thread-two"
               )
    end

    test "Codex invocation preserves materializer-owned clear_env flag" do
      assert {:ok, %Command{} = command} =
               Codex.build_invocation(
                 command: "codex-bin",
                 prompt: "review this diff",
                 cwd: "/workspace",
                 env: %{"CODEX_HOME" => "/materialized/codex-home"},
                 clear_env?: true,
                 model_payload: %{
                   provider: :codex,
                   requested_model: "gpt-5.3-codex",
                   resolved_model: "gpt-5.3-codex",
                   resolution_source: :explicit,
                   reasoning: "high",
                   reasoning_effort: nil,
                   normalized_reasoning_effort: nil,
                   model_family: "gpt-5",
                   catalog_version: nil,
                   visibility: :public,
                   errors: []
                 }
               )

      assert command.cwd == "/workspace"
      assert command.env == %{"CODEX_HOME" => "/materialized/codex-home"}
      assert command.clear_env? == true
    end

    test "Codex governed invocation uses only authority materialized launch fields" do
      assert {:ok, %Command{} = command} =
               Codex.build_invocation(
                 prompt: "review this diff",
                 governed_authority: [
                   authority_ref: "authority://cli/codex",
                   credential_lease_ref: "lease://codex/1",
                   connector_instance_ref: "connector-instance://codex/1",
                   connector_binding_ref: "connector-binding://codex/1",
                   provider_account_ref: "provider-account://codex/1",
                   native_auth_assertion_ref: "native-auth-assertion://codex/1",
                   target_ref: "target://local/1",
                   operation_policy_ref: "operation-policy://codex/1",
                   command: "/authority/bin/codex",
                   cwd: "/workspace",
                   env: %{
                     "CODEX_HOME" => "/authority/codex-home",
                     "CODEX_BASE_URL" => "https://authority.example/v1"
                   },
                   clear_env?: true,
                   config_root: "/authority/config",
                   auth_root: "/authority/auth",
                   base_url: "https://authority.example/v1"
                 ],
                 model_payload: %{
                   provider: :codex,
                   requested_model: "gpt-5.3-codex",
                   resolved_model: "gpt-5.3-codex",
                   resolution_source: :explicit,
                   errors: []
                 }
               )

      assert command.command == "/authority/bin/codex"
      assert command.cwd == "/workspace"

      assert command.env == %{
               "CODEX_HOME" => "/authority/codex-home",
               "CODEX_BASE_URL" => "https://authority.example/v1"
             }

      assert command.clear_env? == true
    end

    test "governed provider profile rejects caller env and cwd overrides" do
      authority = [
        authority_ref: "authority://cli/codex",
        credential_lease_ref: "lease://codex/1",
        connector_instance_ref: "connector-instance://codex/1",
        connector_binding_ref: "connector-binding://codex/1",
        provider_account_ref: "provider-account://codex/1",
        native_auth_assertion_ref: "native-auth-assertion://codex/1",
        target_ref: "target://local/1",
        operation_policy_ref: "operation-policy://codex/1",
        command: "/authority/bin/codex",
        cwd: "/workspace",
        env: %{"CODEX_HOME" => "/authority/codex-home"},
        clear_env?: true
      ]

      assert_raise ArgumentError,
                   "governed launch env must come from materialized authority",
                   fn ->
                     Codex.build_invocation(
                       prompt: "review",
                       governed_authority: authority,
                       env: %{"CODEX_HOME" => "/ambient"}
                     )
                   end

      assert_raise ArgumentError,
                   "governed launch cwd must come from materialized authority",
                   fn ->
                     Codex.build_invocation(
                       prompt: "review",
                       governed_authority: authority,
                       cwd: "/ambient"
                     )
                   end
    end

    test "Codex builds the expected CLI invocation for the Ollama OSS backend" do
      assert {:ok, %Command{} = command} =
               Codex.build_invocation(
                 command: "codex-bin",
                 prompt: "review this diff",
                 cwd: "/tmp/codex",
                 model_payload: %{
                   provider: :codex,
                   requested_model: "gpt-oss:20b",
                   resolved_model: "gpt-oss:20b",
                   resolution_source: :explicit,
                   reasoning: "high",
                   reasoning_effort: nil,
                   normalized_reasoning_effort: nil,
                   model_family: "gpt-oss",
                   catalog_version: nil,
                   visibility: :public,
                   provider_backend: :oss,
                   model_source: :external,
                   env_overrides: %{},
                   settings_patch: %{},
                   backend_metadata: %{
                     "provider_backend" => "oss",
                     "oss_provider" => "ollama"
                   },
                   errors: []
                 }
               )

      assert command.command == "codex-bin"

      assert command.args == [
               "exec",
               "--json",
               "--config",
               ~s(model_provider="ollama"),
               "--config",
               ~s(model="gpt-oss:20b"),
               "--config",
               ~s(model_reasoning_effort="high"),
               "review this diff"
             ]
    end

    test "Amp builds the expected CLI invocation" do
      mcp_config = %{"servers" => [%{"name" => "demo"}]}

      assert {:ok, %Command{} = command} =
               Amp.build_invocation(
                 command: "amp-bin",
                 prompt: "ship it",
                 cwd: "/tmp/amp",
                 model_payload: %{
                   provider: :amp,
                   requested_model: "amp-1",
                   resolved_model: "amp-1",
                   resolution_source: :explicit,
                   reasoning: nil,
                   reasoning_effort: nil,
                   normalized_reasoning_effort: nil,
                   model_family: "amp",
                   catalog_version: "2026-03-25",
                   visibility: :public,
                   errors: []
                 },
                 mode: "smart",
                 mcp_config: mcp_config,
                 include_thinking: true,
                 permission_mode: :dangerously_allow_all
               )

      assert command.command == "amp-bin"

      assert command.args == [
               "--execute",
               "ship it",
               "--stream-json-thinking",
               "--no-ide",
               "--no-notifications",
               "--mode",
               "smart",
               "--mcp-config",
               Jason.encode!(mcp_config),
               "--dangerously-allow-all"
             ]

      assert command.cwd == "/tmp/amp"
    end

    test "Grok treats leading dashes in a prompt as text" do
      assert {:ok, command} =
               Grok.build_invocation(command: "grok-bin", prompt: "--always-approve")

      assert Enum.take(command.args, -2) == ["--", "--always-approve"]
    end

    test "Grok builds the expected CLI invocation" do
      assert {:ok, %Command{} = command} =
               Grok.build_invocation(
                 command: "grok-bin",
                 prompt: "ship grok",
                 cwd: "/tmp/grok",
                 env: %{"XAI_API_KEY" => "redacted"},
                 model_payload: %{
                   provider: :grok,
                   requested_model: "gpt-5",
                   resolved_model: "gpt-5",
                   resolution_source: :explicit,
                   reasoning: "low",
                   errors: []
                 },
                 permission_mode: :bypass,
                 mode: :ask,
                 sandbox: :enabled,
                 approve_mcps: true,
                 worktree: "phase-1",
                 worktree_base: "main",
                 skip_worktree_setup: true,
                 plugin_dirs: ["/plugins/a", "/plugins/b"],
                 headers: [{"X-Trace", "trace-1"}],
                 resume: "chat-123",
                 output_schema: %{
                   "type" => "object",
                   "properties" => %{"answer" => %{"type" => "integer"}},
                   "required" => ["answer"]
                 },
                 max_turns: 2,
                 tools: ["read_file", "grep"],
                 disallowed_tools: ["web_search"],
                 allow: ["Bash(echo*)"],
                 deny: ["Bash(rm*)"]
               )

      assert command.command == "grok-bin"

      assert command.args == [
               "-p",
               "--output-format",
               "stream-json",
               "--include-partial-messages",
               "--model",
               "gpt-5",
               "--reasoning-effort",
               "low",
               "--cwd",
               "/tmp/grok",
               "--resume",
               "chat-123",
               "--mode",
               "ask",
               "--sandbox",
               "enabled",
               "--approve-mcps",
               "--worktree",
               "phase-1",
               "--worktree-ref",
               "main",
               "--skip-worktree-setup",
               "--plugin-dir",
               "/plugins/a",
               "--plugin-dir",
               "/plugins/b",
               "--header",
               "X-Trace: trace-1",
               "--json-schema",
               Jason.encode!(%{
                 "type" => "object",
                 "properties" => %{"answer" => %{"type" => "integer"}},
                 "required" => ["answer"]
               }),
               "--max-turns",
               "2",
               "--tools",
               "read_file,grep",
               "--disallowed-tools",
               "web_search",
               "--allow",
               "Bash(echo*)",
               "--deny",
               "Bash(rm*)",
               "--always-approve",
               "ship grok"
             ]

      assert command.cwd == "/tmp/grok"
      assert command.env == %{"XAI_API_KEY" => "redacted"}
      refute "--prompt" in command.args
    end

    test "Grok materializes :api_key as XAI_API_KEY and lets it win over env" do
      assert {:ok, %Command{} = command} =
               Grok.build_invocation(
                 command: "grok-bin",
                 prompt: "ship grok",
                 api_key: "from-option",
                 env: %{"XAI_API_KEY" => "from-env", "GROK_EXTRA" => "1"}
               )

      assert command.env == %{"XAI_API_KEY" => "from-option", "GROK_EXTRA" => "1"}
      refute "from-option" in command.args
    end

    test "Grok governed invocation uses only authority materialized launch fields" do
      assert {:ok, %Command{} = command} =
               Grok.build_invocation(
                 prompt: "review",
                 governed_authority: grok_authority(),
                 permission_mode: :bypass
               )

      assert command.command == "/authority/bin/grok"
      assert command.cwd == "/workspace/grok"
      assert command.env == %{"XAI_API_KEY" => "authority-key"}
      assert command.clear_env? == true

      assert command.args == [
               "-p",
               "--output-format",
               "stream-json",
               "--include-partial-messages",
               "--always-approve",
               "review"
             ]
    end

    test "Grok governed invocation rejects caller env and cwd overrides" do
      assert_raise ArgumentError,
                   "governed launch env must come from materialized authority",
                   fn ->
                     Grok.build_invocation(
                       prompt: "review",
                       governed_authority: grok_authority(),
                       env: %{"XAI_API_KEY" => "ambient"}
                     )
                   end

      assert_raise ArgumentError,
                   "governed launch cwd must come from materialized authority",
                   fn ->
                     Grok.build_invocation(
                       prompt: "review",
                       governed_authority: grok_authority(),
                       cwd: "/ambient"
                     )
                   end

      assert_raise ArgumentError,
                   "governed launch api_key must come from materialized authority",
                   fn ->
                     Grok.build_invocation(
                       prompt: "review",
                       governed_authority: grok_authority(),
                       api_key: "ambient-key"
                     )
                   end
    end

    test "does not use raw model or reasoning options when payload is absent" do
      assert {:ok, %Command{} = command} =
               Codex.build_invocation(
                 command: "codex-bin",
                 prompt: "review this diff",
                 model: "gpt-5.3-codex",
                 reasoning_effort: :high
               )

      refute "--model" in command.args
      refute "--config" in command.args
    end

    test "does not emit --model when payload model is absent" do
      assert {:ok, %Command{} = command} =
               Amp.build_invocation(
                 command: "amp-bin",
                 model_payload: %{
                   provider: :amp,
                   requested_model: nil,
                   resolved_model: nil,
                   resolution_source: :default,
                   reasoning: nil,
                   reasoning_effort: nil,
                   normalized_reasoning_effort: nil,
                   model_family: "amp",
                   catalog_version: "2026-03-25",
                   visibility: :public,
                   errors: []
                 },
                 prompt: "ship it",
                 cwd: "/tmp/amp"
               )

      assert command.args == [
               "--execute",
               "ship it",
               "--stream-json",
               "--no-ide",
               "--no-notifications"
             ]
    end
  end

  describe "shared option helpers" do
    test "drops placeholder values in maybe_add_pair/3" do
      assert Shared.maybe_add_pair([], "--color", "nil") == []
      assert Shared.maybe_add_pair([], "--color", nil) == []
      assert Shared.maybe_add_pair([], "--color", "null") == []
      assert Shared.maybe_add_pair([], "--color", "") == []
    end

    test "drops placeholder values in maybe_add_repeat/3" do
      assert Shared.maybe_add_repeat([], "--tool", ["bash", "", "nil", "edit"]) == [
               "--tool",
               "bash",
               "--tool",
               "edit"
             ]
    end

    test "drops placeholder values in maybe_add_delimited/3" do
      assert Shared.maybe_add_delimited([], "--extensions", ["fs", "null", "git", ""]) == [
               "--extensions",
               "fs,git"
             ]
    end

    test "serializes scalar pair values safely" do
      assert Shared.maybe_add_pair([], "--threads", 3) == ["--threads", "3"]
      assert Shared.maybe_add_pair([], "--timeout", 3.5) == ["--timeout", "3.5"]
      assert Shared.maybe_add_pair([], "--auto", true) == ["--auto", "true"]
    end

    test "Codex closes stdin on start for one-shot exec runs" do
      assert Codex.transport_options([])[:close_stdin_on_start?] == true
      assert Codex.transport_options(startup_mode: :eager)[:startup_mode] == :eager
    end

    test "shared transport options preserve chunk-first line recovery controls" do
      opts =
        Shared.transport_options(
          max_buffer_size: 1_024,
          oversize_line_chunk_bytes: 128,
          max_recoverable_line_bytes: 16_384,
          oversize_line_mode: :chunk_then_fail,
          buffer_overflow_mode: :fatal,
          ignored: true
        )

      assert opts[:max_buffer_size] == 1_024
      assert opts[:oversize_line_chunk_bytes] == 128
      assert opts[:max_recoverable_line_bytes] == 16_384
      assert opts[:oversize_line_mode] == :chunk_then_fail
      assert opts[:buffer_overflow_mode] == :fatal
      refute Keyword.has_key?(opts, :ignored)
    end

    test "shared transport options map public stdout and stderr byte limits" do
      opts =
        Shared.transport_options(
          max_stdout_buffer_bytes: 2_048,
          max_stderr_buffer_bytes: 512
        )

      assert opts[:max_buffer_size] == 2_048
      assert opts[:max_stderr_buffer_size] == 512
      refute Keyword.has_key?(opts, :max_stdout_buffer_bytes)
      refute Keyword.has_key?(opts, :max_stderr_buffer_bytes)
    end

    test "malformed JSONL emits a bounded parse error event" do
      malformed = String.duplicate("{", 128)

      {[event], state} = Claude.decode_stdout(malformed, Claude.init_parser_state([]))

      assert event.kind == :error
      assert %Payload.Error{code: "parse_error"} = event.payload
      assert event.payload.metadata.line == malformed
      refute Map.has_key?(state, :stdout_buffer)
      refute Map.has_key?(state, :stderr_buffer)
    end

    # An open file descriptor is not a reader. `claude --print` consumes stdin
    # once while assembling its prompt and never reads it again, so a mid-turn
    # write reaches nobody — verified against the shipping CLI. No profile
    # invokes a mode that keeps reading, so none accepts live input, and every
    # lane is steered by interrupt and resume.
    test "no profile accepts more input after its run has started" do
      for profile <- [Claude, Codex, Amp, Grok, Antigravity] do
        refute ProviderProfile.accepts_input_after_start?(profile),
               "#{inspect(profile)} claims to read stdin mid-turn"
      end
    end

    test "accepting live input takes an open stdin and a declared reader, not either alone" do
      # Claude has the open descriptor and not the declaration.
      refute Claude.transport_options([])[:close_stdin_on_start?]
      refute :incremental_input in Claude.capabilities()

      # Codex has neither.
      assert Codex.transport_options([])[:close_stdin_on_start?]
      refute :incremental_input in Codex.capabilities()
    end

    test "Grok closes stdin on start for headless print runs" do
      assert Grok.transport_options([])[:close_stdin_on_start?] == true
      assert Grok.transport_options(startup_mode: :eager)[:startup_mode] == :eager
    end
  end

  describe "parser fixtures" do
    test "Claude decodes its JSONL fixture into normalized events" do
      events = decode_fixture(Claude, "claude")

      assert Enum.map(events, & &1.kind) == [
               :assistant_delta,
               :assistant_message,
               :thinking,
               :tool_use,
               :tool_result,
               :approval_requested,
               :approval_resolved,
               :cost_update,
               :result
             ]

      assert %Payload.AssistantDelta{content: "Hel"} = Enum.at(events, 0).payload
      assert Enum.at(events, 0).provider_session_id == "claude-session-1"

      assert %Payload.AssistantMessage{content: [%{"text" => "Hello", "type" => "text"}]} =
               Enum.at(events, 1).payload

      assert %Payload.Thinking{content: "Need tool", signature: "sig-1"} =
               Enum.at(events, 2).payload

      assert %Payload.ToolUse{
               tool_name: "shell",
               tool_call_id: "tool-1",
               input: %{"cmd" => "pwd"}
             } = Enum.at(events, 3).payload

      assert %Payload.ToolResult{tool_call_id: "tool-1", content: "/tmp", is_error: false} =
               Enum.at(events, 4).payload

      assert %Payload.ApprovalRequested{
               approval_id: "approval-1",
               subject: "shell",
               details: %{"tool_input" => %{"cmd" => "rm -rf /tmp/demo"}}
             } = Enum.at(events, 5).payload

      assert %Payload.ApprovalResolved{
               approval_id: "approval-1",
               decision: :allow,
               reason: "approved"
             } = Enum.at(events, 6).payload

      assert %Payload.CostUpdate{
               input_tokens: 3,
               output_tokens: 5,
               total_tokens: 8,
               cost_usd: 0.12
             } = Enum.at(events, 7).payload

      assert %Payload.Result{
               status: :completed,
               stop_reason: "end_turn",
               output: %{duration_ms: 250, usage: %{input_tokens: 3, output_tokens: 5}}
             } = Enum.at(events, 8).payload

      assert [stderr] = decode_stderr(Claude, "claude warning")
      assert %Payload.Stderr{content: "claude warning"} = stderr.payload
    end

    # The fixture above is the shape the profile was originally written for:
    # top-level `tool_use` and `tool_result` events. `claude --output-format
    # stream-json` emits neither. It emits Anthropic messages, with the tool
    # call inside an `assistant` message's content and its result inside the
    # next `user` message — so a run that edited a dozen files decoded as a
    # dozen assistant messages with no text, and reported zero tools.
    test "Claude decodes tool calls out of assistant and user messages" do
      events = decode_fixture(Claude, "claude_messages")

      assert Enum.map(events, & &1.kind) == [
               :thinking,
               :tool_use,
               :tool_result,
               :tool_use,
               :tool_result,
               :assistant_message
             ]

      assert %Payload.Thinking{content: "I should write the file first.", signature: "sig-abc"} =
               Enum.at(events, 0).payload

      assert %Payload.ToolUse{
               tool_name: "Write",
               tool_call_id: "toolu_01KWG17v6mzWkU85XPUbq8mZ",
               input: %{"file_path" => "/tmp/demo/hello.txt", "content" => "hello\n"}
             } = Enum.at(events, 1).payload

      assert %Payload.ToolResult{
               tool_call_id: "toolu_01KWG17v6mzWkU85XPUbq8mZ",
               content: "File created successfully at: /tmp/demo/hello.txt",
               is_error: false
             } = Enum.at(events, 2).payload

      assert %Payload.ToolUse{tool_name: "Read", tool_call_id: "toolu_01EBeTgT3ZaUu8ZaGwkgKppF"} =
               Enum.at(events, 3).payload

      # A structured tool result arrives as content blocks rather than a string.
      assert %Payload.ToolResult{content: "File does not exist.", is_error: true} =
               Enum.at(events, 4).payload

      assert %Payload.AssistantMessage{
               content: [%{"type" => "text", "text" => "Done."}],
               model: "claude-haiku-4-5"
             } = Enum.at(events, 5).payload

      # The session id still rides on every event decoded after the frame that
      # carried it.
      assert Enum.at(events, 0).provider_session_id == "claude-session-9"
    end

    test "Claude emits no empty assistant message for a tool-only turn" do
      events = decode_fixture(Claude, "claude_messages")

      assert Enum.count(events, &(&1.kind == :assistant_message)) == 1
    end

    test "Claude treats result frames with is_error=true as terminal auth errors" do
      state = Claude.init_parser_state([])

      raw =
        Jason.encode!(%{
          "type" => "result",
          "subtype" => "success",
          "session_id" => "claude-auth-session",
          "result" =>
            "Your organization does not have access to Claude. Please login again or contact your administrator.",
          "is_error" => true
        })

      {[event], state} = Claude.decode_stdout(raw, state)

      assert event.kind == :error
      assert %Payload.Error{} = event.payload
      assert event.payload.code == "auth_error"
      assert event.payload.message =~ "organization does not have access"
      assert event.payload.metadata["recovery"]["class"] == "provider_auth_claim"
      assert event.payload.metadata["recovery"]["retryable?"] == true

      {events_after_exit, _state} =
        Claude.handle_exit(
          %ExecutionPlane.ProcessExit{status: :success, code: 0},
          state
        )

      assert events_after_exit == []
    end

    test "Codex decodes its JSONL fixture into normalized events" do
      events = decode_fixture(Codex, "codex")

      assert Enum.map(events, & &1.kind) == [
               :assistant_delta,
               :assistant_message,
               :thinking,
               :tool_use,
               :tool_result,
               :result
             ]

      assert %Payload.AssistantDelta{content: "Hel"} = Enum.at(events, 0).payload
      assert Enum.at(events, 0).provider_session_id == "codex-session-1"

      assert %Payload.AssistantMessage{content: ["Hello"], model: "gpt-5.3-codex"} =
               Enum.at(events, 1).payload

      assert %Payload.Thinking{content: "Need tool", signature: "sig-2"} =
               Enum.at(events, 2).payload

      assert %Payload.ToolUse{
               tool_name: "shell",
               tool_call_id: "tool-2",
               input: %{"cmd" => "pwd"}
             } = Enum.at(events, 3).payload

      assert %Payload.ToolResult{tool_call_id: "tool-2", content: "/tmp", is_error: false} =
               Enum.at(events, 4).payload

      assert %Payload.Result{
               status: :completed,
               stop_reason: :end_turn,
               output: %{usage: %{input_tokens: 4, output_tokens: 6}}
             } = Enum.at(events, 5).payload

      assert [stderr] = decode_stderr(Codex, "codex warning")
      assert %Payload.Stderr{content: "codex warning"} = stderr.payload
    end

    test "Amp decodes its JSONL fixture into normalized events" do
      events = decode_fixture(Amp, "amp")

      assert Enum.map(events, & &1.kind) == [
               :assistant_delta,
               :assistant_message,
               :tool_use,
               :tool_result,
               :approval_requested,
               :approval_resolved,
               :cost_update,
               :result
             ]

      assert %Payload.AssistantDelta{content: "Hel"} = Enum.at(events, 0).payload
      assert Enum.at(events, 0).provider_session_id == "amp-session-1"

      assert %Payload.AssistantMessage{content: ["Hello"], model: "amp-1"} =
               Enum.at(events, 1).payload

      assert %Payload.ToolUse{
               tool_name: "bash",
               tool_call_id: "tool-4",
               input: %{"cmd" => "pwd"}
             } = Enum.at(events, 2).payload

      assert %Payload.ToolResult{tool_call_id: "tool-4", content: "/tmp", is_error: false} =
               Enum.at(events, 3).payload

      assert %Payload.ApprovalRequested{
               approval_id: "approval-4",
               subject: "bash",
               details: %{"tool_input" => %{"cmd" => "rm -rf /tmp/demo"}}
             } = Enum.at(events, 4).payload

      assert %Payload.ApprovalResolved{
               approval_id: "approval-4",
               decision: :allow,
               reason: "approved"
             } = Enum.at(events, 5).payload

      assert %Payload.CostUpdate{
               input_tokens: 7,
               output_tokens: 9,
               total_tokens: 16,
               cost_usd: 0.21
             } = Enum.at(events, 6).payload

      assert %Payload.Result{
               status: :completed,
               stop_reason: "done",
               output: %{
                 duration_ms: 300,
                 usage: %{input_tokens: 7, output_tokens: 9, total_tokens: 16}
               }
             } = Enum.at(events, 7).payload

      assert [stderr] = decode_stderr(Amp, "amp warning")
      assert %Payload.Stderr{content: "amp warning"} = stderr.payload
    end

    test "Amp decodes current execute stream JSON output" do
      lines = [
        ~s({"type":"system","subtype":"init","session_id":"amp-session-2"}),
        ~s({"type":"assistant","message":{"type":"message","role":"assistant","content":[{"type":"text","text":"OK"}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":13}},"session_id":"amp-session-2"}),
        ~s({"type":"result","subtype":"success","duration_ms":1074,"result":"OK","session_id":"amp-session-2"})
      ]

      {events, _state} =
        Enum.reduce(lines, {[], Amp.init_parser_state([])}, fn line, {acc, state} ->
          {decoded, next_state} = Amp.decode_stdout(line, state)
          {acc ++ decoded, next_state}
        end)

      assert Enum.map(events, & &1.kind) == [:raw, :assistant_message, :result]

      assert %Payload.AssistantMessage{content: [%{"type" => "text", "text" => "OK"}]} =
               Enum.at(events, 1).payload

      assert %Payload.Result{
               status: :completed,
               stop_reason: "success",
               output: %{
                 result: "OK",
                 duration_ms: 1074,
                 usage: %{input_tokens: 10, output_tokens: 13, total_tokens: 23}
               },
               object: nil,
               metadata: %{subtype: "success"}
             } = Enum.at(events, 2).payload

      assert Enum.at(events, 2).provider_session_id == "amp-session-2"
    end

    test "Amp preserves error result status and official result fields" do
      raw =
        Jason.encode!(%{
          "type" => "result",
          "subtype" => "error",
          "result" => "provider failed",
          "duration_ms" => 91,
          "duration_api_ms" => 70,
          "num_turns" => 2,
          "cost_usd" => 0.04,
          "permission_denials" => [%{"tool" => "bash"}],
          "usage" => %{"input_tokens" => 3, "output_tokens" => 4, "total_tokens" => 7}
        })

      assert {[event], _state} = Amp.decode_stdout(raw, Amp.init_parser_state([]))

      assert %Payload.Result{
               status: :error,
               stop_reason: "error",
               output: %{
                 result: "provider failed",
                 duration_ms: 91,
                 duration_api_ms: 70,
                 num_turns: 2,
                 cost_usd: 0.04,
                 permission_denials: [%{"tool" => "bash"}],
                 usage: %{input_tokens: 3, output_tokens: 4, total_tokens: 7}
               },
               object: nil,
               metadata: %{subtype: "error"}
             } = event.payload
    end

    test "Grok decodes its JSONL fixture into normalized events" do
      events = decode_fixture(Grok, "grok")

      assert Enum.map(events, & &1.kind) == [
               :raw,
               :user_message,
               :thinking,
               :assistant_delta,
               :tool_use,
               :tool_result,
               :assistant_delta,
               :assistant_message,
               :result
             ]

      assert %Payload.Raw{content: %{"type" => "system", "subtype" => "init"}} =
               Enum.at(events, 0).payload

      assert Enum.at(events, 0).provider_session_id == "grok-session-1"

      assert %Payload.UserMessage{content: [%{"type" => "text", "text" => "Please help"}]} =
               Enum.at(events, 1).payload

      assert %Payload.Thinking{content: "Need tool"} = Enum.at(events, 2).payload
      assert %Payload.AssistantDelta{content: "Hel"} = Enum.at(events, 3).payload

      assert %Payload.ToolUse{
               tool_name: "shell",
               tool_call_id: "tool-grok-1",
               input: %{"command" => "pwd", "toolCallId" => "tool-grok-1"}
             } = Enum.at(events, 4).payload

      assert %Payload.ToolResult{
               tool_call_id: "tool-grok-1",
               content: "/tmp\n",
               is_error: false
             } = Enum.at(events, 5).payload

      assert %Payload.AssistantDelta{
               content: "lo",
               metadata: %{source: :grok_snapshot_suffix}
             } = Enum.at(events, 6).payload

      assert %Payload.AssistantMessage{
               content: [%{"type" => "text", "text" => "Hello"}],
               metadata: %{source: :grok_final_snapshot}
             } = Enum.at(events, 7).payload

      assert %Payload.Result{
               status: :completed,
               stop_reason: "success",
               object: nil,
               output: %{
                 duration_ms: 250,
                 result: "Hello",
                 usage: %{input_tokens: 3, output_tokens: 5}
               }
             } = Enum.at(events, 8).payload

      assert [stderr] = decode_stderr(Grok, "grok warning")
      assert %Payload.Stderr{content: "grok warning"} = stderr.payload
    end

    test "Grok lifts structured_output onto the result object" do
      state = Grok.init_parser_state(prompt: "hi", command: "grok")

      line =
        Jason.encode!(%{
          "type" => "result",
          "subtype" => "success",
          "is_error" => false,
          "result" => "{\"answer\":42}",
          "structured_output" => %{"answer" => 42}
        })

      assert {[event], _state} = Grok.decode_stdout(line, state)
      assert %Payload.Result{object: %{"answer" => 42}} = event.payload
    end

    test "Grok marks final assistant snapshots without duplicating complete streamed text" do
      state = Grok.init_parser_state([])

      partial =
        ~s({"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"STREAM_OK"}]},"session_id":"grok-session-3","timestamp_ms":1001})

      final =
        ~s({"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"STREAM_OK"}]},"session_id":"grok-session-3"})

      {[partial_event], state} = Grok.decode_stdout(partial, state)
      {[final_event], _state} = Grok.decode_stdout(final, state)

      assert %Payload.AssistantDelta{
               content: "STREAM_OK",
               metadata: %{source: :grok_partial}
             } = partial_event.payload

      assert %Payload.AssistantMessage{
               content: [%{"type" => "text", "text" => "STREAM_OK"}],
               metadata: %{source: :grok_final_snapshot}
             } = final_event.payload
    end

    test "Grok force-closes pending tools on reconnect hints" do
      state = Grok.init_parser_state([])

      started =
        ~s({"type":"tool_call","subtype":"started","call_id":"tool-lost","tool_call":{"shellToolCall":{"args":{"command":"sleep 10","toolCallId":"tool-lost"}}},"session_id":"grok-session-2"})

      reconnect =
        ~s({"type":"connection","subtype":"reconnecting","session_id":"grok-session-2"})

      {[started_event], state} = Grok.decode_stdout(started, state)
      assert started_event.kind == :tool_use

      {events, _state} = Grok.decode_stdout(reconnect, state)
      assert Enum.map(events, & &1.kind) == [:tool_result, :raw]

      assert %Payload.ToolResult{
               tool_call_id: "tool-lost",
               is_error: true,
               metadata: %{reason: :connection_reconnecting}
             } = hd(events).payload
    end

    test "normalized fixture events preserve raw provider payloads" do
      for {profile, fixture_name} <- [
            {Claude, "claude"},
            {Codex, "codex"},
            {Amp, "amp"},
            {Grok, "grok"}
          ] do
        events = decode_fixture(profile, fixture_name)

        assert events != []

        for event <- events do
          assert is_map(event.raw) or is_binary(event.raw)
        end
      end
    end
  end

  defp decode_fixture(profile, fixture_name) do
    fixture_path =
      Path.expand("../fixtures/provider_profiles/#{fixture_name}.jsonl", __DIR__)

    {events, _state} =
      fixture_path
      |> File.stream!(:line, [])
      |> Enum.map(&String.trim_trailing(&1, "\n"))
      |> Enum.reduce({[], profile.init_parser_state([])}, fn line, {acc, state} ->
        {decoded, next_state} = profile.decode_stdout(line, state)
        {acc ++ decoded, next_state}
      end)

    events
  end

  defp decode_stderr(profile, chunk) do
    {events, _state} = profile.decode_stderr(chunk, profile.init_parser_state([]))
    events
  end

  defp grok_authority do
    [
      authority_ref: "authority://cli/grok",
      credential_lease_ref: "lease://grok/1",
      connector_instance_ref: "connector-instance://grok/1",
      connector_binding_ref: "connector-binding://grok/1",
      provider_account_ref: "provider-account://grok/1",
      native_auth_assertion_ref: "native-auth-assertion://grok/1",
      target_ref: "target://local/1",
      operation_policy_ref: "operation-policy://grok/1",
      command: "/authority/bin/grok",
      cwd: "/workspace/grok",
      env: %{"XAI_API_KEY" => "authority-key"},
      clear_env?: true,
      config_root: "/authority/config",
      auth_root: "/authority/auth"
    ]
  end
end
