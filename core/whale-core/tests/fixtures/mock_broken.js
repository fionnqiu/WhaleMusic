const axios = require("axios");

module.exports = {
  platform: "MockBroken",
  version: "0.1.0",
  author: "WhaleTest",
  supportedSearchType: ["music"],
  userVariables: [{ key: "baseUrl", name: "Mock Base URL" }],
  async search(query) {
    if (query === "__INFINITE_LOOP__") {
      // Trigger QuickJS interrupt-handler timeout
      // eslint-disable-next-line no-constant-condition
      while (true) {}
    }
    if (query === "__THROW__") {
      throw new Error("simulated plugin crash");
    }
    return { isEnd: true, data: [] };
  },
  async getMediaSource(musicItem) {
    const vars = env.getUserVariables();
    if (musicItem.id === "dirty_html") {
      return { url: `${vars.baseUrl}/audio/dirty_html` };
    }
    throw new Error("broken media source");
  },
};
