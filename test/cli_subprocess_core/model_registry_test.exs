defmodule CliSubprocessCore.ModelRegistryTest do
  use ExUnit.Case, async: true

  alias CliSubprocessCore.ModelRegistry
  alias CliSubprocessCore.ModelRegistry.Model
  alias CliSubprocessCore.ModelRegistry.Selection

  describe "ModelRegistry.resolve/3" do
    test "resolves with explicit request precedence" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, "gpt-6.1-terra", model: "legacy")

      assert payload.resolution_source == :explicit
      assert payload.resolved_model == "gpt-6.1-terra"
      assert payload.provider == :codex
    end

    test "ignores legacy model values passed through opts" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, nil, model: "gpt-6.1-terra")

      assert payload.resolution_source == :default
      assert payload.resolved_model == "gpt-6.3-astra"
      assert payload.requested_model == nil
    end

    test "falls back to env model when explicit request is absent" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:claude, nil, env_model: "legacy-sonnet")

      assert payload.resolution_source == :env
      assert payload.resolved_model == "legacy-sonnet"
    end

    test "falls back to provider default when no request or env model" do
      assert {:ok, %Selection{} = claude_payload} = ModelRegistry.resolve(:claude, nil)
      assert claude_payload.resolution_source == :default
      assert claude_payload.resolved_model == "sonnet"
    end

    test "errors on empty or placeholder model input" do
      assert {:error, {:empty_or_invalid_model, _, :codex}} = ModelRegistry.resolve(:codex, "")

      assert {:error, {:empty_or_invalid_model, _, :codex}} =
               ModelRegistry.resolve(:codex, "null")

      assert {:error, {:empty_or_invalid_model, _, :claude}} =
               ModelRegistry.resolve(:claude, nil, env_model: "nil")
    end

    test "errors with suggestions for unknown model" do
      assert {:error, {:unknown_model, "unknown", suggestions, :codex}} =
               ModelRegistry.resolve(:codex, "unknown")

      assert is_list(suggestions)
    end

    test "allow_unknown passes an unregistered model through as a Selection" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:claude, "claude-brand-new-2027", allow_unknown: true)

      assert payload.resolved_model == "claude-brand-new-2027"
      assert payload.requested_model == "claude-brand-new-2027"
      assert payload.resolution_source == :explicit
      assert payload.extra["unregistered"] == true
    end

    test "allow_unknown still resolves known aliases normally (no unregistered marker)" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:claude, "claude-opus-4-8", allow_unknown: true)

      assert payload.resolved_model == "claude-opus-4-8"

      assert {:ok, %Selection{} = current} =
               ModelRegistry.resolve(:claude, "claude-opus-5", allow_unknown: true)

      assert current.resolved_model == "claude-opus-5"
      refute Map.get(current.extra, "unregistered")
      refute Map.get(payload.extra, "unregistered")
    end

    test "unknown model still errors without allow_unknown" do
      assert {:error, {:unknown_model, "claude-brand-new-2027", _known, :claude}} =
               ModelRegistry.resolve(:claude, "claude-brand-new-2027")
    end

    test "allow_unknown passes an unregistered Codex model through as a Selection" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, "gpt-5.9-not-yet-released", allow_unknown: true)

      assert payload.resolved_model == "gpt-5.9-not-yet-released"
      assert payload.requested_model == "gpt-5.9-not-yet-released"
      assert payload.resolution_source == :explicit
      assert payload.provider == :codex
      assert payload.extra["unregistered"] == true
    end

    test "allow_unknown still resolves known Codex aliases normally (no unregistered marker)" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, "astra", allow_unknown: true)

      assert payload.resolved_model == "gpt-6-astra"
      refute Map.get(payload.extra, "unregistered")
    end

    test "unknown Codex model still errors without allow_unknown" do
      assert {:error, {:unknown_model, "gpt-5.9-not-yet-released", _known, :codex}} =
               ModelRegistry.resolve(:codex, "gpt-5.9-not-yet-released")
    end

    test "resolves Antigravity models including gemini-3.8-flash and reasoning efforts" do
      assert {:ok, %Selection{} = selection} =
               ModelRegistry.resolve(:antigravity, "gemini-3.8-flash")

      assert selection.resolved_model == "gemini-3.8-flash"
      assert selection.model_family == "gemini"
      assert selection.reasoning == "medium"

      assert {:ok, %Selection{} = selection38} =
               ModelRegistry.resolve(:antigravity, "gemini-3.8-flash", reasoning: "high")

      assert selection38.reasoning == "high"

      assert {:ok, %Selection{} = selection36} =
               ModelRegistry.resolve(:antigravity, "gemini-3.6-flash", reasoning: "low")

      assert selection36.resolved_model == "gemini-3.6-flash"
      assert selection36.reasoning == "low"

      assert {:ok, %Selection{} = selection31} =
               ModelRegistry.resolve(:antigravity, "gemini-3.1-pro", reasoning: "low")

      assert selection31.resolved_model == "gemini-3.1-pro"
      assert selection31.reasoning == "low"

      assert {:ok, %Selection{} = alias_sel} =
               ModelRegistry.resolve(:antigravity, "3.8-flash")

      assert alias_sel.resolved_model == "gemini-3.8-flash"

      assert {:ok, %Selection{} = def_high} =
               ModelRegistry.resolve(:antigravity, "default", reasoning: "high")

      assert def_high.resolved_model == "default"
      assert def_high.reasoning == "high"

      assert {:ok, %Selection{} = def_none} =
               ModelRegistry.resolve(:antigravity, "default")

      assert def_none.resolved_model == "default"
      assert def_none.reasoning == nil
    end

    test "resolves current Claude models with medium default effort" do
      for model <-
            ~w(sonnet opus haiku fable claude-opus-5-6 claude-sonnet-5-6 claude-opus-5-5 claude-sonnet-5-5 claude-haiku-5-5 claude-fable-5-2) do
        assert {:ok, resolved} = ModelRegistry.resolve(:claude, model)
        assert resolved.resolved_model == model
        assert resolved.reasoning == "medium"
      end

      for model <- ["fable", "claude-fable-5", "claude-fable-5-1"] do
        assert {:ok, %Selection{resolved_model: ^model}} =
                 ModelRegistry.resolve(:claude, model)
      end
    end

    test "supports current Haiku effort and keeps legacy Haiku separate" do
      assert {:ok, %Selection{resolved_model: "haiku", reasoning: "max"}} =
               ModelRegistry.resolve(:claude, "haiku", reasoning: :max)

      assert {:error, {:invalid_reasoning_effort, :max, [], :claude}} =
               ModelRegistry.resolve(:claude, "claude-haiku-4-5", reasoning: :max)
    end

    test "resolves current Mythos without exposing it in the public picker" do
      assert {:ok, %Selection{resolved_model: "claude-mythos-5-2", visibility: :restricted}} =
               ModelRegistry.resolve(:claude, "mythos-5.2", reasoning: :xhigh)

      assert {:ok, models} = ModelRegistry.list_visible(:claude)
      refute "claude-mythos-5-2" in models
    end

    test "resolves Claude Fable 5.1 and Mythos 5.1 with aliases" do
      assert {:ok, %Selection{} = fable_full} =
               ModelRegistry.resolve(:claude, "claude-fable-5-1")

      assert fable_full.resolved_model == "claude-fable-5-1"
      assert fable_full.requested_model == "claude-fable-5-1"
      assert fable_full.model_family == "claude"

      assert {:ok, %Selection{} = fable_dot} =
               ModelRegistry.resolve(:claude, "fable-5.1")

      assert fable_dot.resolved_model == "claude-fable-5-1"

      assert {:ok, %Selection{} = mythos} =
               ModelRegistry.resolve(:claude, "claude-mythos-5-1")

      assert mythos.resolved_model == "claude-mythos-5-1"
      assert mythos.visibility == :restricted
    end

    test "resolves GPT-6 Astra with aliases and reasoning efforts" do
      assert {:ok, %Selection{} = astra} =
               ModelRegistry.resolve(:codex, "gpt-6-astra")

      assert astra.resolved_model == "gpt-6-astra"
      assert astra.model_family == "gpt-6"
      assert astra.reasoning == "low"
      assert astra.reasoning_effort == 0.8

      assert {:ok, %Selection{} = astra_xhigh} =
               ModelRegistry.resolve(:codex, "gpt-6-astra", reasoning: "xhigh")

      assert astra_xhigh.reasoning == "xhigh"
      assert astra_xhigh.reasoning_effort == 2.1

      assert {:ok, %Selection{} = gpt6_alias} =
               ModelRegistry.resolve(:codex, "gpt-6")

      assert gpt6_alias.resolved_model == "gpt-6-astra"

      assert {:ok, %Selection{} = astra_alias} =
               ModelRegistry.resolve(:codex, "astra")

      assert astra_alias.resolved_model == "gpt-6-astra"
    end

    test "allow_unknown passes through an env-derived unknown Codex model too" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, nil,
                 env_model: "gpt-5.9-not-yet-released",
                 allow_unknown: true
               )

      assert payload.resolved_model == "gpt-5.9-not-yet-released"
      assert payload.resolution_source == :explicit
      assert payload.extra["unregistered"] == true
    end

    test "normalizes reasoning effort from resolved model" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, "gpt-6.1-terra", reasoning_effort: :high)

      assert payload.reasoning == "high"
      assert is_number(payload.reasoning_effort)
      assert payload.normalized_reasoning_effort == payload.reasoning_effort
    end

    test "resolves the current Codex family with live default efforts" do
      for {model_id, default_effort} <- [
            {"gpt-5.6-sol", "medium"},
            {"gpt-5.6-terra", "medium"},
            {"gpt-5.6-luna", "medium"},
            {"gpt-6-sol", "medium"},
            {"gpt-6-luna", "medium"},
            {"gpt-6-astra", "low"},
            {"gpt-6.1-sol", "medium"},
            {"gpt-6.2-astra", "low"},
            {"gpt-6.2-sol", "medium"},
            {"gpt-6.3-astra", "low"},
            {"gpt-6.1-terra", "low"}
          ] do
        assert {:ok, %Selection{} = payload} = ModelRegistry.resolve(:codex, model_id)
        assert payload.resolved_model == model_id
        assert payload.reasoning == default_effort
        refute Map.get(payload.extra, "unregistered")
      end
    end

    test "resolves every GPT-6.3 Astra CLI effort" do
      for effort <- ~w(low medium high xhigh max ultra persistent) do
        assert {:ok, %Selection{reasoning: ^effort}} =
                 ModelRegistry.resolve(:codex, "gpt-6.3-astra", reasoning_effort: effort)
      end
    end

    test "resolves GPT-6.1 Terra with every live CLI reasoning effort" do
      for effort <- ~w(low medium high xhigh max ultra) do
        assert {:ok, %Selection{reasoning: ^effort}} =
                 ModelRegistry.resolve(:codex, "gpt-6.1-terra", reasoning_effort: effort)
      end
    end

    test "validates GPT-5.6 max and ultra effort support per model" do
      for model_id <- ~w(gpt-5.6-sol gpt-5.6-terra) do
        assert {:ok, %Selection{reasoning: "max"}} =
                 ModelRegistry.resolve(:codex, model_id, reasoning_effort: :max)

        assert {:ok, %Selection{reasoning: "ultra"}} =
                 ModelRegistry.resolve(:codex, model_id, reasoning_effort: :ultra)
      end

      assert {:ok, %Selection{reasoning: "max"}} =
               ModelRegistry.resolve(:codex, "gpt-5.6-luna", reasoning_effort: :max)

      assert {:error,
              {:invalid_reasoning_effort, :ultra, ["high", "low", "max", "medium", "xhigh"],
               :codex}} =
               ModelRegistry.resolve(:codex, "gpt-5.6-luna", reasoning_effort: :ultra)
    end

    test "normalizes Claude effort support from the catalog" do
      assert {:ok, %Selection{} = sonnet_payload} =
               ModelRegistry.resolve(:claude, "sonnet", reasoning_effort: :max)

      assert sonnet_payload.reasoning == "max"

      assert {:ok, %Selection{} = opus_payload} =
               ModelRegistry.resolve(:claude, "opus", reasoning_effort: :xhigh)

      assert opus_payload.reasoning == "xhigh"

      # The current Sonnet supports xhigh.
      assert {:ok, %Selection{} = sonnet_xhigh_payload} =
               ModelRegistry.resolve(:claude, "sonnet", reasoning_effort: :xhigh)

      assert sonnet_xhigh_payload.reasoning == "xhigh"

      # The Fable alias supports the full effort range.
      assert {:ok, %Selection{} = fable_payload} =
               ModelRegistry.resolve(:claude, "fable", reasoning_effort: :xhigh)

      assert fable_payload.reasoning == "xhigh"

      # Legacy Sonnet lacks xhigh.
      assert {:error, {:invalid_reasoning_effort, :xhigh, allowed_efforts, :claude}} =
               ModelRegistry.resolve(:claude, "claude-sonnet-4-6", reasoning_effort: :xhigh)

      assert Enum.sort(allowed_efforts) == ~w(high low max medium)
    end

    test "errors on invalid reasoning effort" do
      assert {:error, {:invalid_reasoning_effort, :unsupported, _, :amp}} =
               ModelRegistry.resolve(:amp, "amp-1", reasoning_effort: :unsupported)
    end

    test "rejects unsupported minimal reasoning for gpt-6.1-terra" do
      assert {:error,
              {:invalid_reasoning_effort, :minimal,
               ["high", "low", "max", "medium", "ultra", "xhigh"], :codex}} =
               ModelRegistry.resolve(:codex, "gpt-6.1-terra", reasoning_effort: :minimal)
    end

    test "resolves Claude Ollama backend models through the core payload" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:claude, "haiku",
                 provider_backend: :ollama,
                 external_model_overrides: %{"haiku" => "llama3.2"},
                 anthropic_base_url: "http://127.0.0.1:11434",
                 ollama_http: &ollama_http/4
               )

      assert payload.requested_model == "haiku"
      assert payload.resolved_model == "llama3.2"
      assert payload.provider_backend == :ollama
      assert payload.model_source == :external
      assert payload.model_family == "llama"

      assert payload.env_overrides == %{
               "ANTHROPIC_AUTH_TOKEN" => "ollama",
               "ANTHROPIC_API_KEY" => "",
               "ANTHROPIC_BASE_URL" => "http://127.0.0.1:11434"
             }

      assert payload.backend_metadata["external_model"] == "llama3.2"
    end

    test "resolves compatible Codex Ollama models through the core payload" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, "gpt-oss:20b",
                 provider_backend: :oss,
                 oss_provider: "ollama",
                 ollama_http: &ollama_http/4
               )

      assert payload.requested_model == "gpt-oss:20b"
      assert payload.resolved_model == "gpt-oss:20b"
      assert payload.provider_backend == :oss
      assert payload.model_source == :external
      assert payload.reasoning == "high"
      assert payload.model_family == "gpt-oss"
      assert payload.backend_metadata["oss_provider"] == "ollama"
      assert payload.backend_metadata["external_model"] == "gpt-oss:20b"
      assert payload.backend_metadata["support_tier"] == "validated_default"
      assert payload.backend_metadata["loaded"] == true
    end

    test "resolves arbitrary Codex Ollama models when Ollama can show them" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, "llama3.2",
                 provider_backend: :oss,
                 oss_provider: "ollama",
                 ollama_base_url: "http://127.0.0.1:22434",
                 ollama_http: &ollama_http/4
               )

      assert payload.requested_model == "llama3.2"
      assert payload.resolved_model == "llama3.2"
      assert payload.provider_backend == :oss
      assert payload.model_source == :external
      assert payload.model_family == "llama"
      assert payload.env_overrides == %{"CODEX_OSS_BASE_URL" => "http://127.0.0.1:22434/v1"}
      assert payload.backend_metadata["oss_provider"] == "ollama"
      assert payload.backend_metadata["external_model"] == "llama3.2"
      assert payload.backend_metadata["support_tier"] == "runtime_validated_only"
    end

    test "preserves explicit Codex Ollama /v1 endpoints in payload env overrides" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, "llama3.2",
                 provider_backend: :oss,
                 oss_provider: "ollama",
                 ollama_base_url: "http://127.0.0.1:22434/v1",
                 ollama_http: &ollama_http/4
               )

      assert payload.env_overrides == %{"CODEX_OSS_BASE_URL" => "http://127.0.0.1:22434/v1"}
    end

    test "defaults Codex Ollama model selection to gpt-oss:20b" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, nil,
                 provider_backend: :oss,
                 oss_provider: "ollama",
                 ollama_http: &ollama_http/4
               )

      assert payload.resolution_source == :default
      assert payload.resolved_model == "gpt-oss:20b"
      assert payload.reasoning == "high"
    end

    test "carries Codex model_provider backend metadata in the resolved payload" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.resolve(:codex, "gpt-6.1-terra",
                 provider_backend: :model_provider,
                 model_provider: "gateway"
               )

      assert payload.provider_backend == :model_provider
      assert payload.resolved_model == "gpt-6.1-terra"
      assert payload.backend_metadata["model_provider"] == "gateway"
    end

    test "rejects unknown provider backend strings without creating atoms" do
      assert {:error, {:model_unavailable, :claude, {:unsupported_provider_backend, "rogue"}}} =
               ModelRegistry.resolve(:claude, nil, provider_backend: "rogue")

      assert {:error, {:model_unavailable, :codex, {:unsupported_provider_backend, "rogue"}}} =
               ModelRegistry.validate(:codex, model: "gpt-6.1-terra", provider_backend: "rogue")
    end

    test "bounds provider name strings to the built-in catalog set" do
      assert {:ok, %Selection{} = payload} = ModelRegistry.resolve("CODEX", "gpt-6.1-terra")
      assert payload.provider == :codex

      assert {:error, {:model_unavailable, :unknown, {:not_found, _reason}}} =
               ModelRegistry.resolve("third-party-profile", nil)
    end
  end

  describe "ModelRegistry.list_visible/2" do
    test "returns visible models by default" do
      assert {:ok, models} = ModelRegistry.list_visible(:codex)

      assert models == [
               "gpt-6.3-astra",
               "gpt-6.2-astra",
               "gpt-6.2-sol",
               "gpt-6.1-terra",
               "gpt-6.1-sol",
               "gpt-6-astra",
               "gpt-6-sol",
               "gpt-6-luna",
               "gpt-5.6-luna"
             ]

      refute "gpt-5.2-codex" in models
      refute "gpt-5.1-codex-max" in models
      refute "gpt-5.1-codex-mini" in models
      refute "gpt-5-codex" in models
      refute "gpt-5-codex-internal" in models
      refute "codex-auto-review" in models
      refute "gpt-5.3-codex" in models
      refute "gpt-5.2" in models
    end

    test "returns all requested visibility families" do
      assert {:ok, models} = ModelRegistry.list_visible(:claude, visibility: :all)
      assert "sonnet" in models
      assert "legacy-sonnet" in models
    end

    test "lists installed Ollama models for Claude Ollama backend" do
      assert {:ok, models} =
               ModelRegistry.list_visible(:claude,
                 provider_backend: :ollama,
                 ollama_http: &ollama_http/4
               )

      assert "llama3.2:latest" in models
      assert "qwen3.5" in models
    end

    test "lists installed Ollama models for Codex OSS backend" do
      assert {:ok, models} =
               ModelRegistry.list_visible(:codex,
                 provider_backend: :oss,
                 oss_provider: "ollama",
                 ollama_http: &ollama_http/4
               )

      assert "gpt-oss:20b" in models
      assert "llama3.2:latest" in models
    end
  end

  describe "ModelRegistry.default_model/2" do
    test "returns the default model id for provider defaults" do
      assert {:ok, "gpt-6.3-astra"} = ModelRegistry.default_model(:codex)
      assert {:ok, "sonnet"} = ModelRegistry.default_model(:claude)
    end

    test "hard fails when Claude Ollama backend has no explicit external default" do
      assert {:error, {:model_unavailable, :claude, :no_external_model_default}} =
               ModelRegistry.default_model(:claude, provider_backend: :ollama)
    end

    test "returns the Codex Ollama default model" do
      assert {:ok, "gpt-oss:20b"} =
               ModelRegistry.default_model(:codex,
                 provider_backend: :oss,
                 oss_provider: "ollama"
               )
    end
  end

  describe "ModelRegistry.validate/2" do
    test "returns hard error for invalid or unknown model" do
      assert {:error, {:unknown_model, "missing", _, :amp}} =
               ModelRegistry.validate(:amp, "missing")

      assert {:error, {:empty_or_invalid_model, _, :amp}} = ModelRegistry.validate(:amp, "nil")
    end

    test "rejects Codex models removed from the current catalog" do
      assert {:error, {:unknown_model, "gpt-5.5", _, :codex}} =
               ModelRegistry.validate(:codex, "gpt-5.5")

      assert {:error, {:unknown_model, "gpt-5.2-codex", _, :codex}} =
               ModelRegistry.validate(:codex, "gpt-5.2-codex")

      assert {:error, {:unknown_model, "gpt-5-codex", _, :codex}} =
               ModelRegistry.validate(:codex, "gpt-5-codex")
    end

    test "validates direct Claude Ollama model ids through the backend-aware request map" do
      assert {:ok, model} =
               ModelRegistry.validate(:claude,
                 model: "llama3.2",
                 provider_backend: :ollama,
                 ollama_http: &ollama_http/4
               )

      assert model.id == "llama3.2"
      assert model.family == "llama"
      assert model.metadata["backend"] == "ollama"
    end

    test "validates compatible Codex Ollama model ids through the backend-aware request map" do
      assert {:ok, model} =
               ModelRegistry.validate(:codex,
                 model: "gpt-oss:20b",
                 provider_backend: :oss,
                 oss_provider: "ollama",
                 ollama_http: &ollama_http/4
               )

      assert model.id == "gpt-oss:20b"
      assert model.family == "gpt-oss"
      assert model.metadata["backend"] == "ollama"
      assert model.metadata["support_tier"] == "validated_default"
      assert model.metadata["loaded"] == true
    end

    test "validates arbitrary direct Codex Ollama model ids through the backend-aware request map" do
      assert {:ok, model} =
               ModelRegistry.validate(:codex,
                 model: "llama3.2",
                 provider_backend: :oss,
                 oss_provider: "ollama",
                 ollama_http: &ollama_http/4
               )

      assert model.id == "llama3.2"
      assert model.family == "llama"
      assert model.metadata["backend"] == "ollama"
      assert model.metadata["support_tier"] == "runtime_validated_only"
    end
  end

  describe "schema-backed model payloads" do
    test "normalizes model metadata and preserves unknown fields" do
      assert {:ok, model} =
               Model.new(:codex, %{
                 "id" => " gpt-6.1-terra ",
                 "aliases" => [" current ", :current, "current"],
                 "visibility" => "public",
                 "reasoning_efforts" => %{"high" => 1.0},
                 "default_reasoning_effort" => "high",
                 "future_flag" => true
               })

      assert %Model{
               provider: :codex,
               id: "gpt-6.1-terra",
               aliases: ["current"],
               visibility: :public,
               reasoning_efforts: %{"high" => 1.0},
               default_reasoning_effort: "high",
               extra: %{"future_flag" => true}
             } = model

      assert Model.to_map(model)["future_flag"] == true
    end

    test "preserves selection extras while keeping ergonomic fields" do
      selection =
        Selection.new(%{
          "provider" => :codex,
          "resolved_model" => "gpt-6.1-terra",
          "resolution_source" => "default",
          "provider_backend" => :model_provider,
          "forward_compat" => %{"v" => 1}
        })

      assert %Selection{
               provider: :codex,
               resolved_model: "gpt-6.1-terra",
               resolution_source: :default,
               provider_backend: :model_provider,
               extra: %{"forward_compat" => %{"v" => 1}}
             } = selection

      assert Selection.to_map(selection)["forward_compat"] == %{"v" => 1}
    end
  end

  describe "ModelRegistry.normalize_reasoning_effort/3" do
    test "normalizes symbolic reasoning effort" do
      assert {:ok, %{reasoning: "medium", reasoning_effort: 1, normalized_reasoning_effort: 1}} =
               ModelRegistry.normalize_reasoning_effort(:codex, "gpt-6.1-terra", :medium)
    end

    test "normalizes numeric reasoning effort when configured" do
      assert {:ok, %{reasoning: "low", reasoning_effort: 0.8, normalized_reasoning_effort: 0.8}} =
               ModelRegistry.normalize_reasoning_effort(:codex, "gpt-6.1-terra", 0.8)
    end
  end

  describe "ModelRegistry.build_arg_payload/3" do
    test "builds the authoritative payload map" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.build_arg_payload(:amp, "amp-1", [])

      assert payload.resolved_model == "amp-1"
      assert payload.provider == :amp
      assert payload.visibility == :public
    end

    test "uses the model default reasoning when reasoning is omitted" do
      assert {:ok, %Selection{} = payload} =
               ModelRegistry.build_arg_payload(:codex, "gpt-6.1-terra", [])

      assert payload.resolved_model == "gpt-6.1-terra"
      assert payload.reasoning == "low"
    end
  end

  defp ollama_http(:get, "/api/tags", nil, _opts) do
    {:ok, 200,
     %{
       "models" => [
         %{"name" => "llama3.2:latest", "model" => "llama3.2:latest"},
         %{"name" => "gpt-oss:20b", "model" => "gpt-oss:20b"},
         %{"name" => "qwen3.5", "model" => "qwen3.5"}
       ]
     }}
  end

  defp ollama_http(:get, "/api/version", nil, _opts) do
    {:ok, 200, %{"version" => "0.18.2"}}
  end

  defp ollama_http(:get, "/api/ps", nil, _opts) do
    {:ok, 200,
     %{
       "models" => [
         %{"name" => "gpt-oss:20b", "model" => "gpt-oss:20b"}
       ]
     }}
  end

  defp ollama_http(:post, "/api/show", %{"model" => "llama3.2"}, _opts) do
    {:ok, 200,
     %{
       "capabilities" => ["completion", "tools"],
       "details" => %{"family" => "llama", "parameter_size" => "3.2B"},
       "model_info" => %{"llama.context_length" => 8192},
       "modified_at" => "2026-03-25T00:00:00Z"
     }}
  end

  defp ollama_http(:post, "/api/show", %{"model" => "gpt-oss:20b"}, _opts) do
    {:ok, 200,
     %{
       "capabilities" => ["completion", "tools"],
       "details" => %{
         "family" => "gpt-oss",
         "parameter_size" => "20B",
         "quantization_level" => "Q4_K_M"
       },
       "model_info" => %{"gpt-oss.context_length" => 131_072},
       "modified_at" => "2026-03-25T00:00:00Z"
     }}
  end

  defp ollama_http(:post, "/api/show", %{"model" => "qwen3.5"}, _opts) do
    {:ok, 200,
     %{
       "capabilities" => ["completion"],
       "details" => %{"family" => "qwen", "parameter_size" => "7B"},
       "modified_at" => "2026-03-25T00:00:00Z"
     }}
  end

  defp ollama_http(:post, "/api/show", %{"model" => model}, _opts) do
    {:ok, 404, %{"error" => "model '#{model}' not found"}}
  end
end
