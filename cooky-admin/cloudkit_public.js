const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { db, getSetting, setSetting } = require("./db");
const { UPLOAD_DIR } = require("./storage");

const CLOUDKIT_HOST = "https://api.apple-cloudkit.com";
const RECORD_TYPE_INGREDIENT = "CookyPublicIngredient";

function getCloudKitConfig() {
  const container = (process.env.CLOUDKIT_CONTAINER || "iCloud.com.flamingowt.cooky").trim();
  const env = (process.env.CLOUDKIT_ENV || "development").trim().toLowerCase() === "production"
    ? "production"
    : "development";
  const keyId = (process.env.CLOUDKIT_KEY_ID || "").trim();
  const keyPath = (process.env.CLOUDKIT_PRIVATE_KEY_PATH || path.join(__dirname, "cloudkit_s2s.pem")).trim();
  let privateKeyPem = (process.env.CLOUDKIT_PRIVATE_KEY || "").replace(/\\n/g, "\n").trim();
  if (!privateKeyPem && keyPath && fs.existsSync(keyPath)) {
    privateKeyPem = fs.readFileSync(keyPath, "utf8").trim();
  }
  const configured = Boolean(container && keyId && privateKeyPem);
  return { container, env, keyId, keyPath, privateKeyPem, configured };
}

function buildRecordName(iconName, name) {
  const raw = String(iconName || name || "custom")
    .toLowerCase()
    .replace(/[^a-z0-9_]/g, "_")
    .replace(/_+/g, "_")
    .replace(/^_|_$/g, "");
  return `pub_ing_${raw || crypto.createHash("md5").update(String(name || "")).digest("hex").slice(0, 10)}`;
}

function signCloudKitRequest(subpath, bodyString, cfg) {
  const isoDate = new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
  const bodyHash = crypto.createHash("sha256").update(bodyString, "utf8").digest("base64");
  const payloadToSign = `${isoDate}:${bodyHash}:${subpath}`;
  const signature = crypto
    .sign("sha256", Buffer.from(payloadToSign, "utf8"), cfg.privateKeyPem)
    .toString("base64");

  return {
    "Content-Type": "application/json",
    "X-Apple-CloudKit-Request-KeyID": cfg.keyId,
    "X-Apple-CloudKit-Request-ISO8601Date": isoDate,
    "X-Apple-CloudKit-Request-SignatureV1": signature,
  };
}

async function cloudKitPost(endpointPath, bodyObj, cfg) {
  const subpath = `/database/1/${cfg.container}/${cfg.env}/public/${endpointPath}`;
  const bodyString = JSON.stringify(bodyObj);
  const headers = signCloudKitRequest(subpath, bodyString, cfg);
  const resp = await fetch(`${CLOUDKIT_HOST}${subpath}`, {
    method: "POST",
    headers,
    body: bodyString,
  });
  const text = await resp.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch (_) {}
  if (!resp.ok) {
    const reason = json?.reason || json?.serverErrorCode || text.slice(0, 240);
    throw new Error(`CloudKit ${endpointPath} HTTP ${resp.status}: ${reason}`);
  }
  return json;
}

async function uploadSingleIngredientToCloudKit(row, cfg) {
  const relUrl = String(row.image_url || "").trim();
  const fileBase = path.basename(relUrl);
  const filePath = path.join(UPLOAD_DIR, fileBase);
  if (!fileBase || !fs.existsSync(filePath)) {
    throw new Error(`本地图片文件不存在: ${fileBase || "(empty)"}`);
  }
  const fileBuffer = fs.readFileSync(filePath);
  const recordName = buildRecordName(row.icon_name, row.name);

  // Step 1: Request asset upload URL
  const tokenRes = await cloudKitPost(
    "assets/upload",
    {
      tokens: [
        {
          recordType: RECORD_TYPE_INGREDIENT,
          fieldName: "imageAsset",
        },
      ],
    },
    cfg
  );
  const uploadUrl = tokenRes?.tokens?.[0]?.url;
  if (!uploadUrl) {
    throw new Error("CloudKit 未返回资产上传 URL");
  }

  // Step 2: Upload raw image bytes to Apple's asset URL
  const uploadResp = await fetch(uploadUrl, {
    method: "POST",
    headers: { "Content-Type": "application/octet-stream" },
    body: fileBuffer,
  });
  const uploadJson = await uploadResp.json().catch(() => null);
  const singleFile = uploadJson?.singleFile;
  if (!uploadResp.ok || !singleFile) {
    throw new Error(`CloudKit 资产上传失败 (HTTP ${uploadResp.status})`);
  }

  // Step 3: Upsert CKRecord (forceUpdate, fallback create if unknown item)
  const recordPayload = {
    recordType: RECORD_TYPE_INGREDIENT,
    recordName,
    fields: {
      name: { value: String(row.name || "") },
      englishName: { value: String(row.english_name || row.name || "") },
      iconName: { value: String(row.icon_name || "") },
      category: { value: String(row.category || "auxiliary") },
      version: { value: Number(row.updated_version || 1) },
      imageAsset: { value: singleFile },
    },
  };

  let modifyRes = await cloudKitPost(
    "records/modify",
    {
      operations: [{ operationType: "forceUpdate", record: recordPayload }],
    },
    cfg
  );
  const firstRec = modifyRes?.records?.[0];
  if (firstRec?.serverErrorCode === "NOT_FOUND" || firstRec?.serverErrorCode === "UNKNOWN_ITEM") {
    modifyRes = await cloudKitPost(
      "records/modify",
      {
        operations: [{ operationType: "create", record: recordPayload }],
      },
      cfg
    );
  }
  const finalRec = modifyRes?.records?.[0];
  if (finalRec?.serverErrorCode) {
    throw new Error(`CloudKit 写入记录失败: ${finalRec.serverErrorCode} ${finalRec.reason || ""}`);
  }

  return recordName;
}

function getPendingCloudKitIngredients(forceAll = false) {
  // 仅同步已发布的非内置补充食材（且存在图片）；默认增量去重（updated_version > cloudkit_synced_version）
  return db
    .prepare(
      forceAll
        ? `SELECT id, name, english_name, category, icon_name, image_url, updated_version, cloudkit_synced_version, cloudkit_record_name
           FROM ingredients
           WHERE is_builtin = 0 AND publish_status = 'published' AND image_url != ''
           ORDER BY id ASC`
        : `SELECT id, name, english_name, category, icon_name, image_url, updated_version, cloudkit_synced_version, cloudkit_record_name
           FROM ingredients
           WHERE is_builtin = 0 AND publish_status = 'published' AND image_url != ''
             AND (cloudkit_synced_version < updated_version OR cloudkit_record_name = '')
           ORDER BY id ASC`
    )
    .all();
}

function getCloudKitSyncStatus() {
  const cfg = getCloudKitConfig();
  const pendingRows = getPendingCloudKitIngredients(false);
  const syncedCount =
    db
      .prepare(
        "SELECT COUNT(*) AS c FROM ingredients WHERE is_builtin = 0 AND publish_status = 'published' AND image_url != '' AND cloudkit_synced_version >= updated_version AND cloudkit_record_name != ''"
      )
      .get()?.c || 0;
  const totalSupplementary =
    db
      .prepare("SELECT COUNT(*) AS c FROM ingredients WHERE is_builtin = 0 AND publish_status = 'published' AND image_url != ''")
      .get()?.c || 0;

  let lastResult = null;
  try {
    const raw = getSetting("cloudkit_last_sync_result", "");
    if (raw) lastResult = JSON.parse(raw);
  } catch (_) {}

  return {
    configured: cfg.configured,
    container: cfg.container,
    env: cfg.env,
    hasKeyId: Boolean(cfg.keyId),
    keyPath: cfg.keyPath,
    pendingCount: pendingRows.length,
    syncedCount,
    totalSupplementary,
    currentVersion: parseInt(getSetting("ingredients_version", "1"), 10) || 1,
    lastSyncAt: getSetting("cloudkit_last_sync_at", ""),
    lastDailyRunDay: getSetting("cloudkit_last_daily_day", ""),
    lastResult,
  };
}

let isSyncRunning = false;

async function syncIngredientsToCloudKit({ trigger = "manual", forceAll = false } = {}) {
  if (isSyncRunning) {
    return { ok: false, error: "CloudKit 同步任务正在执行中，请稍候" };
  }
  const cfg = getCloudKitConfig();
  if (!cfg.configured) {
    const msg = `CloudKit Server-to-Server Key 未配置（需在 .env 配置 CLOUDKIT_KEY_ID 并放置私钥文件 ${cfg.keyPath}）`;
    return { ok: false, error: msg, env: cfg.env, configured: false };
  }

  isSyncRunning = true;
  const startedAt = new Date().toISOString();
  const rows = getPendingCloudKitIngredients(forceAll);
  let uploaded = 0;
  let skipped = 0;
  const errors = [];

  try {
    for (const row of rows) {
      if (!forceAll && row.cloudkit_synced_version >= row.updated_version && row.cloudkit_record_name) {
        skipped++;
        continue;
      }
      try {
        const recordName = await uploadSingleIngredientToCloudKit(row, cfg);
        db.prepare(
          "UPDATE ingredients SET cloudkit_synced_version = ?, cloudkit_record_name = ? WHERE id = ?"
        ).run(row.updated_version || 1, recordName, row.id);
        uploaded++;
      } catch (err) {
        errors.push({ id: row.id, name: row.name, error: err.message });
      }
    }

    const summary = {
      ok: errors.length === 0,
      trigger,
      env: cfg.env,
      container: cfg.container,
      version: parseInt(getSetting("ingredients_version", "1"), 10) || 1,
      totalChecked: rows.length,
      uploaded,
      skipped,
      failed: errors.length,
      errors: errors.slice(0, 10),
      startedAt,
      finishedAt: new Date().toISOString(),
    };
    setSetting("cloudkit_last_sync_at", summary.finishedAt);
    setSetting("cloudkit_last_sync_result", JSON.stringify(summary));
    console.log(
      `☁️ [CloudKit Public ${cfg.env}] Sync (${trigger}) done: uploaded=${uploaded}, skipped=${skipped}, failed=${errors.length}`
    );
    return summary;
  } finally {
    isSyncRunning = false;
  }
}

function getBeijingNowParts() {
  const bj = new Date(Date.now() + 8 * 3600 * 1000);
  const y = bj.getUTCFullYear();
  const m = String(bj.getUTCMonth() + 1).padStart(2, "0");
  const d = String(bj.getUTCDate()).padStart(2, "0");
  return {
    day: `${y}-${m}-${d}`,
    hour: bj.getUTCHours(),
    minute: bj.getUTCMinutes(),
  };
}

function startCloudKitDailySyncJob() {
  // 每分钟检查一次北京时间是否到达 04:00，每天仅自动执行一次增量上传
  setInterval(async () => {
    try {
      const { day, hour, minute } = getBeijingNowParts();
      if (hour !== 4 || minute > 10) return;
      const lastDay = getSetting("cloudkit_last_daily_day", "");
      if (lastDay === day) return;
      setSetting("cloudkit_last_daily_day", day);
      const cfg = getCloudKitConfig();
      if (!cfg.configured) return;
      const pending = getPendingCloudKitIngredients(false);
      if (pending.length === 0) {
        console.log(`☁️ [CloudKit Public ${cfg.env}] 04:00 daily check (${day}): no pending images.`);
        return;
      }
      await syncIngredientsToCloudKit({ trigger: "daily_04am", forceAll: false });
    } catch (err) {
      console.error("☁️ [CloudKit Daily Sync] Error:", err.message);
    }
  }, 60 * 1000);
}

module.exports = {
  buildRecordName,
  getCloudKitConfig,
  getCloudKitSyncStatus,
  syncIngredientsToCloudKit,
  startCloudKitDailySyncJob,
};

