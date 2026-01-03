defmodule YotoxWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :yotox

  @session_options [
    store: :cookie,
    key: "_yotox_key",
    signing_salt: "libro_salt",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: false

  # Serve phoenix.js from the phoenix package
  plug Plug.Static,
    at: "/assets/phoenix",
    from: {:phoenix, "priv/static"}

  # Serve phoenix_live_view.js from the phoenix_live_view package
  plug Plug.Static,
    at: "/assets/phoenix_live_view",
    from: {:phoenix_live_view, "priv/static"}

  plug Plug.Session, @session_options
  plug YotoxWeb.Router
end
