import Config

config :yotox, ecto_repos: [Yotox.ClubRepo, Yotox.LibraryRepo, Yotox.LibroRepo]

# Put your public Yoto client ID here. YOTO_CLIENT_ID overrides this at runtime.
config :yotox, :yoto_client_id, "tpc_c1amKAGt4cmu9roMqqQaRH"

config :yotox, Yotox.ClubRepo,
  database: "club_cards.sqlite3",
  journal_mode: :wal,
  busy_timeout: 5_000

config :yotox, Yotox.LibraryRepo,
  database: "library_cards.sqlite3",
  journal_mode: :wal,
  busy_timeout: 5_000

config :yotox, Yotox.LibroRepo,
  database: "libro_prices.sqlite3",
  journal_mode: :wal,
  busy_timeout: 5_000

config :yotox, Oban,
  engine: Oban.Engines.Lite,
  repo: Yotox.LibroRepo,
  notifier: Oban.Notifiers.PG,
  peer: Oban.Peers.Global,
  prefix: false,
  queues: [libro: 1],
  plugins: [
    {Oban.Plugins.Cron,
     crontab: [
       # Daily scrape at 6 AM UTC
       {"0 6 * * *", Yotox.LibroFM.Workers.ScheduledScrapeWorker}
     ]},
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(5)}
  ]

config :yotox, YotoxWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  http: [port: 4000],
  secret_key_base: "xH8kZ3vN2mL9pQ4wR7yT1uI6oP0aS5dF8gJ2hK4lM7nB9cV1xZ3mW6qE0rY5tU8i",
  live_view: [signing_salt: "libro_live_salt"],
  render_errors: [formats: [html: YotoxWeb.ErrorHTML]]

config :phoenix, :json_library, Jason
