defmodule Yotox.API do
  require Logger

  alias Yotox.MediaFile
  alias Yotox.Upload

  @base_url "https://api.yotoplay.com"
  @client_id "4P2do5RhHDXvCDZDZ6oti27Ft2XdRrzr"

  @type auth_info :: %{
          access_token: String.t(),
          refresh_token: String.t(),
          expires: DateTime.t(),
          id_token: String.t(),
          token_type: String.t(),
          scope: String.t()
        }

  def login(username, password) do
    url = @base_url <> "/auth/token"

    body = [
      audience: @base_url,
      client_id: @client_id,
      grant_type: "password",
      password: password,
      username: username,
      scope: "openid email profile offline_access"
    ]

    res = Req.post!(url, form: body)

    %{
      "access_token" => access_token,
      "refresh_token" => refresh_token,
      "expires_in" => expires_in,
      "id_token" => id_token,
      "token_type" => token_type,
      "scope" => scope
    } = res.body

    expires = DateTime.utc_now() |> DateTime.add(expires_in, :second)

    %{
      access_token: access_token,
      refresh_token: refresh_token,
      expires: expires,
      id_token: id_token,
      token_type: token_type,
      scope: scope
    }
  end

  def refresh_token(auth_info) do
    url = @base_url <> "/auth/token"

    data = [
      client_id: @client_id,
      grant_type: "refresh_token",
      refresh_token: auth_info.refresh_token
    ]

    res = Req.post!(url, form: data)

    %{
      "access_token" => access_token,
      "expires_in" => expires_in,
      "id_token" => id_token,
      "token_type" => token_type
    } = res.body

    expires = DateTime.utc_now() |> DateTime.add(expires_in, :second)

    Map.merge(auth_info, %{
      access_token: access_token,
      expires: expires,
      id_token: id_token,
      token_type: token_type
    })
  end

  defp create_playlist_payload(title, cover_image, chapters, opts) do
    show_overlay? = Keyword.get(opts, :show_overlay?, false)

    {chapters, {duration, file_size}} =
      chapters
      |> Enum.with_index(1)
      |> Enum.map_reduce({0, 0}, fn {chapter, index}, {duration, file_size} ->
        index_str = Integer.to_string(index)

        key = String.pad_leading(index_str, 2, "0")
        overlay_label = if show_overlay?, do: index_str, else: ""

        rendered =
          %{
            display: %{
              icon16x16: "yoto:##{chapter.icon_id}"
            },
            key: key,
            overlayLabel: overlay_label,
            title: chapter.title,
            tracks: [
              %{
                channels: chapter.channels,
                display: %{
                  icon16x16: "yoto:##{chapter.icon_id}"
                },
                duration: chapter.duration,
                fileSize: chapter.file_size,
                format: :aac,
                key: key,
                overlayLabel: overlay_label,
                title: chapter.title,
                trackUrl: "yoto:##{chapter.track_id}",
                type: :audio
              }
            ]
          }

        duration = duration + chapter.duration
        file_size = file_size + chapter.file_size
        {rendered, {duration, file_size}}
      end)

    hours = div(duration, 3600)
    minutes = div(rem(duration, 3600), 60)
    seconds = rem(duration, 60)

    readable_duration = "#{hours}h #{minutes}m #{seconds}s"
    readbale_file_size = Float.round(file_size / 1024 / 1024 * 10, 1)

    %{
      content: %{
        activity: "yoto_Player",
        chapters: chapters,
        config: %{onlineOnly: false},
        restricted: true,
        version: "1"
      },
      metadata: %{
        cover: %{imageL: cover_image},
        media: %{
          duration: duration,
          fileSize: file_size,
          hasStreams: false,
          readableDuration: readable_duration,
          readableFileSize: readbale_file_size
        }
      },
      title: title
    }
  end

  def create_playlist(auth_info, title, image, chapters, opts \\ []) do
    payload = create_playlist_payload(title, image, chapters, opts)

    url = @base_url <> "/content"

    headers = [
      {"authorization", "Bearer " <> auth_info.access_token}
    ]

    Req.post!(url, headers: headers, json: payload)
  end

  def start_upload_file(auth_info, file_path) do
    sha256 = MediaFile.sha256(file_path)
    filename = Path.basename(file_path)

    url = @base_url <> "/media/transcode/audio/uploadUrl"
    query_params = URI.encode_query(%{sha256: sha256, filename: filename})

    headers = [
      {"authorization", "Bearer " <> auth_info.access_token}
    ]

    %{
      "upload" => %{
        "uploadId" => upload_id,
        "uploadUrl" => upload_url
      }
    } = Req.get!(url <> "?" <> query_params, headers: headers).body

    if upload_url do
      headers = [
        {"content-length", File.stat!(file_path).size}
      ]

      Req.put!(upload_url, headers: headers, body: File.stream!(file_path, 10_240))
    end

    upload_id
  end

  @spec check_upload(auth_info :: auth_info, upload_id :: String.t()) ::
          :error | :processing | {:ok, Upload.t()}
  def check_upload(auth_info, upload_id) do
    url = @base_url <> "/media/upload/#{upload_id}/transcoded?loudnorm=false"

    headers = [
      {"authorization", "Bearer " <> auth_info.access_token}
    ]

    res = Req.get!(url, headers: headers)

    case {res.status, res.body} do
      {202, %{"transcode" => %{"erroredAt" => _}}} ->
        %{"transcode" => %{"error" => error}} = res.body
        Logger.warning("Upload #{upload_id} failed with error: #{inspect(error)}")
        :error

      {202, _} ->
        :processing

      {200, _} ->
        %{
          "transcode" => %{
            "transcodedSha256" => track_id,
            "transcodedInfo" => %{
              "channels" => channels,
              "duration" => duration,
              "fileSize" => file_size
            }
          }
        } = res.body

        {:ok,
         %Upload{
           duration: duration,
           channels: channels,
           file_size: file_size,
           track_id: track_id
         }}
    end
  end

  def upload_image(auth_info, file_path) do
    url = @base_url <> "/media/coverImage/user/me/upload?coverType=default"

    headers = [
      {"authorization", "Bearer " <> auth_info.access_token},
      {"content-type", "image/jpeg"},
      {"content-length", File.stat!(file_path).size}
    ]

    Req.post!(url, headers: headers, body: File.stream!(file_path, 10_240))
  end

  def get_library(auth_info) do
    url = @base_url <> "/card/family/library?view=groups&showdeleted=true"
    headers = [{"authorization", "Bearer " <> auth_info.access_token}]
    Req.get!(url, headers: headers)
  end

  def add_card(auth_info, card_id) do
    url = @base_url <> "/card/family/library"
    body = %{cardId: card_id}
    headers = [{"authorization", "Bearer " <> auth_info.access_token}]
    Req.post!(url, headers: headers, json: body)
  end

  def delete_card(auth_info, card_id) do
    url = @base_url <> "/card/family/library/#{card_id}"
    headers = [{"authorization", "Bearer " <> auth_info.access_token}]
    Req.delete!(url, headers: headers)
  end

  def get_card(auth_info, card_id) do
    url = @base_url <> "/card/details/#{card_id}"
    headers = [{"authorization", "Bearer " <> auth_info.access_token}]
    Req.get!(url, headers: headers)
  end

  def upload_icon(auth_info, file_path) do
    url = @base_url <> "/media/displayIcons/user/me/upload"

    headers = [
      {"authorization", "Bearer " <> auth_info.access_token},
      {"content-type", "image/png"},
      {"content-length", File.stat!(file_path).size}
    ]

    res = Req.post!(url, headers: headers, body: File.stream!(file_path, 10_240))
    200 = res.status
    get_in(res.body, ["displayIcon", "mediaId"])
  end

  def get_club_library(auth_info) do
    url = @base_url <> "/card/library/club"
    headers = [{"authorization", "Bearer " <> auth_info.access_token}]
    Req.get!(url, headers: headers)
  end
end
