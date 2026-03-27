defmodule SaffronServer.Operator.SecretOps do
  @moduledoc false

  alias SaffronServer.Operator.DeploymentConfig

  @spec init!(DeploymentConfig.t(), String.t(), keyword()) :: map()
  def init!(config, out_dir, opts \\ []) do
    out_dir = Path.expand(out_dir)
    secrets_dir = Path.join(out_dir, "secrets")
    force? = Keyword.get(opts, :force, false)

    File.mkdir_p!(secrets_dir)

    write_secret!(Path.join(secrets_dir, "gateway_seed.hex"), force?)
    write_secret!(Path.join(secrets_dir, "issuer_seed.hex"), force?)

    for role <- DeploymentConfig.role_names(config) do
      write_secret!(Path.join(secrets_dir, "#{role}_mesh_identity.hex"), force?)
    end

    summary = DeploymentConfig.secret_summary(config, secrets_dir)
    summary_path = Path.join(out_dir, "secret-summary.json")
    File.write!(summary_path, Jason.encode!(summary, pretty: true))

    %{secrets_dir: secrets_dir, summary_path: summary_path, summary: summary}
  end

  defp write_secret!(path, force?) do
    if File.exists?(path) and not force? do
      :ok
    else
      secret =
        :crypto.strong_rand_bytes(32)
        |> Base.encode16(case: :lower)

      File.write!(path, secret <> "\n")
      File.chmod!(path, 0o600)
    end
  end
end
