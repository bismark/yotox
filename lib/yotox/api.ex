defmodule Yotox.API do
  require Logger

  alias Yotox.MediaFile
  alias Yotox.Upload

  @base_url "https://api.yotoplay.com"
  @type auth_info :: %{
          access_token: String.t(),
          refresh_token: String.t(),
          expires: DateTime.t(),
          client_id: String.t(),
          scope: String.t(),
          token_type: String.t()
        }

  defdelegate login(), to: Yotox.Auth
  defdelegate refresh_token(auth_info), to: Yotox.Auth, as: :refresh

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
            display: icon_display(Map.get(chapter, :icon_id)),
            key: key,
            overlayLabel: overlay_label,
            title: chapter.title,
            tracks: [
              %{
                channels: chapter.channels,
                display: icon_display(Map.get(chapter, :icon_id)),
                duration: chapter.duration,
                fileSize: chapter.file_size,
                format: chapter.format,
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
    readable_file_size = Float.round(file_size / 1024 / 1024, 1)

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
          readableFileSize: readable_file_size
        }
      },
      title: title
    }
  end

  defp icon_display(icon_id) when icon_id in [nil, ""], do: %{}
  defp icon_display(icon_id), do: %{icon16x16: "yoto:##{icon_id}"}

  def create_playlist(auth_info, title, image, chapters, opts \\ []) do
    payload = create_playlist_payload(title, image, chapters, opts)

    url = @base_url <> "/content"

    headers = [
      {"authorization", "Bearer " <> Yotox.Auth.ensure_fresh(auth_info).access_token}
    ]

    request!(:post, url,
      headers: headers,
      json: payload,
      log_context: "create playlist #{inspect(title)}"
    )
  end

  def start_upload_file(auth_info, file_path) do
    sha256 = MediaFile.sha256(file_path)
    filename = Path.basename(file_path)

    url = @base_url <> "/media/transcode/audio/uploadUrl"
    query_params = URI.encode_query(%{sha256: sha256, filename: filename})

    headers = [
      {"authorization", "Bearer " <> Yotox.Auth.ensure_fresh(auth_info).access_token}
    ]

    %{
      "upload" => %{
        "uploadId" => upload_id,
        "uploadUrl" => upload_url
      }
    } =
      request!(:get, url <> "?" <> query_params,
        headers: headers,
        log_context: "request audio upload for #{inspect(filename)}"
      ).body

    if upload_url do
      headers = [
        {"content-length", File.stat!(file_path).size},
        {"content-type", MIME.from_path(file_path) || "application/octet-stream"}
      ]

      request!(:put, upload_url,
        headers: headers,
        body: File.stream!(file_path, 10_240),
        log_context: "upload audio #{inspect(filename)}"
      )
    end

    upload_id
  end

  @spec check_upload(auth_info :: auth_info, upload_id :: String.t()) ::
          :error | :processing | {:ok, Upload.t()}
  def check_upload(auth_info, upload_id) do
    url = @base_url <> "/media/upload/#{upload_id}/transcoded?loudnorm=false"

    headers = [
      {"authorization", "Bearer " <> Yotox.Auth.ensure_fresh(auth_info).access_token}
    ]

    res = request!(:get, url, headers: headers, log_context: "check transcode #{upload_id}")

    case res.body do
      %{"transcode" => %{"erroredAt" => errored_at} = transcode} when not is_nil(errored_at) ->
        Logger.error(
          sanitize(
            "Yoto transcode failed: upload_id=#{upload_id}#{error_detail(transcode["error"])}",
            headers: headers
          )
        )

        :error

      %{
        "transcode" => %{
          "transcodedSha256" => track_id,
          "transcodedInfo" =>
            %{
              "channels" => channels,
              "duration" => duration,
              "fileSize" => file_size
            } = info
        }
      }
      when is_binary(track_id) and track_id != "" ->
        format = Map.get(info, "format")

        unless is_binary(format) and format != "" do
          raise "Yoto transcode #{upload_id} returned no audio format; refusing to guess the player codec"
        end

        {:ok,
         %Upload{
           duration: duration,
           channels: channels,
           file_size: file_size,
           track_id: track_id,
           format: format
         }}

      _ ->
        :processing
    end
  end

  def upload_image(auth_info, file_path) do
    url = @base_url <> "/media/coverImage/user/me/upload?coverType=default&autoconvert=true"
    content_type = MIME.from_path(file_path) || "image/jpeg"

    headers = [
      {"authorization", "Bearer " <> Yotox.Auth.ensure_fresh(auth_info).access_token},
      {"content-type", content_type},
      {"content-length", File.stat!(file_path).size}
    ]

    request!(:post, url,
      headers: headers,
      body: File.stream!(file_path, 10_240),
      log_context: "upload cover #{inspect(Path.basename(file_path))}"
    )
  end

  @doc "Lists the authenticated user's Make Your Own playlists."
  def get_myo_content(auth_info) do
    headers = [{"authorization", "Bearer " <> Yotox.Auth.ensure_fresh(auth_info).access_token}]
    request!(:get, @base_url <> "/content/mine", headers: headers)
  end

  @doc "Gets owned/shared MYO content. Use playable: false to retain editable media references."
  def get_card(auth_info, card_id, opts \\ []) do
    headers = [{"authorization", "Bearer " <> Yotox.Auth.ensure_fresh(auth_info).access_token}]

    request!(:get, @base_url <> "/content/#{URI.encode_www_form(card_id)}",
      headers: headers,
      params: [playable: Keyword.get(opts, :playable, true)]
    )
  end

  @doc "Updates an existing MYO playlist using its cardId and complete editable content."
  def update_card(auth_info, %{"cardId" => card_id} = payload)
      when is_binary(card_id) and card_id != "" do
    headers = [{"authorization", "Bearer " <> Yotox.Auth.ensure_fresh(auth_info).access_token}]

    request!(:post, @base_url <> "/content",
      headers: headers,
      json: payload,
      log_context: "update playlist #{inspect(card_id)}"
    )
  end

  # Keep entry points so existing scripts get an actionable error before any
  # account mutation, rather than silently falling back to private endpoints.
  def get_library(_auth_info), do: unsupported!("Family library listing")
  def add_card(_auth_info, _card_id), do: unsupported!("Adding a card to the family library")

  def delete_card(_auth_info, _card_id),
    do: unsupported!("Removing a card from the family library")

  def upload_icon(auth_info, file_path) do
    url = @base_url <> "/media/displayIcons/user/me/upload?autoConvert=true"

    headers = [
      {"authorization", "Bearer " <> Yotox.Auth.ensure_fresh(auth_info).access_token},
      {"content-type", MIME.from_path(file_path) || "image/png"},
      {"content-length", File.stat!(file_path).size}
    ]

    res =
      request!(:post, url,
        headers: headers,
        body: File.stream!(file_path, 10_240),
        log_context: "upload icon #{inspect(Path.basename(file_path))}"
      )

    get_in(res.body, ["displayIcon", "mediaId"])
  end

  def get_club_library(_auth_info), do: unsupported!("Club catalog listing")

  defp unsupported!(operation) do
    raise "#{operation} has no endpoint in the published Yoto API reference. " <>
            "Use the Yoto app for library management; use get_myo_content/1 for your MYO playlists."
  end

  defp request!(method, url, opts) do
    {operation, opts} = Keyword.pop(opts, :log_context, "request")
    endpoint = "#{String.upcase(to_string(method))} #{safe_url(url)}"
    context = "#{operation}; #{endpoint}"

    response = perform_request!(method, url, opts, context)

    if response.status not in 200..299 do
      request_id =
        Enum.find_value(["x-request-id", "x-amzn-requestid", "x-correlation-id"], fn name ->
          List.first(Req.Response.get_header(response, name))
        end)

      error_code =
        case response.body do
          %{"error" => %{"code" => code}} when is_binary(code) -> "; code=#{code}"
          _ -> ""
        end

      request_id = if request_id, do: "; request_id=#{request_id}", else: ""
      detail = response.body |> error_detail() |> sanitize(opts) |> String.slice(0, 500)

      scope_hint =
        if response.status == 403 and String.contains?(detail, "required scope") do
          "; run mix yotox.login again to grant the current scopes (refreshing cannot add scopes)"
        else
          ""
        end

      message =
        sanitize(
          "Yoto API request failed (HTTP #{response.status})#{detail}; #{context}#{error_code}#{request_id}#{scope_hint}",
          opts
        )

      Logger.error(message, http_status: response.status)
      raise message
    end

    response
  end

  defp perform_request!(method, url, opts, context) do
    Req.request!(
      Keyword.merge(
        Application.get_env(:yotox, :yoto_req_options, []),
        Keyword.merge(opts, method: method, url: url)
      )
    )
  rescue
    error in [Req.TransportError, Req.HTTPError] ->
      message =
        sanitize("Yoto API transport failed: #{context}; #{Exception.message(error)}", opts)

      Logger.error(message)
      reraise error, __STACKTRACE__
  end

  defp safe_url(url) do
    uri = URI.parse(url)
    URI.to_string(%{uri | query: nil, fragment: nil, userinfo: nil})
  end

  defp sanitize(message, opts) do
    secrets =
      for {name, value} <- Keyword.get(opts, :headers, []),
          String.downcase(to_string(name)) == "authorization",
          secret <- [to_string(value), String.replace_prefix(to_string(value), "Bearer ", "")],
          secret != "",
          do: secret

    message = Enum.reduce(secrets, message, &String.replace(&2, &1, "[REDACTED]"))
    message = Regex.replace(~r{https?://[^\s"'<>]+}, message, &safe_url/1)
    message |> String.replace(~r/[\r\n\t]+/, " ") |> String.slice(0, 2000)
  end

  defp error_detail(%{"error" => %{} = error}), do: error_detail(error)
  defp error_detail(%{"error" => error}) when is_binary(error), do: error_detail(error)
  defp error_detail(%{"message" => message}) when is_binary(message), do: error_detail(message)
  defp error_detail(message) when is_binary(message), do: ": " <> message
  defp error_detail(_), do: ""
end
