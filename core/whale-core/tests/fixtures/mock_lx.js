/**
 * @name MockLX音源
 * @description Standard LX custom source used for WhaleMusic core integration tests
 * @version 1.0.0
 * @author WhaleMusic Tests
 */

const { EVENT_NAMES, on, send, utils, env, version } = globalThis.lx

if (!env || !version) throw new Error("lx host missing env/version")

const token = utils.buffer.bufToString(utils.buffer.from("whale", "utf-8"), "base64")
if (token !== "d2hhbGU=") throw new Error("lx.utils.buffer mismatch")

on(EVENT_NAMES.request, async ({ source, action, info }) => {
  if (action === "musicUrl") {
    if (!info || !info.musicInfo) throw new Error("musicInfo missing")
    const songId = info.musicInfo.songmid || info.musicInfo.id || "unknown"
    return `https://cdn.example.invalid/${source}/${info.type}/${songId}.mp3`
  }
  if (action === "lyric") {
    return {
      lyric: "[00:01.00]LX 歌词",
      tlyric: "[00:01.00]LX Lyric"
    }
  }
  throw new Error(`unsupported action: ${action}`)
})

send(EVENT_NAMES.inited, {
  openDevTools: false,
  sources: {
    wy: {
      name: "网易云音乐",
      type: "music",
      actions: ["musicUrl", "lyric"],
      qualitys: ["128k", "320k", "flac"],
    },
    tx: {
      name: "QQ音乐",
      type: "music",
      actions: ["musicUrl"],
      qualitys: ["128k", "320k"],
    },
  },
})
