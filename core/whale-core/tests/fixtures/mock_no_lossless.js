const axios = require("axios");

module.exports = {
  platform: "MockNoLossless",
  version: "1.0.0",
  author: "WhaleTest",
  supportedSearchType: ["music"],
  userVariables: [{ key: "baseUrl", name: "Mock Base URL" }],
  async search(query, page, type) {
    const vars = env.getUserVariables();
    const res = await axios.get(`${vars.baseUrl}/no_lossless/search`, {
      params: { q: query, page, type },
    });
    return res.data;
  },
  async getMediaSource(musicItem, quality) {
    if (quality === "super" || quality === "high") {
      return null;
    }
    const vars = env.getUserVariables();
    return {
      url: `${vars.baseUrl}/audio/standard.mp3`,
      headers: { "X-Mock-Source": "no-lossless" },
    };
  },
};
