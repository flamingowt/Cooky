const path = require("path");
const fs = require("fs");
const crypto = require("crypto");

const UPLOAD_DIR = path.join(__dirname, "uploads", "ingredients");
if (!fs.existsSync(UPLOAD_DIR)) {
  fs.mkdirSync(UPLOAD_DIR, { recursive: true });
}

function getStorageMode() {
  const driver = (process.env.STORAGE_DRIVER || "local").toLowerCase();
  if (
    driver === "oss" &&
    process.env.ALIYUN_OSS_BUCKET &&
    process.env.ALIYUN_OSS_ACCESS_KEY_ID &&
    process.env.ALIYUN_OSS_ACCESS_KEY_SECRET
  ) {
    return "oss";
  }
  return "local";
}

/**
 * Save an uploaded ingredient image file and return its public URL/path.
 * Uses local `uploads/ingredients/` by default; when STORAGE_DRIVER=oss and
 * Aliyun OSS credentials are provided, uploads via ali-oss (install `ali-oss` on deploy).
 */
async function saveIngredientImage(fileBuffer, originalName, iconNameHint, reqBaseUrl) {
  const ext = path.extname(originalName || ".jpg").toLowerCase() || ".jpg";
  const safeBase = (iconNameHint || "ing_custom")
    .toLowerCase()
    .replace(/[^a-z0-9_]/g, "_");
  const stamp = crypto.randomBytes(3).toString("hex");
  const filename = `${safeBase}_${stamp}${ext}`;

  const mode = getStorageMode();
  if (mode === "oss") {
    // Lazy-require ali-oss so local dev works without extra dependencies
    const OSS = require("ali-oss");
    const client = new OSS({
      region: process.env.ALIYUN_OSS_REGION || "oss-cn-hangzhou",
      accessKeyId: process.env.ALIYUN_OSS_ACCESS_KEY_ID,
      accessKeySecret: process.env.ALIYUN_OSS_ACCESS_KEY_SECRET,
      bucket: process.env.ALIYUN_OSS_BUCKET,
    });
    const ossKey = `ingredients/${filename}`;
    await client.put(ossKey, fileBuffer);
    const cdnBase = (process.env.ALIYUN_OSS_CDN_BASE_URL || "").replace(/\/+$/, "");
    if (cdnBase) {
      return { mode, url: `${cdnBase}/${ossKey}`, filename };
    }
    return {
      mode,
      url: `https://${process.env.ALIYUN_OSS_BUCKET}.${process.env.ALIYUN_OSS_REGION || "oss-cn-hangzhou"}.aliyuncs.com/${ossKey}`,
      filename,
    };
  }

  const destPath = path.join(UPLOAD_DIR, filename);
  fs.writeFileSync(destPath, fileBuffer);
  // Store relative path so it adapts to whatever host/domain serves it
  return { mode: "local", url: `/uploads/ingredients/${filename}`, filename };
}

module.exports = {
  UPLOAD_DIR,
  getStorageMode,
  saveIngredientImage,
};

