defmodule Yotox.LibroFM.Cloudflare do
  @moduledoc """
  Thin wrapper around Cloudflare Pages Direct Upload API.

  Required environment variables:
  - CLOUDFLARE_API_TOKEN
  - CLOUDFLARE_ACCOUNT_ID
  - CLOUDFLARE_PROJECT_NAME
  """

  @base_url "https://api.cloudflare.com/client/v4"

  defp api_token, do: System.fetch_env!("CLOUDFLARE_API_TOKEN")
  defp account_id, do: System.fetch_env!("CLOUDFLARE_ACCOUNT_ID")
  defp project_name, do: System.fetch_env!("CLOUDFLARE_PROJECT_NAME")

  @doc """
  Deploys the current audiobooks HTML to Cloudflare Pages.
  """
  def deploy do
    html = Yotox.LibroFM.Formatter.render_html()
    deploy_files([{"index.html", html, "text/html"}])
  end

  @doc """
  Deploys files to Cloudflare Pages using Direct Upload.
  Files is a list of {path, content, content_type} tuples.
  """
  def deploy_files(files) do
    # Build file info with hashes (Blake3 format matching wrangler)
    file_data =
      Enum.map(files, fn {path, content, content_type} ->
        hash = compute_hash(path, content)
        %{path: path, content: content, content_type: content_type, hash: hash}
      end)

    hashes = Enum.map(file_data, & &1.hash)

    with {:ok, jwt} <- get_upload_token(),
         {:ok, missing} <- check_missing(jwt, hashes),
         :ok <- upload_missing(jwt, file_data, missing),
         :ok <- upsert_hashes(jwt, hashes),
         {:ok, deployment_id} <- create_deployment(file_data) do
      IO.puts("Deployment complete! ID: #{deployment_id}")
      {:ok, deployment_id}
    end
  end

  # Step 1: Get upload JWT (uses API token)
  defp get_upload_token do
    IO.puts("Getting upload token...")
    url = "#{@base_url}/accounts/#{account_id()}/pages/projects/#{project_name()}/upload-token"

    case Req.get(url, headers: api_auth_headers()) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        jwt = get_in(body, ["result", "jwt"])
        IO.puts("Got upload token")
        {:ok, jwt}

      {:ok, %{status: status, body: body}} ->
        {:error, "Get token HTTP #{status}: #{inspect(body)}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Step 2: Check which files need uploading (uses JWT)
  defp check_missing(jwt, hashes) do
    IO.puts("Checking for missing files...")
    url = "#{@base_url}/pages/assets/check-missing"

    case Req.post(url, headers: jwt_headers(jwt), json: %{hashes: hashes}) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        missing = body["result"] || []
        IO.puts("#{length(missing)} of #{length(hashes)} files need uploading")
        {:ok, missing}

      {:ok, %{status: status, body: body}} ->
        {:error, "Check missing HTTP #{status}: #{inspect(body)}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Step 3: Upload missing files (uses JWT)
  defp upload_missing(_jwt, _file_data, []) do
    IO.puts("All files already uploaded")
    :ok
  end

  defp upload_missing(jwt, file_data, missing_hashes) do
    files_to_upload = Enum.filter(file_data, &(&1.hash in missing_hashes))
    IO.puts("Uploading #{length(files_to_upload)} file(s)...")

    url = "#{@base_url}/pages/assets/upload"

    payload =
      Enum.map(files_to_upload, fn %{content: content, content_type: content_type, hash: hash} ->
        %{
          key: hash,
          value: Base.encode64(content),
          metadata: %{contentType: content_type},
          base64: true
        }
      end)

    case Req.post(url, headers: jwt_headers(jwt), json: payload) do
      {:ok, %{status: status}} when status in 200..299 ->
        IO.puts("Upload successful")
        :ok

      {:ok, %{status: status, body: body}} ->
        {:error, "Upload HTTP #{status}: #{inspect(body)}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Step 4: Upsert hashes (uses JWT)
  defp upsert_hashes(jwt, hashes) do
    IO.puts("Finalizing uploads...")
    url = "#{@base_url}/pages/assets/upsert-hashes"

    case Req.post(url, headers: jwt_headers(jwt), json: %{hashes: hashes}) do
      {:ok, %{status: status}} when status in 200..299 ->
        IO.puts("Hashes registered")
        :ok

      {:ok, %{status: status, body: body}} ->
        {:error, "Upsert hashes HTTP #{status}: #{inspect(body)}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Step 5: Create deployment (uses API token)
  defp create_deployment(file_data) do
    IO.puts("Creating deployment...")
    url = "#{@base_url}/accounts/#{account_id()}/pages/projects/#{project_name()}/deployments"

    manifest =
      file_data
      |> Enum.map(fn %{path: path, hash: hash} -> {"/#{path}", hash} end)
      |> Map.new()
      |> Jason.encode!()

    case Req.post(url,
           headers: api_auth_headers(),
           form_multipart: [manifest: manifest, branch: "main"]
         ) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        deployment_id = get_in(body, ["result", "id"])
        project_url = get_in(body, ["result", "url"])
        IO.puts("Deployed to: #{project_url}")
        {:ok, deployment_id}

      {:ok, %{status: status, body: body}} ->
        {:error, "Create deployment HTTP #{status}: #{inspect(body)}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Compute hash matching wrangler's format:
  # blake3(base64(content) + extension).slice(0, 32)
  defp compute_hash(path, content) do
    extension = Path.extname(path) |> String.trim_leading(".")
    data_to_hash = Base.encode64(content) <> extension

    B3.hash(data_to_hash)
    |> Base.encode16(case: :lower)
    |> String.slice(0, 32)
  end

  # API token auth (for account-scoped endpoints)
  defp api_auth_headers do
    [{"authorization", "Bearer #{api_token()}"}]
  end

  # JWT auth (for asset endpoints)
  defp jwt_headers(jwt) do
    [{"authorization", "Bearer #{jwt}"}]
  end
end
