const crypto = require("crypto");

function getTosConfig() {
  const accessKeyId = String(process.env.TOS_ACCESS_KEY_ID || "").trim();
  const secretAccessKey = String(process.env.TOS_SECRET_ACCESS_KEY || "").trim();
  const bucket = String(process.env.TOS_BUCKET || "feidao-cooky").trim();
  const region = String(process.env.TOS_REGION || "cn-beijing").trim();
  const rawPrefix = String(process.env.TOS_PREFIX || "uploads/").trim();
  const prefix = rawPrefix.endsWith("/") ? rawPrefix : `${rawPrefix}/`;
  const publicEndpoint = String(process.env.TOS_PUBLIC_ENDPOINT || `tos-${region}.volces.com`).trim();
  const getEndpoint = String(process.env.TOS_GET_ENDPOINT || `tos-${region}.ivolces.com`).trim();
  return {
    enabled: Boolean(accessKeyId && secretAccessKey && bucket && region),
    accessKeyId,
    secretAccessKey,
    bucket,
    region,
    prefix,
    publicEndpoint,
    getEndpoint,
  };
}

function hmacSha256(key, data, encoding) {
  const h = crypto.createHmac("sha256", key).update(data, "utf8");
  return encoding ? h.digest(encoding) : h.digest();
}

function sha256Hex(data) {
  return crypto.createHash("sha256").update(data, "utf8").digest("hex");
}

function uriEncode(str, encodeSlash = true) {
  let out = "";
  for (const ch of Buffer.from(str, "utf8")) {
    const c = String.fromCharCode(ch);
    const isUnreserved =
      (ch >= 0x41 && ch <= 0x5a) || // A-Z
      (ch >= 0x61 && ch <= 0x7a) || // a-z
      (ch >= 0x30 && ch <= 0x39) || // 0-9
      c === "_" ||
      c === "-" ||
      c === "~" ||
      c === ".";
    if (isUnreserved || (!encodeSlash && c === "/")) {
      out += c;
    } else {
      out += "%" + ch.toString(16).toUpperCase().padStart(2, "0");
    }
  }
  return out;
}

function formatIsoDate(date) {
  const y = date.getUTCFullYear();
  const m = String(date.getUTCMonth() + 1).padStart(2, "0");
  const d = String(date.getUTCDate()).padStart(2, "0");
  const hh = String(date.getUTCHours()).padStart(2, "0");
  const mm = String(date.getUTCMinutes()).padStart(2, "0");
  const ss = String(date.getUTCSeconds()).padStart(2, "0");
  return {
    dateStamp: `${y}${m}${d}`,
    amzDate: `${y}${m}${d}T${hh}${mm}${ss}Z`,
  };
}

/**
 * Generate a Volcano Engine TOS4-HMAC-SHA256 presigned URL (PUT or GET).
 * Note: TOS4 derives kDate directly from raw secretAccessKey (without "AWS4" prefix).
 */
function signTosPresignedUrl({ method, objectKey, endpoint, expiresSeconds = 600 }) {
  const cfg = getTosConfig();
  if (!cfg.enabled) {
    throw new Error("TOS credentials not configured");
  }
  const cleanKey = String(objectKey || "").replace(/^\/+/, "");
  const host = `${cfg.bucket}.${endpoint || cfg.publicEndpoint}`;
  const canonicalUri = "/" + uriEncode(cleanKey, false);

  const now = new Date();
  const { dateStamp, amzDate } = formatIsoDate(now);
  const credentialScope = `${dateStamp}/${cfg.region}/tos/request`;

  const queryParams = [
    ["X-Tos-Algorithm", "TOS4-HMAC-SHA256"],
    ["X-Tos-Credential", `${cfg.accessKeyId}/${credentialScope}`],
    ["X-Tos-Date", amzDate],
    ["X-Tos-Expires", String(expiresSeconds)],
    ["X-Tos-SignedHeaders", "host"],
  ].sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));

  const canonicalQueryString = queryParams
    .map(([k, v]) => `${uriEncode(k, true)}=${uriEncode(v, true)}`)
    .join("&");

  const canonicalHeaders = `host:${host}\n`;
  const signedHeaders = "host";
  const canonicalRequest = [
    method.toUpperCase(),
    canonicalUri,
    canonicalQueryString,
    canonicalHeaders,
    signedHeaders,
    "UNSIGNED-PAYLOAD",
  ].join("\n");

  const stringToSign = [
    "TOS4-HMAC-SHA256",
    amzDate,
    credentialScope,
    sha256Hex(canonicalRequest),
  ].join("\n");

  const kDate = hmacSha256(cfg.secretAccessKey, dateStamp);
  const kRegion = hmacSha256(kDate, cfg.region);
  const kService = hmacSha256(kRegion, "tos");
  const kSigning = hmacSha256(kService, "request");
  const signature = hmacSha256(kSigning, stringToSign, "hex");

  return `https://${host}${canonicalUri}?${canonicalQueryString}&X-Tos-Signature=${signature}`;
}

function createBatchUploadUrls({ count = 1, deviceId = "", ext = "jpg", expiresSeconds = 600 }) {
  const cfg = getTosConfig();
  if (!cfg.enabled) {
    return null;
  }
  const safeCount = Math.max(1, Math.min(20, parseInt(count, 10) || 1));
  const safeExt = String(ext || "jpg").replace(/[^a-zA-Z0-9]/g, "").toLowerCase() || "jpg";
  const now = new Date();
  const dayStr = `${now.getUTCFullYear()}${String(now.getUTCMonth() + 1).padStart(2, "0")}${String(
    now.getUTCDate()
  ).padStart(2, "0")}`;
  const devTag = String(deviceId || "anon").replace(/[^a-zA-Z0-9_-]/g, "").slice(0, 12) || "anon";

  const items = [];
  for (let i = 0; i < safeCount; i++) {
    const rand = crypto.randomBytes(8).toString("hex");
    const objectKey = `${cfg.prefix}${dayStr}/${devTag}_${Date.now()}_${i}_${rand}.${safeExt}`;
    const putUrl = signTosPresignedUrl({
      method: "PUT",
      objectKey,
      endpoint: cfg.publicEndpoint,
      expiresSeconds,
    });
    items.push({
      objectKey,
      tosUri: `tos://${objectKey}`,
      putUrl,
      expiresIn: expiresSeconds,
    });
  }
  return {
    bucket: cfg.bucket,
    region: cfg.region,
    items,
  };
}

/**
 * Replaces any `tos://<objectKey>` image_url entries in OpenAI-style messages
 * with short-lived TOS presigned GET URLs for Ark to fetch directly.
 */
function expandTosImageUrlsInMessages(messages, expiresSeconds = 600) {
  const cfg = getTosConfig();
  if (!cfg.enabled || !Array.isArray(messages)) {
    return { messages, expandedCount: 0 };
  }
  let expandedCount = 0;
  const cloned = messages.map((msg) => {
    if (!msg || !Array.isArray(msg.content)) return msg;
    const newContent = msg.content.map((part) => {
      if (part && part.type === "image_url" && part.image_url && typeof part.image_url.url === "string") {
        const rawUrl = part.image_url.url.trim();
        if (rawUrl.startsWith("tos://")) {
          const objectKey = rawUrl.slice("tos://".length).replace(/^\/+/, "");
          if (objectKey.startsWith(cfg.prefix)) {
            const signedGetUrl = signTosPresignedUrl({
              method: "GET",
              objectKey,
              endpoint: cfg.getEndpoint,
              expiresSeconds,
            });
            expandedCount += 1;
            return {
              ...part,
              image_url: {
                ...part.image_url,
                url: signedGetUrl,
              },
            };
          }
        }
      }
      return part;
    });
    return { ...msg, content: newContent };
  });
  return { messages: cloned, expandedCount };
}

module.exports = {
  getTosConfig,
  signTosPresignedUrl,
  createBatchUploadUrls,
  expandTosImageUrlsInMessages,
};
