defmodule SaffronServer.Operator.CLI do
  @moduledoc false

  alias SaffronServer.Operator.{
    BootstrapOps,
    DeploymentConfig,
    FrontingValidator,
    SecretOps,
    SetupWizard
  }

  @spec main([String.t()]) :: no_return()
  def main(argv \\ System.argv()) do
    case run(argv) do
      {:ok, output} ->
        IO.puts(output)
        System.halt(0)

      {:error, output} ->
        IO.puts(:stderr, output)
        System.halt(1)
    end
  end

  @spec run([String.t()]) :: {:ok, iodata()} | {:error, iodata()}
  def run(["bootstrap", "generate" | argv]) do
    with_operator_errors(fn ->
      with {:ok, opts} <- parse_bootstrap_generate(argv) do
        result =
          opts.config
          |> DeploymentConfig.load!()
          |> BootstrapOps.generate!(opts.secrets_dir, opts.out)

        {:ok, Jason.encode!(result, pretty: true)}
      end
    end)
  end

  def run(["bootstrap", "uri" | argv]) do
    with_operator_errors(fn ->
      with {:ok, opts} <- parse_bootstrap_uri(argv) do
        {:ok, Jason.encode!(BootstrapOps.uri_from_file!(opts.path), pretty: true)}
      end
    end)
  end

  def run(["secret", "init" | argv]) do
    with_operator_errors(fn ->
      with {:ok, opts} <- parse_secret_init(argv) do
        result =
          opts.config
          |> DeploymentConfig.load!()
          |> SecretOps.init!(opts.out_dir, force: opts.force?)

        {:ok, Jason.encode!(result, pretty: true)}
      end
    end)
  end

  def run(["config", "render" | argv]) do
    with_operator_errors(fn ->
      with {:ok, opts} <- parse_config_render(argv) do
        config = DeploymentConfig.load!(opts.config)

        output =
          case opts.format do
            :env ->
              config
              |> DeploymentConfig.render_env(opts.role, opts.secrets_dir)
              |> render_env_text()

            :json ->
              config
              |> DeploymentConfig.render_runtime_json(opts.role, opts.secrets_dir)
              |> Jason.encode!(pretty: true)

            :summary ->
              config
              |> DeploymentConfig.render_summary()
              |> Jason.encode!(pretty: true)
          end

        maybe_write_output(output, opts.out)
      end
    end)
  end

  def run(["fronting", "contract" | argv]) do
    with_operator_errors(fn ->
      with {:ok, opts} <- parse_fronting_contract(argv) do
        {:ok,
         opts.config
         |> DeploymentConfig.load!()
         |> FrontingValidator.contract()
         |> Jason.encode!(pretty: true)}
      end
    end)
  end

  def run(["fronting", "validate" | argv]) do
    with_operator_errors(fn ->
      with {:ok, opts} <- parse_fronting_validate(argv) do
        result =
          case opts.config do
            nil ->
              FrontingValidator.validate(%{host: opts.host, port: opts.port, zone: opts.zone})

            config_path ->
              config = DeploymentConfig.load!(config_path)
              contract = FrontingValidator.contract(config)

              host =
                case opts.host do
                  nil when contract.bind_ip in ["0.0.0.0", "::"] ->
                    raise ArgumentError,
                          "fronting validate with --config needs --host when gateway.bind_ip is wildcard"

                  nil ->
                    parse_ip!(contract.bind_ip)

                  value ->
                    value
                end

              port = opts.port || contract.bind_port
              zone = opts.zone || contract.zone
              FrontingValidator.validate(%{host: host, port: port, zone: zone})
          end

        {:ok, Jason.encode!(result, pretty: true)}
      end
    end)
  end

  def run(["setup", "init" | argv]) do
    with_operator_errors(fn ->
      with {:ok, opts} <- parse_setup_init(argv) do
        {:ok,
         opts.out_dir
         |> SetupWizard.run!(
           force: opts.force?,
           profile: opts.profile,
           bootstrap_uri: opts.bootstrap_uri
         )
         |> Jason.encode!(pretty: true)}
      end
    end)
  end

  def run(_argv), do: {:error, usage()}

  defp parse_bootstrap_generate(argv) do
    {opts, _rest, _invalid} =
      OptionParser.parse(argv, strict: [config: :string, secrets_dir: :string, out: :string])

    {:ok,
     %{
       config: Keyword.fetch!(opts, :config),
       secrets_dir: Keyword.fetch!(opts, :secrets_dir),
       out: Keyword.get(opts, :out)
     }}
  rescue
    KeyError -> {:error, "bootstrap generate requires --config and --secrets-dir"}
  end

  defp parse_bootstrap_uri(argv) do
    {opts, _rest, _invalid} = OptionParser.parse(argv, strict: [path: :string])
    {:ok, %{path: Keyword.fetch!(opts, :path)}}
  rescue
    KeyError -> {:error, "bootstrap uri requires --path"}
  end

  defp parse_secret_init(argv) do
    {opts, _rest, _invalid} =
      OptionParser.parse(argv, strict: [config: :string, out_dir: :string, force: :boolean])

    {:ok,
     %{
       config: Keyword.fetch!(opts, :config),
       out_dir: Keyword.fetch!(opts, :out_dir),
       force?: Keyword.get(opts, :force, false)
     }}
  rescue
    KeyError -> {:error, "secret init requires --config and --out-dir"}
  end

  defp parse_config_render(argv) do
    {opts, _rest, _invalid} =
      OptionParser.parse(argv,
        strict: [
          config: :string,
          role: :string,
          secrets_dir: :string,
          format: :string,
          out: :string
        ]
      )

    format =
      case Keyword.get(opts, :format, "env") do
        "env" -> :env
        "json" -> :json
        "summary" -> :summary
        other -> raise ArgumentError, "unsupported format #{other}"
      end

    config = Keyword.fetch!(opts, :config)

    {role, secrets_dir} =
      case format do
        :summary ->
          {Keyword.get(opts, :role), Keyword.get(opts, :secrets_dir)}

        _ ->
          {Keyword.fetch!(opts, :role), Keyword.fetch!(opts, :secrets_dir)}
      end

    {:ok,
     %{
       config: config,
       role: role,
       secrets_dir: secrets_dir,
       format: format,
       out: Keyword.get(opts, :out)
     }}
  rescue
    KeyError ->
      {:error, "config render requires --config and, for env/json, --role and --secrets-dir"}

    ArgumentError ->
      {:error, "config render format must be env, json, or summary"}
  end

  defp parse_fronting_contract(argv) do
    {opts, _rest, _invalid} = OptionParser.parse(argv, strict: [config: :string])
    {:ok, %{config: Keyword.fetch!(opts, :config)}}
  rescue
    KeyError -> {:error, "fronting contract requires --config"}
  end

  defp parse_fronting_validate(argv) do
    {opts, _rest, _invalid} =
      OptionParser.parse(argv,
        strict: [config: :string, host: :string, port: :integer, zone: :string]
      )

    config = Keyword.get(opts, :config)
    host = parse_optional_ip(Keyword.get(opts, :host))
    port = Keyword.get(opts, :port)
    zone = Keyword.get(opts, :zone)

    if is_nil(config) and (is_nil(host) or is_nil(port) or is_nil(zone)) do
      {:error, "fronting validate requires --config or all of --host, --port, and --zone"}
    else
      {:ok,
       %{
         config: config,
         host: host,
         port: port,
         zone: zone
       }}
    end
  rescue
    ArgumentError -> {:error, "fronting validate host must be a valid IP address"}
  end

  defp parse_setup_init(argv) do
    {opts, _rest, _invalid} =
      OptionParser.parse(argv,
        strict: [out_dir: :string, force: :boolean, profile: :string, bootstrap_uri: :string]
      )

    profile =
      case Keyword.get(opts, :profile, "host") do
        "host" -> :host
        "docker" -> :docker
        other -> raise ArgumentError, "setup init profile must be host or docker, got #{other}"
      end

    {:ok,
     %{
       out_dir: Keyword.fetch!(opts, :out_dir),
       force?: Keyword.get(opts, :force, false),
       profile: profile,
       bootstrap_uri: Keyword.get(opts, :bootstrap_uri)
     }}
  rescue
    KeyError -> {:error, "setup init requires --out-dir"}
    ArgumentError -> {:error, "setup init profile must be host or docker"}
  end

  defp render_env_text(env) do
    env
    |> Enum.sort_by(fn {key, _value} -> key end)
    |> Enum.map_join("\n", fn {key, value} -> "#{key}=#{value}" end)
  end

  defp maybe_write_output(output, nil), do: {:ok, output}

  defp maybe_write_output(output, path) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, output <> "\n")
    {:ok, output}
  end

  defp parse_optional_ip(nil), do: nil
  defp parse_optional_ip(value), do: parse_ip!(value)

  defp parse_ip!(value) do
    case :inet.parse_address(String.to_charlist(value)) do
      {:ok, ip} -> ip
      _ -> raise ArgumentError, "invalid IP address #{value}"
    end
  end

  defp usage do
    """
    usage:
      saffron-operator bootstrap generate --config PATH --secrets-dir DIR [--out PATH]
      saffron-operator bootstrap uri --path PATH
      saffron-operator secret init --config PATH --out-dir DIR [--force]
      saffron-operator config render --config PATH --role owner|forwarder|exit --secrets-dir DIR [--format env|json|summary] [--out PATH]
      saffron-operator fronting contract --config PATH
      saffron-operator fronting validate --config PATH [--host IP] [--port PORT] [--zone ZONE]
      saffron-operator fronting validate --host IP --port PORT --zone ZONE
      saffron-operator setup init --out-dir DIR [--profile host|docker] [--bootstrap-uri URI] [--force]
    """
  end

  defp with_operator_errors(fun) do
    fun.()
  rescue
    error in [ArgumentError, File.Error] -> {:error, Exception.message(error)}
  end
end
