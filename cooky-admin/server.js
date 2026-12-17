require("dotenv").config();

const express = require("express");
const cors = require("cors");
const multer = require("multer");
const crypto = require("crypto");
const fs = require("fs");
const os = require("os");
const path = require("path");

const {
  db,
  dbPath,
  getSetting,
  setSetting,
  bumpIngredientsVersion,
  restoreIngredientSnapshot,
  hashPassword,
  verifyPassword,
} = require("./db");
const {
  buildRecordName,
  getCloudKitSyncStatus,
  syncIngredientsToCloudKit,
  startCloudKitDailySyncJob,
} = require("./cloudkit_public");
const { UPLOAD_DIR, getStorageMode, saveIngredientImage } = require("./storage");
const { pullOnce, startSyncWorker, getSyncStatus } = require("./sync");
const { getTosConfig, createBatchUploadUrls, expandTosImageUrlsInMessages } = require("./tos_signer");

const PORT = parseInt(process.env.PORT || "8787", 10);
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD || "cooky123";
const SYNC_SECRET = (process.env.SYNC_SECRET || ADMIN_PASSWORD).trim();

const app = express();
app.use(cors());
app.use(express.json({ limit: "12mb" }));

// Global API Performance & 5xx Error Interceptor (RED metrics)
function normalizeRouteTarget(method, urlPath) {
  const clean = String(urlPath || "").split("?")[0]
    .replace(/\/\d+(\/|$)/g, "/:id$1")
    .replace(/\/temp-media\/[^/]+$/, "/temp-media/:file")
    .replace(/\/table\/[^/]+$/, "/table/:name");
  return `${method} ${clean}`;
}

app.use((req, res, next) => {
  const p = req.path || "";
  if (!p.startsWith("/api/") && !p.startsWith("/admin/api/")) {
    return next();
  }
  const t0 = Date.now();
  res.on("finish", () => {
    try {
      const dur = Date.now() - t0;
      const status = res.statusCode || 200;
      const target = normalizeRouteTarget(req.method, p);
      // Skip recording monitor polling itself to avoid noise
      if (p.startsWith("/admin/api/monitor")) return;
      db.prepare(`
        INSERT INTO monitor_perf_samples (app_id, source, target, status_code, success, duration_ms)
        VALUES ('cooky', 'server_api', ?, ?, ?, ?)
      `).run(target, status, status < 500 ? 1 : 0, dur);

      if (status >= 500) {
        const fp = `5xx:${target}`;
        db.prepare(`
          INSERT INTO monitor_error_events (app_id, category, level, fingerprint, platform, error_code, message, duration_ms)
          VALUES ('cooky', 'server_5xx', 'fatal', ?, 'ecs', ?, ?, ?)
        `).run(fp, String(status), `${target} returned HTTP ${status}`, dur);
      }
    } catch (_) {}
  });
  next();
});

// Serve uploaded ingredient images, NAS archived media, and admin static UI
const TEMP_ARCHIVE_DIR = path.join(path.dirname(UPLOAD_DIR), "temp_archive");
const NAS_ARCHIVE_DIR = path.join(path.dirname(UPLOAD_DIR), "nas_archive");
const FEEDBACK_UPLOAD_DIR = path.join(path.dirname(UPLOAD_DIR), "feedbacks");
if (!fs.existsSync(TEMP_ARCHIVE_DIR)) fs.mkdirSync(TEMP_ARCHIVE_DIR, { recursive: true });
if (!fs.existsSync(NAS_ARCHIVE_DIR)) fs.mkdirSync(NAS_ARCHIVE_DIR, { recursive: true });
if (!fs.existsSync(FEEDBACK_UPLOAD_DIR)) fs.mkdirSync(FEEDBACK_UPLOAD_DIR, { recursive: true });
app.use("/uploads/ingredients", express.static(UPLOAD_DIR));
app.use("/uploads/nas_archive", express.static(NAS_ARCHIVE_DIR));
app.use("/uploads/feedbacks", express.static(FEEDBACK_UPLOAD_DIR));
app.use(express.static(path.join(__dirname, "public")));

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 5 * 1024 * 1024 },
});

// Persistent session auth + RBAC middleware
function requireAdmin(req, res, next) {
  const auth = req.headers.authorization || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (!token) {
    return res.status(401).json({ error: "Unauthorized" });
  }
  const session = db
    .prepare(
      `SELECT s.token, s.expires_at, u.id, u.username, u.display_name, u.email, u.phone,
              u.role, u.allowed_apps, u.status, u.last_login_at, u.last_login_ip, u.last_login_location
       FROM admin_sessions s
       JOIN admin_users u ON u.id = s.user_id
       WHERE s.token = ? AND s.expires_at > datetime('now')`
    )
    .get(token);
  if (!session || session.status !== "active") {
    return res.status(401).json({ error: "会话已失效或账号已禁用，请重新登录" });
  }
  req.adminUser = {
    id: session.id,
    username: session.username,
    display_name: session.display_name,
    email: session.email || "",
    phone: session.phone || "",
    role: session.role,
    allowed_apps: session.allowed_apps || "*",
    last_login_at: session.last_login_at || "",
    last_login_ip: session.last_login_ip || "",
    last_login_location: session.last_login_location || "",
  };
  next();
}

function requireRole(...allowedRoles) {
  return (req, res, next) => {
    if (!req.adminUser || !allowedRoles.includes(req.adminUser.role)) {
      return res.status(403).json({ error: "权限不足，无法执行此操作" });
    }
    next();
  };
}

function requireSuperAdminPassword(req, res, next) {
  if (!req.adminUser || req.adminUser.role !== "super_admin") {
    return res.status(403).json({ error: "仅超级管理员（super_admin）可执行手动上线/同步操作" });
  }
  const pwd = String(req.body?.admin_password || req.headers["x-admin-password"] || "");
  if (!pwd) {
    return res.status(403).json({ error: "请输入超级管理员密码以确认上线操作" });
  }
  const userRow = db.prepare("SELECT password_hash FROM admin_users WHERE id = ? AND status = 'active'").get(req.adminUser.id);
  if (!userRow || !verifyPassword(pwd, userRow.password_hash)) {
    return res.status(403).json({ error: "超级管理员密码错误，操作已拒绝" });
  }
  next();
}

function userCanAccessApp(user, appId) {
  if (!user) return false;
  if (user.role === "super_admin" || user.allowed_apps === "*") return true;
  const list = String(user.allowed_apps || "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  return list.includes(appId);
}

function requireSyncAuth(req, res, next) {
  const secret = String(req.headers["x-sync-secret"] || "").trim();
  if (secret && secret === SYNC_SECRET) {
    return next();
  }
  return requireAdmin(req, res, next);
}

function getBaseUrl(req) {
  const proto = req.headers["x-forwarded-proto"] || req.protocol || "http";
  const host = req.headers["x-forwarded-host"] || req.get("host");
  return `${proto}://${host}`;
}

function resolveImageUrl(req, imageUrl) {
  if (!imageUrl) return "";
  if (imageUrl.startsWith("http://") || imageUrl.startsWith("https://")) {
    return imageUrl;
  }
  return `${getBaseUrl(req)}${imageUrl.startsWith("/") ? "" : "/"}${imageUrl}`;
}

function upsertMissingIngredient(rawName, dishTitle = "", category = "auxiliary", deviceId = "") {
  const clean = (rawName || "").trim();
  if (!clean) return;
  const dev = (deviceId || "").trim();
  if (dev) {
    db.prepare("INSERT OR IGNORE INTO missing_ingredient_devices (raw_name, device_id) VALUES (?, ?)").run(clean, dev);
  }
  const uniqueCount = dev
    ? db.prepare("SELECT COUNT(*) AS c FROM missing_ingredient_devices WHERE raw_name = ?").get(clean).c
    : 1;

  const existing = db.prepare("SELECT * FROM missing_ingredients WHERE raw_name = ?").get(clean);
  if (existing) {
    db.prepare(`
      UPDATE missing_ingredients
      SET report_count = report_count + 1,
          unique_device_count = MAX(unique_device_count, ?),
          sample_dish_title = CASE WHEN sample_dish_title = '' THEN ? ELSE sample_dish_title END,
          last_reported_at = datetime('now')
      WHERE id = ?
    `).run(uniqueCount, dishTitle || "", existing.id);
  } else {
    db.prepare(`
      INSERT INTO missing_ingredients (raw_name, sample_dish_title, suggested_category, report_count, unique_device_count, status)
      VALUES (?, ?, ?, 1, ?, 'pending')
    `).run(clean, dishTitle || "", category || "auxiliary", Math.max(1, uniqueCount));
  }
}

// ============================================================
// Health Check
// ============================================================
app.get("/health", (_req, res) => {
  res.json({ ok: true, storage: getStorageMode(), time: new Date().toISOString() });
});

// ============================================================
// 1. Public Client API (Cooky iOS App)
// ============================================================

// Fetch active Prompt & App config
app.get("/api/v1/config", (req, res) => {
  const cfg = db.prepare("SELECT * FROM app_configs WHERE is_active = 1 ORDER BY id DESC LIMIT 1").get();
  const ingredientsVersion = parseInt(getSetting("ingredients_version", "1"), 10) || 1;
  if (!cfg) {
    return res.status(404).json({ error: "No active config" });
  }
  let rules = {};
  try {
    rules = JSON.parse(cfg.link_parsing_rules || "{}");
  } catch (_) {}

  const proto = req.headers["x-forwarded-proto"] || req.protocol || "https";
  const hostHeader = req.headers["x-forwarded-host"] || req.get("host") || "cooky.feidao-digital.cn";
  const proxyEndpoint = `${proto}://${hostHeader}/api/v1/llm/chat`;
  const activeLlmAccount = db
    .prepare("SELECT model_name FROM llm_accounts WHERE is_active = 1 AND is_enabled = 1 ORDER BY id DESC LIMIT 1")
    .get();

  res.json({
    promptVersion: cfg.version,
    promptTemplate: cfg.prompt_template,
    stage1PromptTemplate: cfg.stage1_prompt_template || "",
    llmEndpoint: proxyEndpoint,
    llmModelName: activeLlmAccount?.model_name || cfg.llm_model_name,
    llmApiKey: "", // 安全规范：大模型 API Key 仅存 ECS 服务端，永不下发客户端
    enablePureFoodInference: Boolean(cfg.enable_pure_food_inference),
    maxSamplingFrames: cfg.max_sampling_frames,
    linkParsingRules: rules,
    ingredientsVersion,
    updatedAt: cfg.updated_at,
  });
});

function getPreviewDeviceIds() {
  const raw = getSetting("preview_device_ids", "");
  return raw
    .split(/[\s,，\n]+/)
    .map((s) => s.trim())
    .filter(Boolean);
}

function recordAuditLog(req, { action, targetType = "", targetName = "", summary = "", before = null, after = null }) {
  try {
    const u = req.adminUser || {};
    db.prepare(`
      INSERT INTO admin_audit_logs (
        admin_user_id, admin_username, admin_role, action, target_type, target_name,
        summary, before_json, after_json, ip
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `).run(
      u.id || 0,
      u.username || "system",
      u.role || "",
      String(action || ""),
      String(targetType || ""),
      String(targetName || ""),
      String(summary || ""),
      before ? JSON.stringify(before).slice(0, 4000) : "",
      after ? JSON.stringify(after).slice(0, 4000) : "",
      getClientIp(req)
    );
  } catch (_) {}
}

function validateUploadedImage(file) {
  if (!file) return null;
  const allowed = new Set(["image/jpeg", "image/jpg", "image/png", "image/webp", "image/gif"]);
  if (file.mimetype && !allowed.has(file.mimetype.toLowerCase())) {
    return "仅支持 JPG / PNG / WebP / GIF 格式图片";
  }
  if (file.size > 2 * 1024 * 1024) {
    return "单张食材图片不能超过 2MB，请压缩后再上传";
  }
  return null;
}

// Fetch remote ingredient & alias hot-update manifest (production vs preview whitelist)
app.get("/api/v1/ingredients/manifest", (req, res) => {
  const sinceVersion = parseInt(req.query.sinceVersion || "0", 10) || 0;
  const deviceId = String(req.query.deviceId || "").trim();
  const envParam = String(req.query.env || "").trim().toLowerCase();
  const previewDevices = getPreviewDeviceIds();
  const isPreview = envParam === "preview" || (deviceId && previewDevices.includes(deviceId));

  const currentVersion = parseInt(getSetting("ingredients_version", "1"), 10) || 1;
  const lastRollbackVersion = parseInt(getSetting("ingredients_last_rollback_version", "0"), 10) || 0;

  if (!isPreview && sinceVersion >= currentVersion) {
    return res.json({
      version: currentVersion,
      upToDate: true,
      fullSync: false,
      env: "production",
      aliases: {},
      ingredients: [],
      deletedAliases: [],
      deletedIngredients: [],
    });
  }

  const fullSync = isPreview || sinceVersion === 0 || (lastRollbackVersion > 0 && sinceVersion < lastRollbackVersion);

  const rawIngRows = db
    .prepare(
      isPreview
        ? `SELECT name, english_name, category, icon_name, image_url, updated_version, cloudkit_synced_version, cloudkit_record_name, publish_status, draft_payload_json
           FROM ingredients
           WHERE publish_status != 'pending_delete'
             AND (is_builtin = 0 OR image_url != '' OR publish_status = 'draft' OR draft_payload_json != '')
           ORDER BY id ASC`
        : fullSync
          ? `SELECT name, english_name, category, icon_name, image_url, updated_version, cloudkit_synced_version, cloudkit_record_name, publish_status, draft_payload_json
             FROM ingredients
             WHERE (is_builtin = 0 OR image_url != '') AND publish_status != 'draft'
             ORDER BY id ASC`
          : `SELECT name, english_name, category, icon_name, image_url, updated_version, cloudkit_synced_version, cloudkit_record_name, publish_status, draft_payload_json
             FROM ingredients
             WHERE (is_builtin = 0 OR image_url != '') AND publish_status != 'draft' AND updated_version > ?
             ORDER BY id ASC`
    )
    .all(...(isPreview || fullSync ? [] : [sinceVersion]));

  const remoteIngredients = rawIngRows.map((row) => {
    let name = row.name;
    let englishName = row.english_name || row.name;
    let category = row.category || "auxiliary";
    let iconName = row.icon_name || "";
    let imageUrl = row.image_url || "";
    if (isPreview && row.draft_payload_json) {
      try {
        const d = JSON.parse(row.draft_payload_json);
        if (d.name) name = d.name;
        if (d.english_name) englishName = d.english_name;
        if (d.category) category = d.category;
        if (d.icon_name) iconName = d.icon_name;
        if (d.image_url) imageUrl = d.image_url;
      } catch (_) {}
    }
    const ckRecordName = row.cloudkit_record_name || (iconName ? buildRecordName(iconName, name) : "");
    return {
      name,
      englishName,
      category,
      iconName,
      imageUrl: resolveImageUrl(req, imageUrl),
      updatedVersion: row.updated_version || currentVersion,
      cloudkitRecordName: ckRecordName,
      cloudkitSyncedVersion: row.cloudkit_synced_version || 0,
    };
  });

  const aliasRows = db
    .prepare(
      isPreview
        ? "SELECT alias, target_name FROM ingredient_aliases WHERE is_builtin = 0 AND publish_status != 'pending_delete' ORDER BY id ASC"
        : fullSync
          ? "SELECT alias, target_name FROM ingredient_aliases WHERE is_builtin = 0 AND publish_status = 'published' ORDER BY id ASC"
          : "SELECT alias, target_name FROM ingredient_aliases WHERE is_builtin = 0 AND publish_status = 'published' AND updated_version > ? ORDER BY id ASC"
    )
    .all(...(isPreview || fullSync ? [] : [sinceVersion]));
  const aliases = {};
  for (const r of aliasRows) {
    aliases[r.alias] = r.target_name;
  }

  const deletions = fullSync
    ? []
    : db.prepare("SELECT kind, key_name FROM ingredient_deletions WHERE version > ?").all(sinceVersion);
  const deletedIngredients = deletions.filter((d) => d.kind === "ingredient").map((d) => d.key_name);
  const deletedAliases = deletions.filter((d) => d.kind === "alias").map((d) => d.key_name);

  res.json({
    version: isPreview ? currentVersion + 100000 : currentVersion,
    upToDate: false,
    fullSync,
    env: isPreview ? "preview" : "production",
    aliases,
    ingredients: remoteIngredients,
    deletedAliases,
    deletedIngredients,
  });
});

function maskIpPrefix(ip) {
  if (!ip) return "";
  if (ip.includes(".")) {
    const parts = ip.split(".");
    if (parts.length === 4) return `${parts[0]}.${parts[1]}.${parts[2]}.*`;
  }
  return ip.slice(0, 16);
}

function getCachedGeoForIp(ip) {
  if (!ip || isPrivateIp(ip)) {
    return { hit: true, country: "本地", region: "内网", city: "内网" };
  }
  const row = db.prepare("SELECT country, region, city FROM ip_geo_cache WHERE ip = ?").get(ip);
  if (row) {
    return { hit: true, country: row.country || "", region: row.region || "", city: row.city || "" };
  }
  return { hit: false, country: "", region: "", city: "" };
}

const INFLIGHT_GEO_IPS = new Set();
async function resolveGeoAsyncAndBackfill(ip, eventRowIds, deviceIds) {
  if (!ip || isPrivateIp(ip) || INFLIGHT_GEO_IPS.has(ip)) return;
  INFLIGHT_GEO_IPS.add(ip);
  try {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 3000);
    const resp = await fetch(
      `http://ip-api.com/json/${encodeURIComponent(ip)}?lang=zh-CN&fields=status,country,regionName,city`,
      { signal: controller.signal }
    );
    clearTimeout(timer);
    if (resp.ok) {
      const geo = await resp.json();
      if (geo && geo.status === "success") {
        const country = String(geo.country || "");
        const region = String(geo.regionName || "");
        const city = String(geo.city || "");
        db.prepare(
          "INSERT OR REPLACE INTO ip_geo_cache (ip, country, region, city, updated_at) VALUES (?, ?, ?, ?, datetime('now'))"
        ).run(ip, country, region, city);
        const updEv = db.prepare(
          "UPDATE analytics_events SET geo_country = ?, geo_region = ?, geo_city = ? WHERE id = ?"
        );
        for (const eid of eventRowIds) {
          updEv.run(country, region, city, eid);
        }
        const updDev = db.prepare(
          "UPDATE analytics_devices SET last_geo_country = ?, last_geo_region = ?, last_geo_city = ? WHERE device_id = ?"
        );
        for (const did of deviceIds) {
          updDev.run(country, region, city, did);
        }
      }
    }
  } catch (_) {
  } finally {
    INFLIGHT_GEO_IPS.delete(ip);
  }
}

// Batch analytics event ingestion (with idempotency, coarse IP geo & multi-table fan-out)
app.post("/api/v1/analytics/events", (req, res) => {
  const events = Array.isArray(req.body?.events) ? req.body.events : [];
  if (events.length === 0) {
    return res.json({ accepted: 0 });
  }

  const clientIp = getClientIp(req);
  const ipPrefix = maskIpPrefix(clientIp);
  const cachedGeo = getCachedGeoForIp(clientIp);
  const insertedRowIds = [];
  const touchedDeviceIds = new Set();

  const insertStmt = db.prepare(`
    INSERT OR IGNORE INTO analytics_events (
      event_id, app_id, event_name, device_id, user_id, app_version, os_version,
      prompt_version, session_id, is_vip, network_type, dish_count, category_count,
      client_ip_prefix, geo_country, geo_region, geo_city,
      properties_json, client_ts
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);

  const upsertDeviceStmt = db.prepare(`
    INSERT INTO analytics_devices (
      device_id, app_id, user_id, first_app_version, latest_app_version,
      latest_os_version, latest_prompt_version, is_vip, dish_count, category_count,
      last_geo_country, last_geo_region, last_geo_city
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(device_id) DO UPDATE SET
      app_id = COALESCE(NULLIF(excluded.app_id, ''), analytics_devices.app_id),
      user_id = CASE WHEN excluded.user_id != '' THEN excluded.user_id ELSE analytics_devices.user_id END,
      last_seen_at = datetime('now'),
      latest_app_version = CASE WHEN excluded.latest_app_version != '' THEN excluded.latest_app_version ELSE analytics_devices.latest_app_version END,
      latest_os_version = CASE WHEN excluded.latest_os_version != '' THEN excluded.latest_os_version ELSE analytics_devices.latest_os_version END,
      latest_prompt_version = CASE WHEN excluded.latest_prompt_version != '' THEN excluded.latest_prompt_version ELSE analytics_devices.latest_prompt_version END,
      is_vip = CASE WHEN excluded.is_vip = 1 THEN 1 ELSE analytics_devices.is_vip END,
      dish_count = CASE WHEN excluded.dish_count > 0 THEN excluded.dish_count ELSE analytics_devices.dish_count END,
      category_count = CASE WHEN excluded.category_count > 0 THEN excluded.category_count ELSE analytics_devices.category_count END,
      last_geo_country = CASE WHEN excluded.last_geo_country != '' THEN excluded.last_geo_country ELSE analytics_devices.last_geo_country END,
      last_geo_region = CASE WHEN excluded.last_geo_region != '' THEN excluded.last_geo_region ELSE analytics_devices.last_geo_region END,
      last_geo_city = CASE WHEN excluded.last_geo_city != '' THEN excluded.last_geo_city ELSE analytics_devices.last_geo_city END
  `);

  const upsertSessionStmt = db.prepare(`
    INSERT INTO analytics_sessions (
      session_id, app_id, device_id, entry_source, launch_type, app_version, prompt_version, events_count
    ) VALUES (?, ?, ?, ?, ?, ?, ?, 1)
    ON CONFLICT(session_id) DO UPDATE SET
      events_count = analytics_sessions.events_count + 1
  `);

  const insertPageViewStmt = db.prepare(`
    INSERT INTO analytics_page_views (
      app_id, device_id, session_id, page_name, referrer, target_id, max_mode, duration_ms, is_bounce, scroll_to_bottom
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);

  const insertParseJobStmt = db.prepare(`
    INSERT INTO analytics_parse_jobs (
      app_id, device_id, session_id, prompt_version, kind, source_tag, link_domain,
      status, duration_ms, video_sample_ms, llm_request_ms, is_reprocess, error_message
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);

  const insertVipFunnelStmt = db.prepare(`
    INSERT INTO analytics_vip_funnel (
      app_id, device_id, session_id, action, entry_source, plan_id, plan_title, price, is_vip
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);

  const tx = db.transaction((list) => {
    let count = 0;
    for (const ev of list.slice(0, 200)) {
      if (!ev || !ev.eventName) continue;
      const props = ev.properties && typeof ev.properties === "object" ? ev.properties : {};
      const eventId = String(ev.eventId || props.event_id || "").trim() || null;
      const appId = String(ev.appId || req.body?.appId || props.app_id || "cooky").trim() || "cooky";
      const eventName = String(ev.eventName);
      const deviceId = String(ev.deviceId || "");
      const userId = String(ev.userId || "");
      const appVersion = String(ev.appVersion || "");
      const osVersion = String(ev.osVersion || "");
      const promptVersion = String(ev.promptVersion || "");
      const sessionId = String(ev.sessionId || "");
      const isVip = ev.isVip === true || props.is_vip === true || props.is_vip === 1 ? 1 : 0;
      const networkType = String(ev.networkType || props.network_type || "");
      const dishCount = parseInt(ev.dishCount ?? props.dish_count ?? 0, 10) || 0;
      const categoryCount = parseInt(ev.categoryCount ?? props.category_count ?? 0, 10) || 0;

      const info = insertStmt.run(
        eventId,
        appId,
        eventName,
        deviceId,
        userId,
        appVersion,
        osVersion,
        promptVersion,
        sessionId,
        isVip,
        networkType,
        dishCount,
        categoryCount,
        ipPrefix,
        cachedGeo.country,
        cachedGeo.region,
        cachedGeo.city,
        JSON.stringify(props),
        String(ev.timestamp || "")
      );
      if (info.changes === 0) continue; // Idempotent skip on duplicate event_id
      insertedRowIds.push(info.lastInsertRowid);

      if (deviceId) {
        touchedDeviceIds.add(deviceId);
        upsertDeviceStmt.run(
          deviceId, appId, userId, appVersion, appVersion, osVersion, promptVersion, isVip, dishCount, categoryCount,
          cachedGeo.country, cachedGeo.region, cachedGeo.city
        );
        if (eventName === "app_open") {
          db.prepare("UPDATE analytics_devices SET total_opens = total_opens + 1 WHERE device_id = ?").run(deviceId);
        } else if (eventName === "import_submit" || eventName === "parse_start") {
          db.prepare("UPDATE analytics_devices SET first_import_at = COALESCE(first_import_at, datetime('now')) WHERE device_id = ?").run(deviceId);
        } else if (eventName === "parse_result") {
          db.prepare("UPDATE analytics_devices SET total_parses = total_parses + 1 WHERE device_id = ?").run(deviceId);
        } else if (eventName === "pending_commit") {
          db.prepare(`
            UPDATE analytics_devices
            SET total_commits = total_commits + 1,
                first_commit_at = COALESCE(first_commit_at, datetime('now')),
                time_to_first_commit_sec = COALESCE(
                  time_to_first_commit_sec,
                  CAST((julianday('now') - julianday(first_seen_at)) * 86400 AS INTEGER)
                )
            WHERE device_id = ?
          `).run(deviceId);
        } else if (eventName === "cook_checkin" && props.checked_in !== false) {
          db.prepare("UPDATE analytics_devices SET total_checkins = total_checkins + 1 WHERE device_id = ?").run(deviceId);
        }
      }

      if (sessionId) {
        const entrySource = String(props.entry || props.entry_source || (eventName === "widget_open" ? "widget" : "icon"));
        const launchType = String(props.launch_type || "cold");
        upsertSessionStmt.run(sessionId, appId, deviceId, entrySource, launchType, appVersion, promptVersion);
        if (eventName === "app_background") {
          const sessDur = parseInt(props.session_duration_ms || 0, 10) || 0;
          const pagesViewed = parseInt(props.pages_viewed_count || 0, 10) || 0;
          db.prepare("UPDATE analytics_sessions SET ended_at = datetime('now'), duration_ms = ?, pages_viewed = ? WHERE session_id = ?")
            .run(sessDur, pagesViewed, sessionId);
        }
      }

      if (eventName === "page_leave" && props.page_name) {
        const dur = parseInt(props.duration_ms || 0, 10) || 0;
        insertPageViewStmt.run(
          appId,
          deviceId,
          sessionId,
          String(props.page_name),
          String(props.referrer || ""),
          String(props.dish_id || props.category_id || props.target_id || ""),
          String(props.max_mode || ""),
          dur,
          dur < 300 ? 1 : 0,
          props.scroll_to_bottom ? 1 : 0
        );
      }

      if (
        eventName === "push_permission_result" ||
        eventName === "push_scheduled" ||
        eventName === "push_open" ||
        eventName === "push_conversion"
      ) {
        const pushEventTypeMap = {
          push_permission_result: "permission_result",
          push_scheduled: "scheduled",
          push_open: "opened",
          push_conversion: "converted",
        };
        const pEventType = pushEventTypeMap[eventName] || eventName;
        const pType = String(props.type || props.push_type || "");
        const triggerSource = String(props.trigger_source || "");
        const granted = props.granted === true || props.granted === 1 || props.granted === "true" ? 1 : 0;
        const dishId = String(props.dish_id || "");
        const dishName = String(props.dish_name || "");
        const scheduledHour = props.hour !== undefined ? (parseInt(props.hour, 10) || 0) : -1;
        const delayMinutes = parseInt(props.delay_minutes || 0, 10) || 0;
        const convAction = String(props.conversion_action || props.action || "");
        try {
          db.prepare(`
            INSERT INTO analytics_push_events (
              app_id, device_id, event_type, push_type, trigger_source, granted,
              dish_id, dish_name, scheduled_hour, delay_minutes, conversion_action
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          `).run(
            appId, deviceId, pEventType, pType, triggerSource, granted,
            dishId, dishName, scheduledHour, delayMinutes, convAction
          );
        } catch (_) {}
      }

      if (
        eventName === "parse_result" ||
        eventName === "parse_non_food" ||
        eventName === "parse_not_link" ||
        eventName === "parse_link_unreachable" ||
        eventName === "pending_reprocess_click"
      ) {
        const status =
          eventName === "parse_non_food"
            ? "nonFood"
            : eventName === "parse_not_link"
              ? "notLink"
              : eventName === "parse_link_unreachable"
                ? "linkError"
                : eventName === "pending_reprocess_click"
                  ? "reprocess"
                  : (props.status || (props.success === true ? "completed" : "failed"));
        insertParseJobStmt.run(
          appId,
          deviceId,
          sessionId,
          promptVersion,
          String(props.kind || "link"),
          String(props.source_tag || ""),
          String(props.link_domain || ""),
          String(status),
          parseInt(props.duration_ms || 0, 10) || 0,
          parseInt(props.video_sample_ms || 0, 10) || 0,
          parseInt(props.llm_request_ms || 0, 10) || 0,
          eventName === "pending_reprocess_click" ? 1 : 0,
          String(props.error || "")
        );
      }

      if (eventName.startsWith("vip_")) {
        const action =
          eventName === "vip_exposure" ? "exposure"
            : eventName === "vip_plan_select" ? "plan_select"
            : eventName === "vip_click" ? "click"
            : eventName === "vip_purchase_result" ? `purchase_${props.status || "unknown"}`
            : eventName;
        insertVipFunnelStmt.run(
          appId,
          deviceId,
          sessionId,
          action,
          String(props.entry_source || ""),
          String(props.plan_id || ""),
          String(props.plan_title || ""),
          String(props.price || ""),
          isVip
        );
      }

      if (eventName === "ingredient_unmatched" && props.raw_name) {
        upsertMissingIngredient(
          String(props.raw_name),
          String(props.dish_title || ""),
          String(props.category || "auxiliary"),
          deviceId
        );
      }
      count++;
    }
    return count;
  });

  const accepted = tx(events);
  if (!cachedGeo.hit && insertedRowIds.length > 0) {
    resolveGeoAsyncAndBackfill(clientIp, insertedRowIds, Array.from(touchedDeviceIds));
  }
  res.json({ accepted });
});

// Direct endpoint to report missing ingredients
app.post("/api/v1/ingredients/missing", (req, res) => {
  const items = Array.isArray(req.body?.items) ? req.body.items : [];
  const deviceId = String(req.body?.deviceId || "");
  const tx = db.transaction(() => {
    for (const item of items.slice(0, 50)) {
      upsertMissingIngredient(item?.rawName, item?.dishTitle, item?.category, item?.deviceId || deviceId);
    }
  });
  tx();
  res.json({ ok: true, count: items.length });
});

// ============================================================
// 2. Admin Auth & RBAC User Management
// ============================================================
function getClientIp(req) {
  const xff = String(req.headers["x-forwarded-for"] || "").split(",")[0].trim();
  const realIp = String(req.headers["x-real-ip"] || "").trim();
  const raw = xff || realIp || req.socket?.remoteAddress || req.ip || "";
  return raw.replace(/^::ffff:/, "");
}

function isPrivateIp(ip) {
  return (
    !ip ||
    ip === "127.0.0.1" ||
    ip === "::1" ||
    ip.startsWith("10.") ||
    ip.startsWith("192.168.") ||
    /^172\.(1[6-9]|2\d|3[01])\./.test(ip)
  );
}

async function resolveAndSaveLoginLocation(userId, ip) {
  if (!ip) return;
  if (isPrivateIp(ip)) {
    db.prepare("UPDATE admin_users SET last_login_location = ? WHERE id = ?").run("本地 / 内网", userId);
    return;
  }
  try {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 2500);
    const resp = await fetch(
      `http://ip-api.com/json/${encodeURIComponent(ip)}?lang=zh-CN&fields=status,country,regionName,city`,
      { signal: controller.signal }
    );
    clearTimeout(timer);
    if (resp.ok) {
      const geo = await resp.json();
      if (geo && geo.status === "success") {
        const parts = [geo.country, geo.regionName, geo.city].filter(Boolean);
        const loc = [...new Set(parts)].join(" ");
        if (loc) {
          db.prepare("UPDATE admin_users SET last_login_location = ? WHERE id = ?").run(loc, userId);
        }
      }
    }
  } catch (_) {}
}

app.post("/admin/api/login", (req, res) => {
  const username = String(req.body?.username || "admin").trim() || "admin";
  const password = String(req.body?.password || "");

  const user = db.prepare("SELECT * FROM admin_users WHERE username = ?").get(username);
  if (!user) {
    return res.status(401).json({ error: "账号或密码错误" });
  }
  if (user.status !== "active") {
    return res.status(403).json({ error: "该账号已被禁用，请联系超级管理员" });
  }
  if (!verifyPassword(password, user.password_hash)) {
    return res.status(401).json({ error: "账号或密码错误" });
  }

  const clientIp = getClientIp(req);
  const initialLoc = isPrivateIp(clientIp) ? "本地 / 内网" : (user.last_login_ip === clientIp && user.last_login_location ? user.last_login_location : clientIp);

  const token = crypto.randomBytes(32).toString("hex");
  db.prepare(
    "INSERT INTO admin_sessions (token, user_id, expires_at) VALUES (?, ?, datetime('now', '+7 days'))"
  ).run(token, user.id);
  db.prepare(
    "UPDATE admin_users SET last_login_at = datetime('now'), last_login_ip = ?, last_login_location = ? WHERE id = ?"
  ).run(clientIp, initialLoc, user.id);

  // 异步解析公网 IP 归属地，不阻塞登录响应
  resolveAndSaveLoginLocation(user.id, clientIp);

  res.json({
    token,
    user: {
      id: user.id,
      username: user.username,
      display_name: user.display_name,
      email: user.email || "",
      phone: user.phone || "",
      role: user.role,
      allowed_apps: user.allowed_apps || "*",
      last_login_ip: clientIp,
      last_login_location: initialLoc,
    },
  });
});

app.post("/admin/api/logout", requireAdmin, (req, res) => {
  const auth = req.headers.authorization || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  db.prepare("DELETE FROM admin_sessions WHERE token = ?").run(token);
  res.json({ ok: true });
});

app.get("/admin/api/me", requireAdmin, (req, res) => {
  res.json({ user: req.adminUser });
});

app.put("/admin/api/me/profile", requireAdmin, (req, res) => {
  const displayName = String(req.body?.display_name ?? req.adminUser.display_name).trim();
  const email = String(req.body?.email ?? "").trim();
  const phone = String(req.body?.phone ?? "").trim();
  if (!displayName) {
    return res.status(400).json({ error: "姓名/昵称不能为空" });
  }
  db.prepare("UPDATE admin_users SET display_name = ?, email = ?, phone = ? WHERE id = ?").run(
    displayName,
    email,
    phone,
    req.adminUser.id
  );
  res.json({
    ok: true,
    user: { ...req.adminUser, display_name: displayName, email, phone },
  });
});

app.post("/admin/api/me/password", requireAdmin, (req, res) => {
  const oldPassword = String(req.body?.old_password || "");
  const newPassword = String(req.body?.new_password || "");
  if (newPassword.length < 6) {
    return res.status(400).json({ error: "新密码长度不能少于 6 位" });
  }
  const user = db.prepare("SELECT * FROM admin_users WHERE id = ?").get(req.adminUser.id);
  if (!user || !verifyPassword(oldPassword, user.password_hash)) {
    return res.status(400).json({ error: "原密码不正确" });
  }
  db.prepare("UPDATE admin_users SET password_hash = ? WHERE id = ?").run(hashPassword(newPassword), user.id);
  res.json({ ok: true });
});

app.get("/admin/api/users", requireAdmin, requireRole("super_admin"), (_req, res) => {
  const users = db
    .prepare(
      `SELECT id, username, display_name, email, phone, role, allowed_apps, status,
              last_login_at, last_login_ip, last_login_location, created_at
       FROM admin_users ORDER BY id ASC`
    )
    .all();
  res.json({ users });
});

app.post("/admin/api/users", requireAdmin, requireRole("super_admin"), (req, res) => {
  const username = String(req.body?.username || "").trim().toLowerCase().replace(/[^a-z0-9_.-]/g, "");
  const displayName = String(req.body?.display_name || username).trim();
  const password = String(req.body?.password || "");
  const role = ["super_admin", "operator", "analyst"].includes(req.body?.role) ? req.body.role : "analyst";
  const allowedApps = String(req.body?.allowed_apps || "*").trim() || "*";

  if (!username || username.length < 3) {
    return res.status(400).json({ error: "用户名至少需要 3 位英文/数字字符" });
  }
  if (password.length < 6) {
    return res.status(400).json({ error: "初始密码长度不能少于 6 位" });
  }
  try {
    const info = db
      .prepare(
        `INSERT INTO admin_users (username, display_name, password_hash, role, allowed_apps, status)
         VALUES (?, ?, ?, ?, ?, 'active')`
      )
      .run(username, displayName, hashPassword(password), role, allowedApps);
    res.json({ ok: true, id: info.lastInsertRowid });
  } catch (err) {
    res.status(400).json({ error: "用户名已存在或参数有误" });
  }
});

app.put("/admin/api/users/:id", requireAdmin, requireRole("super_admin"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  const target = db.prepare("SELECT * FROM admin_users WHERE id = ?").get(id);
  if (!target) return res.status(404).json({ error: "账号不存在" });

  const displayName = req.body?.display_name != null ? String(req.body.display_name).trim() : target.display_name;
  const role = ["super_admin", "operator", "analyst"].includes(req.body?.role) ? req.body.role : target.role;
  const allowedApps = req.body?.allowed_apps != null ? (String(req.body.allowed_apps).trim() || "*") : target.allowed_apps;
  const status = ["active", "disabled"].includes(req.body?.status) ? req.body.status : target.status;
  const newPassword = String(req.body?.password || "").trim();

  if (id === req.adminUser.id && (status !== "active" || role !== "super_admin")) {
    return res.status(400).json({ error: "不能禁用或降级当前正在登录的超级管理员账号" });
  }

  db.prepare(
    "UPDATE admin_users SET display_name = ?, role = ?, allowed_apps = ?, status = ? WHERE id = ?"
  ).run(displayName, role, allowedApps, status, id);

  if (newPassword) {
    if (newPassword.length < 6) {
      return res.status(400).json({ error: "重置密码长度不能少于 6 位" });
    }
    db.prepare("UPDATE admin_users SET password_hash = ? WHERE id = ?").run(hashPassword(newPassword), id);
  }
  if (status !== "active") {
    db.prepare("DELETE FROM admin_sessions WHERE user_id = ?").run(id);
  }
  res.json({ ok: true });
});

app.delete("/admin/api/users/:id", requireAdmin, requireRole("super_admin"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  if (id === req.adminUser.id) {
    return res.status(400).json({ error: "不能删除当前登录账号" });
  }
  db.prepare("DELETE FROM admin_sessions WHERE user_id = ?").run(id);
  db.prepare("DELETE FROM admin_users WHERE id = ?").run(id);
  res.json({ ok: true });
});

// ============================================================
// 3. Feidao Multi-App Registry & Analytics Overview
// ============================================================
app.get("/admin/api/apps", requireAdmin, (req, res) => {
  const allApps = db.prepare("SELECT * FROM apps ORDER BY id ASC").all();
  const apps = allApps.filter((a) => userCanAccessApp(req.adminUser, a.app_id));
  res.json({ apps });
});

app.post("/admin/api/apps", requireAdmin, requireRole("super_admin"), (req, res) => {
  const appId = String(req.body?.app_id || "").trim().toLowerCase().replace(/[^a-z0-9_-]/g, "");
  const name = String(req.body?.name || "").trim();
  const platform = String(req.body?.platform || "iOS").trim();
  const bundleId = String(req.body?.bundle_id || "").trim();
  const iconEmoji = String(req.body?.icon_emoji || "📱").trim();
  const color = String(req.body?.color || "#2563eb").trim();
  const description = String(req.body?.description || "").trim();
  if (!appId || !name) {
    return res.status(400).json({ error: "app_id 和应用名称不能为空" });
  }
  try {
    db.prepare(`
      INSERT INTO apps (app_id, name, platform, bundle_id, icon_emoji, color, description)
      VALUES (?, ?, ?, ?, ?, ?, ?)
    `).run(appId, name, platform, bundleId, iconEmoji, color, description);
    res.json({ ok: true, app_id: appId });
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

app.get("/admin/api/analytics/overview", requireAdmin, (req, res) => {
  const days = Math.min(90, Math.max(1, parseInt(req.query.days || "7", 10) || 7));
  const appId = String(req.query.appId || "all").trim();
  const sinceExpr = `-${days} days`;
  const appWhere = appId && appId !== "all" ? " AND app_id = ?" : "";
  const appParams = appId && appId !== "all" ? [appId] : [];

  const totalEvents = db
    .prepare(`SELECT COUNT(*) AS c FROM analytics_events WHERE created_at >= datetime('now', ?)${appWhere}`)
    .get(sinceExpr, ...appParams).c;

  const activeDevices = db
    .prepare(
      `SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE device_id != '' AND created_at >= datetime('now', ?)${appWhere}`
    )
    .get(sinceExpr, ...appParams).c;

  const todayDAU = db
    .prepare(
      `SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE device_id != '' AND substr(created_at, 1, 10) = date('now')${appWhere}`
    )
    .get(...appParams).c;

  const totalDevices = db
    .prepare(`SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE device_id != ''${appWhere}`)
    .get(...appParams).c;

  const countEvent = (name) =>
    db
      .prepare(`SELECT COUNT(*) AS c FROM analytics_events WHERE event_name = ? AND created_at >= datetime('now', ?)${appWhere}`)
      .get(name, sinceExpr, ...appParams).c;

  const appOpens = countEvent("app_open");
  const commitCount = countEvent("pending_commit");
  const cookCheckinCount = countEvent("cook_checkin");
  const widgetOpenCount = countEvent("widget_open");
  const dishViewCount = countEvent("dish_view");
  const shareCount = countEvent("dish_share_click");
  const unmatchedCount = countEvent("ingredient_unmatched");
  const vipExposureCount = countEvent("vip_exposure");
  const vipClickCount = countEvent("vip_click");

  // Compute D1 & D7 retention across cohorts
  const firstDays = db
    .prepare(
      `SELECT device_id, MIN(substr(created_at, 1, 10)) AS first_day
       FROM analytics_events
       WHERE device_id != ''${appWhere}
       GROUP BY device_id`
    )
    .all(...appParams);
  const activeDayPairs = new Set(
    db
      .prepare(
        `SELECT DISTINCT device_id || '|' || substr(created_at, 1, 10) AS k
         FROM analytics_events
         WHERE device_id != ''${appWhere}`
      )
      .all(...appParams)
      .map((r) => r.k)
  );
  const addDays = (iso, delta) => {
    const d = new Date(`${iso}T00:00:00Z`);
    d.setUTCDate(d.getUTCDate() + delta);
    return d.toISOString().slice(0, 10);
  };
  const todayIso = new Date().toISOString().slice(0, 10);
  let d1Base = 0, d1Hit = 0, d7Base = 0, d7Hit = 0;
  for (const row of firstDays) {
    const d1 = addDays(row.first_day, 1);
    if (d1 <= todayIso) {
      d1Base++;
      if (activeDayPairs.has(`${row.device_id}|${d1}`)) d1Hit++;
    }
    const d7 = addDays(row.first_day, 7);
    if (d7 <= todayIso) {
      d7Base++;
      if (activeDayPairs.has(`${row.device_id}|${d7}`)) d7Hit++;
    }
  }

  const parseRows = db
    .prepare(
      `SELECT properties_json FROM analytics_events WHERE event_name = 'parse_result' AND created_at >= datetime('now', ?)${appWhere}`
    )
    .all(sinceExpr, ...appParams);

  let parseTotal = 0;
  let parseSuccess = 0;
  let durationSum = 0;
  let durationCount = 0;
  for (const r of parseRows) {
    parseTotal++;
    try {
      const p = JSON.parse(r.properties_json || "{}");
      if (p.status === "success" || p.status === "completed" || p.success === true) parseSuccess++;
      if (typeof p.duration_ms === "number" && p.duration_ms > 0) {
        durationSum += p.duration_ms;
        durationCount++;
      }
    } catch (_) {}
  }

  const importRows = db
    .prepare(
      `SELECT properties_json FROM analytics_events WHERE event_name = 'import_click' AND created_at >= datetime('now', ?)${appWhere}`
    )
    .all(sinceExpr, ...appParams);
  const importSources = {};
  for (const r of importRows) {
    try {
      const src = JSON.parse(r.properties_json || "{}").source || "unknown";
      importSources[src] = (importSources[src] || 0) + 1;
    } catch (_) {}
  }

  const dailyTrend = db
    .prepare(
      `SELECT substr(created_at, 1, 10) AS day,
              COUNT(*) AS events,
              COUNT(DISTINCT NULLIF(device_id, '')) AS devices,
              SUM(CASE WHEN event_name = 'app_open' THEN 1 ELSE 0 END) AS opens,
              SUM(CASE WHEN event_name = 'parse_result' THEN 1 ELSE 0 END) AS parses,
              SUM(CASE WHEN event_name = 'pending_commit' THEN 1 ELSE 0 END) AS commits,
              SUM(CASE WHEN event_name = 'dish_view' THEN 1 ELSE 0 END) AS dishViews,
              SUM(CASE WHEN event_name = 'cook_checkin' THEN 1 ELSE 0 END) AS checkins,
              SUM(CASE WHEN event_name = 'widget_open' THEN 1 ELSE 0 END) AS widgetOpens,
              SUM(CASE WHEN event_name = 'vip_exposure' THEN 1 ELSE 0 END) AS vipExposures,
              SUM(CASE WHEN event_name = 'vip_click' THEN 1 ELSE 0 END) AS vipClicks
       FROM analytics_events
       WHERE created_at >= datetime('now', ?)${appWhere}
       GROUP BY day
       ORDER BY day ASC`
    )
    .all(sinceExpr, ...appParams);

  const eventBreakdown = db
    .prepare(
      `SELECT event_name, COUNT(*) AS count
       FROM analytics_events
       WHERE created_at >= datetime('now', ?)${appWhere}
       GROUP BY event_name
       ORDER BY count DESC`
    )
    .all(sinceExpr, ...appParams);

  const pendingMissingCount = db
    .prepare("SELECT COUNT(*) AS c FROM missing_ingredients WHERE status = 'pending'")
    .get().c;

  const sessionStats = db
    .prepare(
      `SELECT AVG(CASE WHEN duration_ms > 0 THEN duration_ms END) AS avg_dur,
              COUNT(*) AS session_count
       FROM analytics_sessions
       WHERE started_at >= datetime('now', ?)${appWhere}`
    )
    .get(sinceExpr, ...appParams);

  const ahaStats = db
    .prepare(
      `SELECT COUNT(*) AS total_devices,
              SUM(CASE WHEN first_commit_at IS NOT NULL THEN 1 ELSE 0 END) AS committed_devices,
              AVG(CASE WHEN time_to_first_commit_sec >= 0 THEN time_to_first_commit_sec END) AS avg_first_commit_sec
       FROM analytics_devices
       WHERE 1=1${appWhere}`
    )
    .get(...appParams);

  const pageDwellStats = db
    .prepare(
      `SELECT page_name,
              COUNT(*) AS views,
              SUM(CASE WHEN is_bounce = 0 THEN 1 ELSE 0 END) AS valid_views,
              ROUND(AVG(CASE WHEN is_bounce = 0 THEN duration_ms END)) AS avg_dwell_ms
       FROM analytics_page_views
       WHERE created_at >= datetime('now', ?)${appWhere}
       GROUP BY page_name
       ORDER BY views DESC`
    )
    .all(sinceExpr, ...appParams);

  const promptQualityStats = db
    .prepare(
      `SELECT prompt_version,
              SUM(CASE WHEN is_reprocess = 0 AND status NOT IN ('notLink', 'linkError') THEN 1 ELSE 0 END) AS total_parses,
              SUM(CASE WHEN status = 'completed' THEN 1 ELSE 0 END) AS success_parses,
              SUM(CASE WHEN status = 'nonFood' THEN 1 ELSE 0 END) AS non_food_count,
              SUM(CASE WHEN status = 'notLink' THEN 1 ELSE 0 END) AS not_link_count,
              SUM(CASE WHEN status = 'linkError' THEN 1 ELSE 0 END) AS link_error_count,
              SUM(is_reprocess) AS reprocess_count,
              ROUND(AVG(CASE WHEN duration_ms > 0 AND status NOT IN ('notLink', 'linkError') THEN duration_ms END)) AS avg_duration_ms
       FROM analytics_parse_jobs
       WHERE created_at >= datetime('now', ?)${appWhere}
       GROUP BY prompt_version
       ORDER BY total_parses DESC`
    )
    .all(sinceExpr, ...appParams);

  const linkDomainStats = db
    .prepare(
      `SELECT link_domain,
              COUNT(*) AS total,
              SUM(CASE WHEN status = 'completed' THEN 1 ELSE 0 END) AS success,
              ROUND(AVG(CASE WHEN duration_ms > 0 THEN duration_ms END)) AS avg_duration_ms
       FROM analytics_parse_jobs
       WHERE link_domain != '' AND is_reprocess = 0 AND created_at >= datetime('now', ?)${appWhere}
       GROUP BY link_domain
       ORDER BY total DESC`
    )
    .all(sinceExpr, ...appParams);

  const vipEntryStats = db
    .prepare(
      `SELECT COALESCE(NULLIF(entry_source, ''), 'unknown') AS entry_source,
              SUM(CASE WHEN action = 'exposure' THEN 1 ELSE 0 END) AS exposures,
              SUM(CASE WHEN action = 'click' THEN 1 ELSE 0 END) AS clicks
       FROM analytics_vip_funnel
       WHERE created_at >= datetime('now', ?)${appWhere}
       GROUP BY entry_source
       ORDER BY exposures DESC`
    )
    .all(sinceExpr, ...appParams);

  // Feidao multi-app comparison summary
  const registeredApps = db.prepare("SELECT * FROM apps ORDER BY id ASC").all();
  const appComparison = registeredApps.map((appRow) => {
    const aid = appRow.app_id;
    const dau = db
      .prepare("SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE app_id = ? AND device_id != '' AND substr(created_at, 1, 10) = date('now')")
      .get(aid).c;
    const actDev = db
      .prepare("SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE app_id = ? AND device_id != '' AND created_at >= datetime('now', ?)")
      .get(aid, sinceExpr).c;
    const totDev = db
      .prepare("SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE app_id = ? AND device_id != ''")
      .get(aid).c;
    const evCount = db
      .prepare("SELECT COUNT(*) AS c FROM analytics_events WHERE app_id = ? AND created_at >= datetime('now', ?)")
      .get(aid, sinceExpr).c;
    const opens = db
      .prepare("SELECT COUNT(*) AS c FROM analytics_events WHERE app_id = ? AND event_name = 'app_open' AND created_at >= datetime('now', ?)")
      .get(aid, sinceExpr).c;
    const vExp = db
      .prepare("SELECT COUNT(*) AS c FROM analytics_events WHERE app_id = ? AND event_name = 'vip_exposure' AND created_at >= datetime('now', ?)")
      .get(aid, sinceExpr).c;
    const vClk = db
      .prepare("SELECT COUNT(*) AS c FROM analytics_events WHERE app_id = ? AND event_name = 'vip_click' AND created_at >= datetime('now', ?)")
      .get(aid, sinceExpr).c;
    return {
      app_id: aid,
      name: appRow.name,
      platform: appRow.platform,
      icon_emoji: appRow.icon_emoji,
      color: appRow.color,
      status: appRow.status,
      todayDAU: dau,
      activeDevices: actDev,
      totalDevices: totDev,
      events: evCount,
      appOpens: opens,
      vipExposureCount: vExp,
      vipClickCount: vClk,
      vipCtr: vExp > 0 ? Math.round((vClk / vExp) * 1000) / 10 : 0,
    };
  });

  // ============================================================
  // Enhanced Analytics v2: North Star, 8-Step Funnel, N-Day & Aha Retention,
  // Engagement Percentiles, AI P50/P95 & Fail Reasons, 5-Step Commercialization, Cost & Margin
  // ============================================================
  const calcPercentile = (arr, p) => {
    if (!arr.length) return 0;
    const sorted = [...arr].sort((a, b) => a - b);
    const idx = Math.min(sorted.length - 1, Math.max(0, Math.ceil((p / 100) * sorted.length) - 1));
    return Math.round(sorted[idx]);
  };

  // 1. North Star + DAU/MAU + New vs Returning + Resurrection
  const weeklyCheckins = db
    .prepare(`SELECT COUNT(*) AS c FROM analytics_events WHERE event_name = 'cook_checkin' AND created_at >= datetime('now', '-7 days')${appWhere}`)
    .get(...appParams).c;
  const weeklyCommits = db
    .prepare(`SELECT COUNT(*) AS c FROM analytics_events WHERE event_name = 'pending_commit' AND created_at >= datetime('now', '-7 days')${appWhere}`)
    .get(...appParams).c;
  const weeklyActiveCookers = db
    .prepare(`SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE event_name = 'cook_checkin' AND device_id != '' AND created_at >= datetime('now', '-7 days')${appWhere}`)
    .get(...appParams).c;
  const mau30 = db
    .prepare(`SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE device_id != '' AND created_at >= datetime('now', '-30 days')${appWhere}`)
    .get(...appParams).c;

  const firstDayMap = new Map(firstDays.map((r) => [r.device_id, r.first_day]));
  const todayDeviceRows = db
    .prepare(`SELECT DISTINCT device_id FROM analytics_events WHERE device_id != '' AND substr(created_at, 1, 10) = date('now')${appWhere}`)
    .all(...appParams);
  let todayNewDevices = 0;
  let todayReturningDevices = 0;
  for (const r of todayDeviceRows) {
    if (firstDayMap.get(r.device_id) === todayIso) todayNewDevices++;
    else todayReturningDevices++;
  }

  // Resurrection: devices active before (now - days - 7), inactive in the 7 days before window, and active again in window
  const windowStartIso = addDays(todayIso, -days);
  const gapStartIso = addDays(windowStartIso, -7);
  const allDeviceDaysRows = db
    .prepare(`SELECT device_id, substr(created_at, 1, 10) AS day FROM analytics_events WHERE device_id != ''${appWhere} GROUP BY device_id, day`)
    .all(...appParams);
  const deviceDaysMap = new Map();
  for (const r of allDeviceDaysRows) {
    if (!deviceDaysMap.has(r.device_id)) deviceDaysMap.set(r.device_id, []);
    deviceDaysMap.get(r.device_id).push(r.day);
  }
  let resurrectionBase = 0;
  let resurrectedCount = 0;
  for (const [, dList] of deviceDaysMap.entries()) {
    const hadOld = dList.some((d) => d < gapStartIso);
    const hadGap = dList.some((d) => d >= gapStartIso && d < windowStartIso);
    const activeInWindow = dList.some((d) => d >= windowStartIso);
    if (hadOld && !hadGap) {
      resurrectionBase++;
      if (activeInWindow) resurrectedCount++;
    }
  }

  // 2. 8-Step Core Conversion Funnel (Distinct devices in window)
  const distinctDevicesByEvent = (eventNames) => {
    const ph = eventNames.map(() => "?").join(",");
    return new Set(
      db
        .prepare(`SELECT DISTINCT device_id FROM analytics_events WHERE device_id != '' AND event_name IN (${ph}) AND created_at >= datetime('now', ?)${appWhere}`)
        .all(...eventNames, sinceExpr, ...appParams)
        .map((r) => r.device_id)
    );
  };
  const funnelOpenSet = distinctDevicesByEvent(["app_open"]);
  const funnelEntrySet = distinctDevicesByEvent(["import_click", "media_permission_result", "import_submit"]);
  const funnelSubmitSet = distinctDevicesByEvent(["import_submit"]);
  const funnelParseStartSet = distinctDevicesByEvent(["parse_start"]);
  const funnelParseSuccessSet = new Set(
    db
      .prepare(`SELECT DISTINCT device_id, properties_json FROM analytics_events WHERE device_id != '' AND event_name = 'parse_result' AND created_at >= datetime('now', ?)${appWhere}`)
      .all(sinceExpr, ...appParams)
      .filter((r) => {
        try {
          const p = JSON.parse(r.properties_json || "{}");
          return p.status === "success" || p.status === "completed" || p.success === true;
        } catch {
          return false;
        }
      })
      .map((r) => r.device_id)
  );
  const funnelCommitCounts = db
    .prepare(`SELECT device_id, COUNT(*) AS c FROM analytics_events WHERE device_id != '' AND event_name = 'pending_commit' AND created_at >= datetime('now', ?)${appWhere} GROUP BY device_id`)
    .all(sinceExpr, ...appParams);
  const funnelCommit1Set = new Set(funnelCommitCounts.filter((r) => r.c >= 1).map((r) => r.device_id));
  const funnelCommit2Set = new Set(funnelCommitCounts.filter((r) => r.c >= 2).map((r) => r.device_id));
  const funnelCheckinSet = distinctDevicesByEvent(["cook_checkin"]);

  const rawFunnelSteps = [
    { key: "app_open", label: "启动 App", users: funnelOpenSet.size },
    { key: "import_entry", label: "点击导入 / 授权", users: funnelEntrySet.size },
    { key: "import_submit", label: "提交素材", users: funnelSubmitSet.size },
    { key: "parse_start", label: "AI 解析开始", users: funnelParseStartSet.size },
    { key: "parse_success", label: "解析成功", users: funnelParseSuccessSet.size },
    { key: "first_commit", label: "确认入库", users: funnelCommit1Set.size },
    { key: "first_cook", label: "下厨打卡", users: funnelCheckinSet.size },
    { key: "second_commit", label: "二次入库", users: funnelCommit2Set.size },
  ];
  const baseUsers = rawFunnelSteps[0].users || 0;
  let maxDropDelta = -1;
  let maxDropIdx = -1;
  const conversionFunnel = rawFunnelSteps.map((s, idx) => {
    const prevUsers = idx === 0 ? s.users : rawFunnelSteps[idx - 1].users;
    const stepRate = prevUsers > 0 ? Math.min(100, Math.round((s.users / prevUsers) * 1000) / 10) : null;
    const overallRate = baseUsers > 0 ? Math.min(100, Math.round((s.users / baseUsers) * 1000) / 10) : null;
    if (idx > 0 && prevUsers > 0) {
      const dropPct = Math.max(0, 100 - (s.users / prevUsers) * 100);
      if (dropPct > maxDropDelta) {
        maxDropDelta = dropPct;
        maxDropIdx = idx;
      }
    }
    return { ...s, stepRate, overallRate, prevUsers, isMaxDropoff: false };
  });
  if (maxDropIdx >= 0 && maxDropDelta > 0) {
    conversionFunnel[maxDropIdx].isMaxDropoff = true;
  }

  // 3. N-Day Retention Curve (D1, D3, D7, D14, D30) + Aha Split (Committed vs Uncommitted)
  const committedAllTimeSet = new Set(
    db
      .prepare(`SELECT DISTINCT device_id FROM analytics_events WHERE device_id != '' AND event_name = 'pending_commit'${appWhere}`)
      .all(...appParams)
      .map((r) => r.device_id)
  );
  const calcRetentionForOffset = (offset, filterFn = null) => {
    let base = 0;
    let hit = 0;
    for (const row of firstDays) {
      if (filterFn && !filterFn(row.device_id)) continue;
      const targetDay = addDays(row.first_day, offset);
      if (targetDay <= todayIso) {
        base++;
        if (activeDayPairs.has(`${row.device_id}|${targetDay}`)) hit++;
      }
    }
    return {
      day: offset,
      base,
      hit,
      rate: base > 0 ? Math.round((hit / base) * 1000) / 10 : null,
    };
  };
  const retentionStructure = {
    curve: [1, 3, 7, 14, 30].map((d) => calcRetentionForOffset(d)),
    ahaComparison: {
      committed: {
        users: firstDays.filter((r) => committedAllTimeSet.has(r.device_id)).length,
        d1: calcRetentionForOffset(1, (id) => committedAllTimeSet.has(id)),
        d3: calcRetentionForOffset(3, (id) => committedAllTimeSet.has(id)),
        d7: calcRetentionForOffset(7, (id) => committedAllTimeSet.has(id)),
      },
      uncommitted: {
        users: firstDays.filter((r) => !committedAllTimeSet.has(r.device_id)).length,
        d1: calcRetentionForOffset(1, (id) => !committedAllTimeSet.has(id)),
        d3: calcRetentionForOffset(3, (id) => !committedAllTimeSet.has(id)),
        d7: calcRetentionForOffset(7, (id) => !committedAllTimeSet.has(id)),
      },
    },
  };

  // 4. Engagement Distribution (Session P50/P90, Deduplicated Dish Views, Active Days Buckets)
  const sessionDurRows = db
    .prepare(`SELECT duration_ms FROM analytics_sessions WHERE duration_ms > 0 AND started_at >= datetime('now', ?)${appWhere}`)
    .all(sinceExpr, ...appParams)
    .map((r) => Number(r.duration_ms));

  // Deduplicate dish_view: same (device_id + session_id + dish_id) counts once, or within 5s window
  const dishViewRawRows = db
    .prepare(
      `SELECT device_id, session_id, properties_json, created_at
       FROM analytics_events
       WHERE event_name = 'dish_view' AND created_at >= datetime('now', ?)${appWhere}
       ORDER BY created_at ASC`
    )
    .all(sinceExpr, ...appParams);
  const seenSessionDish = new Set();
  const lastDeviceDishTs = new Map();
  const dedupViewsByDevice = new Map();
  const dedupViewsBySession = new Map();
  let dishViewDedupCount = 0;
  for (const r of dishViewRawRows) {
    let dishId = "unknown";
    try {
      const p = JSON.parse(r.properties_json || "{}");
      dishId = String(p.dish_id || p.dish_name || "unknown");
    } catch {}
    const dev = r.device_id || "anon";
    const sess = r.session_id || "";
    const ts = Date.parse(r.created_at + "Z") || 0;
    if (sess) {
      const sk = `${dev}|${sess}|${dishId}`;
      if (seenSessionDish.has(sk)) continue;
      seenSessionDish.add(sk);
    } else {
      const dk = `${dev}|${dishId}`;
      const prevTs = lastDeviceDishTs.get(dk) || 0;
      if (ts > 0 && prevTs > 0 && ts - prevTs < 5000) continue;
      lastDeviceDishTs.set(dk, ts);
    }
    dishViewDedupCount++;
    dedupViewsByDevice.set(dev, (dedupViewsByDevice.get(dev) || 0) + 1);
    if (sess) dedupViewsBySession.set(sess, (dedupViewsBySession.get(sess) || 0) + 1);
  }
  const viewsPerDeviceArr = Array.from(dedupViewsByDevice.values());
  const viewsPerSessionArr = Array.from(dedupViewsBySession.values());

  // Active days buckets in window
  const activeDaysInWindowRows = db
    .prepare(
      `SELECT device_id, COUNT(DISTINCT substr(created_at, 1, 10)) AS active_days
       FROM analytics_events
       WHERE device_id != '' AND created_at >= datetime('now', ?)${appWhere}
       GROUP BY device_id`
    )
    .all(sinceExpr, ...appParams);
  const activeDaysBuckets = { d1: 0, d2_3: 0, d4_6: 0, d7plus: 0 };
  for (const r of activeDaysInWindowRows) {
    const n = Number(r.active_days || 0);
    if (n <= 1) activeDaysBuckets.d1++;
    else if (n <= 3) activeDaysBuckets.d2_3++;
    else if (n <= 6) activeDaysBuckets.d4_6++;
    else activeDaysBuckets.d7plus++;
  }

  const engagementDistribution = {
    sessionSampleSize: sessionDurRows.length,
    sessionAvgMs: Math.round(sessionStats?.avg_dur || 0),
    sessionP50Ms: calcPercentile(sessionDurRows, 50),
    sessionP90Ms: calcPercentile(sessionDurRows, 90),
    dishViewRawCount: dishViewCount,
    dishViewDedupCount,
    dishViewUsers: viewsPerDeviceArr.length,
    dishViewPerUserMean: viewsPerDeviceArr.length > 0 ? Math.round((dishViewDedupCount / viewsPerDeviceArr.length) * 10) / 10 : 0,
    dishViewPerUserP50: calcPercentile(viewsPerDeviceArr, 50),
    dishViewPerUserP90: calcPercentile(viewsPerDeviceArr, 90),
    avgViewsPerSession: viewsPerSessionArr.length > 0 ? Math.round((viewsPerSessionArr.reduce((a, b) => a + b, 0) / viewsPerSessionArr.length) * 10) / 10 : 0,
    activeDaysBuckets,
  };

  // 5. AI Quality: Separate Success vs Fail P50/P95 + Failure Reason Breakdown + API Error Rate
  const successDurs = [];
  const failDurs = [];
  const failReasonCounts = {
    non_food: 0,
    not_link: 0,
    link_unreachable: 0,
    timeout: 0,
    model_error: 0,
    other: 0,
  };
  for (const r of parseRows) {
    try {
      const p = JSON.parse(r.properties_json || "{}");
      const isOk = p.status === "success" || p.status === "completed" || p.success === true;
      const d = typeof p.duration_ms === "number" && p.duration_ms > 0 ? p.duration_ms : 0;
      if (isOk) {
        if (d > 0) successDurs.push(d);
      } else {
        if (d > 0) failDurs.push(d);
        const err = String(p.error || p.error_reason || p.status || "").toLowerCase();
        if (err.includes("non_food") || err.includes("nonfood") || err.includes("非美食")) failReasonCounts.non_food++;
        else if (err.includes("timeout") || err.includes("timed out") || err.includes("超时")) failReasonCounts.timeout++;
        else if (err.includes("not_link") || err.includes("notlink")) failReasonCounts.not_link++;
        else if (err.includes("unreachable") || err.includes("link_error") || err.includes("打不开")) failReasonCounts.link_unreachable++;
        else if (err.includes("http") || err.includes("json") || err.includes("model") || err.includes("429") || err.includes("502")) failReasonCounts.model_error++;
        else failReasonCounts.other++;
      }
    } catch {}
  }
  failReasonCounts.non_food += countEvent("parse_non_food");
  failReasonCounts.not_link += countEvent("parse_not_link");
  failReasonCounts.link_unreachable += countEvent("parse_link_unreachable");

  const apiPerfRow = db
    .prepare(
      `SELECT COUNT(*) AS total, SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS errs
       FROM monitor_perf_samples
       WHERE created_at >= datetime('now', ?)${appWhere}`
    )
    .get(sinceExpr, ...appParams);
  const apiTotalSamples = Number(apiPerfRow?.total || 0);
  const apiErrorCount = Number(apiPerfRow?.errs || 0);

  const aiQuality = {
    successCount: parseSuccess,
    failCount: Math.max(0, parseTotal - parseSuccess),
    successP50Ms: calcPercentile(successDurs, 50),
    successP95Ms: calcPercentile(successDurs, 95),
    successAvgMs: successDurs.length ? Math.round(successDurs.reduce((a, b) => a + b, 0) / successDurs.length) : 0,
    failP50Ms: calcPercentile(failDurs, 50),
    failP95Ms: calcPercentile(failDurs, 95),
    failAvgMs: failDurs.length ? Math.round(failDurs.reduce((a, b) => a + b, 0) / failDurs.length) : 0,
    failReasons: [
      { key: "non_food", label: "非食物内容", count: failReasonCounts.non_food },
      { key: "not_link", label: "非有效链接", count: failReasonCounts.not_link },
      { key: "link_unreachable", label: "链接不可达/打不开", count: failReasonCounts.link_unreachable },
      { key: "timeout", label: "请求超时", count: failReasonCounts.timeout },
      { key: "model_error", label: "模型/接口报错", count: failReasonCounts.model_error },
      { key: "other", label: "其它失败", count: failReasonCounts.other },
    ],
    apiTotalSamples,
    apiErrorCount,
    apiErrorRate: apiTotalSamples > 0 ? Math.round((apiErrorCount / apiTotalSamples) * 1000) / 10 : 0,
  };

  // 6. Commercialization 5-Step Funnel + MRR / ARPPU / Package Breakdown
  const vipExpDevices = distinctDevicesByEvent(["vip_exposure"]).size;
  const vipClkDevices = distinctDevicesByEvent(["vip_click"]).size;
  const vipStartDevices = distinctDevicesByEvent(["vip_purchase_start"]).size;
  const vipSuccessRows = db
    .prepare(
      `SELECT device_id, properties_json FROM analytics_events
       WHERE event_name IN ('vip_purchase_success', 'vip_purchase_result') AND created_at >= datetime('now', ?)${appWhere}`
    )
    .all(sinceExpr, ...appParams);
  const payingDeviceSet = new Set();
  let totalRevenueCny = 0;
  let mrrCny = 0;
  const packageMap = {};
  for (const r of vipSuccessRows) {
    try {
      const p = JSON.parse(r.properties_json || "{}");
      if (p.status && p.status !== "success" && p.success !== true) continue;
      if (r.device_id) payingDeviceSet.add(r.device_id);
      const price = Number(p.price_cny || p.price || 0);
      if (Number.isFinite(price) && price > 0) {
        totalRevenueCny += price;
        const cycle = String(p.billing_cycle || p.plan_id || "").toLowerCase();
        if (cycle.includes("year") || cycle.includes("annual")) mrrCny += price / 12;
        else if (cycle.includes("lifetime")) mrrCny += price / 24;
        else mrrCny += price;
      }
      const planLabel = String(p.plan_title || p.plan_id || "未知套餐");
      packageMap[planLabel] = (packageMap[planLabel] || 0) + 1;
    } catch {}
  }
  const vipCancelCount = countEvent("vip_purchase_cancel");
  const vipFailCount = countEvent("vip_purchase_fail");
  const payingUsers = payingDeviceSet.size;
  const commSteps = [
    { key: "exposure", label: "订阅页曝光 (vip_exposure)", users: vipExpDevices, count: vipExposureCount },
    { key: "click", label: "点击购买按钮 (vip_click)", users: vipClkDevices, count: vipClickCount },
    { key: "start", label: "拉起 Apple 支付 (purchase_start)", users: vipStartDevices, count: countEvent("vip_purchase_start") },
    { key: "success", label: "支付成功 (purchase_success)", users: payingUsers, count: vipSuccessRows.length },
  ];
  const commercialization = {
    funnel: commSteps.map((s, i) => ({
      ...s,
      stepRate: i === 0 ? 100 : (commSteps[i - 1].users > 0 ? Math.round((s.users / commSteps[i - 1].users) * 1000) / 10 : null),
    })),
    cancelCount: vipCancelCount,
    failCount: vipFailCount,
    payingUsers,
    totalRevenueCny: Math.round(totalRevenueCny * 100) / 100,
    mrrCny: Math.round(mrrCny * 100) / 100,
    arppuCny: payingUsers > 0 ? Math.round((totalRevenueCny / payingUsers) * 100) / 100 : 0,
    payConversionRate: activeDevices > 0 ? Math.round((payingUsers / activeDevices) * 1000) / 10 : 0,
    packageBreakdown: Object.entries(packageMap).map(([plan, count]) => ({ plan, count })),
  };

  // 7. Cost & Gross Margin Economics
  const tokenAgg = db
    .prepare(
      `SELECT COUNT(*) AS calls,
              COALESCE(SUM(prompt_tokens), 0) AS prompt_tokens,
              COALESCE(SUM(completion_tokens), 0) AS completion_tokens,
              COALESCE(SUM(total_tokens), 0) AS total_tokens,
              COALESCE(SUM(estimated_cost_cny), 0) AS total_cost
       FROM llm_token_usage
       WHERE created_at >= datetime('now', ?)${appWhere}`
    )
    .get(sinceExpr, ...appParams);
  const byModel = db
    .prepare(
      `SELECT model_name,
              COUNT(*) AS calls,
              COALESCE(SUM(prompt_tokens), 0) AS prompt_tokens,
              COALESCE(SUM(completion_tokens), 0) AS completion_tokens,
              COALESCE(SUM(total_tokens), 0) AS total_tokens,
              ROUND(COALESCE(SUM(estimated_cost_cny), 0), 4) AS cost_cny
       FROM llm_token_usage
       WHERE created_at >= datetime('now', ?)${appWhere}
       GROUP BY model_name
       ORDER BY cost_cny DESC`
    )
    .all(sinceExpr, ...appParams);
  const totalAiCostCny = Number(tokenAgg?.total_cost || 0);
  const fixedMonthlyCostCny = parseFloat(getSetting("fixed_monthly_infra_cost_cny", "120")) || 120;
  const periodFixedCostCny = Math.round((fixedMonthlyCostCny * (days / 30)) * 100) / 100;
  const grossProfitCny = Math.round((totalRevenueCny - totalAiCostCny) * 100) / 100;
  const grossMarginPct = totalRevenueCny > 0 ? Math.round((grossProfitCny / totalRevenueCny) * 1000) / 10 : null;
  const costEconomics = {
    trackedCalls: Number(tokenAgg?.calls || 0),
    totalPromptTokens: Number(tokenAgg?.prompt_tokens || 0),
    totalCompletionTokens: Number(tokenAgg?.completion_tokens || 0),
    totalTokens: Number(tokenAgg?.total_tokens || 0),
    totalAiCostCny: Math.round(totalAiCostCny * 10000) / 10000,
    costPerParseCny: parseTotal > 0 ? Math.round((totalAiCostCny / parseTotal) * 10000) / 10000 : 0,
    costPerCommitCny: commitCount > 0 ? Math.round((totalAiCostCny / commitCount) * 10000) / 10000 : 0,
    fixedMonthlyCostCny,
    periodFixedCostCny,
    grossProfitCny,
    grossMarginPct,
    byModel,
  };

  res.json({
    appId,
    days,
    totalEvents,
    todayDAU,
    activeDevices,
    totalDevices,
    d1RetentionRate: d1Base > 0 ? Math.round((d1Hit / d1Base) * 1000) / 10 : null,
    d1SampleBase: d1Base,
    d7RetentionRate: d7Base > 0 ? Math.round((d7Hit / d7Base) * 1000) / 10 : null,
    d7SampleBase: d7Base,
    appOpens,
    avgOpensPerUser: activeDevices > 0 ? Math.round((appOpens / activeDevices) * 10) / 10 : 0,
    avgSessionDurationMs: Math.round(sessionStats?.avg_dur || 0),
    ahaCommitRate:
      ahaStats?.total_devices > 0
        ? Math.round((ahaStats.committed_devices / ahaStats.total_devices) * 1000) / 10
        : 0,
    ahaSampleBase: Number(ahaStats?.total_devices || 0),
    avgTimeToFirstCommitSec: Math.round(ahaStats?.avg_first_commit_sec || 0),
    parseTotal,
    parseSuccess,
    parseSuccessRate: parseTotal > 0 ? Math.round((parseSuccess / parseTotal) * 1000) / 10 : 0,
    avgParseMs: durationCount > 0 ? Math.round(durationSum / durationCount) : 0,
    commitCount,
    commitConversionRate: parseSuccess > 0 ? Math.round((commitCount / parseSuccess) * 1000) / 10 : 0,
    cookCheckinCount,
    widgetOpenCount,
    dishViewCount,
    shareCount,
    unmatchedCount,
    vipExposureCount,
    vipClickCount,
    vipCtr: vipExposureCount > 0 ? Math.round((vipClickCount / vipExposureCount) * 1000) / 10 : 0,
    pendingMissingCount,
    importSources,
    dailyTrend,
    eventBreakdown,
    pageDwellStats,
    promptQualityStats,
    linkDomainStats,
    vipEntryStats,
    appComparison,
    northStar: {
      weeklyCheckins,
      weeklyCommits,
      weeklyActiveCookers,
      mau30,
      dauMauRatio: mau30 > 0 ? Math.round((todayDAU / mau30) * 1000) / 10 : 0,
      todayNewDevices,
      todayReturningDevices,
      resurrectedCount,
      resurrectionBase,
      resurrectionRate: resurrectionBase > 0 ? Math.round((resurrectedCount / resurrectionBase) * 1000) / 10 : null,
    },
    conversionFunnel,
    retentionStructure,
    engagementDistribution,
    aiQuality,
    commercialization,
    costEconomics,
    ingredientsVersion: parseInt(getSetting("ingredients_version", "1"), 10) || 1,
    storageMode: getStorageMode(),
    dbPath,
  });
});

app.get("/admin/api/analytics/schema", requireAdmin, (_req, res) => {
  const tables = db
    .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
    .all()
    .map((t) => {
      const count = db.prepare(`SELECT COUNT(*) AS c FROM "${t.name}"`).get().c;
      const columns = db.prepare(`PRAGMA table_info("${t.name}")`).all().map((c) => ({
        name: c.name,
        type: c.type,
        pk: Boolean(c.pk),
      }));
      return { table: t.name, rowCount: count, columns };
    });
  res.json({ tables });
});

// ============================================================
// 3a-extra. User-Level Daily Analytics & Coarse Geo Distribution
// ============================================================
app.get("/admin/api/analytics/users", requireAdmin, (req, res) => {
  const appId = String(req.query.appId || "cooky").trim() || "cooky";
  const days = Math.min(90, Math.max(1, parseInt(req.query.days || "14", 10) || 14));
  const q = String(req.query.q || "").trim();
  const sort = String(req.query.sort || "commits").trim();

  const orderMap = {
    commits: "commits DESC, parses DESC, opens DESC",
    parses: "parses DESC, commits DESC",
    opens: "opens DESC, commits DESC",
    checkins: "checkins DESC, commits DESC",
    active_days: "active_days DESC, commits DESC",
    last_seen: "last_seen_bj DESC",
  };
  const orderSql = orderMap[sort] || orderMap.commits;

  const sinceModifier = `-${days - 1} day`;
  const whereParts = ["e.app_id = ?", "e.device_id != ''", "date(e.created_at, '+8 hours') >= date('now', '+8 hours', ?)"];
  const params = [appId, sinceModifier];
  if (q) {
    whereParts.push("(e.device_id LIKE ? OR e.user_id LIKE ? OR COALESCE(d.last_geo_region, e.geo_region) LIKE ? OR COALESCE(d.last_geo_city, e.geo_city) LIKE ?)");
    params.push(`%${q}%`, `%${q}%`, `%${q}%`, `%${q}%`);
  }

  const users = db
    .prepare(
      `SELECT
         e.device_id,
         MAX(COALESCE(NULLIF(e.user_id, ''), d.user_id, '')) AS user_id,
         MAX(COALESCE(NULLIF(d.last_geo_country, ''), e.geo_country, '')) AS geo_country,
         MAX(COALESCE(NULLIF(d.last_geo_region, ''), e.geo_region, '')) AS geo_region,
         MAX(COALESCE(NULLIF(d.last_geo_city, ''), e.geo_city, '')) AS geo_city,
         MAX(COALESCE(d.latest_app_version, e.app_version, '')) AS app_version,
         MAX(COALESCE(d.is_vip, e.is_vip, 0)) AS is_vip,
         MAX(COALESCE(d.dish_count, e.dish_count, 0)) AS dish_count,
         COUNT(DISTINCT date(e.created_at, '+8 hours')) AS active_days,
         SUM(CASE WHEN e.event_name = 'app_open' THEN 1 ELSE 0 END) AS opens,
         SUM(CASE WHEN e.event_name = 'parse_result' THEN 1 ELSE 0 END) AS parses,
         SUM(CASE WHEN e.event_name = 'pending_commit' THEN 1 ELSE 0 END) AS commits,
         SUM(CASE WHEN e.event_name = 'dish_view' THEN 1 ELSE 0 END) AS dish_views,
         SUM(CASE WHEN e.event_name = 'cook_checkin' THEN 1 ELSE 0 END) AS checkins,
         COUNT(*) AS total_events,
         MAX(datetime(e.created_at, '+8 hours')) AS last_seen_bj
       FROM analytics_events e
       LEFT JOIN analytics_devices d ON d.device_id = e.device_id
       WHERE ${whereParts.join(" AND ")}
       GROUP BY e.device_id
       ORDER BY ${orderSql}
       LIMIT 200`
    )
    .all(...params)
    .map((u) => ({
      ...u,
      location: [u.geo_region, u.geo_city].filter(Boolean).filter((v, idx, arr) => arr.indexOf(v) === idx).join(" · ") || u.geo_country || "未知",
      avg_daily_commits: u.active_days > 0 ? Number((u.commits / u.active_days).toFixed(2)) : 0,
    }));

  const geoDistribution = db
    .prepare(
      `SELECT
         COALESCE(NULLIF(d.last_geo_region, ''), NULLIF(e.geo_region, ''), '未知') AS region,
         COALESCE(NULLIF(d.last_geo_city, ''), NULLIF(e.geo_city, ''), '') AS city,
         COUNT(DISTINCT e.device_id) AS users,
         SUM(CASE WHEN e.event_name = 'pending_commit' THEN 1 ELSE 0 END) AS commits
       FROM analytics_events e
       LEFT JOIN analytics_devices d ON d.device_id = e.device_id
       WHERE e.app_id = ? AND e.device_id != '' AND date(e.created_at, '+8 hours') >= date('now', '+8 hours', ?)
       GROUP BY region, city
       ORDER BY users DESC, commits DESC
       LIMIT 15`
    )
    .all(appId, sinceModifier);

  const totalCommits = users.reduce((s, u) => s + (u.commits || 0), 0);
  const totalActiveUserDays = users.reduce((s, u) => s + (u.active_days || 0), 0);

  res.json({
    days,
    totalUsers: users.length,
    totalCommits,
    avgCommitsPerActiveUserDay: totalActiveUserDays > 0 ? Number((totalCommits / totalActiveUserDays).toFixed(2)) : 0,
    geoDistribution,
    users,
  });
});

app.get("/admin/api/analytics/users/:deviceId/daily", requireAdmin, (req, res) => {
  const deviceId = String(req.params.deviceId || "").trim();
  const appId = String(req.query.appId || "cooky").trim() || "cooky";
  const days = Math.min(90, Math.max(1, parseInt(req.query.days || "30", 10) || 30));
  const sinceModifier = `-${days - 1} day`;

  const device = db.prepare("SELECT * FROM analytics_devices WHERE device_id = ?").get(deviceId) || null;
  const daily = db
    .prepare(
      `SELECT
         date(created_at, '+8 hours') AS day,
         SUM(CASE WHEN event_name = 'app_open' THEN 1 ELSE 0 END) AS opens,
         SUM(CASE WHEN event_name = 'parse_result' THEN 1 ELSE 0 END) AS parses,
         SUM(CASE WHEN event_name = 'pending_commit' THEN 1 ELSE 0 END) AS commits,
         SUM(CASE WHEN event_name = 'dish_view' THEN 1 ELSE 0 END) AS dish_views,
         SUM(CASE WHEN event_name = 'cook_checkin' THEN 1 ELSE 0 END) AS checkins,
         COUNT(*) AS total_events,
         MAX(CASE WHEN geo_city != '' THEN geo_region || ' · ' || geo_city WHEN geo_region != '' THEN geo_region ELSE '' END) AS geo_location
       FROM analytics_events
       WHERE app_id = ? AND device_id = ? AND date(created_at, '+8 hours') >= date('now', '+8 hours', ?)
       GROUP BY day
       ORDER BY day DESC`
    )
    .all(appId, deviceId, sinceModifier);

  res.json({ deviceId, device, days, daily });
});

// ============================================================
// 3b. Admin DB Explorer (with Chinese Table & Column Descriptions)
// ============================================================
const DB_TABLE_DOCS = {
  settings: "全局键值配置表（存储食材库版本号、同步游标等系统配置）",
  app_configs: "App 远端热更新配置表（大模型 Endpoint、模型名、Prompt 模板与链接解析规则）",
  ingredients: "标准食材图库主表（含 317 种内置基础食材与后台热更新新增食材）",
  ingredient_aliases: "食材同义词/别名映射表（将口语或识别别名归一化映射到标准主名）",
  ingredient_snapshots: "食材与别名库版本快照表（用于历史变更追溯与一键回滚）",
  ingredient_deletions: "食材与别名删除增量记录表（用于客户端增量同步删除）",
  missing_ingredients: "客户端上报缺失食材收集箱（按独立用户数与上报次数统计待补图食材）",
  missing_ingredient_devices: "缺失食材去重设备明细表（用于计算每种缺失食材的独立缺失用户数）",
  analytics_events: "客户端行为埋点明细流水表（记录启动、浏览、解析、入库、打卡与粗略地区）",
  analytics_devices: "设备用户画像与生命周期表（累计启动/解析/入库/打卡、Aha 转化与最近地区）",
  analytics_sessions: "用户访问会话表（记录每次冷/热启动来源、停留时长与浏览页数）",
  analytics_page_views: "页面停留与跳出分析表（用于评估各页面停留时长与滚底率）",
  analytics_parse_jobs: "AI 菜谱解析任务流水表（按平台/链接类型统计解析耗时、成功率与报错）",
  analytics_vip_funnel: "VIP 会员商业化漏斗表（曝光 → 选套餐 → 点击 → 支付结果转化追踪）",
  analytics_daily_metrics: "每日指标预聚合宽表（按天汇总 DAU、解析数、入库数等核心 KPI）",
  ip_geo_cache: "IP 粗略地理位置缓存表（缓存 IP 对应的国家/省/市，避免重复查询外网）",
  apps: "多应用注册表（飞岛科技中台接入的各产品元信息）",
  admin_audit_logs: "中台运营操作审计日志表（记录谁在何时修改、发布、删除或回滚了什么内容）",
  admin_users: "中台管理员账号与 RBAC 角色权限表",
  admin_sessions: "中台管理员登录会话 Token 表",
  recipe_url_cache: "菜谱链接解析结果缓存表（相同链接秒级命中，免重复调用大模型）",
  llm_parse_logs: "大模型输入输出审计日志表（记录上下文、OCR、输出 JSON 与耗时）",
  llm_accounts: "大模型账号与 API Key 管理表（ECS 代理主备调度与额度统计，密钥已脱敏）",
  media_archive_tasks: "NAS 媒体冷归档任务队列表（ECS 临时中转与本地 NAS 同步状态）",
  monitor_error_events: "客户端与服务端异常/崩溃错误采集表",
  monitor_perf_samples: "接口耗时与性能采样记录表（用于 P95/P99 监控）",
  monitor_host_metrics: "服务器主机资源监控表（CPU、内存、磁盘、网络负载时序数据）",
  monitor_alerts: "监控告警事件记录表（触发阈值、级别与恢复状态）",
  user_feedbacks: "用户意见反馈表（记录客户端提交的建议、Bug 反馈、菜谱纠错及处理状态）",
  analytics_push_events: "推送通知效果与转化归因表（记录通知权限同意率、各场景排程、打开率 CTR 及 2 小时内下厨转化）",
};

const DB_COLUMN_DOCS = {
  id: "自增主键 ID",
  key: "配置键名",
  value: "配置值",
  app_id: "所属应用标识（如 cooky）",
  version: "版本号",
  name: "名称 / 标准中文主名",
  english_name: "英文名称",
  category: "分类（main主料 / auxiliary辅料 / seasoning调料）",
  icon_name: "食材图标资源名（对应客户端 Assets 或远端缓存文件名）",
  image_url: "图片访问 URL 路径",
  is_builtin: "是否内置基础数据（1=内置，0=后台热更新）",
  updated_version: "最近变更对应的食材库版本号（用于客户端增量同步）",
  alias: "同义词 / 别名",
  target_name: "映射目标标准主名",
  raw_name: "客户端原始上报食材名",
  sample_dish_title: "上报时所属示例菜谱名称",
  suggested_category: "建议归属分类",
  report_count: "累计上报总次数",
  unique_device_count: "独立上报设备/用户数",
  status: "当前状态（如 pending / resolved_alias / resolved_new / ignored / completed / failed）",
  resolved_to: "处理结果（归并的目标主名或新增的食材名）",
  last_reported_at: "最近一次上报时间（UTC）",
  event_id: "客户端事件唯一幂等 ID",
  event_name: "埋点事件名（如 app_open / parse_result / pending_commit / dish_view / cook_checkin）",
  device_id: "匿名设备唯一标识（用于统计独立用户）",
  user_id: "用户账号标识（如有）",
  app_version: "客户端 App 版本号",
  os_version: "iOS 系统版本",
  prompt_version: "生效的 Prompt 版本号",
  session_id: "单次启动会话 ID",
  is_vip: "是否 VIP 会员（1=是，0=否）",
  network_type: "网络类型（wifi / 5g / 4g 等）",
  dish_count: "用户当前库内菜谱总数",
  category_count: "用户当前分类总数",
  client_ip_prefix: "脱敏客户端 IP 前三段（仅用于排障，不存完整 IP）",
  geo_country: "粗略位置：国家（基于 IP 离线/缓存解析，无 GPS 权限弹窗）",
  geo_region: "粗略位置：省份 / 州",
  geo_city: "粗略位置：城市",
  last_geo_country: "最近活跃粗略国家",
  last_geo_region: "最近活跃粗略省份",
  last_geo_city: "最近活跃粗略城市",
  properties_json: "埋点扩展属性 JSON",
  client_ts: "客户端本地触发时间戳",
  first_seen_at: "首次出现时间（UTC）",
  last_seen_at: "最近活跃时间（UTC）",
  total_opens: "累计启动次数",
  total_parses: "累计 AI 解析次数",
  total_commits: "累计成功入库菜谱数",
  total_checkins: "累计下厨打卡次数",
  first_import_at: "首次提交导入时间",
  first_commit_at: "首次成功入库时间（Aha Moment）",
  time_to_first_commit_sec: "从首次打开到首次入库耗时（秒）",
  duration_ms: "耗时 / 停留时长（毫秒）",
  created_at: "记录创建时间（UTC）",
  updated_at: "记录更新时间（UTC）",
  note: "备注说明",
  snapshot_json: "完整版本快照 JSON",
  kind: "类型标识",
  key_name: "被删除的主名或别名",
  url_key: "标准化链接唯一键（如 xhs:note_id）",
  dish_name: "解析出的菜谱名称",
  recipe_json: "结构化菜谱 JSON 缓存",
  hit_count: "缓存命中次数",
  is_manual_edited: "是否经人工运营精修（1=是）",
  ip: "公网 IP（仅缓存表使用）",
  country: "国家",
  region: "省份",
  city: "城市",
  username: "管理员登录用户名",
  role: "管理员角色（super_admin / operator / analyst）",
  last_login_ip: "最近登录 IP",
  last_login_location: "最近登录地点",
};

function getColumnComment(colName) {
  return DB_COLUMN_DOCS[colName] || "";
}

const COOKY_ONLY_TABLES = new Set([
  "app_configs",
  "ingredients",
  "ingredient_aliases",
  "ingredient_snapshots",
  "ingredient_deletions",
  "missing_ingredients",
  "missing_ingredient_devices",
  "recipe_url_cache",
  "llm_parse_logs",
  "llm_accounts",
  "media_archive_tasks",
  "settings",
  "ip_geo_cache",
]);

const PLATFORM_GLOBAL_TABLES = new Set(["apps", "admin_users", "admin_sessions"]);

app.get("/admin/api/db/tables", requireAdmin, requireRole("super_admin"), (req, res) => {
  const appId = String(req.query.appId || "").trim();
  const allTables = db
    .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
    .all();

  const tables = [];
  for (const t of allTables) {
    if (appId && PLATFORM_GLOBAL_TABLES.has(t.name)) continue;
    const rawCols = db.prepare(`PRAGMA table_info("${t.name}")`).all();
    const hasAppId = rawCols.some((c) => c.name === "app_id");

    // Non-cooky apps only see app_id-scoped tables (until a dedicated per-app DB file is mounted)
    if (appId && appId !== "cooky" && !hasAppId) continue;

    const count =
      appId && hasAppId
        ? db.prepare(`SELECT COUNT(*) AS c FROM "${t.name}" WHERE app_id = ?`).get(appId).c
        : db.prepare(`SELECT COUNT(*) AS c FROM "${t.name}"`).get().c;

    const columns = rawCols.map((c) => ({
      name: c.name,
      type: c.type,
      pk: Boolean(c.pk),
      notnull: Boolean(c.notnull),
      comment: getColumnComment(c.name),
    }));
    tables.push({
      name: t.name,
      description: DB_TABLE_DOCS[t.name] || "业务数据表",
      scope: hasAppId ? "per_app_rows" : (COOKY_ONLY_TABLES.has(t.name) ? "cooky_native" : "platform"),
      rowCount: count,
      columns,
    });
  }
  res.json({ dbPath, appId: appId || "all", tables });
});

app.get("/admin/api/db/table/:name", requireAdmin, requireRole("super_admin"), (req, res) => {
  const tableName = String(req.params.name || "").trim();
  const appId = String(req.query.appId || "").trim();
  const valid = db
    .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?")
    .get(tableName);
  if (!valid) {
    return res.status(404).json({ error: "表不存在" });
  }

  const page = Math.max(1, parseInt(req.query.page || "1", 10) || 1);
  const pageSize = Math.min(100, Math.max(10, parseInt(req.query.pageSize || "30", 10) || 30));
  const offset = (page - 1) * pageSize;
  const q = String(req.query.q || "").trim();

  const columns = db.prepare(`PRAGMA table_info("${tableName}")`).all().map((c) => ({
    name: c.name,
    type: c.type,
    pk: Boolean(c.pk),
    comment: getColumnComment(c.name),
  }));
  const colNames = columns.map((c) => c.name);
  const hasAppId = colNames.includes("app_id");
  const orderCol = colNames.includes("id") ? "id DESC" : "rowid DESC";

  const whereParts = [];
  const params = [];
  if (appId && hasAppId) {
    whereParts.push(`"app_id" = ?`);
    params.push(appId);
  }
  if (q && colNames.length > 0) {
    whereParts.push("(" + colNames.map((c) => `CAST("${c}" AS TEXT) LIKE ?`).join(" OR ") + ")");
    params.push(...colNames.map(() => `%${q}%`));
  }
  const whereSql = whereParts.length ? "WHERE " + whereParts.join(" AND ") : "";

  const total = db.prepare(`SELECT COUNT(*) AS c FROM "${tableName}" ${whereSql}`).get(...params).c;
  const rawRows = db
    .prepare(`SELECT * FROM "${tableName}" ${whereSql} ORDER BY ${orderCol} LIMIT ? OFFSET ?`)
    .all(...params, pageSize, offset);

  const rows = rawRows.map((row) => {
    if (!row || typeof row !== "object") return row;
    const copy = { ...row };
    if (Object.prototype.hasOwnProperty.call(copy, "api_key") && copy.api_key) {
      copy.api_key = maskApiKey(copy.api_key);
    }
    if (Object.prototype.hasOwnProperty.call(copy, "llm_api_key") && copy.llm_api_key) {
      copy.llm_api_key = maskApiKey(copy.llm_api_key);
    }
    return copy;
  });

  res.json({
    table: tableName,
    appId: appId || "all",
    tableDescription: DB_TABLE_DOCS[tableName] || "业务数据表",
    columns,
    total,
    page,
    pageSize,
    rows,
  });
});

app.post("/admin/api/db/query", requireAdmin, requireRole("super_admin"), (req, res) => {
  const rawSql = String(req.body?.sql || "").trim().replace(/;+\s*$/, "");
  if (!rawSql) return res.status(400).json({ error: "请输入 SQL 查询语句" });
  if (!/^(SELECT|PRAGMA|EXPLAIN)\b/i.test(rawSql)) {
    return res.status(400).json({ error: "为保证线上数据安全，仅允许执行只读 SELECT / PRAGMA / EXPLAIN 查询" });
  }
  if (rawSql.includes(";")) {
    return res.status(400).json({ error: "不支持多条 SQL 语句同时执行" });
  }
  const t0 = Date.now();
  try {
    const rows = db.prepare(rawSql).all();
    const limited = rows.slice(0, 200);
    const columns = limited.length > 0 ? Object.keys(limited[0]) : [];
  res.json({
    ok: true,
    elapsedMs: Date.now() - t0,
    totalRows: rows.length,
    truncated: rows.length > 200,
    columns,
    rows: limited,
  });
  } catch (err) {
    res.status(400).json({ error: err.message });
  }
});

app.get("/admin/api/analytics/events", requireAdmin, (req, res) => {
  const limit = Math.min(200, Math.max(1, parseInt(req.query.limit || "50", 10) || 50));
  const eventName = (req.query.eventName || "").trim();
  const appId = (req.query.appId || "all").trim();

  let sql = "SELECT * FROM analytics_events WHERE 1=1";
  const params = [];
  if (appId && appId !== "all") {
    sql += " AND app_id = ?";
    params.push(appId);
  }
  if (eventName) {
    sql += " AND event_name = ?";
    params.push(eventName);
  }
  sql += " ORDER BY id DESC LIMIT ?";
  params.push(limit);

  const rows = db.prepare(sql).all(...params);
  res.json({ events: rows });
});

// ============================================================
// 4. Admin Config & Prompt Management
// ============================================================
app.get("/admin/api/configs", requireAdmin, (_req, res) => {
  const configs = db.prepare("SELECT * FROM app_configs ORDER BY id DESC").all();
  res.json({ configs });
});

app.post("/admin/api/configs", requireAdmin, requireRole("super_admin"), (req, res) => {
  const {
    version,
    llm_endpoint,
    llm_model_name,
    llm_api_key = "",
    prompt_template,
    stage1_prompt_template = "",
    link_parsing_rules = {},
    enable_pure_food_inference = true,
    max_sampling_frames = 36,
    note = "",
    activate = true,
  } = req.body || {};

  if (!version || !prompt_template) {
    return res.status(400).json({ error: "version 和 prompt_template 不能为空" });
  }

  const tx = db.transaction(() => {
    if (activate) {
      db.prepare("UPDATE app_configs SET is_active = 0").run();
    }
    const info = db
      .prepare(`
      INSERT INTO app_configs (
        version, llm_endpoint, llm_model_name, llm_api_key,
        prompt_template, stage1_prompt_template, link_parsing_rules,
        enable_pure_food_inference, max_sampling_frames,
        is_active, note
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `)
      .run(
        String(version).trim(),
        String(llm_endpoint || "https://ark.cn-beijing.volces.com/api/v3/chat/completions").trim(),
        String(llm_model_name || "doubao-seed-2-1-lite-260915").trim(),
        String(llm_api_key || "").trim(),
        String(prompt_template),
        String(stage1_prompt_template || ""),
        typeof link_parsing_rules === "string" ? link_parsing_rules : JSON.stringify(link_parsing_rules || {}),
        enable_pure_food_inference ? 1 : 0,
        parseInt(max_sampling_frames, 10) || 36,
        activate ? 1 : 0,
        String(note || "")
      );
    return info.lastInsertRowid;
  });

  const id = tx();
  res.json({ ok: true, id });
});

app.post("/admin/api/configs/:id/activate", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, (req, res) => {
  const id = parseInt(req.params.id, 10);
  const exists = db.prepare("SELECT id FROM app_configs WHERE id = ?").get(id);
  if (!exists) return res.status(404).json({ error: "Config not found" });

  db.transaction(() => {
    db.prepare("UPDATE app_configs SET is_active = 0").run();
    db.prepare("UPDATE app_configs SET is_active = 1, updated_at = datetime('now') WHERE id = ?").run(id);
  })();

  res.json({ ok: true });
});

// ============================================================
// 5. Admin Ingredients & Aliases Management
// ============================================================
app.get("/admin/api/ingredients", requireAdmin, (req, res) => {
  const q = (req.query.q || "").trim();
  const type = (req.query.type || "all").trim();

  let sql = "SELECT * FROM ingredients WHERE 1=1";
  const params = [];
  if (type === "custom") {
    sql += " AND (is_builtin = 0 OR image_url != '')";
  } else if (type === "builtin") {
    sql += " AND is_builtin = 1";
  }
  if (q) {
    sql += " AND (name LIKE ? OR english_name LIKE ? OR icon_name LIKE ?)";
    params.push(`%${q}%`, `%${q}%`, `%${q}%`);
  }
  sql += " ORDER BY is_builtin ASC, id DESC";

  const rows = db.prepare(sql).all(...params);
  const aliases = db.prepare("SELECT * FROM ingredient_aliases ORDER BY id DESC").all();

  const aliasesByTarget = {};
  for (const a of aliases) {
    if (!aliasesByTarget[a.target_name]) aliasesByTarget[a.target_name] = [];
    aliasesByTarget[a.target_name].push(a);
  }

  const builtinDir = path.join(__dirname, "public", "builtin_ingredients");
  const toBeijingDate = (utcStr) => {
    if (!utcStr) return "";
    const normalized = String(utcStr).includes("T") ? String(utcStr) : String(utcStr).replace(" ", "T") + "Z";
    const d = new Date(normalized);
    if (Number.isNaN(d.getTime())) return String(utcStr).slice(0, 10);
    const bj = new Date(d.getTime() + 8 * 3600 * 1000);
    return bj.toISOString().slice(0, 10);
  };
  const items = rows.map((r) => {
    let resolvedUrl = resolveImageUrl(req, r.image_url);
    if (!resolvedUrl && r.icon_name) {
      const candidate = path.join(builtinDir, `${r.icon_name}.jpg`);
      if (fs.existsSync(candidate)) {
        resolvedUrl = `/builtin_ingredients/${encodeURIComponent(r.icon_name)}.jpg`;
      }
    }
    return {
      ...r,
      created_day_bj: toBeijingDate(r.created_at),
      resolved_image_url: resolvedUrl,
      aliases: aliasesByTarget[r.name] || [],
    };
  });

  res.json({
    ingredientsVersion: parseInt(getSetting("ingredients_version", "1"), 10) || 1,
    total: items.length,
    ingredients: items,
  });
});

app.post("/admin/api/ingredients", requireAdmin, requireRole("super_admin", "operator"), upload.single("image"), async (req, res) => {
  try {
    const imgErr = validateUploadedImage(req.file);
    if (imgErr) return res.status(400).json({ error: imgErr });

    const name = String(req.body?.name || "").trim();
    const englishName = String(req.body?.english_name || name).trim();
    const category = ["main", "auxiliary", "seasoning"].includes(String(req.body?.category || ""))
      ? String(req.body.category)
      : "auxiliary";
    let iconName = String(req.body?.icon_name || "").trim();
    const aliasesRaw = String(req.body?.aliases || "").trim();

    if (!name) return res.status(400).json({ error: "食材名称不能为空" });
    if (!iconName) {
      iconName = `ing_remote_${crypto.randomBytes(3).toString("hex")}`;
    }

    let imageUrl = String(req.body?.image_url || "").trim();
    if (req.file) {
      const saved = await saveIngredientImage(req.file.buffer, req.file.originalname, iconName, getBaseUrl(req));
      imageUrl = saved.url;
    }

    const existing = db.prepare("SELECT * FROM ingredients WHERE name = ?").get(name);
    let id;
    if (existing) {
      const draftPayload = {
        name: existing.name,
        english_name: englishName || existing.english_name,
        category,
        icon_name: req.file ? iconName : existing.icon_name,
        image_url: imageUrl || existing.image_url,
      };
      db.prepare(`
        UPDATE ingredients
        SET draft_payload_json = ?,
            updated_at = datetime('now')
        WHERE id = ?
      `).run(JSON.stringify(draftPayload), existing.id);
      id = existing.id;
    } else {
      const info = db
        .prepare(`
        INSERT INTO ingredients (name, english_name, category, icon_name, image_url, is_builtin, publish_status, draft_payload_json)
        VALUES (?, ?, ?, ?, ?, 0, 'draft', '')
      `)
        .run(name, englishName, category, iconName, imageUrl);
      id = info.lastInsertRowid;
    }

    if (aliasesRaw) {
      const list = aliasesRaw.split(/[,，、\n]/).map((s) => s.trim()).filter(Boolean);
      const ins = db.prepare("INSERT OR REPLACE INTO ingredient_aliases (alias, target_name, is_builtin, publish_status) VALUES (?, ?, 0, 'draft')");
      for (const a of list) {
        if (a !== name) ins.run(a, name);
      }
    }

    recordAuditLog(req, {
      action: "ingredient.draft_save",
      targetType: "ingredient",
      targetName: name,
      summary: `提交食材草稿：${name}（待审核发布）`,
      after: { name, englishName, category, imageUrl },
    });
    res.json({ ok: true, id, draft: true, imageUrl: resolveImageUrl(req, imageUrl) });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

// Edit & update a single existing ingredient (super_admin only -> writes to draft_payload_json, built-in name locked!)
app.post("/admin/api/ingredients/:id/update", requireAdmin, requireRole("super_admin"), upload.single("image"), async (req, res) => {
  try {
    const imgErr = validateUploadedImage(req.file);
    if (imgErr) return res.status(400).json({ error: imgErr });

    const id = parseInt(req.params.id, 10);
    const existing = db.prepare("SELECT * FROM ingredients WHERE id = ?").get(id);
    if (!existing) return res.status(404).json({ error: "食材不存在" });

    const newName = String(req.body?.name || existing.name).trim();
    const englishName = String(req.body?.english_name ?? existing.english_name ?? newName).trim();
    const category = ["main", "auxiliary", "seasoning"].includes(String(req.body?.category || ""))
      ? String(req.body.category)
      : existing.category;
    const aliasesRaw = req.body?.aliases !== undefined ? String(req.body.aliases) : null;

    if (!newName) return res.status(400).json({ error: "食材名称不能为空" });
    if (existing.is_builtin && newName !== existing.name) {
      return res.status(400).json({ error: "内置基础食材主名已锁定不可修改（可编辑英文名、分类、别名或替换图片）" });
    }
    if (newName !== existing.name) {
      const dup = db.prepare("SELECT id FROM ingredients WHERE name = ? AND id != ?").get(newName, id);
      if (dup) return res.status(409).json({ error: `标准主名「${newName}」已存在` });
    }

    let existingDraft = {};
    if (existing.draft_payload_json) {
      try { existingDraft = JSON.parse(existing.draft_payload_json); } catch (_) {}
    }

    let nextIconName = existingDraft.icon_name || existing.icon_name || `ing_remote_${crypto.randomBytes(3).toString("hex")}`;
    let nextImageUrl = existingDraft.image_url || existing.image_url || "";
    if (req.file) {
      nextIconName = `ing_remote_${crypto.randomBytes(3).toString("hex")}`;
      const saved = await saveIngredientImage(req.file.buffer, req.file.originalname, nextIconName, getBaseUrl(req));
      nextImageUrl = saved.url;
    }

    const draftPayload = {
      name: newName,
      english_name: englishName,
      category,
      icon_name: nextIconName,
      image_url: nextImageUrl,
    };

    db.transaction(() => {
      if (existing.publish_status === "draft") {
        // Brand-new unpublished draft: edit in place directly
        db.prepare(`
          UPDATE ingredients
          SET name = ?, english_name = ?, category = ?, icon_name = ?, image_url = ?, updated_at = datetime('now')
          WHERE id = ?
        `).run(newName, englishName, category, nextIconName, nextImageUrl, id);
      } else {
        // Already published: keep live row intact, stage changes in draft_payload_json!
        db.prepare(`
          UPDATE ingredients
          SET draft_payload_json = ?, updated_at = datetime('now')
          WHERE id = ?
        `).run(JSON.stringify(draftPayload), id);
      }

      if (aliasesRaw !== null) {
        const desired = aliasesRaw
          .split(/[,，、\n]/)
          .map((s) => s.trim())
          .filter((s) => s && s !== newName);
        const desiredSet = new Set(desired);

        const currentCustom = db
          .prepare("SELECT id, alias, publish_status FROM ingredient_aliases WHERE target_name = ? AND is_builtin = 0")
          .all(existing.name);
        for (const row of currentCustom) {
          if (!desiredSet.has(row.alias)) {
            if (row.publish_status === "draft") {
              db.prepare("DELETE FROM ingredient_aliases WHERE id = ?").run(row.id);
            } else {
              db.prepare("UPDATE ingredient_aliases SET publish_status = 'pending_delete' WHERE id = ?").run(row.id);
            }
          }
        }

        const ins = db.prepare(
          "INSERT INTO ingredient_aliases (alias, target_name, is_builtin, publish_status) VALUES (?, ?, 0, 'draft') ON CONFLICT(alias) DO UPDATE SET target_name = excluded.target_name, is_builtin = 0, publish_status = 'draft'"
        );
        for (const a of desired) {
          ins.run(a, existing.name);
        }
      }
    })();

    recordAuditLog(req, {
      action: "ingredient.draft_edit",
      targetType: "ingredient",
      targetName: existing.name,
      summary: `暂存编辑草稿：${existing.name}${req.file ? "（含替换新图）" : ""}`,
      before: { name: existing.name, english_name: existing.english_name, category: existing.category, image_url: existing.image_url },
      after: draftPayload,
    });

    res.json({
      ok: true,
      id,
      draft: true,
      name: newName,
      iconName: nextIconName,
      imageUrl: resolveImageUrl(req, nextImageUrl),
    });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.delete("/admin/api/ingredients/:id", requireAdmin, requireRole("super_admin"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  const row = db.prepare("SELECT * FROM ingredients WHERE id = ?").get(id);
  if (!row) return res.status(404).json({ error: "Not found" });
  if (row.is_builtin) return res.status(400).json({ error: "内置基础食材不可删除" });

  if (row.publish_status === "draft") {
    db.prepare("DELETE FROM ingredient_aliases WHERE target_name = ? AND is_builtin = 0 AND publish_status = 'draft'").run(row.name);
    db.prepare("DELETE FROM ingredients WHERE id = ?").run(id);
  } else {
    db.prepare("UPDATE ingredients SET publish_status = 'pending_delete', updated_at = datetime('now') WHERE id = ?").run(id);
  }
  recordAuditLog(req, {
    action: "ingredient.draft_delete",
    targetType: "ingredient",
    targetName: row.name,
    summary: row.publish_status === "draft" ? `撤回未发布草稿食材：${row.name}` : `标记待删除食材（发布后生效）：${row.name}`,
    before: { name: row.name, category: row.category, image_url: row.image_url },
  });
  res.json({ ok: true, draft: true });
});

app.post("/admin/api/aliases", requireAdmin, requireRole("super_admin", "operator"), (req, res) => {
  const alias = String(req.body?.alias || "").trim();
  const targetName = String(req.body?.target_name || "").trim();
  if (!alias || !targetName) {
    return res.status(400).json({ error: "alias 和 target_name 不能为空" });
  }
  const target = db.prepare("SELECT name FROM ingredients WHERE name = ?").get(targetName);
  if (!target) {
    return res.status(404).json({ error: `目标主名「${targetName}」不存在` });
  }
  db.prepare(
    "INSERT INTO ingredient_aliases (alias, target_name, is_builtin, publish_status) VALUES (?, ?, 0, 'draft') ON CONFLICT(alias) DO UPDATE SET target_name = excluded.target_name, is_builtin = 0, publish_status = 'draft'"
  ).run(alias, targetName);
  recordAuditLog(req, {
    action: "alias.draft_add",
    targetType: "alias",
    targetName: alias,
    summary: `新增别名草稿：${alias} -> ${targetName}`,
    after: { alias, targetName },
  });
  res.json({ ok: true, draft: true });
});

app.delete("/admin/api/aliases/:id", requireAdmin, requireRole("super_admin"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  const row = db.prepare("SELECT * FROM ingredient_aliases WHERE id = ?").get(id);
  if (!row) return res.status(404).json({ error: "别名不存在" });
  if (row.publish_status === "draft") {
    db.prepare("DELETE FROM ingredient_aliases WHERE id = ?").run(id);
  } else {
    db.prepare("UPDATE ingredient_aliases SET publish_status = 'pending_delete' WHERE id = ?").run(id);
  }
  recordAuditLog(req, {
    action: "alias.draft_delete",
    targetType: "alias",
    targetName: row.alias,
    summary: `标记删除别名草稿：${row.alias} -> ${row.target_name}`,
  });
  res.json({ ok: true, draft: true });
});

// ============================================================
// 5b. Draft Diff Preview, One-Click Publish, Preview Whitelist & Audit Logs
// ============================================================
app.get("/admin/api/ingredients/drafts", requireAdmin, (req, res) => {
  const builtinDir = path.join(__dirname, "public", "builtin_ingredients");
  const resolveThumb = (imageUrl, iconName) => {
    let u = resolveImageUrl(req, imageUrl);
    if (!u && iconName && fs.existsSync(path.join(builtinDir, `${iconName}.jpg`))) {
      u = `/builtin_ingredients/${encodeURIComponent(iconName)}.jpg`;
    }
    return u;
  };

  const addedIngredients = db
    .prepare("SELECT * FROM ingredients WHERE publish_status = 'draft' ORDER BY id DESC")
    .all()
    .map((r) => ({
      id: r.id,
      name: r.name,
      english_name: r.english_name,
      category: r.category,
      icon_name: r.icon_name,
      image_url: resolveThumb(r.image_url, r.icon_name),
    }));

  const modifiedIngredients = db
    .prepare("SELECT * FROM ingredients WHERE publish_status = 'published' AND draft_payload_json != '' ORDER BY updated_at DESC")
    .all()
    .map((r) => {
      let d = {};
      try { d = JSON.parse(r.draft_payload_json); } catch (_) {}
      return {
        id: r.id,
        before: {
          name: r.name,
          english_name: r.english_name,
          category: r.category,
          icon_name: r.icon_name,
          image_url: resolveThumb(r.image_url, r.icon_name),
        },
        after: {
          name: d.name || r.name,
          english_name: d.english_name || r.english_name,
          category: d.category || r.category,
          icon_name: d.icon_name || r.icon_name,
          image_url: resolveThumb(d.image_url || r.image_url, d.icon_name || r.icon_name),
        },
      };
    });

  const deletedIngredients = db
    .prepare("SELECT * FROM ingredients WHERE publish_status = 'pending_delete' ORDER BY id DESC")
    .all()
    .map((r) => ({
      id: r.id,
      name: r.name,
      category: r.category,
      image_url: resolveThumb(r.image_url, r.icon_name),
    }));

  const addedAliases = db
    .prepare("SELECT id, alias, target_name FROM ingredient_aliases WHERE publish_status = 'draft' ORDER BY id DESC")
    .all();

  const deletedAliases = db
    .prepare("SELECT id, alias, target_name FROM ingredient_aliases WHERE publish_status = 'pending_delete' ORDER BY id DESC")
    .all();

  const totalChanges =
    addedIngredients.length +
    modifiedIngredients.length +
    deletedIngredients.length +
    addedAliases.length +
    deletedAliases.length;

  res.json({
    currentVersion: parseInt(getSetting("ingredients_version", "1"), 10) || 1,
    totalChanges,
    addedIngredients,
    modifiedIngredients,
    deletedIngredients,
    addedAliases,
    deletedAliases,
    previewDeviceIds: getPreviewDeviceIds(),
  });
});

app.post("/admin/api/ingredients/publish", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, (req, res) => {
  const note = String(req.body?.note || "").trim();
  const nextVer = (parseInt(getSetting("ingredients_version", "1"), 10) || 1) + 1;

  const added = db.prepare("SELECT id, name FROM ingredients WHERE publish_status = 'draft'").all();
  const modified = db.prepare("SELECT * FROM ingredients WHERE publish_status = 'published' AND draft_payload_json != ''").all();
  const toDelete = db.prepare("SELECT * FROM ingredients WHERE publish_status = 'pending_delete'").all();
  const addedAliases = db.prepare("SELECT id, alias, target_name FROM ingredient_aliases WHERE publish_status = 'draft'").all();
  const deletedAliases = db.prepare("SELECT id, alias, target_name FROM ingredient_aliases WHERE publish_status = 'pending_delete'").all();

  const totalChanges = added.length + modified.length + toDelete.length + addedAliases.length + deletedAliases.length;
  if (totalChanges === 0) {
    return res.status(400).json({ error: "当前没有待发布的草稿变更" });
  }

  db.transaction(() => {
    for (const r of added) {
      db.prepare("UPDATE ingredients SET publish_status = 'published', updated_version = ?, updated_at = datetime('now') WHERE id = ?")
        .run(nextVer, r.id);
    }
    for (const r of modified) {
      let d = {};
      try { d = JSON.parse(r.draft_payload_json); } catch (_) {}
      const newName = d.name || r.name;
      db.prepare(`
        UPDATE ingredients
        SET name = ?, english_name = ?, category = ?, icon_name = ?, image_url = ?,
            draft_payload_json = '', publish_status = 'published', updated_version = ?, updated_at = datetime('now')
        WHERE id = ?
      `).run(
        newName,
        d.english_name || r.english_name,
        d.category || r.category,
        d.icon_name || r.icon_name,
        d.image_url || r.image_url,
        nextVer,
        r.id
      );
      if (newName !== r.name) {
        db.prepare("UPDATE ingredient_aliases SET target_name = ?, updated_version = ? WHERE target_name = ?")
          .run(newName, nextVer, r.name);
      }
    }
    for (const r of toDelete) {
      const relAliases = db.prepare("SELECT alias FROM ingredient_aliases WHERE target_name = ? AND is_builtin = 0").all(r.name);
      for (const a of relAliases) {
        db.prepare("INSERT INTO ingredient_deletions (version, kind, key_name) VALUES (?, 'alias', ?)").run(nextVer, a.alias);
      }
      db.prepare("INSERT INTO ingredient_deletions (version, kind, key_name) VALUES (?, 'ingredient', ?)").run(nextVer, r.name);
      db.prepare("DELETE FROM ingredient_aliases WHERE target_name = ? AND is_builtin = 0").run(r.name);
      db.prepare("DELETE FROM ingredients WHERE id = ?").run(r.id);
    }
    for (const a of addedAliases) {
      db.prepare("UPDATE ingredient_aliases SET publish_status = 'published', updated_version = ? WHERE id = ?")
        .run(nextVer, a.id);
    }
    for (const a of deletedAliases) {
      db.prepare("INSERT INTO ingredient_deletions (version, kind, key_name) VALUES (?, 'alias', ?)").run(nextVer, a.alias);
      db.prepare("DELETE FROM ingredient_aliases WHERE id = ?").run(a.id);
    }
  })();

  const autoSummary = note || `正式发布：+${added.length}新增 / ~${modified.length}编辑 / -${toDelete.length}删除 / +${addedAliases.length}别名`;
  const version = bumpIngredientsVersion(autoSummary);

  recordAuditLog(req, {
    action: "ingredients.publish",
    targetType: "release",
    targetName: `v${version}`,
    summary: autoSummary,
    after: {
      version,
      added: added.map((x) => x.name),
      modified: modified.map((x) => x.name),
      deleted: toDelete.map((x) => x.name),
      addedAliases: addedAliases.map((x) => `${x.alias}->${x.target_name}`),
      deletedAliases: deletedAliases.map((x) => x.alias),
    },
  });

  res.json({ ok: true, ingredientsVersion: version, summary: autoSummary, totalChanges });
});

app.post("/admin/api/ingredients/discard-drafts", requireAdmin, requireRole("super_admin"), (req, res) => {
  db.transaction(() => {
    db.prepare("DELETE FROM ingredients WHERE publish_status = 'draft'").run();
    db.prepare("UPDATE ingredients SET draft_payload_json = '' WHERE draft_payload_json != ''").run();
    db.prepare("UPDATE ingredients SET publish_status = 'published' WHERE publish_status = 'pending_delete'").run();
    db.prepare("DELETE FROM ingredient_aliases WHERE publish_status = 'draft'").run();
    db.prepare("UPDATE ingredient_aliases SET publish_status = 'published' WHERE publish_status = 'pending_delete'").run();
  })();
  recordAuditLog(req, {
    action: "ingredients.discard_drafts",
    targetType: "release",
    targetName: "drafts",
    summary: "清空全部未发布的食材与别名草稿",
  });
  res.json({ ok: true });
});

app.put("/admin/api/ingredients/preview-devices", requireAdmin, requireRole("super_admin"), (req, res) => {
  const raw = Array.isArray(req.body?.deviceIds)
    ? req.body.deviceIds.join("\n")
    : String(req.body?.deviceIds || "");
  const clean = raw
    .split(/[\s,，\n]+/)
    .map((s) => s.trim())
    .filter(Boolean);
  setSetting("preview_device_ids", clean.join("\n"));
  recordAuditLog(req, {
    action: "ingredients.preview_whitelist",
    targetType: "setting",
    targetName: "preview_device_ids",
    summary: `更新测试机预览白名单（共 ${clean.length} 台设备）`,
    after: { deviceIds: clean },
  });
  res.json({ ok: true, previewDeviceIds: clean });
});

app.get("/admin/api/audit-logs", requireAdmin, requireRole("super_admin"), (req, res) => {
  const limit = Math.min(200, Math.max(10, parseInt(req.query.limit || "60", 10) || 60));
  const rows = db
    .prepare(
      `SELECT *, datetime(created_at, '+8 hours') AS created_at_bj
       FROM admin_audit_logs
       ORDER BY id DESC
       LIMIT ?`
    )
    .all(limit);
  res.json({ logs: rows });
});

app.get("/admin/api/ingredients/history", requireAdmin, (_req, res) => {
  const rows = db
    .prepare("SELECT id, version, note, created_at FROM ingredient_snapshots ORDER BY id DESC LIMIT 30")
    .all();
  const currentVersion = parseInt(getSetting("ingredients_version", "1"), 10) || 1;
  res.json({ currentVersion, snapshots: rows });
});

app.post("/admin/api/ingredients/rollback/:version", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, (req, res) => {
  const targetVersion = parseInt(req.params.version, 10);
  const newVersion = restoreIngredientSnapshot(targetVersion);
  if (!newVersion) {
    return res.status(404).json({ error: "未找到该食材库历史快照" });
  }
  recordAuditLog(req, {
    action: "ingredients.rollback",
    targetType: "release",
    targetName: `v${targetVersion} -> v${newVersion}`,
    summary: `回滚食材与别名库至历史版本 v${targetVersion}（生成新版本 v${newVersion}）`,
  });
  res.json({ ok: true, ingredientsVersion: newVersion });
});

// ============================================================
// 6. Admin Missing Ingredients Inbox (with daily new-item filtering)
// ============================================================
app.get("/admin/api/missing-ingredients", requireAdmin, (req, res) => {
  const status = String(req.query.status || "pending").trim();
  const dateParam = String(req.query.date || "").trim(); // YYYY-MM-DD (Beijing time)
  const daysParam = String(req.query.days || "all").trim(); // all | today | yesterday | 7 | 30

  const where = [];
  const params = [];

  if (status && status !== "all") {
    where.push("status = ?");
    params.push(status);
  }

  if (/^\d{4}-\d{2}-\d{2}$/.test(dateParam)) {
    where.push("date(created_at, '+8 hours') = ?");
    params.push(dateParam);
  } else if (daysParam === "today") {
    where.push("date(created_at, '+8 hours') = date('now', '+8 hours')");
  } else if (daysParam === "yesterday") {
    where.push("date(created_at, '+8 hours') = date('now', '+8 hours', '-1 day')");
  } else if (daysParam === "7" || daysParam === "30") {
    const n = parseInt(daysParam, 10) - 1;
    where.push(`date(created_at, '+8 hours') >= date('now', '+8 hours', '-${n} day')`);
  }

  const whereSql = where.length ? `WHERE ${where.join(" AND ")}` : "";
  const rows = db
    .prepare(
      `SELECT *, date(created_at, '+8 hours') AS created_day, datetime(created_at, '+8 hours') AS created_at_bj
       FROM missing_ingredients
       ${whereSql}
       ORDER BY created_at DESC, unique_device_count DESC, report_count DESC, id DESC`
    )
    .all(...params);

  // Daily breakdown of newly discovered missing ingredients (last 30 days, Beijing time)
  const statusFilterSql = status && status !== "all" ? "AND status = ?" : "";
  const dailyParams = status && status !== "all" ? [status] : [];
  const dailyStats = db
    .prepare(
      `SELECT date(created_at, '+8 hours') AS day,
              COUNT(*) AS total,
              SUM(CASE WHEN status = 'pending' THEN 1 ELSE 0 END) AS pending
       FROM missing_ingredients
       WHERE date(created_at, '+8 hours') >= date('now', '+8 hours', '-29 day')
       ${statusFilterSql}
       GROUP BY day
       ORDER BY day DESC`
    )
    .all(...dailyParams);

  const totalPendingRow = db
    .prepare("SELECT COUNT(*) AS c FROM missing_ingredients WHERE status = 'pending'")
    .get();
  const todayCountRow = db
    .prepare(
      "SELECT COUNT(*) AS c FROM missing_ingredients WHERE date(created_at, '+8 hours') = date('now', '+8 hours')"
    )
    .get();

  res.json({
    items: rows,
    dailyStats,
    totalPendingCount: totalPendingRow ? totalPendingRow.c : 0,
    todayNewCount: todayCountRow ? todayCountRow.c : 0,
  });
});

app.post("/admin/api/missing-ingredients/:id/resolve-alias", requireAdmin, requireRole("super_admin", "operator"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  const targetName = String(req.body?.target_name || "").trim();
  const row = db.prepare("SELECT * FROM missing_ingredients WHERE id = ?").get(id);
  if (!row) return res.status(404).json({ error: "Not found" });
  if (!targetName) return res.status(400).json({ error: "请指定目标主名" });

  db.transaction(() => {
    db.prepare(
      "INSERT INTO ingredient_aliases (alias, target_name, is_builtin, publish_status) VALUES (?, ?, 0, 'draft') ON CONFLICT(alias) DO UPDATE SET target_name = excluded.target_name, is_builtin = 0, publish_status = 'draft'"
    ).run(row.raw_name, targetName);
    db.prepare("UPDATE missing_ingredients SET status = 'resolved_alias', resolved_to = ? WHERE id = ?").run(
      targetName,
      id
    );
  })();
  recordAuditLog(req, {
    action: "missing.resolve_alias_draft",
    targetType: "alias",
    targetName: row.raw_name,
    summary: `缺失食材归别名草稿：${row.raw_name} -> ${targetName}`,
  });
  res.json({ ok: true, draft: true });
});

app.post("/admin/api/missing-ingredients/:id/resolve-new", requireAdmin, requireRole("super_admin", "operator"), upload.single("image"), async (req, res) => {
  try {
    const imgErr = validateUploadedImage(req.file);
    if (imgErr) return res.status(400).json({ error: imgErr });

    const id = parseInt(req.params.id, 10);
    const row = db.prepare("SELECT * FROM missing_ingredients WHERE id = ?").get(id);
    if (!row) return res.status(404).json({ error: "Not found" });

    const name = String(req.body?.name || row.raw_name).trim();
    const category = ["main", "auxiliary", "seasoning"].includes(String(req.body?.category || ""))
      ? String(req.body.category)
      : (row.suggested_category || "auxiliary");
    const iconName = String(req.body?.icon_name || `ing_remote_${crypto.randomBytes(3).toString("hex")}`).trim();

    let imageUrl = "";
    if (req.file) {
      const saved = await saveIngredientImage(req.file.buffer, req.file.originalname, iconName, getBaseUrl(req));
      imageUrl = saved.url;
    }

    const existing = db.prepare("SELECT * FROM ingredients WHERE name = ?").get(name);
    db.transaction(() => {
      if (existing) {
        const draftPayload = {
          name: existing.name,
          english_name: existing.english_name || name,
          category,
          icon_name: req.file ? iconName : existing.icon_name,
          image_url: imageUrl || existing.image_url,
        };
        db.prepare("UPDATE ingredients SET draft_payload_json = ?, updated_at = datetime('now') WHERE id = ?")
          .run(JSON.stringify(draftPayload), existing.id);
      } else {
        db.prepare(`
          INSERT INTO ingredients (name, english_name, category, icon_name, image_url, is_builtin, publish_status, draft_payload_json)
          VALUES (?, ?, ?, ?, ?, 0, 'draft', '')
        `).run(name, name, category, iconName, imageUrl);
      }

      if (row.raw_name !== name) {
        db.prepare(
          "INSERT OR REPLACE INTO ingredient_aliases (alias, target_name, is_builtin, publish_status) VALUES (?, ?, 0, 'draft')"
        ).run(row.raw_name, name);
      }

      db.prepare("UPDATE missing_ingredients SET status = 'resolved_new', resolved_to = ? WHERE id = ?").run(name, id);
    })();

    recordAuditLog(req, {
      action: "missing.resolve_new_draft",
      targetType: "ingredient",
      targetName: name,
      summary: `缺失食材传图新增草稿：${name}`,
      after: { name, category, imageUrl },
    });
    res.json({ ok: true, draft: true, imageUrl: resolveImageUrl(req, imageUrl) });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.post("/admin/api/missing-ingredients/:id/ignore", requireAdmin, requireRole("super_admin", "operator"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  db.prepare("UPDATE missing_ingredients SET status = 'ignored' WHERE id = ?").run(id);
  res.json({ ok: true });
});

// Batch resolve up to 9 missing ingredients from sliced 3x3 grid tiles
app.post(
  "/admin/api/missing-ingredients/batch-resolve-grid",
  requireAdmin,
  requireRole("super_admin", "operator"),
  upload.array("images", 9),
  async (req, res) => {
    try {
      const files = req.files || [];
      let items = [];
      try {
        items = JSON.parse(String(req.body?.items || "[]"));
      } catch (_) {
        return res.status(400).json({ error: "items 参数 JSON 解析失败" });
      }
      if (!Array.isArray(items) || items.length === 0) {
        return res.status(400).json({ error: "请至少提供 1 个待入库食材" });
      }
      if (files.length < items.length) {
        return res.status(400).json({ error: `切片图片数量不足（需要 ${items.length} 张，实际收到 ${files.length} 张）` });
      }

      const savedRecords = [];
      for (let i = 0; i < items.length; i++) {
        const it = items[i] || {};
        const name = String(it.name || it.raw_name || "").trim();
        if (!name) continue;
        const rawName = String(it.raw_name || name).trim();
        const category = ["main", "auxiliary", "seasoning"].includes(String(it.category || ""))
          ? String(it.category)
          : "auxiliary";
        const iconName = `ing_remote_${crypto.randomBytes(3).toString("hex")}`;
        const file = files[i];
        const saved = await saveIngredientImage(file.buffer, file.originalname || `${iconName}.jpg`, iconName, getBaseUrl(req));
        savedRecords.push({
          id: it.id ? parseInt(it.id, 10) : null,
          rawName,
          name,
          category,
          iconName,
          imageUrl: saved.url,
        });
      }

      if (savedRecords.length === 0) {
        return res.status(400).json({ error: "没有有效的食材名称可入库" });
      }

      db.transaction(() => {
        const insertDraft = db.prepare(`
          INSERT INTO ingredients (name, english_name, category, icon_name, image_url, is_builtin, publish_status, draft_payload_json)
          VALUES (?, ?, ?, ?, ?, 0, 'draft', '')
        `);
        const updateDraftPayload = db.prepare(
          "UPDATE ingredients SET draft_payload_json = ?, updated_at = datetime('now') WHERE id = ?"
        );
        const upsertAlias = db.prepare(
          "INSERT OR REPLACE INTO ingredient_aliases (alias, target_name, is_builtin, publish_status) VALUES (?, ?, 0, 'draft')"
        );
        const markMissing = db.prepare(
          "UPDATE missing_ingredients SET status = 'resolved_new', resolved_to = ? WHERE id = ?"
        );

        for (const rec of savedRecords) {
          const existing = db.prepare("SELECT * FROM ingredients WHERE name = ?").get(rec.name);
          if (existing) {
            updateDraftPayload.run(
              JSON.stringify({
                name: existing.name,
                english_name: existing.english_name || rec.name,
                category: rec.category,
                icon_name: rec.iconName,
                image_url: rec.imageUrl,
              }),
              existing.id
            );
          } else {
            insertDraft.run(rec.name, rec.name, rec.category, rec.iconName, rec.imageUrl);
          }
          if (rec.rawName && rec.rawName !== rec.name) {
            upsertAlias.run(rec.rawName, rec.name);
          }
          if (rec.id) {
            markMissing.run(rec.name, rec.id);
          }
        }
      })();

      const namesSummary = savedRecords.map((r) => r.name).join("、");
      recordAuditLog(req, {
        action: "missing.batch_grid_draft",
        targetType: "batch",
        targetName: `${savedRecords.length}种食材`,
        summary: `九宫格批量切片入草稿(${savedRecords.length}种)：${namesSummary}`,
      });
      res.json({
        ok: true,
        draft: true,
        count: savedRecords.length,
        saved: savedRecords.map((r) => ({
          ...r,
          resolved_image_url: resolveImageUrl(req, r.imageUrl),
        })),
      });
    } catch (err) {
      res.status(500).json({ error: err.message });
    }
  }
);

// ============================================================
// 7. Cloud <-> NAS Sync Endpoints
// ============================================================
app.get("/admin/api/sync/status", requireAdmin, (_req, res) => {
  res.json(getSyncStatus());
});

app.post("/admin/api/sync/now", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, async (_req, res) => {
  const result = await pullOnce();
  res.json(result);
});

app.get("/admin/api/sync/events", requireSyncAuth, (req, res) => {
  const afterId = parseInt(req.query.afterId || "0", 10) || 0;
  const limit = Math.min(2000, Math.max(1, parseInt(req.query.limit || "1000", 10) || 1000));
  const events = db
    .prepare("SELECT * FROM analytics_events WHERE id > ? ORDER BY id ASC LIMIT ?")
    .all(afterId, limit);
  const maxId = events.length > 0 ? events[events.length - 1].id : afterId;
  res.json({ events, maxId });
});

app.get("/admin/api/sync/bundle", requireSyncAuth, (req, res) => {
  const configs = db.prepare("SELECT * FROM app_configs ORDER BY id ASC").all();
  const ingredients = db
    .prepare("SELECT * FROM ingredients ORDER BY id ASC")
    .all()
    .map((r) => ({ ...r, resolved_image_url: resolveImageUrl(req, r.image_url) }));
  const aliases = db.prepare("SELECT * FROM ingredient_aliases ORDER BY id ASC").all();
  const missingIngredients = db.prepare("SELECT * FROM missing_ingredients ORDER BY id ASC").all();
  const ingredientsVersion = parseInt(getSetting("ingredients_version", "1"), 10) || 1;
  res.json({ configs, ingredients, aliases, missingIngredients, ingredientsVersion });
});

// ============================================================
// 8. Recipe URL Cache, LLM Parse Audit Logs & NAS Media Archive
// ============================================================

// 8a. Client cache lookup by canonical url_key (e.g. xhs:66a8f12b...)
app.get("/api/v1/recipes/cache", (req, res) => {
  const key = String(req.query.key || "").trim();
  if (!key) return res.json({ hit: false });

  const row = db.prepare("SELECT * FROM recipe_url_cache WHERE url_key = ?").get(key);
  if (!row || !row.recipe_json) {
    return res.json({ hit: false });
  }

  db.prepare(
    "UPDATE recipe_url_cache SET hit_count = hit_count + 1, last_hit_at = datetime('now') WHERE id = ?"
  ).run(row.id);

  res.json({
    hit: true,
    urlKey: row.url_key,
    dishName: row.dish_name,
    promptVersion: row.prompt_version,
    isManualEdited: Boolean(row.is_manual_edited),
    recipeJson: row.recipe_json,
    hitCount: (row.hit_count || 0) + 1,
  });
});

function normalizeLinkSource(rawPlatform, urlKey = "", sourceUrl = "") {
  const candidates = [rawPlatform, urlKey.includes(":") ? urlKey.split(":")[0] : ""].map((s) => String(s || "").toLowerCase().trim());
  for (const c of candidates) {
    if (!c) continue;
    if (c === "xhs" || c === "xiaohongshu") return "xhs";
    if (c === "dy" || c === "douyin") return "dy";
    if (c === "bili" || c === "bilibili") return "bili";
    if (c === "xcf" || c === "xiachufang") return "xcf";
    if (c === "web") return "web";
    return c;
  }
  const u = String(sourceUrl || "").toLowerCase();
  if (u.includes("xiaohongshu.com") || u.includes("xhslink.com")) return "xhs";
  if (u.includes("douyin.com") || u.includes("iesdouyin.com")) return "dy";
  if (u.includes("bilibili.com") || u.includes("b23.tv")) return "bili";
  if (u.includes("xiachufang.com")) return "xcf";
  return u ? "web" : "";
}

function extractContentId(urlKey = "", sourceUrl = "") {
  const k = String(urlKey || "").trim();
  if (k.includes(":")) {
    const after = k.slice(k.indexOf(":") + 1).trim();
    if (after) return after;
  }
  const u = String(sourceUrl || "").trim();
  if (!u) return "";
  const patterns = [
    /\/(?:discovery\/item|explore)\/([0-9a-fA-F]{16,32})/,
    /\/video\/(BV[0-9A-Za-z]+|\d{10,24})/,
    /\/note\/(\d{10,24})/,
    /\/recipe\/(\d+)/,
  ];
  for (const re of patterns) {
    const m = u.match(re);
    if (m && m[1]) return m[1];
  }
  return "";
}

function normalizeAuditStatus(rawStatus) {
  const s = String(rawStatus || "").trim();
  if (s === "nonFood" || s === "non_recipe") return "non_recipe";
  if (s === "committed") return "committed";
  if (s === "deleted") return "deleted";
  if (s === "reprocessed" || s === "reprocess") return "reprocessed";
  if (s === "failed" || s === "error") return "failed";
  return "uncommitted";
}

function normalizeInputType(rawInputType, rawKind) {
  const t = String(rawInputType || "").toLowerCase().trim();
  if (t === "camera" || t === "拍照") return "camera";
  if (t === "image" || t === "images" || t === "photo" || t === "图片") return "image";
  if (t === "link" || t === "链接") return "link";
  if (t === "video" || t === "视频") return "video";
  const k = String(rawKind || "").toLowerCase().trim();
  if (k === "camera") return "camera";
  if (k === "images" || k === "image" || k === "photo") return "image";
  if (k === "video") return "video";
  return "link";
}

function normalizeLinkSource(rawPlatform, urlKey = "", sourceUrl = "") {
  const candidates = [rawPlatform, urlKey.includes(":") ? urlKey.split(":")[0] : ""].map((s) => String(s || "").toLowerCase().trim());
  for (const c of candidates) {
    if (!c) continue;
    if (c === "xhs" || c === "xiaohongshu") return "xhs";
    if (c === "dy" || c === "douyin") return "dy";
    if (c === "bili" || c === "bilibili") return "bili";
    if (c === "xcf" || c === "xiachufang") return "xcf";
    if (c === "web") return "web";
    return c;
  }
  const u = String(sourceUrl || "").toLowerCase();
  if (u.includes("xiaohongshu.com") || u.includes("xhslink.com")) return "xhs";
  if (u.includes("douyin.com") || u.includes("iesdouyin.com")) return "dy";
  if (u.includes("bilibili.com") || u.includes("b23.tv")) return "bili";
  if (u.includes("xiachufang.com")) return "xcf";
  return u ? "web" : "";
}

function extractContentId(urlKey = "", sourceUrl = "") {
  const k = String(urlKey || "").trim();
  if (k.includes(":")) {
    const after = k.slice(k.indexOf(":") + 1).trim();
    if (after) return after;
  }
  const u = String(sourceUrl || "").trim();
  if (!u) return "";
  const patterns = [
    /\/(?:discovery\/item|explore)\/([0-9a-fA-F]{16,32})/,
    /\/video\/(BV[0-9A-Za-z]+|\d{10,24})/,
    /\/note\/(\d{10,24})/,
    /\/recipe\/(\d+)/,
  ];
  for (const re of patterns) {
    const m = u.match(re);
    if (m && m[1]) return m[1];
  }
  return "";
}

function normalizeAuditStatus(rawStatus) {
  const s = String(rawStatus || "").trim();
  if (s === "nonFood" || s === "non_recipe") return "non_recipe";
  if (s === "committed") return "committed";
  if (s === "deleted") return "deleted";
  if (s === "failed" || s === "error") return "failed";
  return "uncommitted";
}

function normalizeInputType(rawInputType, rawKind) {
  const t = String(rawInputType || "").toLowerCase().trim();
  if (t === "camera" || t === "拍照") return "camera";
  if (t === "image" || t === "images" || t === "photo" || t === "图片") return "image";
  if (t === "link" || t === "链接") return "link";
  if (t === "video" || t === "视频") return "video";
  const k = String(rawKind || "").toLowerCase().trim();
  if (k === "camera") return "camera";
  if (k === "images" || k === "image" || k === "photo") return "image";
  if (k === "video") return "video";
  return "link";
}

// 8b. Client reports LLM input/output audit log & upserts URL cache + archive task
app.post("/api/v1/recipes/cache", (req, res) => {
  const body = req.body || {};
  const taskId = String(body.taskId || "").trim();
  const urlKey = String(body.urlKey || "").trim();
  const platform = String(body.platform || "").trim();
  const sourceUrl = String(body.sourceUrl || "").trim();
  const dishName = String(body.dishName || "").trim();
  const kind = String(body.kind || "link").trim();
  const inputType = normalizeInputType(body.inputType, kind);
  const linkSource = String(body.linkSource || "").trim() || normalizeLinkSource(platform, urlKey, sourceUrl);
  const contentId = String(body.contentId || "").trim() || extractContentId(urlKey, sourceUrl);
  const isMediaOnlyInput = inputType === "camera" || inputType === "image";
  const rawInput = isMediaOnlyInput ? "" : String(body.input || sourceUrl || "").slice(0, 2000);

  const promptVersion = String(body.promptVersion || "").trim();
  const modelName = String(body.modelName || "").trim();
  const deviceId = String(body.deviceId || "").trim();
  const cacheHit = body.cacheHit ? 1 : 0;
  const inputContextText = isMediaOnlyInput ? "" : String(body.inputContextText || "").slice(0, 20000);
  const inputOcrText = isMediaOnlyInput ? "" : String(body.inputOcrText || "").slice(0, 30000);
  const outputJson = typeof body.outputJson === "string" ? body.outputJson : JSON.stringify(body.outputJson || {});
  const rawStatus = String(body.status || "uncommitted").trim();
  const status = normalizeAuditStatus(rawStatus);
  const errorMessage = String(body.errorMessage || "").slice(0, 1000);
  const durationMs = parseInt(body.durationMs || 0, 10) || 0;
  const mediaUrls = Array.isArray(body.mediaUrls) ? body.mediaUrls.slice(0, 15) : [];

  const tx = db.transaction(() => {
    db.prepare(`
      INSERT INTO llm_parse_logs (
        app_id, device_id, task_id, url_key, kind, input_type, input, link_source, content_id,
        prompt_version, model_name, cache_hit, input_context_text, input_ocr_text, output_json,
        status, error_message, duration_ms
      ) VALUES ('cooky', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `).run(
      deviceId, taskId, urlKey, kind, inputType, rawInput, linkSource, contentId,
      promptVersion, modelName, cacheHit, inputContextText, inputOcrText, outputJson,
      status, errorMessage, durationMs
    );

    const isCacheableRecipe = status === "uncommitted" || status === "committed";
    if (urlKey && isCacheableRecipe && outputJson && outputJson.length > 20 && !cacheHit) {
      const existing = db.prepare("SELECT id, is_manual_edited FROM recipe_url_cache WHERE url_key = ?").get(urlKey);
      if (!existing) {
        db.prepare(`
          INSERT INTO recipe_url_cache (
            url_key, platform, source_url, dish_name, prompt_version,
            recipe_json, context_text, hit_count, is_manual_edited
          ) VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0)
        `).run(urlKey, linkSource || platform, sourceUrl, dishName, promptVersion, outputJson, inputContextText);
      } else if (!existing.is_manual_edited) {
        db.prepare(`
          UPDATE recipe_url_cache
          SET source_url = CASE WHEN ? != '' THEN ? ELSE source_url END,
              dish_name = CASE WHEN ? != '' THEN ? ELSE dish_name END,
              prompt_version = ?,
              recipe_json = ?,
              context_text = CASE WHEN ? != '' THEN ? ELSE context_text END,
              updated_at = datetime('now')
          WHERE id = ?
        `).run(sourceUrl, sourceUrl, dishName, dishName, promptVersion, outputJson, inputContextText, inputContextText, existing.id);
      }

      // Queue media archive task for NAS if not yet archived
      const cacheRow = db.prepare("SELECT media_archived FROM recipe_url_cache WHERE url_key = ?").get(urlKey);
      if (cacheRow && !cacheRow.media_archived && (sourceUrl || mediaUrls.length > 0)) {
        const pendingTask = db.prepare("SELECT id FROM media_archive_tasks WHERE url_key = ? AND status = 'pending'").get(urlKey);
        if (!pendingTask) {
          db.prepare(`
            INSERT INTO media_archive_tasks (url_key, source_url, media_urls_json, status)
            VALUES (?, ?, ?, 'pending')
          `).run(urlKey, sourceUrl, JSON.stringify(mediaUrls));
        } else if (sourceUrl) {
          db.prepare(
            "UPDATE media_archive_tasks SET source_url = ?, media_urls_json = ?, updated_at = datetime('now') WHERE id = ?"
          ).run(sourceUrl, JSON.stringify(mediaUrls), pendingTask.id);
        }
      }
    }
  });
  tx();
  res.json({ ok: true });
});

// 8b-2. Client updates audit log status when pending item is committed (已入库), deleted (已删除), or reprocessed (重新识别)
app.post("/api/v1/recipes/log-status", (req, res) => {
  const body = req.body || {};
  const taskId = String(body.taskId || "").trim();
  const urlKey = String(body.urlKey || "").trim();
  const deviceId = String(body.deviceId || "").trim();
  const allowed = new Set(["non_recipe", "committed", "uncommitted", "deleted", "reprocessed"]);
  const nextStatus = normalizeAuditStatus(body.status);
  if (!allowed.has(nextStatus)) {
    return res.status(400).json({ error: "invalid status" });
  }
  let changed = 0;
  if (taskId) {
    // 仅更新该 task_id 最新一条日志，避免覆盖先前已被标为「重新识别」的历史记录
    const latestByTask = db
      .prepare("SELECT id FROM llm_parse_logs WHERE task_id = ? ORDER BY id DESC LIMIT 1")
      .get(taskId);
    if (latestByTask) {
      changed = db.prepare("UPDATE llm_parse_logs SET status = ? WHERE id = ?").run(nextStatus, latestByTask.id).changes;
    }
  }
  if (changed === 0 && urlKey && deviceId) {
    const latest = db
      .prepare("SELECT id FROM llm_parse_logs WHERE url_key = ? AND device_id = ? ORDER BY id DESC LIMIT 1")
      .get(urlKey, deviceId);
    if (latest) {
      changed = db.prepare("UPDATE llm_parse_logs SET status = ? WHERE id = ?").run(nextStatus, latest.id).changes;
    }
  }
  res.json({ ok: true, updated: changed });
});

// 8b-2. Client updates audit log status when pending item is committed (已入库), deleted (已删除), or reprocessed (重新识别)
app.post("/api/v1/recipes/log-status", (req, res) => {
  const body = req.body || {};
  const taskId = String(body.taskId || "").trim();
  const urlKey = String(body.urlKey || "").trim();
  const deviceId = String(body.deviceId || "").trim();
  const allowed = new Set(["non_recipe", "committed", "uncommitted", "deleted", "reprocessed"]);
  const nextStatus = normalizeAuditStatus(body.status);
  if (!allowed.has(nextStatus)) {
    return res.status(400).json({ error: "invalid status" });
  }
  let changed = 0;
  if (taskId) {
    // 仅更新该 task_id 最新一条日志，避免覆盖先前已被标为「重新识别」的历史记录
    const latestByTask = db
      .prepare("SELECT id FROM llm_parse_logs WHERE task_id = ? ORDER BY id DESC LIMIT 1")
      .get(taskId);
    if (latestByTask) {
      changed = db.prepare("UPDATE llm_parse_logs SET status = ? WHERE id = ?").run(nextStatus, latestByTask.id).changes;
    }
  }
  if (changed === 0 && urlKey && deviceId) {
    const latest = db
      .prepare("SELECT id FROM llm_parse_logs WHERE url_key = ? AND device_id = ? ORDER BY id DESC LIMIT 1")
      .get(urlKey, deviceId);
    if (latest) {
      changed = db.prepare("UPDATE llm_parse_logs SET status = ? WHERE id = ?").run(nextStatus, latest.id).changes;
    }
  }
  res.json({ ok: true, updated: changed });
});

// 8c. Client silent upload of compressed cover + step images (~200KB) for NAS archival
app.post("/api/v1/recipes/media-temp", upload.array("images", 16), (req, res) => {
  const urlKey = String(req.body?.urlKey || `local_${crypto.randomBytes(6).toString("hex")}`).trim();
  const safePrefix = urlKey.replace(/[^a-zA-Z0-9_-]/g, "_").slice(0, 60);
  const files = Array.isArray(req.files) ? req.files : [];
  if (files.length === 0) {
    return res.status(400).json({ error: "No images uploaded" });
  }

  const savedNames = [];
  for (let i = 0; i < files.length; i++) {
    const fname = `${safePrefix}_${String(i + 1).padStart(2, "0")}.jpg`;
    fs.writeFileSync(path.join(TEMP_ARCHIVE_DIR, fname), files[i].buffer);
    savedNames.push(fname);
  }

  const existingTask = db.prepare("SELECT id, temp_bundle_path FROM media_archive_tasks WHERE url_key = ? AND status = 'pending'").get(urlKey);
  if (existingTask) {
    const merged = [...new Set([...String(existingTask.temp_bundle_path || "").split(",").filter(Boolean), ...savedNames])].join(",");
    db.prepare("UPDATE media_archive_tasks SET temp_bundle_path = ?, updated_at = datetime('now') WHERE id = ?").run(merged, existingTask.id);
  } else {
    db.prepare(
      "INSERT INTO media_archive_tasks (url_key, temp_bundle_path, status) VALUES (?, ?, 'pending')"
    ).run(urlKey, savedNames.join(","));
  }

  res.json({ ok: true, count: savedNames.length, urlKey });
});

// 8d. NAS Sync Endpoints for Archive Tasks & Temp Media Cleanup
app.get("/admin/api/sync/archive-tasks", requireSyncAuth, (req, res) => {
  const limit = Math.min(100, Math.max(1, parseInt(req.query.limit || "30", 10) || 30));
  const tasks = db
    .prepare("SELECT * FROM media_archive_tasks WHERE status = 'pending' ORDER BY id ASC LIMIT ?")
    .all(limit);
  const caches = db
    .prepare("SELECT * FROM recipe_url_cache ORDER BY updated_at DESC LIMIT 200")
    .all();
  const logs = db
    .prepare("SELECT * FROM llm_parse_logs ORDER BY id DESC LIMIT 200")
    .all()
    .reverse();
  res.json({ tasks, caches, logs });
});

app.get("/admin/api/sync/temp-media/:filename", requireSyncAuth, (req, res) => {
  const fname = path.basename(String(req.params.filename || ""));
  const fullPath = path.join(TEMP_ARCHIVE_DIR, fname);
  if (!fname || !fs.existsSync(fullPath)) {
    return res.status(404).json({ error: "Not found" });
  }
  res.sendFile(fullPath);
});

app.post("/admin/api/sync/archive-ack", requireSyncAuth, (req, res) => {
  const taskId = parseInt(req.body?.taskId || "0", 10);
  const urlKey = String(req.body?.urlKey || "").trim();
  const nasArchivePath = String(req.body?.nasArchivePath || "").trim();

  const task = db.prepare("SELECT * FROM media_archive_tasks WHERE id = ?").get(taskId);
  if (task) {
    // Delete temp compressed files from ECS disk to keep 40GB SSD clean
    if (task.temp_bundle_path) {
      for (const fname of String(task.temp_bundle_path).split(",").map((s) => s.trim()).filter(Boolean)) {
        const p = path.join(TEMP_ARCHIVE_DIR, path.basename(fname));
        if (fs.existsSync(p)) {
          try { fs.unlinkSync(p); } catch (_) {}
        }
      }
    }
    db.prepare(
      "UPDATE media_archive_tasks SET status = 'archived', temp_bundle_path = '', nas_archive_path = ?, updated_at = datetime('now') WHERE id = ?"
    ).run(nasArchivePath, taskId);
  }
  if (urlKey) {
    db.prepare(
      "UPDATE recipe_url_cache SET media_archived = 1, nas_archive_path = ?, updated_at = datetime('now') WHERE url_key = ?"
    ).run(nasArchivePath, urlKey);
  }
  res.json({ ok: true });
});

// 8e. Admin UI Endpoints for Recipe Cache & LLM Audit Logs
app.get("/admin/api/recipes/cache", requireAdmin, (req, res) => {
  const q = String(req.query.q || "").trim();
  const platform = String(req.query.platform || "all").trim();
  const manual = String(req.query.manual || "all").trim();
  const days = parseInt(req.query.days || "0", 10) || 0;
  let sql = "SELECT * FROM recipe_url_cache WHERE 1=1";
  const params = [];
  if (platform && platform !== "all") {
    if (platform === "dy") {
      sql += " AND platform IN ('dy', 'douyin')";
    } else if (platform === "bili") {
      sql += " AND platform IN ('bili', 'bilibili')";
    } else {
      sql += " AND platform = ?";
      params.push(platform);
    }
  }
  if (manual === "1" || manual === "0") {
    sql += " AND is_manual_edited = ?";
    params.push(parseInt(manual, 10));
  }
  if (days > 0) {
    sql += " AND created_at >= datetime('now', ?)";
    params.push(`-${days} days`);
  }
  if (q) {
    sql += " AND (dish_name LIKE ? OR url_key LIKE ? OR source_url LIKE ? OR context_text LIKE ?)";
    params.push(`%${q}%`, `%${q}%`, `%${q}%`, `%${q}%`);
  }
  sql += " ORDER BY created_at DESC, hit_count DESC LIMIT 200";
  const items = db.prepare(sql).all(...params);

  const stats = db.prepare(`
    SELECT COUNT(*) AS totalCached,
           COALESCE(SUM(hit_count), 0) AS totalHits,
           SUM(CASE WHEN media_archived = 1 THEN 1 ELSE 0 END) AS archivedCount
    FROM recipe_url_cache
  `).get();
  const logStats = db.prepare(`
    SELECT COUNT(*) AS totalLogs,
           SUM(CASE WHEN cache_hit = 1 THEN 1 ELSE 0 END) AS hitLogs
    FROM llm_parse_logs
  `).get();

  const totalLogs = logStats?.totalLogs || 0;
  const hitLogs = logStats?.hitLogs || 0;
  res.json({
    stats: {
      totalCached: stats?.totalCached || 0,
      totalHits: stats?.totalHits || 0,
      archivedCount: stats?.archivedCount || 0,
      totalLogs,
      hitRate: totalLogs > 0 ? Math.round((hitLogs / totalLogs) * 1000) / 10 : 0,
    },
    items,
  });
});

app.put("/admin/api/recipes/cache/:id", requireAdmin, requireRole("super_admin", "operator"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  const row = db.prepare("SELECT * FROM recipe_url_cache WHERE id = ?").get(id);
  if (!row) return res.status(404).json({ error: "缓存记录不存在" });

  const dishName = String(req.body?.dish_name ?? row.dish_name).trim();
  const recipeJson = String(req.body?.recipe_json ?? "").trim();
  const lockManual = req.body?.is_manual_edited !== false ? 1 : 0;

  try {
    JSON.parse(recipeJson);
  } catch (e) {
    return res.status(400).json({ error: "recipe_json 不是合法 JSON：" + e.message });
  }

  db.prepare(
    "UPDATE recipe_url_cache SET dish_name = ?, recipe_json = ?, is_manual_edited = ?, updated_at = datetime('now') WHERE id = ?"
  ).run(dishName, recipeJson, lockManual, id);

  res.json({ ok: true });
});

app.delete("/admin/api/recipes/cache/:id", requireAdmin, requireRole("super_admin", "operator"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  db.prepare("DELETE FROM recipe_url_cache WHERE id = ?").run(id);
  res.json({ ok: true });
});

app.get("/admin/api/recipes/logs", requireAdmin, (req, res) => {
  const limit = Math.min(200, Math.max(10, parseInt(req.query.limit || "100", 10) || 100));
  const q = String(req.query.q || "").trim();
  const inputType = String(req.query.inputType || "all").trim();
  const linkSource = String(req.query.linkSource || "all").trim();
  const status = String(req.query.status || "all").trim();
  const cacheHit = String(req.query.cacheHit || "all").trim();
  const days = parseInt(req.query.days || "0", 10) || 0;

  let sql = "SELECT * FROM llm_parse_logs WHERE 1=1";
  const params = [];
  if (inputType && inputType !== "all") {
    sql += " AND input_type = ?";
    params.push(inputType);
  }
  if (linkSource && linkSource !== "all") {
    sql += " AND link_source = ?";
    params.push(linkSource);
  }
  if (status && status !== "all") {
    sql += " AND status = ?";
    params.push(status);
  }
  if (cacheHit === "1" || cacheHit === "0") {
    sql += " AND cache_hit = ?";
    params.push(parseInt(cacheHit, 10));
  }
  if (days > 0) {
    sql += " AND created_at >= datetime('now', ?)";
    params.push(`-${days} days`);
  }
  if (q) {
    sql += " AND (content_id LIKE ? OR input LIKE ? OR url_key LIKE ? OR output_json LIKE ? OR device_id LIKE ?)";
    params.push(`%${q}%`, `%${q}%`, `%${q}%`, `%${q}%`, `%${q}%`);
  }
  sql += " ORDER BY id DESC LIMIT ?";
  params.push(limit);
  const logs = db.prepare(sql).all(...params);
  res.json({ logs });
});

// ============================================================
// 9. APM Monitoring, Host Health Sampling & Webhook Alerting
// ============================================================
function percentile(sortedArr, p) {
  if (!sortedArr || sortedArr.length === 0) return 0;
  const idx = Math.min(sortedArr.length - 1, Math.max(0, Math.ceil((p / 100) * sortedArr.length) - 1));
  return Math.round(sortedArr[idx] || 0);
}

function collectHostSnapshot() {
  const cpuLoad1m = Math.round((os.loadavg()[0] || 0) * 100) / 100;
  const totalMem = os.totalmem() || 1;
  const freeMem = os.freemem() || 0;
  const memUsedPct = Math.round(((totalMem - freeMem) / totalMem) * 1000) / 10;
  const rssMb = Math.round((process.memoryUsage().rss / (1024 * 1024)) * 10) / 10;

  let diskUsedPct = 0;
  let diskFreeGb = 0;
  try {
    if (typeof fs.statfsSync === "function") {
      const st = fs.statfsSync(path.dirname(dbPath));
      const totalBytes = st.blocks * st.bsize;
      const freeBytes = st.bavail * st.bsize;
      diskFreeGb = Math.round((freeBytes / (1024 ** 3)) * 100) / 100;
      diskUsedPct = totalBytes > 0 ? Math.round(((totalBytes - freeBytes) / totalBytes) * 1000) / 10 : 0;
    }
  } catch (_) {}

  let dbSizeMb = 0;
  try {
    dbSizeMb = Math.round((fs.statSync(dbPath).size / (1024 * 1024)) * 100) / 100;
  } catch (_) {}

  let tempDirMb = 0;
  try {
    const files = fs.readdirSync(TEMP_ARCHIVE_DIR);
    let totalB = 0;
    for (const f of files) {
      totalB += fs.statSync(path.join(TEMP_ARCHIVE_DIR, f)).size;
    }
    tempDirMb = Math.round((totalB / (1024 * 1024)) * 100) / 100;
  } catch (_) {}

  const pendingArchiveCount = db
    .prepare("SELECT COUNT(*) AS c FROM media_archive_tasks WHERE status = 'pending'")
    .get().c;

  return {
    cpuLoad1m,
    cpuCores: os.cpus().length || 1,
    memUsedPct,
    totalMemGb: Math.round((totalMem / (1024 ** 3)) * 10) / 10,
    rssMb,
    diskUsedPct,
    diskFreeGb,
    dbSizeMb,
    tempDirMb,
    pendingArchiveCount,
    uptimeHours: Math.round((process.uptime() / 3600) * 10) / 10,
  };
}

async function sendWebhookAlert(title, detail, level = "P1") {
  const url = String(getSetting("alert_webhook_url", "") || "").trim();
  if (!url) return false;
  const text = `【飞岛科技监控 ${level}】${title}\n${detail}\n时间: ${new Date().toISOString()}`;
  const payload = url.includes("feishu") || url.includes("lark")
    ? { msg_type: "text", content: { text } }
    : { msgtype: "text", text: { content: text } };
  try {
    const resp = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    return resp.ok;
  } catch (_) {
    return false;
  }
}

function triggerOrCooldownAlert(ruleKey, level, title, detail, appId = "all") {
  const recent = db
    .prepare(
      "SELECT id FROM monitor_alerts WHERE rule_key = ? AND created_at >= datetime('now', '-30 minutes') LIMIT 1"
    )
    .get(ruleKey);
  if (recent) return;
  db.prepare(
    "INSERT INTO monitor_alerts (app_id, rule_key, level, title, detail, status, notified_at) VALUES (?, ?, ?, ?, ?, 'firing', datetime('now'))"
  ).run(appId, ruleKey, level, title, detail);
  sendWebhookAlert(title, detail, level);
}

function evaluateHealthAndSampleHost() {
  try {
    const snap = collectHostSnapshot();
    db.prepare(`
      INSERT INTO monitor_host_metrics (
        cpu_load_1m, mem_used_pct, rss_mb, disk_used_pct, disk_free_gb, db_size_mb, pending_archive_count
      ) VALUES (?, ?, ?, ?, ?, ?, ?)
    `).run(
      snap.cpuLoad1m, snap.memUsedPct, snap.rssMb, snap.diskUsedPct,
      snap.diskFreeGb, snap.dbSizeMb, snap.pendingArchiveCount
    );

    if (snap.diskUsedPct >= 85) {
      triggerOrCooldownAlert("ecs_disk_high", "P0", "ECS 磁盘水位告急", `当前磁盘使用率 ${snap.diskUsedPct}%，仅剩 ${snap.diskFreeGb} GB`);
    }
    if (snap.memUsedPct >= 90) {
      triggerOrCooldownAlert("ecs_mem_high", "P0", "ECS 内存水位告急", `当前内存使用率 ${snap.memUsedPct}%，Node RSS ${snap.rssMb} MB`);
    }
    if (snap.pendingArchiveCount > 50) {
      triggerOrCooldownAlert("nas_archive_backlog", "P2", "NAS 媒体归档积压", `当前待归档任务 ${snap.pendingArchiveCount} 条，请检查绿联 NAS 同步状态`);
    }

    // Check recent 5xx burst
    const recent5xx = db
      .prepare("SELECT COUNT(*) AS c FROM monitor_error_events WHERE category = 'server_5xx' AND created_at >= datetime('now', '-5 minutes')")
      .get().c;
    if (recent5xx >= 5) {
      triggerOrCooldownAlert("api_5xx_burst", "P0", "服务端 5xx 错误飙升", `近 5 分钟发生 ${recent5xx} 次 5xx 服务端异常`);
    }

    // Check link_fetch failure rate per platform in last 15 min
    const linkStats = db.prepare(`
      SELECT target, COUNT(*) AS total, SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS fails
      FROM monitor_perf_samples
      WHERE source = 'link_fetch' AND created_at >= datetime('now', '-15 minutes')
      GROUP BY target
    `).all();
    for (const ls of linkStats) {
      if (ls.total >= 5 && ls.fails / ls.total > 0.4) {
        const rate = Math.round((ls.fails / ls.total) * 100);
        triggerOrCooldownAlert(
          `link_fail_${ls.target}`,
          "P0",
          `${ls.target} 链接抓取失败率飙升`,
          `近 15 分钟 ${ls.target} 抓取 ${ls.total} 次失败 ${ls.fails} 次（失败率 ${rate}%），请检查是否触发反爬或改版`,
          "cooky"
        );
      }
    }
  } catch (_) {}
}

// Client batch monitoring report (errors / crashes / perf samples)
app.post("/api/v1/monitor/report", (req, res) => {
  const errors = Array.isArray(req.body?.errors) ? req.body.errors : [];
  const perfSamples = Array.isArray(req.body?.perfSamples) ? req.body.perfSamples : [];
  const defaultAppId = String(req.body?.appId || "cooky").trim() || "cooky";

  const insErr = db.prepare(`
    INSERT INTO monitor_error_events (
      app_id, category, level, fingerprint, platform, error_code, message,
      stack_or_detail, device_id, app_version, os_version, prompt_version, duration_ms
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);
  const insPerf = db.prepare(`
    INSERT INTO monitor_perf_samples (
      app_id, source, target, status_code, success, duration_ms, meta_json
    ) VALUES (?, ?, ?, ?, ?, ?, ?)
  `);

  const tx = db.transaction(() => {
    for (const e of errors.slice(0, 100)) {
      if (!e || !e.category) continue;
      const cat = String(e.category);
      const code = String(e.errorCode || e.error_code || "");
      const msg = String(e.message || "").slice(0, 500);
      const fp = String(e.fingerprint || `${cat}:${e.platform || ""}:${code}:${msg.slice(0, 60)}`);
      insErr.run(
        String(e.appId || defaultAppId),
        cat,
        String(e.level || "error"),
        fp,
        String(e.platform || ""),
        code,
        msg,
        String(e.stackOrDetail || e.detail || "").slice(0, 8000),
        String(e.deviceId || ""),
        String(e.appVersion || ""),
        String(e.osVersion || ""),
        String(e.promptVersion || ""),
        parseInt(e.durationMs || 0, 10) || 0
      );
    }
    for (const s of perfSamples.slice(0, 100)) {
      if (!s || !s.source) continue;
      insPerf.run(
        String(s.appId || defaultAppId),
        String(s.source),
        String(s.target || "default"),
        parseInt(s.statusCode || 200, 10) || 200,
        s.success === false ? 0 : 1,
        parseInt(s.durationMs || 0, 10) || 0,
        JSON.stringify(s.meta && typeof s.meta === "object" ? s.meta : {})
      );
    }
  });
  tx();
  res.json({ ok: true, acceptedErrors: errors.length, acceptedPerf: perfSamples.length });
});

// Admin Monitoring Overview
app.get("/admin/api/monitor/overview", requireAdmin, (req, res) => {
  const hours = Math.min(168, Math.max(1, parseInt(req.query.hours || "24", 10) || 24));
  const appId = String(req.query.appId || "all").trim();
  const sinceExpr = `-${hours} hours`;
  const appWhere = appId && appId !== "all" ? " AND app_id = ?" : "";
  const appParams = appId && appId !== "all" ? [appId] : [];

  const host = collectHostSnapshot();
  const hostHistory = db
    .prepare("SELECT * FROM monitor_host_metrics WHERE created_at >= datetime('now', ?) ORDER BY id ASC LIMIT 288")
    .all(sinceExpr);

  const alerts = db
    .prepare(`SELECT * FROM monitor_alerts WHERE 1=1${appId !== "all" ? " AND (app_id = 'all' OR app_id = ?)" : ""} ORDER BY id DESC LIMIT 30`)
    .all(...(appId !== "all" ? [appId] : []));
  const firingCount = alerts.filter((a) => a.status === "firing").length;

  // Group perf samples for P50 / P95 calculations
  const perfRows = db
    .prepare(`SELECT source, target, status_code, success, duration_ms FROM monitor_perf_samples WHERE created_at >= datetime('now', ?)${appWhere}`)
    .all(sinceExpr, ...appParams);

  const groupPerf = (filterSource) => {
    const map = {};
    for (const r of perfRows) {
      if (r.source !== filterSource) continue;
      if (!map[r.target]) map[r.target] = { target: r.target, total: 0, success: 0, err5xx: 0, durs: [] };
      const g = map[r.target];
      g.total++;
      if (r.success) g.success++;
      if (r.status_code >= 500) g.err5xx++;
      if (r.duration_ms > 0) g.durs.push(r.duration_ms);
    }
    return Object.values(map)
      .map((g) => {
        g.durs.sort((a, b) => a - b);
        return {
          target: g.target,
          total: g.total,
          successRate: g.total > 0 ? Math.round((g.success / g.total) * 1000) / 10 : 100,
          err5xx: g.err5xx,
          p50: percentile(g.durs, 50),
          p95: percentile(g.durs, 95),
          maxMs: g.durs.length ? g.durs[g.durs.length - 1] : 0,
        };
      })
      .sort((a, b) => b.total - a.total);
  };

  const apiMetrics = groupPerf("server_api").slice(0, 20);
  const linkMetrics = groupPerf("link_fetch");
  const llmMetrics = groupPerf("llm_request");
  const sampleMetrics = groupPerf("video_sample");
  const launchMetrics = groupPerf("cold_launch");

  // Stage latency breakdown
  const stageBreakdown = ["link_fetch", "video_sample", "llm_request", "cold_launch"].map((src) => {
    const durs = perfRows.filter((r) => r.source === src && r.duration_ms > 0).map((r) => r.duration_ms).sort((a, b) => a - b);
    const total = perfRows.filter((r) => r.source === src).length;
    const ok = perfRows.filter((r) => r.source === src && r.success).length;
    return {
      stage: src,
      total,
      successRate: total > 0 ? Math.round((ok / total) * 1000) / 10 : null,
      p50: percentile(durs, 50),
      p95: percentile(durs, 95),
    };
  });

  // Aggregated errors by fingerprint
  const errorGroups = db
    .prepare(`
      SELECT fingerprint, category, level, platform, error_code,
             MAX(message) AS message,
             MAX(stack_or_detail) AS sample_detail,
             MAX(app_version) AS latest_version,
             COUNT(*) AS occurrences,
             COUNT(DISTINCT NULLIF(device_id, '')) AS affected_devices,
             MAX(created_at) AS last_seen_at
      FROM monitor_error_events
      WHERE created_at >= datetime('now', ?)${appWhere}
      GROUP BY fingerprint
      ORDER BY occurrences DESC, last_seen_at DESC
      LIMIT 40
    `)
    .all(sinceExpr, ...appParams);

  const crashSessions = db
    .prepare(`SELECT COUNT(DISTINCT device_id) AS c FROM monitor_error_events WHERE category IN ('crash','hang') AND created_at >= datetime('now', ?)${appWhere}`)
    .get(sinceExpr, ...appParams).c;
  const activeDevices = db
    .prepare(`SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE device_id != '' AND created_at >= datetime('now', ?)${appWhere}`)
    .get(sinceExpr, ...appParams).c;
  const crashFreeRate = activeDevices > 0 ? Math.max(0, Math.round(((activeDevices - crashSessions) / activeDevices) * 1000) / 10) : 100;

  // Passive real-user parse latency distribution & time-axis series (NO synthetic polling)
  let rawParseRows = db
    .prepare(`
      SELECT created_at, duration_ms, status, cache_hit
      FROM llm_parse_logs
      WHERE created_at >= datetime('now', ?)${appWhere}
      ORDER BY created_at ASC
    `)
    .all(sinceExpr, ...appParams)
    .map((r) => ({
      created_at: r.created_at,
      duration_ms: Number(r.duration_ms || 0),
      failed: r.status !== "completed" ? 1 : 0,
      cache_hit: r.cache_hit ? 1 : 0,
    }));

  // Fallback to passive analytics_parse_jobs if llm_parse_logs has no rows in window
  if (rawParseRows.length === 0) {
    const jobRows = db
      .prepare(`
        SELECT created_at, duration_ms, status
        FROM analytics_parse_jobs
        WHERE created_at >= datetime('now', ?)
        ORDER BY created_at ASC
      `)
      .all(sinceExpr);
    rawParseRows = jobRows.map((r) => ({
      created_at: r.created_at,
      duration_ms: Number(r.duration_ms || 0),
      failed: r.status !== "completed" && r.status !== "success" ? 1 : 0,
      cache_hit: 0,
    }));
  }

  const parseDurs = rawParseRows.filter((r) => r.duration_ms > 0).map((r) => r.duration_ms).sort((a, b) => a - b);
  const parseTotal = rawParseRows.length;
  const parseFailCount = rawParseRows.filter((r) => r.failed).length;
  const parseCacheHits = rawParseRows.filter((r) => r.cache_hit).length;
  const parseSummary = {
    total: parseTotal,
    failCount: parseFailCount,
    failRate: parseTotal > 0 ? Math.round((parseFailCount / parseTotal) * 1000) / 10 : 0,
    cacheHits: parseCacheHits,
    avgMs: parseDurs.length ? Math.round(parseDurs.reduce((a, b) => a + b, 0) / parseDurs.length) : 0,
    p50Ms: percentile(parseDurs, 50),
    p95Ms: percentile(parseDurs, 95),
  };

  const bucketDefs = [
    { key: "lt3s", label: "< 3s", hint: "极速 / 命中缓存", min: 0, max: 3000, color: "#10b981" },
    { key: "3to8s", label: "3 ~ 8s", hint: "正常", min: 3000, max: 8000, color: "#4f46e5" },
    { key: "8to15s", label: "8 ~ 15s", hint: "偏慢", min: 8000, max: 15000, color: "#f59e0b" },
    { key: "15to30s", label: "15 ~ 30s", hint: "较慢（需关注）", min: 15000, max: 30000, color: "#f97316" },
    { key: "gt30s", label: "> 30s", hint: "超时风险", min: 30000, max: Infinity, color: "#ef4444" },
  ];
  const parseLatencyBuckets = bucketDefs.map((b) => {
    const count = parseDurs.filter((d) => d >= b.min && d < b.max).length;
    return {
      key: b.key,
      label: b.label,
      hint: b.hint,
      color: b.color,
      count,
      pct: parseDurs.length > 0 ? Math.round((count / parseDurs.length) * 1000) / 10 : 0,
    };
  });

  const groupByHour = hours <= 48;
  const timelineMap = new Map();
  for (const r of rawParseRows) {
    const ts = String(r.created_at || "");
    const key = groupByHour ? `${ts.slice(0, 13)}:00` : ts.slice(0, 10);
    const label = groupByHour ? ts.slice(5, 13) + "时" : ts.slice(5, 10);
    if (!timelineMap.has(key)) {
      timelineMap.set(key, { bucket: key, label, total: 0, failCount: 0, cacheHits: 0, durs: [] });
    }
    const item = timelineMap.get(key);
    item.total++;
    if (r.failed) item.failCount++;
    if (r.cache_hit) item.cacheHits++;
    if (r.duration_ms > 0) item.durs.push(r.duration_ms);
  }
  const parseTimeline = Array.from(timelineMap.values())
    .sort((a, b) => a.bucket.localeCompare(b.bucket))
    .map((item) => {
      item.durs.sort((a, b) => a - b);
      const avgMs = item.durs.length ? Math.round(item.durs.reduce((a, b) => a + b, 0) / item.durs.length) : 0;
      return {
        bucket: item.bucket,
        label: item.label,
        total: item.total,
        failCount: item.failCount,
        failRate: item.total > 0 ? Math.round((item.failCount / item.total) * 1000) / 10 : 0,
        cacheHits: item.cacheHits,
        avgMs,
        p50Ms: percentile(item.durs, 50),
        p95Ms: percentile(item.durs, 95),
      };
    });

  const cacheRow = db.prepare(`
    SELECT COUNT(*) AS totalCached,
           COALESCE(SUM(hit_count), 0) AS totalHits
    FROM recipe_url_cache
  `).get() || { totalCached: 0, totalHits: 0 };
  const cacheTotalLookups = (cacheRow.totalCached || 0) + (cacheRow.totalHits || 0);
  const cacheHitRate = cacheTotalLookups > 0
    ? Math.round(((cacheRow.totalHits || 0) / cacheTotalLookups) * 1000) / 10
    : 0;
  const windowLogCache = db.prepare(`
    SELECT COUNT(*) AS total,
           SUM(CASE WHEN cache_hit = 1 THEN 1 ELSE 0 END) AS hits
    FROM llm_parse_logs
    WHERE created_at >= datetime('now', ?)${appWhere}
  `).get(sinceExpr, ...appParams) || { total: 0, hits: 0 };
  const windowCacheHitRate = windowLogCache.total > 0
    ? Math.round(((windowLogCache.hits || 0) / windowLogCache.total) * 1000) / 10
    : cacheHitRate;

  res.json({
    hours,
    healthStatus: firingCount > 0 ? (alerts.some((a) => a.status === "firing" && a.level === "P0") ? "critical" : "warning") : "healthy",
    firingCount,
    crashFreeRate,
    recipeCacheStats: {
      totalCached: cacheRow.totalCached || 0,
      totalHits: cacheRow.totalHits || 0,
      totalLookups: cacheTotalLookups,
      cacheHitRate,
      windowTotal: windowLogCache.total || 0,
      windowHits: windowLogCache.hits || 0,
      windowCacheHitRate,
    },
    host,
    hostHistory,
    alerts,
    apiMetrics,
    linkMetrics,
    llmMetrics,
    sampleMetrics,
    launchMetrics,
    stageBreakdown,
    errorGroups,
    parseSummary,
    parseLatencyBuckets,
    parseTimeline,
    webhookUrl: getSetting("alert_webhook_url", ""),
  });
});

app.post("/admin/api/monitor/alerts/:id/resolve", requireAdmin, requireRole("super_admin", "operator"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  db.prepare("UPDATE monitor_alerts SET status = 'resolved', resolved_at = datetime('now') WHERE id = ?").run(id);
  res.json({ ok: true });
});

app.post("/admin/api/monitor/webhook", requireAdmin, requireRole("super_admin"), async (req, res) => {
  const url = String(req.body?.webhook_url || "").trim();
  const sendTest = Boolean(req.body?.test);
  setSetting("alert_webhook_url", url);
  let testSent = false;
  if (sendTest && url) {
    testSent = await sendWebhookAlert("测试告警通知", "飞岛科技应用管理中台监控告警通道连通成功！", "TEST");
  }
  res.json({ ok: true, testSent });
});

// ============================================================
// User Feedbacks (Public submit + Admin triage)
// ============================================================
const FEEDBACK_CATEGORIES = new Set(["suggestion", "bug", "recipe", "other"]);
const FEEDBACK_STATUSES = new Set(["open", "in_progress", "resolved", "ignored"]);

function parseFeedbackMultipart(req, res, next) {
  if (req.is("multipart/form-data")) {
    upload.array("images", 4)(req, res, (err) => {
      if (err) {
        return res.status(400).json({ error: `图片上传失败：${err.message}` });
      }
      next();
    });
  } else {
    next();
  }
}

app.post("/api/v1/feedback", parseFeedbackMultipart, (req, res) => {
  try {
    const body = req.body || {};
    const content = String(body.content || "").trim();
    if (!content) {
      return res.status(400).json({ error: "反馈内容不能为空" });
    }
    if (content.length > 2000) {
      return res.status(400).json({ error: "反馈内容请控制在 2000 字以内" });
    }
    const rawCategory = String(body.category || "suggestion").trim().toLowerCase();
    const category = FEEDBACK_CATEGORIES.has(rawCategory) ? rawCategory : "suggestion";
    const appId = String(body.app_id || "cooky").trim().slice(0, 40) || "cooky";
    const deviceId = String(body.device_id || "").trim().slice(0, 120);
    const userNickname = String(body.user_nickname || "").trim().slice(0, 80);
    const contact = String(body.contact || "").trim().slice(0, 160);
    const appVersion = String(body.app_version || "").trim().slice(0, 40);
    const osVersion = String(body.os_version || "").trim().slice(0, 40);
    const deviceModel = String(body.device_model || "").trim().slice(0, 80);

    const savedImages = [];
    const files = Array.isArray(req.files) ? req.files : [];
    for (let i = 0; i < Math.min(files.length, 4); i++) {
      const f = files[i];
      if (!f || !f.buffer || !f.buffer.length) continue;
      const mime = String(f.mimetype || "").toLowerCase();
      let ext = ".jpg";
      if (mime.includes("png")) ext = ".png";
      else if (mime.includes("webp")) ext = ".webp";
      else if (mime.includes("heic")) ext = ".heic";
      const fname = `fb_${Date.now()}_${crypto.randomBytes(4).toString("hex")}_${i}${ext}`;
      fs.writeFileSync(path.join(FEEDBACK_UPLOAD_DIR, fname), f.buffer);
      savedImages.push(`/uploads/feedbacks/${fname}`);
    }

    const info = db.prepare(`
      INSERT INTO user_feedbacks (
        app_id, device_id, user_nickname, category, content, contact,
        app_version, os_version, device_model, images_json, status
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'open')
    `).run(
      appId, deviceId, userNickname, category, content, contact,
      appVersion, osVersion, deviceModel, JSON.stringify(savedImages)
    );

    res.json({
      ok: true,
      id: info.lastInsertRowid,
      images: savedImages,
      message: "感谢您的反馈，我们已收到并会尽快跟进处理！",
    });
  } catch (err) {
    console.error("[feedback] submit error:", err);
    res.status(500).json({ error: "提交失败，请稍后重试" });
  }
});

app.get("/admin/api/feedbacks", requireAdmin, (req, res) => {
  const appId = String(req.query.app_id || "cooky").trim() || "cooky";
  const status = String(req.query.status || "all").trim();
  const category = String(req.query.category || "all").trim();
  const q = String(req.query.q || "").trim();
  const limit = Math.min(200, Math.max(1, parseInt(req.query.limit || "100", 10) || 100));

  const conds = ["app_id = ?"];
  const params = [appId];
  if (status && status !== "all" && FEEDBACK_STATUSES.has(status)) {
    conds.push("status = ?");
    params.push(status);
  }
  if (category && category !== "all" && FEEDBACK_CATEGORIES.has(category)) {
    conds.push("category = ?");
    params.push(category);
  }
  if (q) {
    conds.push("(content LIKE ? OR contact LIKE ? OR user_nickname LIKE ? OR admin_note LIKE ?)");
    const like = `%${q}%`;
    params.push(like, like, like, like);
  }

  const rawRows = db.prepare(`
    SELECT *, datetime(created_at, '+8 hours') AS created_at_bj, datetime(updated_at, '+8 hours') AS updated_at_bj
    FROM user_feedbacks
    WHERE ${conds.join(" AND ")}
    ORDER BY
      CASE status WHEN 'open' THEN 0 WHEN 'in_progress' THEN 1 WHEN 'resolved' THEN 2 ELSE 3 END,
      datetime(created_at) DESC,
      id DESC
    LIMIT ?
  `).all(...params, limit);

  const rows = rawRows.map((r) => {
    let images = [];
    try {
      const parsed = JSON.parse(r.images_json || "[]");
      if (Array.isArray(parsed)) images = parsed;
    } catch (_) {}
    return { ...r, images };
  });

  const countRows = db.prepare(`
    SELECT status, COUNT(*) AS cnt
    FROM user_feedbacks
    WHERE app_id = ?
    GROUP BY status
  `).all(appId);
  const counts = { total: 0, open: 0, in_progress: 0, resolved: 0, ignored: 0 };
  for (const r of countRows) {
    counts[r.status] = r.cnt;
    counts.total += r.cnt;
  }

  res.json({ items: rows, counts });
});

app.patch("/admin/api/feedbacks/:id", requireAdmin, requireRole("super_admin", "operator"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  if (!id) return res.status(400).json({ error: "无效的反馈 ID" });
  const existing = db.prepare("SELECT * FROM user_feedbacks WHERE id = ?").get(id);
  if (!existing) return res.status(404).json({ error: "反馈记录不存在" });

  const nextStatus = req.body?.status !== undefined ? String(req.body.status).trim() : existing.status;
  if (!FEEDBACK_STATUSES.has(nextStatus)) {
    return res.status(400).json({ error: "无效的处理状态" });
  }
  const nextNote = req.body?.admin_note !== undefined ? String(req.body.admin_note).trim().slice(0, 1000) : existing.admin_note;
  const handler = req.adminUser?.display_name || req.adminUser?.username || "";

  db.prepare(`
    UPDATE user_feedbacks
    SET status = ?, admin_note = ?, handled_by = ?, updated_at = datetime('now')
    WHERE id = ?
  `).run(nextStatus, nextNote, handler, id);

  const updated = db.prepare("SELECT * FROM user_feedbacks WHERE id = ?").get(id);
  recordAuditLog(req, {
    action: "feedback.update",
    targetType: "user_feedback",
    targetName: `#${id}`,
    summary: `更新反馈 #${id} 状态为 ${nextStatus}`,
    before: { status: existing.status, admin_note: existing.admin_note },
    after: { status: updated.status, admin_note: updated.admin_note },
  });
  res.json({ ok: true, item: updated });
});

app.delete("/admin/api/feedbacks/:id", requireAdmin, requireRole("super_admin"), (req, res) => {
  const id = parseInt(req.params.id, 10);
  if (!id) return res.status(400).json({ error: "无效的反馈 ID" });
  const existing = db.prepare("SELECT * FROM user_feedbacks WHERE id = ?").get(id);
  if (!existing) return res.status(404).json({ error: "反馈记录不存在" });

  try {
    const imgs = JSON.parse(existing.images_json || "[]");
    if (Array.isArray(imgs)) {
      for (const rel of imgs) {
        const fname = path.basename(String(rel || ""));
        if (fname) {
          const fp = path.join(FEEDBACK_UPLOAD_DIR, fname);
          if (fs.existsSync(fp)) fs.unlinkSync(fp);
        }
      }
    }
  } catch (_) {}

  db.prepare("DELETE FROM user_feedbacks WHERE id = ?").run(id);
  recordAuditLog(req, {
    action: "feedback.delete",
    targetType: "user_feedback",
    targetName: `#${id}`,
    summary: `删除反馈 #${id}`,
    before: { content: existing.content, status: existing.status },
  });
  res.json({ ok: true });
});

// ============================================================
// Push Notification Analytics (Permission / Open Rate / Conversion)
// ============================================================
app.get("/admin/api/analytics/push", requireAdmin, (req, res) => {
  const appId = String(req.query.app_id || "cooky").trim() || "cooky";
  const days = Math.min(90, Math.max(1, parseInt(req.query.days || "14", 10) || 14));
  const since = `-${days} days`;

  const permRow = db.prepare(`
    SELECT
      COUNT(*) AS total,
      SUM(CASE WHEN granted = 1 THEN 1 ELSE 0 END) AS granted
    FROM analytics_push_events
    WHERE app_id = ? AND event_type = 'permission_result' AND created_at >= datetime('now', ?)
  `).get(appId, since) || { total: 0, granted: 0 };

  const funnelRow = db.prepare(`
    SELECT
      SUM(CASE WHEN event_type = 'scheduled' THEN 1 ELSE 0 END) AS scheduled,
      SUM(CASE WHEN event_type = 'opened' THEN 1 ELSE 0 END) AS opened,
      SUM(CASE WHEN event_type = 'converted' THEN 1 ELSE 0 END) AS converted,
      AVG(CASE WHEN event_type = 'opened' AND delay_minutes >= 0 THEN delay_minutes END) AS avg_delay
    FROM analytics_push_events
    WHERE app_id = ? AND created_at >= datetime('now', ?)
  `).get(appId, since) || { scheduled: 0, opened: 0, converted: 0, avg_delay: 0 };

  const permTotal = permRow.total || 0;
  const permGranted = permRow.granted || 0;
  const scheduled = funnelRow.scheduled || 0;
  const opened = funnelRow.opened || 0;
  const converted = funnelRow.converted || 0;

  const byTypeRows = db.prepare(`
    SELECT
      push_type,
      SUM(CASE WHEN event_type = 'scheduled' THEN 1 ELSE 0 END) AS scheduled,
      SUM(CASE WHEN event_type = 'opened' THEN 1 ELSE 0 END) AS opened,
      SUM(CASE WHEN event_type = 'converted' THEN 1 ELSE 0 END) AS converted,
      AVG(CASE WHEN event_type = 'opened' AND delay_minutes >= 0 THEN delay_minutes END) AS avg_delay
    FROM analytics_push_events
    WHERE app_id = ? AND push_type != '' AND created_at >= datetime('now', ?)
    GROUP BY push_type
    ORDER BY opened DESC, scheduled DESC
  `).all(appId, since);

  const byType = byTypeRows.map((r) => ({
    push_type: r.push_type,
    scheduled: r.scheduled || 0,
    opened: r.opened || 0,
    converted: r.converted || 0,
    open_rate: r.scheduled > 0 ? Number(((r.opened / r.scheduled) * 100).toFixed(1)) : 0,
    conversion_rate: r.opened > 0 ? Number(((r.converted / r.opened) * 100).toFixed(1)) : 0,
    avg_delay_minutes: r.avg_delay ? Number(r.avg_delay.toFixed(1)) : 0,
  }));

  const daily = db.prepare(`
    SELECT
      date(created_at, '+8 hours') AS day,
      SUM(CASE WHEN event_type = 'scheduled' THEN 1 ELSE 0 END) AS scheduled,
      SUM(CASE WHEN event_type = 'opened' THEN 1 ELSE 0 END) AS opened,
      SUM(CASE WHEN event_type = 'converted' THEN 1 ELSE 0 END) AS converted
    FROM analytics_push_events
    WHERE app_id = ? AND created_at >= datetime('now', ?)
    GROUP BY day
    ORDER BY day DESC
    LIMIT 30
  `).all(appId, since);

  const recent = db.prepare(`
    SELECT *, datetime(created_at, '+8 hours') AS created_at_bj
    FROM analytics_push_events
    WHERE app_id = ?
    ORDER BY id DESC
    LIMIT 50
  `).all(appId);

  res.json({
    days,
    kpi: {
      permissionPrompts: permTotal,
      permissionGranted: permGranted,
      permissionRate: permTotal > 0 ? Number(((permGranted / permTotal) * 100).toFixed(1)) : 0,
      totalScheduled: scheduled,
      totalOpened: opened,
      openRate: scheduled > 0 ? Number(((opened / scheduled) * 100).toFixed(1)) : 0,
      totalConverted: converted,
      conversionRate: opened > 0 ? Number(((converted / opened) * 100).toFixed(1)) : 0,
      avgDelayMinutes: funnelRow.avg_delay ? Number(funnelRow.avg_delay.toFixed(1)) : 0,
    },
    byType,
    daily,
    recent,
  });
});

function startMonitorJob() {
  setTimeout(() => evaluateHealthAndSampleHost(), 5000);
  setInterval(() => evaluateHealthAndSampleHost(), 5 * 60 * 1000);
  // Daily cleanup for monitoring tables (keep 14d perf, 30d errors/host)
  setInterval(() => {
    try {
      db.prepare("DELETE FROM monitor_perf_samples WHERE created_at < datetime('now', '-14 days')").run();
      db.prepare("DELETE FROM monitor_error_events WHERE created_at < datetime('now', '-30 days')").run();
      db.prepare("DELETE FROM monitor_host_metrics WHERE created_at < datetime('now', '-30 days')").run();
    } catch (_) {}
  }, 12 * 60 * 60 * 1000);
}

function startRetentionJob() {
  const days = parseInt(process.env.CLOUD_RETENTION_DAYS || "0", 10) || 0;
  if (days <= 0 || process.env.SYNC_SOURCE_URL) return;
  const prune = () => {
    const info = db
      .prepare("DELETE FROM analytics_events WHERE created_at < datetime('now', ?)")
      .run(`-${days} days`);
    if (info.changes > 0) {
      console.log(`🧹 [Retention] Pruned ${info.changes} events older than ${days} days`);
    }
  };
  setInterval(prune, 6 * 60 * 60 * 1000);
}

// ============================================================
// Secure Server-Side LLM Proxy (API Key NEVER leaves ECS)
// ============================================================
const llmRateBuckets = new Map(); // key -> { shortTs: number[], dayTs: number[] }

function checkLlmRateLimit(key) {
  const now = Date.now();
  const shortWin = 5 * 60 * 1000;
  const dayWin = 24 * 60 * 60 * 1000;
  let bucket = llmRateBuckets.get(key);
  if (!bucket) {
    bucket = { shortTs: [], dayTs: [] };
    llmRateBuckets.set(key, bucket);
  }
  bucket.shortTs = bucket.shortTs.filter((t) => now - t < shortWin);
  bucket.dayTs = bucket.dayTs.filter((t) => now - t < dayWin);
  if (bucket.shortTs.length >= 60) {
    return { allowed: false, reason: "请求过于频繁，请稍等片刻再试" };
  }
  if (bucket.dayTs.length >= 80) {
    return { allowed: false, reason: "今日 AI 解析次数已达上限，请明天再试" };
  }
  bucket.shortTs.push(now);
  bucket.dayTs.push(now);
  if (llmRateBuckets.size > 5000) {
    llmRateBuckets.clear();
  }
  return { allowed: true };
}

function getTodayIsoDate() {
  const now = new Date(Date.now() + 8 * 3600 * 1000);
  return now.toISOString().slice(0, 10);
}

function maskApiKey(rawKey) {
  const s = String(rawKey || "").trim();
  if (!s) return "";
  if (s.length <= 8) return `${s.slice(0, 2)}****`;
  return `${s.slice(0, 4)}****${s.slice(-4)}`;
}

function serializeLlmAccount(row) {
  if (!row) return null;
  const today = getTodayIsoDate();
  const isToday = row.today_date === today;
  const todayReqs = isToday ? (row.today_requests || 0) : 0;
  const todayFree = isToday ? (row.today_free_requests || 0) : 0;
  const todayPaid = isToday ? (row.today_paid_requests || 0) : 0;
  return {
    id: row.id,
    name: row.name,
    provider: row.provider,
    endpoint: row.endpoint,
    model_name: row.model_name,
    api_key_masked: maskApiKey(row.api_key),
    has_api_key: Boolean(String(row.api_key || "").trim()),
    is_active: Boolean(row.is_active),
    is_enabled: Boolean(row.is_enabled),
    priority: row.priority,
    daily_limit: row.daily_limit,
    today_requests: todayReqs,
    today_free_requests: todayFree,
    today_paid_requests: todayPaid,
    total_requests: row.total_requests || 0,
    total_free_requests: row.total_free_requests || 0,
    total_paid_requests: row.total_paid_requests || 0,
    total_errors: row.total_errors || 0,
    last_status: row.last_status || "",
    last_error: row.last_error || "",
    last_used_at: row.last_used_at || null,
    notes: row.notes || "",
    created_by: row.created_by || "system",
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
}

function recordLlmAccountUsage(accountId, { ok, errorMsg = "", billingType = "free" }) {
  if (!accountId) return;
  try {
    const today = getTodayIsoDate();
    const row = db
      .prepare("SELECT today_date, today_requests, today_free_requests, today_paid_requests FROM llm_accounts WHERE id = ?")
      .get(accountId);
    if (!row) return;
    const isToday = row.today_date === today;
    const isPaid = String(billingType || "").toLowerCase() === "paid";
    const nextTodayReqs = isToday ? (row.today_requests || 0) + 1 : 1;
    const nextTodayFree = (isToday ? (row.today_free_requests || 0) : 0) + (isPaid ? 0 : 1);
    const nextTodayPaid = (isToday ? (row.today_paid_requests || 0) : 0) + (isPaid ? 1 : 0);
    db.prepare(`
      UPDATE llm_accounts
      SET today_date = ?,
          today_requests = ?,
          today_free_requests = ?,
          today_paid_requests = ?,
          total_requests = total_requests + 1,
          total_free_requests = total_free_requests + ?,
          total_paid_requests = total_paid_requests + ?,
          total_errors = total_errors + ?,
          last_status = ?,
          last_error = ?,
          last_used_at = datetime('now'),
          updated_at = datetime('now')
      WHERE id = ?
    `).run(
      today,
      nextTodayReqs,
      nextTodayFree,
      nextTodayPaid,
      isPaid ? 0 : 1,
      isPaid ? 1 : 0,
      ok ? 0 : 1,
      ok ? "ok" : "error",
      ok ? "" : String(errorMsg || "").slice(0, 300),
      accountId
    );
  } catch (e) {
    console.warn("[llm_accounts] usage update failed:", e.message);
  }
}

function getOrderedLlmCandidates(activeCfg) {
  const today = getTodayIsoDate();
  const rows = db
    .prepare(`
      SELECT * FROM llm_accounts
      WHERE is_enabled = 1 AND TRIM(api_key) != ''
      ORDER BY is_active DESC, priority ASC, id ASC
    `)
    .all();

  if (rows.length > 0) {
    const withinQuota = rows.filter((r) => {
      if (!r.daily_limit || r.daily_limit <= 0) return true;
      const usedToday = r.today_date === today ? (r.today_requests || 0) : 0;
      return usedToday < r.daily_limit;
    });
    return { candidates: withinQuota, quotaExhausted: withinQuota.length === 0 };
  }

  // Fallback to env/app_configs when llm_accounts has no enabled entries
  const fallbackKey = String(process.env.ARK_API_KEY || activeCfg?.llm_api_key || "").trim();
  if (!fallbackKey) {
    return { candidates: [], quotaExhausted: false };
  }
  return {
    candidates: [
      {
        id: null,
        name: "ENV_FALLBACK",
        provider: "volcengine",
        endpoint: String(
          process.env.ARK_API_ENDPOINT ||
            activeCfg?.llm_endpoint ||
            "https://ark.cn-beijing.volces.com/api/v3/chat/completions"
        ).trim(),
        model_name: String(activeCfg?.llm_model_name || "doubao-seed-2-0-lite-260215").trim(),
        api_key: fallbackKey,
      },
    ],
    quotaExhausted: false,
  };
}

// ============================================================
// Volcano Engine TOS Presigned Direct-Upload URLs (Client PUT -> TOS, Zero ECS Bandwidth)
// ============================================================
app.post("/api/v1/tos/upload-urls", (req, res) => {
  const deviceId = String(req.headers["x-device-id"] || req.body?.device_id || "").trim();
  const cfg = getTosConfig();
  if (!cfg.enabled) {
    return res.status(503).json({ error: "TOS direct upload not configured" });
  }
  const count = Math.max(1, Math.min(20, parseInt(req.body?.count, 10) || 1));
  const ext = String(req.body?.ext || "jpg");
  const result = createBatchUploadUrls({ count, deviceId, ext, expiresSeconds: 600 });
  return res.json({
    ok: true,
    bucket: result.bucket,
    region: result.region,
    items: result.items,
  });
});

app.post("/api/v1/llm/chat", async (req, res) => {
  const startedAt = Date.now();
  const deviceId = String(req.headers["x-device-id"] || req.body?.device_id || "").trim();
  const rawBilling = String(req.headers["x-cooky-billing-type"] || req.body?.billing_type || "free").trim().toLowerCase();
  const billingType = rawBilling === "paid" ? "paid" : "free";
  const vipTier = String(req.headers["x-cooky-vip-tier"] || req.body?.vip_tier || "free").trim();
  const quotaSource = String(req.headers["x-cooky-quota-source"] || req.body?.quota_source || "monthly").trim();
  const rateKey = deviceId || getClientIp(req) || "anon";
  const rate = checkLlmRateLimit(rateKey);
  if (!rate.allowed) {
    return res.status(429).json({ error: rate.reason });
  }

  const rawMessages = req.body?.messages;
  if (!Array.isArray(rawMessages) || rawMessages.length === 0) {
    return res.status(400).json({ error: "messages 不能为空" });
  }
  const { messages, expandedCount: tosExpandedCount } = expandTosImageUrlsInMessages(rawMessages, 600);

  const activeCfg = db.prepare("SELECT * FROM app_configs WHERE is_active = 1 ORDER BY id DESC LIMIT 1").get();
  const { candidates, quotaExhausted } = getOrderedLlmCandidates(activeCfg);
  if (quotaExhausted) {
    return res.status(429).json({ error: "所有已启用的大模型账号今日配额已用尽，请在中台调整限额或切换账号" });
  }
  if (candidates.length === 0) {
    return res.status(503).json({ error: "服务端未配置可用的大模型账号（请在中台「大模型账号管理」添加）" });
  }

  const retryableStatuses = new Set([401, 402, 403, 429, 500, 502, 503, 504]);
  let lastStatus = 502;
  let lastContentType = "application/json; charset=utf-8";
  let lastRawText = JSON.stringify({ error: "大模型代理请求失败" });

  for (let i = 0; i < candidates.length; i++) {
    const acc = candidates[i];
    const upstreamUrl = String(acc.endpoint || "").trim();
    // 优先使用中台账号绑定的 model_name，保证后台热切换模型/厂商即刻生效
    const upstreamModel = String(acc.model_name || req.body?.model || activeCfg?.llm_model_name || "").trim();
    const forwardBody = {
      model: upstreamModel,
      messages,
      temperature: typeof req.body?.temperature === "number" ? req.body.temperature : 0.2,
    };
    if (req.body?.thinking !== undefined && acc.provider === "volcengine") {
      forwardBody.thinking = req.body.thinking;
    }
    if (req.body?.response_format !== undefined) {
      forwardBody.response_format = req.body.response_format;
    }

    try {
      const upstreamResp = await fetch(upstreamUrl, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${String(acc.api_key).trim()}`,
        },
        body: JSON.stringify(forwardBody),
      });
      const rawText = await upstreamResp.text();
      const durMs = Date.now() - startedAt;

      recordLlmAccountUsage(acc.id, {
        ok: upstreamResp.ok,
        errorMsg: upstreamResp.ok ? "" : `HTTP ${upstreamResp.status}: ${rawText.slice(0, 220)}`,
        billingType,
      });

      try {
        db.prepare(`
          INSERT INTO monitor_perf_samples (app_id, source, target, status_code, success, duration_ms, meta_json)
          VALUES ('cooky', 'server', 'llm_proxy', ?, ?, ?, ?)
        `).run(
          upstreamResp.status,
          upstreamResp.ok ? 1 : 0,
          durMs,
          JSON.stringify({
            account_id: acc.id,
            account_name: acc.name,
            model: upstreamModel,
            device_id: deviceId.slice(0, 12),
            billing_type: billingType,
            vip_tier: vipTier,
            quota_source: quotaSource,
            tos_images: tosExpandedCount,
            attempt: i + 1,
          })
        );
      } catch (_) {}

      // 记录真实 Token 消耗与预估成本（用于中台单次解析成本与毛利率看板）
      if (upstreamResp.ok) {
        try {
          const parsedBody = JSON.parse(rawText);
          const usage = parsedBody?.usage || {};
          const pTok = Number(usage.prompt_tokens || 0);
          const cTok = Number(usage.completion_tokens || 0);
          const tTok = Number(usage.total_tokens || pTok + cTok);
          if (tTok > 0) {
            // 默认按豆包多模态主力模型单价估算（输入 ¥0.0008/1K，输出 ¥0.002/1K；lite/flash 按半价）
            const mLower = String(upstreamModel || "").toLowerCase();
            const inRate = mLower.includes("lite") || mLower.includes("flash") ? 0.0003 : 0.0008;
            const outRate = mLower.includes("lite") || mLower.includes("flash") ? 0.0006 : 0.002;
            const estCost = (pTok / 1000) * inRate + (cTok / 1000) * outRate;
            db.prepare(`
              INSERT INTO llm_token_usage (
                app_id, device_id, account_id, model_name, feature, billing_type,
                prompt_tokens, completion_tokens, total_tokens, estimated_cost_cny, duration_ms, success
              ) VALUES ('cooky', ?, ?, ?, 'recipe_parse', ?, ?, ?, ?, ?, ?, 1)
            `).run(deviceId.slice(0, 64), acc.id, String(upstreamModel || ""), billingType, pTok, cTok, tTok, estCost, durMs);
          }
        } catch (_) {}
      }

      if (upstreamResp.ok || !retryableStatuses.has(upstreamResp.status) || i === candidates.length - 1) {
        res.status(upstreamResp.status);
        res.setHeader("Content-Type", upstreamResp.headers.get("content-type") || "application/json; charset=utf-8");
        return res.send(rawText);
      }

      lastStatus = upstreamResp.status;
      lastContentType = upstreamResp.headers.get("content-type") || "application/json; charset=utf-8";
      lastRawText = rawText;
      console.warn(`[llm_proxy] account #${acc.id}(${acc.name}) returned ${upstreamResp.status}, failing over to next backup...`);
    } catch (err) {
      const durMs = Date.now() - startedAt;
      recordLlmAccountUsage(acc.id, { ok: false, errorMsg: String(err.message || err), billingType });
      try {
        db.prepare(`
          INSERT INTO monitor_perf_samples (app_id, source, target, status_code, success, duration_ms, meta_json)
          VALUES ('cooky', 'server', 'llm_proxy', 502, 0, ?, ?)
        `).run(
          durMs,
          JSON.stringify({
            account_id: acc.id,
            account_name: acc.name,
            billing_type: billingType,
            vip_tier: vipTier,
            quota_source: quotaSource,
            error: String(err.message || err).slice(0, 200),
            attempt: i + 1,
          })
        );
      } catch (_) {}
      console.error(`[llm_proxy] account #${acc.id}(${acc.name}) upstream error:`, err);
      lastStatus = 502;
      lastRawText = JSON.stringify({ error: `大模型代理请求失败：${err.message}` });
    }
  }

  res.status(lastStatus);
  res.setHeader("Content-Type", lastContentType);
  return res.send(lastRawText);
});

// ============================================================
// Admin LLM Account Management (super_admin only)
// ============================================================
app.get("/admin/api/llm-accounts", requireAdmin, requireRole("super_admin"), (_req, res) => {
  const rows = db
    .prepare("SELECT * FROM llm_accounts ORDER BY is_active DESC, is_enabled DESC, priority ASC, id ASC")
    .all();
  const accounts = rows.map(serializeLlmAccount);
  const active = accounts.find((a) => a.is_active && a.is_enabled) || null;
  const enabledBackups = accounts.filter((a) => !a.is_active && a.is_enabled).length;
  const todayTotal = accounts.reduce((sum, a) => sum + (a.today_requests || 0), 0);
  const todayFreeTotal = accounts.reduce((sum, a) => sum + (a.today_free_requests || 0), 0);
  const todayPaidTotal = accounts.reduce((sum, a) => sum + (a.today_paid_requests || 0), 0);
  const totalRequests = accounts.reduce((sum, a) => sum + (a.total_requests || 0), 0);
  const totalFreeRequests = accounts.reduce((sum, a) => sum + (a.total_free_requests || 0), 0);
  const totalPaidRequests = accounts.reduce((sum, a) => sum + (a.total_paid_requests || 0), 0);
  const totalErrors = accounts.reduce((sum, a) => sum + (a.total_errors || 0), 0);

  res.json({
    accounts,
    summary: {
      active_account_name: active ? active.name : "未设置（回退环境变量）",
      active_model_name: active ? active.model_name : "-",
      enabled_backups: enabledBackups,
      total_accounts: accounts.length,
      today_requests: todayTotal,
      today_free_requests: todayFreeTotal,
      today_paid_requests: todayPaidTotal,
      total_requests: totalRequests,
      total_free_requests: totalFreeRequests,
      total_paid_requests: totalPaidRequests,
      total_errors: totalErrors,
      env_fallback_present: Boolean(String(process.env.ARK_API_KEY || "").trim()),
    },
  });
});

app.post("/admin/api/llm-accounts", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, (req, res) => {
  const {
    name,
    provider = "volcengine",
    endpoint,
    model_name,
    api_key,
    priority = 100,
    daily_limit = 0,
    is_enabled = true,
    set_active = false,
    notes = "",
  } = req.body || {};

  const cleanName = String(name || "").trim();
  const cleanEndpoint = String(endpoint || "").trim();
  const cleanModel = String(model_name || "").trim();
  const cleanKey = String(api_key || "").trim();

  if (!cleanName || !cleanEndpoint || !cleanModel || !cleanKey) {
    return res.status(400).json({ error: "账号名称、Endpoint、模型名称、API Key 均为必填项" });
  }
  if (!/^https?:\/\//i.test(cleanEndpoint)) {
    return res.status(400).json({ error: "Endpoint 必须以 http:// 或 https:// 开头" });
  }

  const tx = db.transaction(() => {
    const shouldActivate = Boolean(set_active) && Boolean(is_enabled);
    if (shouldActivate) {
      db.prepare("UPDATE llm_accounts SET is_active = 0").run();
    }
    const info = db
      .prepare(`
        INSERT INTO llm_accounts (
          name, provider, endpoint, model_name, api_key,
          is_active, is_enabled, priority, daily_limit, notes, created_by
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      `)
      .run(
        cleanName,
        String(provider || "volcengine").trim(),
        cleanEndpoint,
        cleanModel,
        cleanKey,
        shouldActivate ? 1 : 0,
        is_enabled ? 1 : 0,
        parseInt(priority, 10) || 100,
        Math.max(0, parseInt(daily_limit, 10) || 0),
        String(notes || "").trim(),
        req.adminUser?.username || "admin"
      );
    return info.lastInsertRowid;
  });

  const newId = tx();
  const created = db.prepare("SELECT * FROM llm_accounts WHERE id = ?").get(newId);
  recordAuditLog(req, {
    action: "llm_account.create",
    targetType: "llm_account",
    targetName: cleanName,
    summary: `新增大模型账号「${cleanName}」(${provider} / ${cleanModel})${set_active ? " 并设为主用" : ""}`,
  });
  res.json({ ok: true, account: serializeLlmAccount(created) });
});

app.put("/admin/api/llm-accounts/:id", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, (req, res) => {
  const id = parseInt(req.params.id, 10);
  const existing = db.prepare("SELECT * FROM llm_accounts WHERE id = ?").get(id);
  if (!existing) return res.status(404).json({ error: "大模型账号不存在" });

  const {
    name,
    provider,
    endpoint,
    model_name,
    api_key,
    priority,
    daily_limit,
    is_enabled,
    notes,
  } = req.body || {};

  const cleanName = name !== undefined ? String(name).trim() : existing.name;
  const cleanProvider = provider !== undefined ? String(provider).trim() : existing.provider;
  const cleanEndpoint = endpoint !== undefined ? String(endpoint).trim() : existing.endpoint;
  const cleanModel = model_name !== undefined ? String(model_name).trim() : existing.model_name;
  const nextKey = api_key && String(api_key).trim() ? String(api_key).trim() : existing.api_key;
  const nextPriority = priority !== undefined ? (parseInt(priority, 10) || 100) : existing.priority;
  const nextDailyLimit = daily_limit !== undefined ? Math.max(0, parseInt(daily_limit, 10) || 0) : existing.daily_limit;
  const nextEnabled = is_enabled !== undefined ? (is_enabled ? 1 : 0) : existing.is_enabled;
  const nextNotes = notes !== undefined ? String(notes).trim() : existing.notes;

  if (!cleanName || !cleanEndpoint || !cleanModel) {
    return res.status(400).json({ error: "账号名称、Endpoint、模型名称不能为空" });
  }
  if (existing.is_active && !nextEnabled) {
    return res.status(400).json({ error: "当前线上主用账号不可直接停用，请先将其他账号设为主用" });
  }

  db.prepare(`
    UPDATE llm_accounts
    SET name = ?, provider = ?, endpoint = ?, model_name = ?, api_key = ?,
        priority = ?, daily_limit = ?, is_enabled = ?, notes = ?, updated_at = datetime('now')
    WHERE id = ?
  `).run(
    cleanName,
    cleanProvider,
    cleanEndpoint,
    cleanModel,
    nextKey,
    nextPriority,
    nextDailyLimit,
    nextEnabled,
    nextNotes,
    id
  );

  const updated = db.prepare("SELECT * FROM llm_accounts WHERE id = ?").get(id);
  const keyRotated = Boolean(api_key && String(api_key).trim());
  recordAuditLog(req, {
    action: "llm_account.update",
    targetType: "llm_account",
    targetName: cleanName,
    summary: `更新大模型账号「${cleanName}」(${cleanModel})${keyRotated ? "，已轮换 API Key" : ""}`,
  });
  res.json({ ok: true, account: serializeLlmAccount(updated) });
});

app.post("/admin/api/llm-accounts/:id/activate", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, (req, res) => {
  const id = parseInt(req.params.id, 10);
  const existing = db.prepare("SELECT * FROM llm_accounts WHERE id = ?").get(id);
  if (!existing) return res.status(404).json({ error: "大模型账号不存在" });
  if (!String(existing.api_key || "").trim()) {
    return res.status(400).json({ error: "该账号未配置 API Key，无法设为主用" });
  }

  const tx = db.transaction(() => {
    db.prepare("UPDATE llm_accounts SET is_active = 0").run();
    db.prepare("UPDATE llm_accounts SET is_active = 1, is_enabled = 1, updated_at = datetime('now') WHERE id = ?").run(id);
  });
  tx();

  const updated = db.prepare("SELECT * FROM llm_accounts WHERE id = ?").get(id);
  recordAuditLog(req, {
    action: "llm_account.activate",
    targetType: "llm_account",
    targetName: existing.name,
    summary: `切换线上主用大模型账号为「${existing.name}」(${existing.model_name})`,
  });
  res.json({ ok: true, account: serializeLlmAccount(updated) });
});

app.post("/admin/api/llm-accounts/:id/test", requireAdmin, requireRole("super_admin"), async (req, res) => {
  const id = parseInt(req.params.id, 10);
  const acc = db.prepare("SELECT * FROM llm_accounts WHERE id = ?").get(id);
  if (!acc) return res.status(404).json({ error: "大模型账号不存在" });
  if (!String(acc.api_key || "").trim()) {
    return res.status(400).json({ error: "该账号未配置 API Key" });
  }

  const startedAt = Date.now();
  try {
    const testBody = {
      model: acc.model_name,
      messages: [{ role: "user", content: "请仅回复 OK" }],
      max_tokens: 16,
      temperature: 0,
    };
    if (acc.provider === "volcengine") {
      testBody.thinking = { type: "disabled" };
    }
    const resp = await fetch(acc.endpoint, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${String(acc.api_key).trim()}`,
      },
      body: JSON.stringify(testBody),
    });
    const durMs = Date.now() - startedAt;
    const text = await resp.text();
    let replyPreview = "";
    if (resp.ok) {
      try {
        const parsed = JSON.parse(text);
        replyPreview = String(parsed?.choices?.[0]?.message?.content || "OK").trim().slice(0, 80);
      } catch (_) {
        replyPreview = text.slice(0, 80);
      }
      db.prepare(`
        UPDATE llm_accounts
        SET last_status = 'tested_ok', last_error = '', updated_at = datetime('now')
        WHERE id = ?
      `).run(id);
      return res.json({
        ok: true,
        status: resp.status,
        duration_ms: durMs,
        reply: replyPreview,
      });
    } else {
      const errSnippet = `HTTP ${resp.status}: ${text.slice(0, 260)}`;
      db.prepare(`
        UPDATE llm_accounts
        SET last_status = 'tested_fail', last_error = ?, updated_at = datetime('now')
        WHERE id = ?
      `).run(errSnippet, id);
      return res.json({
        ok: false,
        status: resp.status,
        duration_ms: durMs,
        error: errSnippet,
      });
    }
  } catch (err) {
    const durMs = Date.now() - startedAt;
    const errSnippet = String(err.message || err).slice(0, 260);
    db.prepare(`
      UPDATE llm_accounts
      SET last_status = 'tested_fail', last_error = ?, updated_at = datetime('now')
      WHERE id = ?
    `).run(errSnippet, id);
    return res.json({
      ok: false,
      status: 0,
      duration_ms: durMs,
      error: errSnippet,
    });
  }
});

app.delete("/admin/api/llm-accounts/:id", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, (req, res) => {
  const id = parseInt(req.params.id, 10);
  const existing = db.prepare("SELECT * FROM llm_accounts WHERE id = ?").get(id);
  if (!existing) return res.status(404).json({ error: "大模型账号不存在" });
  if (existing.is_active) {
    return res.status(400).json({ error: "无法删除当前线上主用账号，请先切换其他账号为主用" });
  }
  db.prepare("DELETE FROM llm_accounts WHERE id = ?").run(id);
  recordAuditLog(req, {
    action: "llm_account.delete",
    targetType: "llm_account",
    targetName: existing.name,
    summary: `删除大模型账号「${existing.name}」(${existing.model_name})`,
  });
  res.json({ ok: true });
});

// ============================================================
// CloudKit Public DB Supplementary Ingredient Image Sync
// ============================================================
app.get("/admin/api/cloudkit/status", requireAdmin, (_req, res) => {
  res.json(getCloudKitSyncStatus());
});

app.post("/admin/api/cloudkit/sync-ingredients", requireAdmin, requireRole("super_admin"), requireSuperAdminPassword, async (req, res) => {
  const forceAll = Boolean(req.body?.forceAll);
  const result = await syncIngredientsToCloudKit({ trigger: "manual", forceAll });
  recordAuditLog(req, {
    action: "cloudkit.sync_ingredients",
    targetType: "cloudkit_public",
    targetName: result.env || "development",
    summary: result.ok
      ? `手动同步补图至 CloudKit (${result.env})：上传 ${result.uploaded} 张，跳过 ${result.skipped} 张`
      : `CloudKit 同步未完成：${result.error || `失败 ${result.failed} 张`}`,
    after: result,
  });
  if (!result.configured && result.error) {
    return res.status(400).json(result);
  }
  res.json(result);
});

// ============================================================
// User Data Lightweight Backup & Cloud Restore (Folders + Recipe IDs + URLs)
// ============================================================
function resolveBackupUserKey(appleUserId, deviceId) {
  const apple = String(appleUserId || "").trim();
  if (apple) return `apple:${apple}`;
  const dev = String(deviceId || "").trim();
  if (dev) return `device:${dev}`;
  return "";
}

function parseSingleRecipeFromRawJson(rawJsonStr, preferredTitle = "") {
  if (!rawJsonStr || typeof rawJsonStr !== "string") return null;
  let parsed = null;
  try {
    parsed = JSON.parse(rawJsonStr);
  } catch {
    return null;
  }
  if (!parsed || typeof parsed !== "object") return null;

  let target = parsed;
  if (Array.isArray(parsed.dishes) && parsed.dishes.length > 0) {
    const cleanPref = String(preferredTitle || "").trim();
    target =
      (cleanPref && parsed.dishes.find((d) => String(d?.title || "").trim() === cleanPref)) ||
      parsed.dishes[0];
  }
  if (!target || typeof target !== "object") return null;
  if (!target.title && !target.steps && !target.ingredients) return null;

  const normalizeIng = (arr) =>
    Array.isArray(arr)
      ? arr
          .filter((x) => x && String(x.name || "").trim())
          .map((x) => ({
            name: String(x.name || "").trim(),
            english: String(x.english || "").trim(),
            amount: String(x.amount || "").trim(),
          }))
      : [];

  const mainList = normalizeIng(target.ingredients?.main || target.main_ingredients);
  const auxList = normalizeIng(target.ingredients?.auxiliary || target.auxiliary_ingredients);
  const seasonings = Array.isArray(target.seasonings)
    ? target.seasonings
        .filter((s) => s && String(s.name || "").trim())
        .map((s) => ({
          name: String(s.name || "").trim(),
          english: String(s.english || "").trim(),
          amount: String(s.amount || "").trim(),
          ratio: Number.isFinite(Number(s.ratio)) ? Number(s.ratio) : 0.5,
        }))
    : [];
  const steps = Array.isArray(target.steps)
    ? target.steps
        .filter((st) => st && String(st.text || "").trim())
        .map((st, idx) => ({
          number: String(st.number || String(idx + 1).padStart(2, "0")),
          text: String(st.text || "").trim(),
          stage: st.stage ? String(st.stage) : null,
        }))
    : [];
  const chefNotes = Array.isArray(target.chef_notes)
    ? target.chef_notes.map((n) => String(n || "").trim()).filter(Boolean)
    : [];

  return {
    title: String(target.title || preferredTitle || "").trim(),
    english_title: String(target.english_title || "").trim(),
    subtitle: String(target.subtitle || "").trim(),
    description: String(target.description || "").trim(),
    cooking_time: String(target.cooking_time || "20分钟").trim(),
    calories: String(target.calories || "450大卡").trim(),
    difficulty: String(target.difficulty || "Easy").trim(),
    main_ingredients: mainList,
    auxiliary_ingredients: auxList,
    seasonings,
    steps,
    chef_notes: chefNotes,
  };
}

function lookupRecipeDataForBackupItem(row) {
  const dishId = String(row.dish_id || "").trim();
  const taskId = String(row.task_id || "").trim();
  const recipeUrl = String(row.recipe_url || "").trim();
  const dishName = String(row.dish_name || "").trim();

  // 1. 精确匹配 llm_parse_logs.task_id
  if (taskId) {
    const byTask = db
      .prepare(
        "SELECT output_json FROM llm_parse_logs WHERE task_id = ? AND output_json != '' AND status != 'failed' ORDER BY id DESC LIMIT 1"
      )
      .get(taskId);
    const parsed = parseSingleRecipeFromRawJson(byTask?.output_json, dishName);
    if (parsed) return { matched: true, source: "llm_parse_logs(task_id)", recipe: parsed };
  }

  // 2. 用 dish_id 去掉 dish_ 前缀做 task_id 前缀匹配（兼容老版本未存完整 task_id 的菜谱）
  if (dishId.startsWith("dish_") && dishId.length >= 11) {
    const prefix = dishId.slice(5);
    const byPrefix = db
      .prepare(
        "SELECT output_json FROM llm_parse_logs WHERE task_id LIKE ? AND output_json != '' AND status != 'failed' ORDER BY id DESC LIMIT 1"
      )
      .get(`${prefix}%`);
    const parsed = parseSingleRecipeFromRawJson(byPrefix?.output_json, dishName);
    if (parsed) return { matched: true, source: "llm_parse_logs(dish_prefix)", recipe: parsed };
  }

  // 3. 通过原始链接匹配 recipe_url_cache 或 llm_parse_logs
  if (recipeUrl) {
    const byExactCache = db
      .prepare("SELECT recipe_json FROM recipe_url_cache WHERE source_url = ? AND recipe_json != '' ORDER BY id DESC LIMIT 1")
      .get(recipeUrl);
    const parsedExact = parseSingleRecipeFromRawJson(byExactCache?.recipe_json, dishName);
    if (parsedExact) return { matched: true, source: "recipe_url_cache(source_url)", recipe: parsedExact };

    const contentId = extractContentId("", recipeUrl);
    if (contentId) {
      const byCidCache = db
        .prepare("SELECT recipe_json FROM recipe_url_cache WHERE url_key LIKE ? AND recipe_json != '' ORDER BY id DESC LIMIT 1")
        .get(`%:${contentId}`);
      const parsedCid = parseSingleRecipeFromRawJson(byCidCache?.recipe_json, dishName);
      if (parsedCid) return { matched: true, source: "recipe_url_cache(content_id)", recipe: parsedCid };

      const byCidLog = db
        .prepare(
          "SELECT output_json FROM llm_parse_logs WHERE content_id = ? AND output_json != '' AND status != 'failed' ORDER BY id DESC LIMIT 1"
        )
        .get(contentId);
      const parsedCidLog = parseSingleRecipeFromRawJson(byCidLog?.output_json, dishName);
      if (parsedCidLog) return { matched: true, source: "llm_parse_logs(content_id)", recipe: parsedCidLog };
    }

    const byInputLog = db
      .prepare(
        "SELECT output_json FROM llm_parse_logs WHERE input = ? AND output_json != '' AND status != 'failed' ORDER BY id DESC LIMIT 1"
      )
      .get(recipeUrl);
    const parsedInput = parseSingleRecipeFromRawJson(byInputLog?.output_json, dishName);
    if (parsedInput) return { matched: true, source: "llm_parse_logs(input)", recipe: parsedInput };
  }

  return { matched: false, source: "", recipe: null };
}

// Client API: 轻量同步用户文件夹名 + 入库食谱 ID + 食谱链接到 ECS
app.post("/api/v1/user-backup/sync", (req, res) => {
  const body = req.body || {};
  const appleUserId = String(body.appleUserId || "").trim();
  const deviceId = String(body.deviceId || "").trim();
  const nickname = String(body.nickname || "").trim().slice(0, 80);
  const userKey = resolveBackupUserKey(appleUserId, deviceId);
  if (!userKey) {
    return res.status(400).json({ error: "missing appleUserId or deviceId" });
  }

  const folders = Array.isArray(body.folders) ? body.folders : [];
  const normalizedRows = [];
  const seenDishIds = new Set();

  for (const folder of folders.slice(0, 200)) {
    const folderId = String(folder?.folderId || "").trim().slice(0, 80);
    const folderName = String(folder?.folderName || "").trim().slice(0, 80) || "未命名文件夹";
    const folderIcon = String(folder?.folderIcon || "🍽️").trim().slice(0, 16) || "🍽️";
    const recipes = Array.isArray(folder?.recipes) ? folder.recipes : [];
    for (const r of recipes.slice(0, 500)) {
      const dishId = String(r?.dishId || "").trim().slice(0, 120);
      if (!dishId || dishId.startsWith("preset_") || seenDishIds.has(dishId)) continue;
      seenDishIds.add(dishId);
      normalizedRows.push({
        folderId,
        folderName,
        folderIcon,
        dishId,
        taskId: String(r?.taskId || "").trim().slice(0, 120),
        recipeUrl: String(r?.recipeUrl || "").trim().slice(0, 1000),
        dishName: String(r?.dishName || "").trim().slice(0, 120),
      });
    }
  }

  const folderNameSet = new Set(normalizedRows.map((x) => x.folderName));

  const tx = db.transaction(() => {
    db.prepare(`
      INSERT INTO user_backup_users (user_key, apple_user_id, device_id, nickname, folder_count, recipe_count, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, datetime('now'))
      ON CONFLICT(user_key) DO UPDATE SET
        apple_user_id = CASE WHEN excluded.apple_user_id != '' THEN excluded.apple_user_id ELSE user_backup_users.apple_user_id END,
        device_id = CASE WHEN excluded.device_id != '' THEN excluded.device_id ELSE user_backup_users.device_id END,
        nickname = CASE WHEN excluded.nickname != '' THEN excluded.nickname ELSE user_backup_users.nickname END,
        folder_count = excluded.folder_count,
        recipe_count = excluded.recipe_count,
        updated_at = datetime('now')
    `).run(userKey, appleUserId, deviceId, nickname, folderNameSet.size, normalizedRows.length);

    db.prepare("DELETE FROM user_recipe_backups WHERE user_key = ?").run(userKey);

    const ins = db.prepare(`
      INSERT INTO user_recipe_backups (user_key, folder_id, folder_name, folder_icon, dish_id, task_id, recipe_url, dish_name, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))
    `);
    for (const row of normalizedRows) {
      ins.run(userKey, row.folderId, row.folderName, row.folderIcon, row.dishId, row.taskId, row.recipeUrl, row.dishName);
    }
  });
  tx();

  res.json({
    ok: true,
    userKey,
    folderCount: folderNameSet.size,
    recipeCount: normalizedRows.length,
  });
});

// Client API: 拉取用户云端备份并根据食谱 ID/链接从 ECS 数据库查出结构化食谱数据（不含图片）
app.post("/api/v1/user-backup/restore", (req, res) => {
  const body = req.body || {};
  const appleUserId = String(body.appleUserId || "").trim();
  const deviceId = String(body.deviceId || "").trim();
  if (!appleUserId && !deviceId) {
    return res.status(400).json({ error: "missing appleUserId or deviceId" });
  }

  const candidateKeys = [];
  if (appleUserId) candidateKeys.push(`apple:${appleUserId}`);
  if (deviceId) candidateKeys.push(`device:${deviceId}`);

  // 合并查询（优先 Apple ID，补充同设备历史备份，按 dish_id 去重）
  const placeholders = candidateKeys.map(() => "?").join(",");
  const rows = db
    .prepare(
      `SELECT * FROM user_recipe_backups WHERE user_key IN (${placeholders}) ORDER BY updated_at DESC, id ASC`
    )
    .all(...candidateKeys);

  const deduped = [];
  const seen = new Set();
  for (const r of rows) {
    if (seen.has(r.dish_id)) continue;
    seen.add(r.dish_id);
    const lookup = lookupRecipeDataForBackupItem(r);
    if (lookup.matched && lookup.recipe) {
      deduped.push({
        folderId: r.folder_id || "",
        folderName: r.folder_name || "云端恢复",
        folderIcon: r.folder_icon || "🍽️",
        dishId: r.dish_id,
        taskId: r.task_id || "",
        recipeUrl: r.recipe_url || "",
        matchSource: lookup.source,
        recipe: lookup.recipe,
      });
    }
  }

  res.json({
    ok: true,
    totalBackedUp: rows.length,
    restorableCount: deduped.length,
    items: deduped,
  });
});

// Admin API: 用户数据备份总览与列表
app.get("/admin/api/user-backups", requireAdmin, (req, res) => {
  const q = String(req.query.q || "").trim();
  const stats = db
    .prepare(
      `SELECT
        COUNT(*) AS totalUsers,
        COALESCE(SUM(folder_count), 0) AS totalFolders,
        COALESCE(SUM(recipe_count), 0) AS totalRecipes
       FROM user_backup_users`
    )
    .get();

  let users = [];
  if (q) {
    const like = `%${q}%`;
    users = db
      .prepare(
        `SELECT DISTINCT u.*
         FROM user_backup_users u
         LEFT JOIN user_recipe_backups b ON b.user_key = u.user_key
         WHERE u.user_key LIKE ? OR u.apple_user_id LIKE ? OR u.device_id LIKE ? OR u.nickname LIKE ?
            OR b.folder_name LIKE ? OR b.dish_id LIKE ? OR b.task_id LIKE ? OR b.recipe_url LIKE ? OR b.dish_name LIKE ?
         ORDER BY u.updated_at DESC
         LIMIT 200`
      )
      .all(like, like, like, like, like, like, like, like, like);
  } else {
    users = db
      .prepare("SELECT * FROM user_backup_users ORDER BY updated_at DESC LIMIT 200")
      .all();
  }

  res.json({
    ok: true,
    stats: {
      totalUsers: Number(stats?.totalUsers || 0),
      totalFolders: Number(stats?.totalFolders || 0),
      totalRecipes: Number(stats?.totalRecipes || 0),
    },
    users,
  });
});

// Admin API: 查看单个用户的文件夹与食谱备份明细（含云端查库命中状态）
app.get("/admin/api/user-backups/:userKey", requireAdmin, (req, res) => {
  const userKey = decodeURIComponent(String(req.params.userKey || "")).trim();
  if (!userKey) return res.status(400).json({ error: "missing userKey" });

  const user = db.prepare("SELECT * FROM user_backup_users WHERE user_key = ?").get(userKey);
  if (!user) return res.status(404).json({ error: "未找到该用户备份记录" });

  const rows = db
    .prepare("SELECT * FROM user_recipe_backups WHERE user_key = ? ORDER BY folder_name ASC, updated_at DESC")
    .all(userKey);

  const folderMap = new Map();
  let matchedCount = 0;

  for (const r of rows) {
    const lookup = lookupRecipeDataForBackupItem(r);
    if (lookup.matched) matchedCount += 1;
    const fKey = r.folder_name || "未命名文件夹";
    if (!folderMap.has(fKey)) {
      folderMap.set(fKey, {
        folderId: r.folder_id || "",
        folderName: fKey,
        folderIcon: r.folder_icon || "🍽️",
        recipes: [],
      });
    }
    folderMap.get(fKey).recipes.push({
      dishId: r.dish_id,
      taskId: r.task_id || "",
      recipeUrl: r.recipe_url || "",
      dishName: lookup.recipe?.title || r.dish_name || "",
      matched: lookup.matched,
      matchSource: lookup.source,
      updatedAt: r.updated_at,
    });
  }

  res.json({
    ok: true,
    user,
    matchedCount,
    totalRecipes: rows.length,
    folders: Array.from(folderMap.values()),
  });
});

app.delete("/admin/api/user-backups/:userKey", requireAdmin, requireRole("super_admin", "operator"), (req, res) => {
  const userKey = decodeURIComponent(String(req.params.userKey || "")).trim();
  if (!userKey) return res.status(400).json({ error: "missing userKey" });
  const tx = db.transaction(() => {
    db.prepare("DELETE FROM user_recipe_backups WHERE user_key = ?").run(userKey);
    db.prepare("DELETE FROM user_backup_users WHERE user_key = ?").run(userKey);
  });
  tx();
  recordAuditLog(req, {
    action: "user_backup.delete",
    targetType: "user_backup",
    targetName: userKey,
    summary: `删除用户备份索引「${userKey}」`,
  });
  res.json({ ok: true });
});

app.listen(PORT, "0.0.0.0", () => {
  console.log(`🍳 Cooky Admin & Config Server running at http://localhost:${PORT}`);
  console.log(`   Storage driver: ${getStorageMode()} | DB: ${dbPath}`);
  startSyncWorker();
  startRetentionJob();
  startMonitorJob();
  startCloudKitDailySyncJob();
});

