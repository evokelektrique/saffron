defmodule SaffronServer.Operator.BootstrapOps do
  @moduledoc false

  alias SaffronServer.Bootstrap
  alias SaffronServer.Operator.DeploymentConfig

  @spec generate!(DeploymentConfig.t(), String.t(), String.t() | nil) :: map()
  def generate!(config, secrets_dir, output_path \\ nil) do
    issuer_seed_path = Path.join(Path.expand(secrets_dir), "issuer_seed.hex")

    issuer_seed =
      issuer_seed_path |> File.read!() |> String.trim() |> Base.decode16!(case: :mixed)

    issuer_public_key_hex =
      issuer_seed
      |> SaffronServer.Core.Crypto.ed25519_public_from_seed()
      |> Base.encode16(case: :lower)

    bootstrap =
      Bootstrap.from_source!(
        DeploymentConfig.bootstrap_source_values(config,
          issuer_public_key_hex: issuer_public_key_hex
        ),
        issuer_seed: issuer_seed,
        issuer_signer_id: config.bootstrap.issuer_id,
        issuer_key_id: config.bootstrap.issuer_key_id,
        require_gateway_id: config.gateway.gateway_id,
        require_service_id: config.service.service_id,
        require_carrier: "dns-encrypted",
        require_issuer_scope: config.bootstrap.issuer_id
      )

    output_path = output_path || DeploymentConfig.bootstrap_output_path(config)
    File.mkdir_p!(Path.dirname(output_path))
    File.write!(output_path, bootstrap.canonical_bytes)

    %{
      bootstrap_path: output_path,
      bootstrap_uri: Bootstrap.uri(bootstrap),
      record_id: Bootstrap.record_id(bootstrap),
      subject_id: Bootstrap.subject_id(bootstrap),
      issuer_id: Bootstrap.issuer_scope(bootstrap)
    }
  end

  @spec uri_from_file!(String.t()) :: map()
  def uri_from_file!(path) do
    canonical_bytes = File.read!(path)
    decoded = Jason.decode!(canonical_bytes)

    trusted_signers =
      for signature <- Map.get(decoded, "signatures", []),
          trusted_key <- get_in(decoded, ["payload", "trusted_keys"]) || [],
          signature["key_id"] == trusted_key["key_id"],
          signature["algorithm_id"] == trusted_key["algorithm_id"] do
        %{
          signer_id: signature["signer_id"],
          algorithm_id: signature["algorithm_id"],
          key_id: signature["key_id"],
          public_key: Base.decode16!(trusted_key["public_key_hex"], case: :mixed)
        }
      end

    bootstrap = Bootstrap.from_source!(canonical_bytes, trusted_signers: trusted_signers)

    %{
      bootstrap_path: path,
      bootstrap_uri: Bootstrap.uri(bootstrap),
      record_id: Bootstrap.record_id(bootstrap),
      subject_id: Bootstrap.subject_id(bootstrap),
      issuer_id: Bootstrap.issuer_scope(bootstrap)
    }
  end
end
