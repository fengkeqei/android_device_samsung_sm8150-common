#!/system/bin/sh
# Seed Now Playing (闻曲知音) defaults on first boot only.
# ASI reads the NNFP index manifest from DeviceConfig; without it the local
# recognizer resolves region "" DB -1 and never matches. Existing values are
# left untouched so later ASI updates / user toggles win.
export PATH=/system/bin:/system/xbin:/vendor/bin:$PATH
ns=device_personalization_services
key=NowPlaying__ambient_music_index_manifest_17_09_02
want="4090:https://storage.googleapis.com/music-iq-db/updatable_db_v4/20261215-000042/manifest.json"
cur="$(cmd device_config get "$ns" "$key" 2>/dev/null)"
case "$cur" in
    ""|null)
        cmd device_config put "$ns" "$key" "$want"
        ;;
esac
cur="$(settings get secure now_playing_enabled 2>/dev/null)"
case "$cur" in
    ""|null)
        settings put secure now_playing_enabled 1
        ;;
esac
