defmodule Yotox.Audible.Login do
  defmodule OAuthHelper do
    require Logger

    @market_place_id "AF2M0KC94RCEA"
    @device_type "A2CZJZGLK2JJVM"

    def create_code_verifier(length \\ 32) do
      :crypto.strong_rand_bytes(length)
      |> Base.url_encode64(padding: false)
    end

    def build_oauth_url(code_verifier) do
      serial = Uniq.UUID.uuid4() |> String.upcase() |> String.replace("-", "")
      client_id = (serial <> "#" <> @device_type) |> Base.encode16(case: :lower)
      code_challenge = :crypto.hash(:sha256, code_verifier) |> Base.url_encode64(padding: false)

      oauth_params = %{
        "openid.oa2.response_type" => "code",
        "openid.oa2.code_challenge_method" => "S256",
        "openid.oa2.code_challenge" => code_challenge,
        "openid.return_to" => "https://www.amazon.com/ap/maplanding",
        "openid.assoc_handle" => "amzn_audible_ios_us",
        "openid.identity" => "http://specs.openid.net/auth/2.0/identifier_select",
        "pageId" => "amzn_audible_ios",
        "accountStatusPolicy" => "P1",
        "openid.claimed_id" => "http://specs.openid.net/auth/2.0/identifier_select",
        "openid.mode" => "checkid_setup",
        "openid.ns.oa2" => "http://www.amazon.com/ap/ext/oauth/2",
        "openid.oa2.client_id" => "device:" <> client_id,
        "openid.ns.pape" => "http://specs.openid.net/extensions/pape/1.0",
        "marketPlaceId" => @market_place_id,
        "openid.oa2.scope" => "device_auth_access",
        "forceMobileLayout" => "true",
        "openid.ns" => "http://specs.openid.net/auth/2.0",
        "openid.pape.max_auth_age" => "0"
      }

      query_string = URI.encode_query(oauth_params)

      {"https://www.amazon.com/ap/signin?" <> query_string, serial}
    end
  end
end
