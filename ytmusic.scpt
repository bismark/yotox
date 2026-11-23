tell application "Cocomelon\ Radio"
    set found to false
    set youtubeURL to "music.youtube.com"

    repeat with t in (tabs of windows)
        if (URL of t contains youtubeURL) then
            set found to true
            tell t to do JavaScript "document.querySelector('#play-pause-button').click();"
            exit repeat
        end if
    end repeat

    if not found then
        display notification "YouTube Music tab not found in Safari" with title "YouTube Control"
    end if
end tell
