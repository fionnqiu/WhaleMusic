const axios = require("axios");
const cheerio = require("cheerio");
const CryptoJS = require("crypto-js");
const dayjs = require("dayjs");
const he = require("he");
const qs = require("qs");

module.exports = {
  platform: "MockFull",
  version: "1.2.0",
  author: "WhaleTest",
  srcUrl: "https://example.invalid/mock_full.js",
  primaryKey: ["id"],
  supportedSearchType: ["music", "artist", "album", "sheet"],
  userVariables: [
    { key: "apiToken", name: "API Token", hint: "Secret token", secret: true },
    { key: "baseUrl", name: "Mock Base URL" }
  ],
  async search(query, page, type) {
    const vars = env.getUserVariables();
    const base = vars.baseUrl;
    const token = vars.apiToken || "";
    const sig = CryptoJS.MD5(`${query}:${page}:${token}`).toString();
    const queryStr = qs.stringify({ q: query, page, type, sig });
    console.log(`Cookie: secret_cookie=xyz Authorization: Bearer ${token} date=${dayjs("2026-12-08").format("YYYY-MM-DD")}`);

    const res = await axios.get(`${base}/search?${queryStr}`, {
      headers: { Authorization: `Bearer ${token}` }
    });
    const $ = cheerio.load(res.data.html || "<div></div>");
    const parsedTitle = he.decode($(".title").text() || query);

    if (type === "music") {
      return {
        isEnd: true,
        data: (res.data.items || []).map((item) => ({
          ...item,
          title: item.title || parsedTitle,
        })),
      };
    }
    return { isEnd: true, data: res.data.items || [] };
  },
  async getMediaSource(musicItem, quality) {
    const vars = env.getUserVariables();
    const base = vars.baseUrl;
    const res = await axios.get(`${base}/media`, {
      params: { id: musicItem.id, quality },
    });
    return res.data;
  },
  async getLyric(musicItem) {
    const vars = env.getUserVariables();
    const res = await axios.get(`${vars.baseUrl}/lyric`, { params: { id: musicItem.id } });
    return res.data;
  },
  async getTopLists() {
    const vars = env.getUserVariables();
    const res = await axios.get(`${vars.baseUrl}/toplists`);
    return res.data;
  },
  async getTopListDetail(topListItem, page) {
    const vars = env.getUserVariables();
    const res = await axios.get(`${vars.baseUrl}/toplist_detail`, {
      params: { id: topListItem.id, page },
    });
    return res.data;
  },
  async getRecommendSheetTags() {
    const vars = env.getUserVariables();
    const res = await axios.get(`${vars.baseUrl}/tags`);
    return res.data;
  },
  async getRecommendSheetsByTag(tag, page) {
    const vars = env.getUserVariables();
    const res = await axios.get(`${vars.baseUrl}/sheets`, {
      params: { tag: tag.id, page },
    });
    return res.data;
  },
  async getMusicSheetInfo(sheetItem, page) {
    const vars = env.getUserVariables();
    const res = await axios.get(`${vars.baseUrl}/sheet_info`, {
      params: { id: sheetItem.id, page },
    });
    return res.data;
  },
  async importMusicSheet(urlLike) {
    const vars = env.getUserVariables();
    const res = await axios.get(`${vars.baseUrl}/import_sheet`, {
      params: { url: urlLike },
    });
    return res.data;
  },
};
