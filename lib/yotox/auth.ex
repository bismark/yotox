defmodule Yotox.Auth do
  @moduledoc "OAuth authorization code + PKCE authentication for a Yoto public client."

  @redirect_uri "http://127.0.0.1:54387/callback"
  @scope "user:content:manage user:content:view offline_access"
  @token_url "https://login.yotoplay.com/oauth/token"

  def client_id! do
    case Application.get_env(:yotox, :yoto_client_id) do
      id when is_binary(id) and id != "" ->
        id

      _ ->
        raise "Set :yoto_client_id in config/config.exs or YOTO_CLIENT_ID to your public client ID from https://dashboard.yoto.dev/"
    end
  end

  def authorization_request(opts \\ []) do
    verifier = random_token()
    state = random_token()
    client_id = Keyword.get_lazy(opts, :client_id, &client_id!/0)
    redirect_uri = Keyword.get(opts, :redirect_uri, @redirect_uri)
    scope = Keyword.get(opts, :scope, @scope)

    params = %{
      audience: "https://api.yotoplay.com",
      client_id: client_id,
      response_type: "code",
      redirect_uri: redirect_uri,
      scope: scope,
      state: state,
      code_challenge: Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false),
      code_challenge_method: "S256"
    }

    %{
      url: "https://login.yotoplay.com/authorize?" <> URI.encode_query(params),
      verifier: verifier,
      state: state,
      client_id: client_id,
      redirect_uri: redirect_uri,
      scope: scope
    }
  end

  def login(opts \\ []) do
    request = authorization_request(opts)
    uri = URI.parse(request.redirect_uri)

    unless uri.scheme == "http" and uri.host == "127.0.0.1" and
             uri.path == "/callback" and is_nil(uri.query) and is_nil(uri.fragment) and
             is_nil(uri.userinfo) do
      raise ArgumentError, "Yoto CLI callback must be http://127.0.0.1:<port>/callback"
    end

    owner = self()
    ref = make_ref()

    {:ok, server} =
      Bandit.start_link(
        plug: {Yotox.Auth.Callback, {owner, ref, request.state}},
        ip: {127, 0, 0, 1},
        port: uri.port,
        startup_log: false
      )

    try do
      IO.puts("Sign in to Yoto by opening this URL in your browser:\n\n#{request.url}\n")

      receive do
        {^ref, {:ok, code}} ->
          auth = exchange_code(request, code)
          save(auth)
          auth

        {^ref, {:error, _reason}} ->
          raise "Yoto authorization was denied. Run mix yotox.login to try again."
      after
        Keyword.get(opts, :timeout_ms, 300_000) ->
          raise "Yoto login timed out. Run mix yotox.login to try again."
      end
    after
      Supervisor.stop(server)
    end
  end

  def exchange_code(request, code) do
    token_request(
      [
        grant_type: "authorization_code",
        client_id: request.client_id,
        code: code,
        code_verifier: request.verifier,
        redirect_uri: request.redirect_uri
      ],
      %{
        client_id: request.client_id,
        scope: request.scope,
        session_id: random_token()
      }
    )
  end

  def refresh(auth) do
    validate_client!(auth)

    token_request(
      [
        grant_type: "refresh_token",
        client_id: auth.client_id,
        refresh_token: auth.refresh_token
      ],
      auth
    )
  end

  def load do
    auth = read!()
    validate_client!(auth)
    ensure_fresh(auth)
  end

  # API callers may hold an auth map throughout a long audiobook upload. Reuse
  # the latest persisted tokens for that login before rotating a single-use token.
  def ensure_fresh(auth) do
    validate_client!(auth)

    :global.trans({__MODULE__, self()}, fn ->
      auth = latest_session(auth)

      if DateTime.diff(auth.expires, DateTime.utc_now()) <= 30 do
        auth = refresh(auth)
        save(auth)
        auth
      else
        auth
      end
    end)
  end

  def save(auth) do
    path = auth_path()
    temporary = path <> ".tmp-" <> random_token()

    try do
      File.open!(temporary, [:write, :exclusive], fn file ->
        File.chmod!(temporary, 0o600)
        IO.binwrite(file, Jason.encode!(auth))
      end)

      File.rename!(temporary, path)
    after
      File.rm(temporary)
    end

    :ok
  end

  defp read! do
    case File.read(auth_path()) do
      {:ok, json} ->
        # Decode only known keys; never intern arbitrary JSON keys as atoms.
        data = Jason.decode!(json)
        {:ok, expires, _} = DateTime.from_iso8601(data["expires"])

        %{
          access_token: data["access_token"],
          refresh_token: data["refresh_token"],
          expires: expires,
          client_id: data["client_id"],
          session_id: data["session_id"],
          scope: data["scope"],
          token_type: data["token_type"]
        }

      {:error, :enoent} ->
        raise "No Yoto login found. Set YOTO_CLIENT_ID and run mix yotox.login."

      {:error, reason} ->
        raise File.Error, reason: reason, action: "read", path: auth_path()
    end
  end

  defp latest_session(%{session_id: session_id} = auth) when is_binary(session_id) do
    if File.exists?(auth_path()) do
      stored = read!()
      if stored.session_id == session_id, do: stored, else: auth
    else
      auth
    end
  end

  defp latest_session(auth), do: auth

  defp validate_client!(auth) do
    if auth[:client_id] != client_id!() do
      raise "Yoto tokens belong to a legacy or different client. Run mix yotox.login to sign in again."
    end
  end

  defp token_request(form, previous) do
    response =
      Req.post!(
        @token_url,
        Keyword.merge(Application.get_env(:yotox, :yoto_req_options, []),
          form: form,
          retry: false,
          redirect: false
        )
      )

    case response do
      %{status: 200, body: %{"access_token" => access, "refresh_token" => refresh} = body} ->
        # Some responses omit expires_in; the JWT exp is the documented fallback.
        expires =
          case body["expires_in"] do
            seconds when is_integer(seconds) -> DateTime.add(DateTime.utc_now(), seconds)
            _ -> jwt_expiry!(access)
          end

        Map.merge(previous, %{
          access_token: access,
          refresh_token: refresh,
          expires: expires,
          scope: Map.get(body, "scope", previous[:scope]),
          token_type: Map.get(body, "token_type", "Bearer")
        })

      _ ->
        raise "Yoto token request failed (HTTP #{response.status}). Run mix yotox.login to sign in again."
    end
  end

  defp jwt_expiry!(token) do
    [_, payload, _] = String.split(token, ".")
    %{"exp" => seconds} = payload |> Base.url_decode64!(padding: false) |> Jason.decode!()
    DateTime.from_unix!(seconds)
  end

  defp auth_path, do: Application.get_env(:yotox, :yoto_auth_path, ".auth_info")
  defp random_token, do: :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
end

defmodule Yotox.Auth.Callback do
  @moduledoc false
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, {owner, ref, state}) do
    conn = fetch_query_params(conn)

    case {conn.method, conn.request_path, conn.query_params} do
      {"GET", "/callback", %{"state" => ^state, "error" => error}} ->
        conn = respond(conn, 400, "Yoto authorization was denied. Return to your terminal.")
        send(owner, {ref, {:error, error}})
        conn

      {"GET", "/callback", %{"state" => ^state, "code" => code}} when code != "" ->
        conn =
          respond(
            conn,
            200,
            "Authorization received. You can close this tab and return to your terminal."
          )

        send(owner, {ref, {:ok, code}})
        conn

      {"GET", "/callback", _} ->
        respond(conn, 400, "Invalid authorization callback.")

      _ ->
        respond(conn, 404, "Not found.")
    end
  end

  defp respond(conn, status, text) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain")
    |> send_resp(status, text)
  end
end
