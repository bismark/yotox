defmodule Yotox.OfficialAPITest do
  use ExUnit.Case, async: false
  @moduletag capture_log: true
  import ExUnit.CaptureLog
  import Plug.Conn
  alias Yotox.{API, Auth}

  setup do
    {:ok, _} = Application.ensure_all_started(:req)

    path =
      Path.join(System.tmp_dir!(), "yotox-test-#{System.unique_integer([:positive])}.auth_info")

    old_client = Application.get_env(:yotox, :yoto_client_id)
    old_path = Application.get_env(:yotox, :yoto_auth_path)
    old_options = Application.get_env(:yotox, :yoto_req_options)
    old_icon_cache = Application.get_env(:yotox, :yoto_icon_cache_path)
    Application.put_env(:yotox, :yoto_client_id, "test-client")
    Application.put_env(:yotox, :yoto_auth_path, path)
    Application.put_env(:yotox, :yoto_req_options, plug: {Req.Test, __MODULE__}, retry: false)
    Application.put_env(:yotox, :yoto_icon_cache_path, path <> ".icons.json")

    on_exit(fn ->
      if old_client,
        do: Application.put_env(:yotox, :yoto_client_id, old_client),
        else: Application.delete_env(:yotox, :yoto_client_id)

      if old_path,
        do: Application.put_env(:yotox, :yoto_auth_path, old_path),
        else: Application.delete_env(:yotox, :yoto_auth_path)

      if old_options,
        do: Application.put_env(:yotox, :yoto_req_options, old_options),
        else: Application.delete_env(:yotox, :yoto_req_options)

      File.rm(path)
      File.rm(path <> ".icons.json")

      if old_icon_cache,
        do: Application.put_env(:yotox, :yoto_icon_cache_path, old_icon_cache),
        else: Application.delete_env(:yotox, :yoto_icon_cache_path)
    end)

    %{
      path: path,
      auth: %{
        client_id: "test-client",
        session_id: "test-session",
        access_token: "access",
        refresh_token: "refresh",
        expires: DateTime.add(DateTime.utc_now(), 3600)
      }
    }
  end

  test "chapter icon media IDs are reused across calls and isolated by login session", %{
    auth: auth
  } do
    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/media/displayIcons/user/me/upload"
      send(parent, :icon_uploaded)
      Req.Test.json(conn, %{displayIcon: %{mediaId: "saved-icon"}})
    end)

    assert Yotox.ChapterIcon.upload(auth, 1) == "saved-icon"
    assert_received :icon_uploaded
    assert Yotox.ChapterIcon.upload(auth, 1) == "saved-icon"
    refute_received :icon_uploaded

    # Refreshing credentials does not invalidate image references.
    assert Yotox.ChapterIcon.upload(%{auth | access_token: "new-access"}, 1) == "saved-icon"
    refute_received :icon_uploaded

    assert Yotox.ChapterIcon.upload(auth, 2) == "saved-icon"
    assert_received :icon_uploaded
    assert Yotox.ChapterIcon.upload(%{auth | session_id: "another-login"}, 1) == "saved-icon"
    assert_received :icon_uploaded

    bytes = File.read!(Application.fetch_env!(:yotox, :yoto_icon_cache_path))
    refute bytes =~ "access"
    refute bytes =~ "refresh"
    refute bytes =~ "test-session"
    assert map_size(Jason.decode!(bytes)["icons"]) == 3
  end

  test "chapter icons preview never uploads; applying preserves everything except icon references",
       %{auth: auth} do
    Auth.save(auth)
    card = retitle_fixture()
    chapter = hd(card["content"]["chapters"])
    intro = %{chapter | "title" => "Intro Credits"}
    card = put_in(card, ["content", "chapters"], [intro, chapter, chapter])
    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "GET"
      assert fetch_query_params(conn).query_params["playable"] == "false"
      Req.Test.json(conn, %{card: card})
    end)

    output =
      ExUnit.CaptureIO.capture_io(fn ->
        Mix.Tasks.Yotox.ChapterIcons.run(["abc12", "--dry-run"])
      end)

    assert output =~ "2 chapter icons"
    assert output =~ "keep existing icon"

    Req.Test.stub(__MODULE__, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/content/abc12"} ->
          Req.Test.json(conn, %{card: card})

        {"POST", "/media/displayIcons/user/me/upload"} ->
          {:ok, body, conn} = read_body(conn)
          assert body == Yotox.ChapterIcon.png(1)
          assert get_req_header(conn, "content-type") == ["image/png"]
          send(parent, :chapter_icon_uploaded)
          Req.Test.json(conn, %{displayIcon: %{mediaId: "chapter-icon"}})

        {"POST", "/content"} ->
          {:ok, body, conn} = read_body(conn)
          actual = Jason.decode!(body)
          updated = put_in(chapter, ["display", "icon16x16"], "yoto:#chapter-icon")

          updated =
            Map.update!(updated, "tracks", fn tracks ->
              Enum.map(tracks, &put_in(&1, ["display", "icon16x16"], "yoto:#chapter-icon"))
            end)

          expected =
            card
            |> Map.take(~w(cardId title slug content metadata))
            |> put_in(["content", "chapters"], [intro, updated, updated])

          assert actual == expected
          send(parent, :chapter_icons_saved)
          Req.Test.json(conn, %{card: actual})
      end
    end)

    ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Yotox.ChapterIcons.run(["abc12"]) end)
    assert_received :chapter_icon_uploaded
    refute_received :chapter_icon_uploaded
    assert_received :chapter_icons_saved
  end

  test "chapter icon ranges ignore titles and preserve entries outside the range", %{auth: auth} do
    Auth.save(auth)
    original = retitle_fixture()
    chapter = hd(original["content"]["chapters"])
    chapter = Map.put(chapter, "title", "Unhelpful title")
    card = put_in(original, ["content", "chapters"], List.duplicate(chapter, 4))
    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/content/abc12"} ->
          Req.Test.json(conn, %{card: card})

        {"POST", "/media/displayIcons/user/me/upload"} ->
          {:ok, body, conn} = read_body(conn)
          number = Enum.find(1..2, &(body == Yotox.ChapterIcon.png(&1)))
          assert number
          Req.Test.json(conn, %{displayIcon: %{mediaId: "icon-#{number}"}})

        {"POST", "/content"} ->
          {:ok, body, conn} = read_body(conn)
          updated = Jason.decode!(body)["content"]["chapters"]
          assert Enum.at(updated, 0) == chapter
          assert Enum.at(updated, 3) == chapter

          for {entry, n} <- Enum.zip(Enum.slice(updated, 1, 2), 1..2) do
            assert entry["display"]["icon16x16"] == "yoto:#icon-#{n}"

            for track <- entry["tracks"],
                do: assert(track["display"]["icon16x16"] == "yoto:#icon-#{n}")
          end

          send(parent, :range_saved)
          Req.Test.json(conn, %{})
      end
    end)

    args = ["abc12", "--first-chapter-track", "2", "--last-chapter-track", "3"]

    output =
      ExUnit.CaptureIO.capture_io(fn ->
        Mix.Tasks.Yotox.ChapterIcons.run(args ++ ["--dry-run"])
      end)

    assert output =~ "2 chapter icons"
    refute_received :range_saved
    ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Yotox.ChapterIcons.run(args) end)
    assert_received :range_saved

    for args <- [
          ["--first-chapter-track", "2"],
          ["--first-chapter-track", "0", "--last-chapter-track", "3"],
          ["--first-chapter-track", "3", "--last-chapter-track", "2"],
          ["--first-chapter-track", "1", "--last-chapter-track", "5"]
        ] do
      assert_raise Mix.Error, fn -> Mix.Tasks.Yotox.ChapterIcons.run(["abc12" | args]) end
    end
  end

  test "retitle updates only titles and uses stable media references", %{auth: auth} do
    Auth.save(auth)
    card = retitle_fixture()
    {expected, changes} = Yotox.PlaylistTitles.plan(card)
    assert length(changes) == 2

    assert get_in(expected, ["content", "chapters", Access.at(0), "title"]) ==
             "Chapter 1: Heather And Picket Catch A Star"

    original_chapter = hd(card["content"]["chapters"])
    updated_chapter = hd(expected["content"]["chapters"])

    assert Map.drop(updated_chapter, ["title", "tracks"]) ==
             Map.drop(original_chapter, ["title", "tracks"])

    assert Map.delete(hd(updated_chapter["tracks"]), "title") ==
             Map.delete(hd(original_chapter["tracks"]), "title")

    assert expected["metadata"] == card["metadata"]
    assert expected["content"]["config"] == card["content"]["config"]
    refute Map.has_key?(expected, "userId")

    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/content/abc12"} ->
          assert fetch_query_params(conn).query_params["playable"] == "false"
          Req.Test.json(conn, %{card: card})

        {"POST", "/content"} ->
          {:ok, body, conn} = read_body(conn)
          assert Jason.decode!(body) == expected
          send(parent, :updated_existing_playlist)
          Req.Test.json(conn, %{card: expected})
      end
    end)

    ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Yotox.Retitle.run(["abc12"]) end)
    assert_received :updated_existing_playlist
    assert {^expected, []} = Yotox.PlaylistTitles.plan(expected)
  end

  test "retitle preview and already clean playlists never write", %{auth: auth} do
    Auth.save(auth)
    card = retitle_fixture()

    for {args, response_card} <- [
          {["abc12", "--dry-run"], card},
          {["abc12"], elem(Yotox.PlaylistTitles.plan(card), 0)}
        ] do
      Req.Test.stub(__MODULE__, fn conn ->
        assert conn.method == "GET"
        assert conn.request_path == "/content/abc12"
        Req.Test.json(conn, %{card: response_card})
      end)

      ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Yotox.Retitle.run(args) end)
    end
  end

  test "format repair changes only uploaded track formats", %{auth: auth} do
    Auth.save(auth)
    card = retitle_fixture()

    expected =
      card
      |> Map.take(~w(cardId title slug content metadata))
      |> put_in(["content", "chapters", Access.at(0), "tracks", Access.at(0), "format"], "opus")

    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/content/abc12"} ->
          assert fetch_query_params(conn).query_params["playable"] == "false"
          Req.Test.json(conn, %{card: card})

        {"POST", "/content"} ->
          {:ok, body, conn} = read_body(conn)
          assert Jason.decode!(body) == expected
          send(parent, :repaired_formats)
          Req.Test.json(conn, %{card: expected})
      end
    end)

    ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Yotox.SetFormat.run(["abc12", "opus"]) end)
    assert_received :repaired_formats
  end

  test "format preview, matching formats, and streaming audio never write", %{auth: auth} do
    Auth.save(auth)
    card = retitle_fixture()

    for args <- [["abc12", "opus", "--dry-run"], ["abc12", "aac"]] do
      Req.Test.stub(__MODULE__, fn conn ->
        assert conn.method == "GET"
        Req.Test.json(conn, %{card: card})
      end)

      ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Yotox.SetFormat.run(args) end)
    end

    streaming =
      put_in(
        card,
        ["content", "chapters", Access.at(0), "tracks", Access.at(0), "trackUrl"],
        "https://example.com/live.mp3"
      )

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "GET"
      Req.Test.json(conn, %{card: streaming})
    end)

    assert_raise Mix.Error, ~r/not uploaded MYO audio/, fn ->
      Mix.Tasks.Yotox.SetFormat.run(["abc12", "opus"])
    end
  end

  defp retitle_fixture do
    %{
      "cardId" => "abc12",
      "title" => "The Green Ember",
      "userId" => "server-owned",
      "metadata" => %{"cover" => %{"imageL" => "https://example.com/cover.png"}},
      "content" => %{
        "config" => %{"resumeTimeout" => 2_592_000},
        "chapters" => [
          %{
            "key" => "01",
            "title" => "chapter 1_Heather And Picket Catch A Star",
            "display" => %{},
            "tracks" => [
              %{
                "key" => "01",
                "title" => "chapter 1_Heather And Picket Catch A Star",
                "trackUrl" => "yoto:#existing-audio",
                "duration" => 737,
                "display" => %{},
                "type" => "audio",
                "format" => "aac"
              }
            ]
          }
        ]
      }
    }
  end

  test "authorization uses PKCE, state, own client and MYO scopes" do
    request = Auth.authorization_request()
    params = request.url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert params["client_id"] == "test-client"
    assert params["response_type"] == "code"
    assert params["redirect_uri"] == "http://127.0.0.1:54387/callback"
    assert params["scope"] == "user:content:manage user:content:view offline_access"
    assert params["state"] == request.state

    assert params["code_challenge"] ==
             Base.url_encode64(:crypto.hash(:sha256, request.verifier), padding: false)

    refute Auth.authorization_request().state == request.state
  end

  test "missing scopes explain that a new login is required", %{auth: auth} do
    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> put_status(403)
      |> Req.Test.json(%{
        error: %{
          code: "forbidden",
          message:
            "User does not have required scope(s): 'user:content:view', 'family:library:view'"
        }
      })
    end)

    assert_raise RuntimeError, ~r/run mix yotox.login again/, fn ->
      API.get_card(auth, "6kRvX", playable: false)
    end
  end

  test "callback rejects missing/wrong state without completing login" do
    ref = make_ref()

    for query <- ["code=secret", "state=wrong&code=secret", "state=expected"] do
      conn =
        Plug.Test.conn(:get, "/callback?#{query}")
        |> Auth.Callback.call({self(), ref, "expected"})

      assert conn.status == 400
      refute_received {^ref, _}
    end
  end

  test "callback accepts matching state and handles denial" do
    ref = make_ref()

    conn =
      Plug.Test.conn(:get, "/callback?state=expected&code=code")
      |> Auth.Callback.call({self(), ref, "expected"})

    assert conn.status == 200
    assert_received {^ref, {:ok, "code"}}

    conn =
      Plug.Test.conn(:get, "/callback?state=expected&error=access_denied")
      |> Auth.Callback.call({self(), ref, "expected"})

    assert conn.status == 400
    assert_received {^ref, {:error, "access_denied"}}
  end

  test "authorization code exchange uses official token endpoint and PKCE verifier" do
    request = Auth.authorization_request()

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.host == "login.yotoplay.com"
      assert conn.request_path == "/oauth/token"
      {:ok, body, conn} = read_body(conn)
      params = URI.decode_query(body)
      assert params["grant_type"] == "authorization_code"
      assert params["code_verifier"] == request.verifier
      assert params["code"] == "code"
      refute Map.has_key?(params, "client_secret")

      Req.Test.json(conn, %{
        access_token: "new-access",
        refresh_token: "new-refresh",
        expires_in: 3600
      })
    end)

    auth = Auth.exchange_code(request, "code")
    assert auth.access_token == "new-access"
    assert auth.client_id == "test-client"
  end

  test "expired tokens rotate once and persist for callers holding old auth", %{
    auth: auth,
    path: path
  } do
    auth = %{auth | expires: DateTime.add(DateTime.utc_now(), -10)}
    Auth.save(auth)

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = read_body(conn)
      assert URI.decode_query(body)["refresh_token"] == "refresh"
      send(self(), :refreshed)

      Req.Test.json(conn, %{
        access_token: "new-access",
        refresh_token: "rotated-refresh",
        expires_in: 3600
      })
    end)

    refreshed = Auth.load()
    assert refreshed.refresh_token == "rotated-refresh"
    assert Jason.decode!(File.read!(path))["refresh_token"] == "rotated-refresh"
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    assert_received :refreshed
    assert Auth.ensure_fresh(auth).access_token == "new-access"
    refute_received :refreshed
  end

  test "legacy and different-client tokens require reauthentication", %{auth: auth} do
    for client <- [nil, "another-client"] do
      Auth.save(%{auth | client_id: client})
      assert_raise RuntimeError, ~r/legacy or different client/, &Auth.load/0
    end
  end

  test "token errors omit response secrets and leave saved tokens intact", %{
    auth: auth,
    path: path
  } do
    auth = %{auth | expires: DateTime.add(DateTime.utc_now(), -10)}
    Auth.save(auth)
    before = File.read!(path)

    Req.Test.stub(__MODULE__, fn conn ->
      conn |> put_status(400) |> Req.Test.json(%{error: "sensitive-response"})
    end)

    error = assert_raise RuntimeError, ~r/HTTP 400/, &Auth.load/0
    refute error.message =~ "sensitive-response"
    assert File.read!(path) == before
  end

  test "content lookup uses public content route and playable URLs", %{auth: auth} do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/content/card-id"
      assert fetch_query_params(conn).query_params["playable"] == "true"
      assert get_req_header(conn, "authorization") == ["Bearer access"]
      Req.Test.json(conn, %{card: %{cardId: "card-id"}})
    end)

    assert API.get_card(auth, "card-id").status == 200
  end

  test "transcode responses cover pending, completed and failed", %{auth: auth} do
    Req.Test.stub(__MODULE__, fn conn -> Req.Test.json(conn, %{transcode: %{}}) end)
    assert API.check_upload(auth, "upload") == :processing

    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        transcode: %{
          transcodedSha256: "hash",
          transcodedInfo: %{channels: "stereo", duration: 12, fileSize: 1024, format: "opus"}
        }
      })
    end)

    assert {:ok, %{track_id: "hash", duration: 12, format: "opus"}} =
             API.check_upload(auth, "upload")

    Req.Test.stub(__MODULE__, fn conn ->
      conn |> put_status(202) |> Req.Test.json(%{transcode: %{erroredAt: "now", error: "failed"}})
    end)

    assert API.check_upload(auth, "upload") == :error
  end

  test "completed transcodes without a format are rejected rather than guessed", %{auth: auth} do
    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        transcode: %{
          transcodedSha256: "hash",
          transcodedInfo: %{channels: "mono", duration: 12, fileSize: 1024}
        }
      })
    end)

    assert_raise RuntimeError, ~r/returned no audio format/, fn ->
      API.check_upload(auth, "upload")
    end
  end

  test "private endpoints fail without making network calls", %{auth: auth} do
    for call <- [
          fn -> API.get_library(auth) end,
          fn -> API.get_club_library(auth) end,
          fn -> API.add_card(auth, "id") end,
          fn -> API.delete_card(auth, "id") end
        ] do
      assert_raise RuntimeError, ~r/no endpoint in the published/, call
    end

    assert_raise RuntimeError, ~r/add-to-library is unavailable/, fn ->
      Yotox.LibroFM.YotoImporter.import(add_to_library?: true, source_dir: "/unused")
    end
  end

  test "audio uploads send MIME type without forwarding bearer credentials", %{
    auth: auth,
    path: path
  } do
    audio_path = path <> ".mp3"
    File.write!(audio_path, "audio")
    on_exit(fn -> File.rm(audio_path) end)

    Req.Test.stub(__MODULE__, fn conn ->
      case conn.method do
        "GET" ->
          assert conn.request_path == "/media/transcode/audio/uploadUrl"

          assert fetch_query_params(conn).query_params["sha256"] ==
                   Yotox.MediaFile.sha256(audio_path)

          Req.Test.json(conn, %{
            upload: %{uploadId: "upload", uploadUrl: "https://uploads.example.com/audio"}
          })

        "PUT" ->
          assert conn.host == "uploads.example.com"
          assert get_req_header(conn, "content-type") == ["audio/mpeg"]
          assert get_req_header(conn, "authorization") == []
          {:ok, "audio", conn} = read_body(conn)
          send(self(), :uploaded)
          send_resp(conn, 200, "")
      end
    end)

    assert API.start_upload_file(auth, audio_path) == "upload"
    assert_received :uploaded

    # A null upload URL means Yoto already has this checksum.
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "GET"
      Req.Test.json(conn, %{upload: %{uploadId: "existing", uploadUrl: nil}})
    end)

    assert API.start_upload_file(auth, audio_path) == "existing"
  end

  test "API errors raise before a failed upload can be treated as successful", %{auth: auth} do
    Req.Test.stub(__MODULE__, fn conn ->
      conn |> put_status(403) |> Req.Test.json(%{error: "forbidden"})
    end)

    assert_raise RuntimeError, ~r/HTTP 403/, fn -> API.get_myo_content(auth) end
  end

  test "local M4A import supports default, title-based, and range-based chapter icons", %{
    auth: auth,
    path: path
  } do
    source = path <> "-source"
    working = path <> "-working"
    File.mkdir_p!(source)

    File.write!(
      Path.join(source, "003_chapter 1_Heather And Picket Catch A Star.m4a"),
      "audio fixture"
    )

    cover = Path.join(source, "cover.jpg")
    File.write!(cover, "cover fixture")
    Auth.save(auth)

    on_exit(fn ->
      File.rm_rf(source)
      File.rm_rf(working)
    end)

    for icon_opts <- [[], [chapter_icons?: true], [first_chapter_track: 1, last_chapter_track: 1]] do
      expected_display =
        if icon_opts == [], do: %{}, else: %{"icon16x16" => "yoto:#generated-chapter"}

      Req.Test.stub(__MODULE__, fn conn ->
        case conn.request_path do
          "/media/displayIcons/user/me/upload" ->
            refute icon_opts == []
            {:ok, body, conn} = read_body(conn)
            assert body == Yotox.ChapterIcon.png(1)
            Req.Test.json(conn, %{displayIcon: %{mediaId: "generated-chapter"}})

          "/media/coverImage/user/me/upload" ->
            Req.Test.json(conn, %{coverImage: %{mediaUrl: "https://example.com/cover.jpg"}})

          "/media/transcode/audio/uploadUrl" ->
            Req.Test.json(conn, %{upload: %{uploadId: "upload", uploadUrl: nil}})

          "/media/upload/upload/transcoded" ->
            Req.Test.json(conn, %{
              transcode: %{
                transcodedSha256: "audio-id",
                transcodedInfo: %{
                  channels: "stereo",
                  duration: 12,
                  fileSize: 1024,
                  format: "opus"
                }
              }
            })

          "/content" ->
            {:ok, body, conn} = read_body(conn)
            playlist = Jason.decode!(body)
            assert playlist["title"] == "The Green Ember"
            [chapter] = playlist["content"]["chapters"]
            assert chapter["title"] == "Chapter 1: Heather And Picket Catch A Star"
            assert hd(chapter["tracks"])["title"] == chapter["title"]
            assert chapter["display"] == expected_display
            assert hd(chapter["tracks"])["display"] == expected_display
            assert hd(chapter["tracks"])["trackUrl"] == "yoto:#audio-id"
            assert hd(chapter["tracks"])["format"] == "opus"
            Req.Test.json(conn, %{card: %{cardId: "new-card"}})
        end
      end)

      ExUnit.CaptureIO.capture_io(fn ->
        result =
          Yotox.LibroFM.YotoImporter.import(
            Keyword.merge(
              [
                source_dir: source,
                title: "The Green Ember",
                cover_image: cover,
                working_dir: working
              ],
              icon_opts
            )
          )

        assert result.card_id == "new-card"
        assert result.track_count == 1
      end)
    end

    Req.Test.stub(__MODULE__, fn _conn -> flunk("Invalid ranges must fail before any uploads") end)

    assert_raise ArgumentError, ~r/exceeds the 1 audio files/, fn ->
      ExUnit.CaptureIO.capture_io(fn ->
        Yotox.LibroFM.YotoImporter.import(
          source_dir: source,
          cover_image: cover,
          working_dir: working,
          first_chapter_track: 1,
          last_chapter_track: 2
        )
      end)
    end

    assert Path.wildcard(Path.join(working, "**/icon.png")) == []
  end

  test "parallel audio uploads are bounded, retain order, and never create a partial playlist", %{
    auth: auth,
    path: path
  } do
    Auth.save(auth)
    source = path <> "-parallel-source"
    working = path <> "-parallel-working"
    File.mkdir_p!(source)
    for n <- 1..4, do: File.write!(Path.join(source, "#{n}_track.m4a"), "audio #{n}")
    cover = Path.join(source, "cover.jpg")
    File.write!(cover, "cover")

    on_exit(fn ->
      File.rm_rf(source)
      File.rm_rf(working)
    end)

    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      case conn.request_path do
        "/media/coverImage/user/me/upload" ->
          Req.Test.json(conn, %{coverImage: %{mediaUrl: "https://example.com/cover.jpg"}})

        "/media/transcode/audio/uploadUrl" ->
          filename = fetch_query_params(conn).query_params["filename"]
          {n, _} = Integer.parse(filename)
          send(parent, {:upload_started, n, self()})

          if n <= 2 do
            receive do
              :continue_upload -> :ok
            after
              5_000 -> flunk("Test did not release upload worker")
            end
          end

          Req.Test.json(conn, %{upload: %{uploadId: "upload-#{n}", uploadUrl: nil}})

        "/media/upload/upload-" <> suffix ->
          {n, _} = Integer.parse(suffix)
          send(parent, {:transcoded, n})

          Req.Test.json(conn, %{
            transcode: %{
              transcodedSha256: "audio-#{n}",
              transcodedInfo: %{channels: "mono", duration: n, fileSize: 1024, format: "opus"}
            }
          })

        "/content" ->
          {:ok, body, conn} = read_body(conn)
          chapters = Jason.decode!(body)["content"]["chapters"]

          assert Enum.map(chapters, &hd(&1["tracks"])["trackUrl"]) ==
                   Enum.map(1..4, &"yoto:#audio-#{&1}")

          send(parent, :parallel_playlist_saved)
          Req.Test.json(conn, %{card: %{cardId: "parallel-card"}})
      end
    end)

    opts = [source_dir: source, cover_image: cover, working_dir: working, upload_concurrency: 2]

    task =
      Task.async(fn ->
        ExUnit.CaptureIO.capture_io(fn ->
          assert Yotox.LibroFM.YotoImporter.import(opts).card_id == "parallel-card"
        end)
      end)

    assert_receive {:upload_started, 1, first}, 3_000
    assert_receive {:upload_started, 2, second}, 3_000
    refute_receive {:upload_started, _, _}, 50
    send(second, :continue_upload)
    assert_receive {:transcoded, 4}, 3_000
    refute_received :parallel_playlist_saved
    send(first, :continue_upload)
    Task.await(task, 5_000)
    assert_received :parallel_playlist_saved

    Req.Test.stub(__MODULE__, fn conn ->
      case conn.request_path do
        "/media/coverImage/user/me/upload" ->
          Req.Test.json(conn, %{coverImage: %{mediaUrl: "https://example.com/cover.jpg"}})

        "/media/transcode/audio/uploadUrl" ->
          conn |> put_status(400) |> Req.Test.json(%{error: %{message: "Rejected audio"}})

        "/content" ->
          flunk("Failed uploads must not create a playlist")
      end
    end)

    ExUnit.CaptureIO.capture_io(fn ->
      assert_raise RuntimeError, ~r/Rejected audio/, fn ->
        Yotox.LibroFM.YotoImporter.import(opts)
      end
    end)
  end

  test "API errors include Yoto's validation message", %{auth: auth} do
    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> put_status(400)
      |> Req.Test.json(%{error: %{code: "bad-request", message: "Invalid image file"}})
    end)

    assert_raise RuntimeError, ~r/HTTP 400.*Invalid image file/, fn ->
      API.get_myo_content(auth)
    end
  end

  test "HTTP failures log context and request ID without credentials", %{auth: auth, path: path} do
    image = path <> ".png"
    File.write!(image, "image fixture")
    on_exit(fn -> File.rm(image) end)

    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> put_resp_header("x-request-id", "request-123")
      |> put_status(400)
      |> Req.Test.json(%{
        error: %{
          code: "bad-request",
          message:
            "Invalid image\nBearer access https://uploads.example.com/icon?signature=secret#fragment"
        }
      })
    end)

    log =
      capture_log(fn ->
        error = assert_raise RuntimeError, ~r/HTTP 400/, fn -> API.upload_icon(auth, image) end
        refute error.message =~ "Bearer access"
        refute error.message =~ "signature=secret"
      end)

    assert log =~ "upload icon"
    assert log =~ Path.basename(image)
    assert log =~ "POST https://api.yotoplay.com/media/displayIcons/user/me/upload"
    assert log =~ "Invalid image"
    assert log =~ "code=bad-request"
    assert log =~ "request_id=request-123"
    assert log =~ "[REDACTED]"
    refute log =~ "Bearer access"
    refute log =~ "signature=secret"
    refute log =~ "#fragment"
  end

  test "transport failures are logged and preserve their type for retries", %{auth: auth} do
    Req.Test.stub(__MODULE__, fn conn -> Req.Test.transport_error(conn, :timeout) end)

    log =
      capture_log(fn ->
        assert_raise Req.TransportError, fn -> API.get_myo_content(auth) end
      end)

    assert log =~ "Yoto API transport failed"
    assert log =~ "GET https://api.yotoplay.com/content/mine"
    assert log =~ "timeout"
  end

  test "custom icons use raw image bytes and explicit playlist icons are preserved", %{
    auth: auth,
    path: path
  } do
    image = path <> ".png"
    File.write!(image, "image fixture")
    on_exit(fn -> File.rm(image) end)

    Req.Test.stub(__MODULE__, fn conn ->
      case conn.request_path do
        "/media/displayIcons/user/me/upload" ->
          assert get_req_header(conn, "content-type") == ["image/png"]
          {:ok, "image fixture", conn} = read_body(conn)
          Req.Test.json(conn, %{displayIcon: %{mediaId: "custom-icon"}})

        "/content" ->
          {:ok, body, conn} = read_body(conn)
          [chapter] = Jason.decode!(body)["content"]["chapters"]
          assert chapter["display"]["icon16x16"] == "yoto:#custom-icon"
          assert hd(chapter["tracks"])["display"]["icon16x16"] == "yoto:#custom-icon"
          Req.Test.json(conn, %{card: %{cardId: "card"}})
      end
    end)

    assert API.upload_icon(auth, image) == "custom-icon"

    track = %Yotox.Track{
      title: "Chapter",
      icon_id: "custom-icon",
      duration: 12,
      file_size: 1024,
      track_id: "audio",
      channels: "stereo"
    }

    assert API.create_playlist(auth, "Custom", "https://example.com/cover.jpg", [track]).status ==
             200
  end

  test "import failures identify the failed stage and filename", %{auth: auth, path: path} do
    source = path <> "-source"
    working = path <> "-working"
    File.mkdir_p!(source)
    File.write!(Path.join(source, "chapter.m4a"), "audio fixture")
    cover = Path.join(source, "cover.jpg")
    File.write!(cover, "cover fixture")
    Auth.save(auth)

    on_exit(fn ->
      File.rm_rf(source)
      File.rm_rf(working)
    end)

    Req.Test.stub(__MODULE__, fn conn ->
      conn |> put_status(400) |> Req.Test.json(%{error: %{message: "Invalid cover"}})
    end)

    log =
      capture_log(fn ->
        ExUnit.CaptureIO.capture_io(fn ->
          assert_raise RuntimeError, ~r/Invalid cover/, fn ->
            Yotox.LibroFM.YotoImporter.import(
              source_dir: source,
              cover_image: cover,
              working_dir: working
            )
          end
        end)
      end)

    assert log =~ "Yoto import failed during upload cover"
    assert log =~ "cover.jpg"
  end

  test "login timeout closes its loopback listener and preserves existing tokens", %{
    auth: auth,
    path: path
  } do
    {:ok, _} = Application.ensure_all_started(:bandit)
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    Auth.save(auth)
    before = File.read!(path)

    ExUnit.CaptureIO.capture_io(fn ->
      assert_raise RuntimeError, ~r/login timed out/, fn ->
        Auth.login(timeout_ms: 1, redirect_uri: "http://127.0.0.1:#{port}/callback")
      end
    end)

    assert {:error, :econnrefused} = :gen_tcp.connect({127, 0, 0, 1}, port, [], 1000)
    assert File.read!(path) == before
  end

  test "JWT expiry is used when expires_in is absent" do
    expiry = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_unix()

    jwt =
      "header." <>
        Base.url_encode64(Jason.encode!(%{exp: expiry}), padding: false) <> ".signature"

    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{access_token: jwt, refresh_token: "refresh"})
    end)

    auth = Auth.exchange_code(Auth.authorization_request(), "code")
    assert DateTime.to_unix(auth.expires) == expiry
  end
end
