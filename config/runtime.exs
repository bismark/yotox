import Config

if client_id = System.get_env("YOTO_CLIENT_ID") do
  config :yotox, :yoto_client_id, client_id
end
