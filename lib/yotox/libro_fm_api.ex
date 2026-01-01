defmodule Yotox.LibroFMApi do

  @base_url "https://libro.fm"

  @type auth_info :: %{
    access_token: String.t(),
    created_at: DateTime.t(),
  }

  def login(username, password) do
    url = @base_url <> "/oauth/token"

    body = %{
      grant_type: "password",
      username: username,
      password: password
    }

    res = Req.post!(url, json: body)
    %{"access_token" => access_token, "created_at" => created_at} = res.body

    %{
      access_token: access_token,
      created_at: DateTime.from_unix!(created_at)
    }
  end

  def get_library(auth_info) do
    url = @base_url <> "/api/v10/library"
    headers = [
      {"authorization", "Bearer #{auth_info.access_token}"}
    ]

    res = Req.get!(url, headers: headers)
    res.body
  end

  def get_book(auth_info, book_id) do
    url = @base_url <> "/api/v10/explore/audiobook_details/#{book_id}"
    headers = [
      {"authorization", "Bearer #{auth_info.access_token}"}
    ]

    res = Req.get!(url, headers: headers)
    res.body
  end

  def metadata_by_isbn(auth_info, isbn) do
    url = @base_url <> "/api/v10/users/metadata/by_isbn/#{isbn}"
    headers = [
      {"authorization", "Bearer #{auth_info.access_token}"}
    ]

    res = Req.get!(url, headers: headers)
    res.body
  end

  def purchases(auth_info) do
    url = @base_url <> "/api/v10/users/purchases"
    headers = [
      {"authorization", "Bearer #{auth_info.access_token}"}
    ]
    res = Req.get!(url, headers: headers)
    res.body
  end

  def purchase_info(auth_info, purchase_id) do
    url = @base_url <> "/api/v10/users/purchases/#{purchase_id}"
    headers = [
      {"authorization", "Bearer #{auth_info.access_token}"}
    ]
    res = Req.get!(url, headers: headers)
    res.body
  end
end
