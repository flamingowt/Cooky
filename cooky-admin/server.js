require("dotenv").config();

const express = require("express");
const cors = require("cors");
const multer = require("multer");
const crypto = require("crypto");
const path = require("path");

const { db, dbPath, getSetting, bumpIngredientsVersion } = require("./db");
const { UPLOAD_DIR, getStorageMode, saveIngredientImage } = require("./storage");
const { pullOnce, startSyncWorker, getSyncStatus } = require("./sync");

const PORT = parseInt(process.env.PORT || "8787", 10);
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD || "cooky123";
const SYNC_SECRET = (process.env.SYNC_SECRET || ADMIN_PASSWORD).trim();

const app = express();
app.use(cors());
app.use(express.json({ limit: "2mb" }));

// Serve uploaded ingredient images and admin static UI
app.use("/uploads/ingredients", express.static(UPLOAD_DIR));
app.use(express.static(path.join(__dirname, "public")));

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 5 * 1024 * 1024 },
});

// Simple token store for admin web UI
const adminTokens = new Set();

function requireAdmin(req, res, next) {
  const auth = req.headers.authorization || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (!token || !adminTokens.has(token)) {
    return res.status(401).json({ error: "Unauthorized" });
  }
  next();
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

function upsertMissingIngredient(rawName, dishTitle = "", category = "auxiliary") {
  const clean = (rawName || "").trim();
  if (!clean) return;
  const existing = db.prepare("SELECT * FROM missing_ingredients WHERE raw_name = ?").get(clean);
  if (existing) {
    db.prepare(`
      UPDATE missing_ingredients
      SET report_count = report_count + 1,
          sample_dish_title = CASE WHEN sample_dish_title = '' THEN ? ELSE sample_dish_title END,
          last_reported_at = datetime('now')
      WHERE id = ?
    `).run(dishTitle || "", existing.id);
  } else {
    db.prepare(`
      INSERT INTO missing_ingredients (raw_name, sample_dish_title, suggested_category, report_count, status)
      VALUES (?, ?, ?, 1, 'pending')
    `).run(clean, dishTitle || "", category || "auxiliary");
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
app.get("/api/v1/config", (_req, res) => {
  const cfg = db.prepare("SELECT * FROM app_configs WHERE is_active = 1 ORDER BY id DESC LIMIT 1").get();
  const ingredientsVersion = parseInt(getSetting("ingredients_version", "1"), 10) || 1;
  if (!cfg) {
    return res.status(404).json({ error: "No active config" });
  }
  let rules = {};
  try {
    rules = JSON.parse(cfg.link_parsing_rules || "{}");
  } catch (_) {}

  res.json({
    promptVersion: cfg.version,
    promptTemplate: cfg.prompt_template,
    llmEndpoint: cfg.llm_endpoint,
    llmModelName: cfg.llm_model_name,
    llmApiKey: cfg.llm_api_key || "",
    enablePureFoodInference: Boolean(cfg.enable_pure_food_inference),
    maxSamplingFrames: cfg.max_sampling_frames,
    linkParsingRules: rules,
    ingredientsVersion,
    updatedAt: cfg.updated_at,
  });
});

// Fetch remote ingredient & alias hot-update manifest
app.get("/api/v1/ingredients/manifest", (req, res) => {
  const sinceVersion = parseInt(req.query.sinceVersion || "0", 10) || 0;
  const currentVersion = parseInt(getSetting("ingredients_version", "1"), 10) || 1;

  if (sinceVersion >= currentVersion) {
    return res.json({
      version: currentVersion,
      upToDate: true,
      aliases: {},
      ingredients: [],
    });
  }

  // Return all custom/overridden ingredients (or builtin ones with custom image_url) + all non-builtin aliases
  const remoteIngredients = db
    .prepare(
      `SELECT name, english_name, category, icon_name, image_url
       FROM ingredients
       WHERE is_builtin = 0 OR image_url != ''
       ORDER BY id ASC`
    )
    .all()
    .map((row) => ({
      name: row.name,
      englishName: row.english_name || row.name,
      category: row.category || "auxiliary",
      iconName: row.icon_name || "",
      imageUrl: resolveImageUrl(req, row.image_url),
    }));

  const aliasRows = db
    .prepare("SELECT alias, target_name FROM ingredient_aliases WHERE is_builtin = 0 ORDER BY id ASC")
    .all();
  const aliases = {};
  for (const r of aliasRows) {
    aliases[r.alias] = r.target_name;
  }

  res.json({
    version: currentVersion,
    upToDate: false,
    aliases,
    ingredients: remoteIngredients,
  });
});

// Batch analytics event ingestion
app.post("/api/v1/analytics/events", (req, res) => {
  const events = Array.isArray(req.body?.events) ? req.body.events : [];
  if (events.length === 0) {
    return res.json({ accepted: 0 });
  }

  const insertStmt = db.prepare(`
    INSERT INTO analytics_events (
      event_name, device_id, user_id, app_version, os_version,
      prompt_version, session_id, properties_json, client_ts
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);

  const tx = db.transaction((list) => {
    let count = 0;
    for (const ev of list.slice(0, 200)) {
      if (!ev || !ev.eventName) continue;
      const props = ev.properties && typeof ev.properties === "object" ? ev.properties : {};
      insertStmt.run(
        String(ev.eventName),
        String(ev.deviceId || ""),
        String(ev.userId || ""),
        String(ev.appVersion || ""),
        String(ev.osVersion || ""),
        String(ev.promptVersion || ""),
        String(ev.sessionId || ""),
        JSON.stringify(props),
        String(ev.timestamp || "")
      );
      if (ev.eventName === "ingredient_unmatched" && props.raw_name) {
        upsertMissingIngredient(
          String(props.raw_name),
          String(props.dish_title || ""),
          String(props.category || "auxiliary")
        );
      }
      count++;
    }
    return count;
  });

  const accepted = tx(events);
  res.json({ accepted });
});

// Direct endpoint to report missing ingredients
app.post("/api/v1/ingredients/missing", (req, res) => {
  const items = Array.isArray(req.body?.items) ? req.body.items : [];
  const tx = db.transaction(() => {
    for (const item of items.slice(0, 50)) {
      upsertMissingIngredient(item?.rawName, item?.dishTitle, item?.category);
    }
  });
  tx();
  res.json({ ok: true, count: items.length });
});

// ============================================================
// 2. Admin Auth
// ============================================================
app.post("/admin/api/login", (req, res) => {
  const password = String(req.body?.password || "");
  if (password !== ADMIN_PASSWORD) {
    return res.status(401).json({ error: "密码错误" });
  }
  const token = crypto.randomBytes(24).toString("hex");
  adminTokens.add(token);
  res.json({ token });
});

app.post("/admin/api/logout", requireAdmin, (req, res) => {
  const auth = req.headers.authorization || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  adminTokens.delete(token);
  res.json({ ok: true });
});

// ============================================================
// 3. Admin Analytics Overview & Events
// ============================================================
app.get("/admin/api/analytics/overview", requireAdmin, (req, res) => {
  const days = Math.min(90, Math.max(1, parseInt(req.query.days || "7", 10) || 7));
  const sinceExpr = `-${days} days`;

  const totalEvents = db
    .prepare("SELECT COUNT(*) AS c FROM analytics_events WHERE created_at >= datetime('now', ?)")
    .get(sinceExpr).c;

  const activeDevices = db
    .prepare(
      "SELECT COUNT(DISTINCT device_id) AS c FROM analytics_events WHERE device_id != '' AND created_at >= datetime('now', ?)"
    )
    .get(sinceExpr).c;

  const parseRows = db
    .prepare(
      "SELECT properties_json FROM analytics_events WHERE event_name = 'parse_result' AND created_at >= datetime('now', ?)"
    )
    .all(sinceExpr);

  let parseTotal = 0;
  let parseSuccess = 0;
  let durationSum = 0;
  let durationCount = 0;
  for (const r of parseRows) {
    parseTotal++;
    try {
      const p = JSON.parse(r.properties_json || "{}");
      if (p.status === "success") parseSuccess++;
      if (typeof p.duration_ms === "number" && p.duration_ms > 0) {
        durationSum += p.duration_ms;
        durationCount++;
      }
    } catch (_) {}
  }

  const importRows = db
    .prepare(
      "SELECT properties_json FROM analytics_events WHERE event_name = 'import_click' AND created_at >= datetime('now', ?)"
    )
    .all(sinceExpr);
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
              COUNT(DISTINCT NULLIF(device_id, '')) AS devices
       FROM analytics_events
       WHERE created_at >= datetime('now', ?)
       GROUP BY day
       ORDER BY day ASC`
    )
    .all(sinceExpr);

  const eventBreakdown = db
    .prepare(
      `SELECT event_name, COUNT(*) AS count
       FROM analytics_events
       WHERE created_at >= datetime('now', ?)
       GROUP BY event_name
       ORDER BY count DESC`
    )
    .all(sinceExpr);

  const pendingMissingCount = db
    .prepare("SELECT COUNT(*) AS c FROM missing_ingredients WHERE status = 'pending'")
    .get().c;

  res.json({
    days,
    totalEvents,
    activeDevices,
    parseTotal,
    parseSuccess,
    parseSuccessRate: parseTotal > 0 ? Math.round((parseSuccess / parseTotal) * 1000) / 10 : 0,
    avgParseMs: durationCount > 0 ? Math.round(durationSum / durationCount) : 0,
    pendingMissingCount,
    importSources,
    dailyTrend,
    eventBreakdown,
    ingredientsVersion: parseInt(getSetting("ingredients_version", "1"), 10) || 1,
    storageMode: getStorageMode(),
    dbPath,
  });
});

app.get("/admin/api/analytics/events", requireAdmin, (req, res) => {
  const limit = Math.min(200, Math.max(1, parseInt(req.query.limit || "50", 10) || 50));
  const eventName = (req.query.eventName || "").trim();
  const rows = eventName
    ? db
        .prepare("SELECT * FROM analytics_events WHERE event_name = ? ORDER BY id DESC LIMIT ?")
        .all(eventName, limit)
    : db.prepare("SELECT * FROM analytics_events ORDER BY id DESC LIMIT ?").all(limit);
  res.json({ events: rows });
});

// ============================================================
// 4. Admin Config & Prompt Management
// ============================================================
app.get("/admin/api/configs", requireAdmin, (_req, res) => {
  const configs = db.prepare("SELECT * FROM app_configs ORDER BY id DESC").all();
  res.json({ configs });
});

app.post("/admin/api/configs", requireAdmin, (req, res) => {
  const {
    version,
    llm_endpoint,
    llm_model_name,
    llm_api_key = "",
    prompt_template,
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
        prompt_template, link_parsing_rules,
        enable_pure_food_inference, max_sampling_frames,
        is_active, note
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `)
      .run(
        String(version).trim(),
        String(llm_endpoint || "https://ark.cn-beijing.volces.com/api/v3/chat/completions").trim(),
        String(llm_model_name || "doubao-seed-2-1-lite-260915").trim(),
        String(llm_api_key || "").trim(),
        String(prompt_template),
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

app.post("/admin/api/configs/:id/activate", requireAdmin, (req, res) => {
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

  const items = rows.map((r) => ({
    ...r,
    resolved_image_url: resolveImageUrl(req, r.image_url),
    aliases: aliasesByTarget[r.name] || [],
  }));

  res.json({
    ingredientsVersion: parseInt(getSetting("ingredients_version", "1"), 10) || 1,
    total: items.length,
    ingredients: items,
  });
});

app.post("/admin/api/ingredients", requireAdmin, upload.single("image"), async (req, res) => {
  try {
    const name = String(req.body?.name || "").trim();
    const englishName = String(req.body?.english_name || name).trim();
    const category = String(req.body?.category || "auxiliary").trim();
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
      db.prepare(`
        UPDATE ingredients
        SET english_name = ?, category = ?, icon_name = ?,
            image_url = CASE WHEN ? != '' THEN ? ELSE image_url END,
            updated_at = datetime('now')
        WHERE id = ?
      `).run(englishName, category, iconName || existing.icon_name, imageUrl, imageUrl, existing.id);
      id = existing.id;
    } else {
      const info = db
        .prepare(`
        INSERT INTO ingredients (name, english_name, category, icon_name, image_url, is_builtin)
        VALUES (?, ?, ?, ?, ?, 0)
      `)
        .run(name, englishName, category, iconName, imageUrl);
      id = info.lastInsertRowid;
    }

    if (aliasesRaw) {
      const list = aliasesRaw.split(/[,，、\n]/).map((s) => s.trim()).filter(Boolean);
      const ins = db.prepare("INSERT OR REPLACE INTO ingredient_aliases (alias, target_name, is_builtin) VALUES (?, ?, 0)");
      for (const a of list) {
        if (a !== name) ins.run(a, name);
      }
    }

    const version = bumpIngredientsVersion();
    res.json({ ok: true, id, imageUrl: resolveImageUrl(req, imageUrl), ingredientsVersion: version });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.delete("/admin/api/ingredients/:id", requireAdmin, (req, res) => {
  const id = parseInt(req.params.id, 10);
  const row = db.prepare("SELECT * FROM ingredients WHERE id = ?").get(id);
  if (!row) return res.status(404).json({ error: "Not found" });
  if (row.is_builtin) return res.status(400).json({ error: "内置基础食材不可删除" });

  db.transaction(() => {
    db.prepare("DELETE FROM ingredient_aliases WHERE target_name = ? AND is_builtin = 0").run(row.name);
    db.prepare("DELETE FROM ingredients WHERE id = ?").run(id);
  })();
  const version = bumpIngredientsVersion();
  res.json({ ok: true, ingredientsVersion: version });
});

app.post("/admin/api/aliases", requireAdmin, (req, res) => {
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
    "INSERT INTO ingredient_aliases (alias, target_name, is_builtin) VALUES (?, ?, 0) ON CONFLICT(alias) DO UPDATE SET target_name = excluded.target_name, is_builtin = 0"
  ).run(alias, targetName);
  const version = bumpIngredientsVersion();
  res.json({ ok: true, ingredientsVersion: version });
});

app.delete("/admin/api/aliases/:id", requireAdmin, (req, res) => {
  const id = parseInt(req.params.id, 10);
  db.prepare("DELETE FROM ingredient_aliases WHERE id = ?").run(id);
  const version = bumpIngredientsVersion();
  res.json({ ok: true, ingredientsVersion: version });
});

// ============================================================
// 6. Admin Missing Ingredients Inbox
// ============================================================
app.get("/admin/api/missing-ingredients", requireAdmin, (req, res) => {
  const status = (req.query.status || "pending").trim();
  const rows =
    status === "all"
      ? db.prepare("SELECT * FROM missing_ingredients ORDER BY report_count DESC, id DESC").all()
      : db
          .prepare("SELECT * FROM missing_ingredients WHERE status = ? ORDER BY report_count DESC, id DESC")
          .all(status);
  res.json({ items: rows });
});

app.post("/admin/api/missing-ingredients/:id/resolve-alias", requireAdmin, (req, res) => {
  const id = parseInt(req.params.id, 10);
  const targetName = String(req.body?.target_name || "").trim();
  const row = db.prepare("SELECT * FROM missing_ingredients WHERE id = ?").get(id);
  if (!row) return res.status(404).json({ error: "Not found" });
  if (!targetName) return res.status(400).json({ error: "请指定目标主名" });

  db.transaction(() => {
    db.prepare(
      "INSERT INTO ingredient_aliases (alias, target_name, is_builtin) VALUES (?, ?, 0) ON CONFLICT(alias) DO UPDATE SET target_name = excluded.target_name, is_builtin = 0"
    ).run(row.raw_name, targetName);
    db.prepare("UPDATE missing_ingredients SET status = 'resolved_alias', resolved_to = ? WHERE id = ?").run(
      targetName,
      id
    );
  })();
  const version = bumpIngredientsVersion();
  res.json({ ok: true, ingredientsVersion: version });
});

app.post("/admin/api/missing-ingredients/:id/resolve-new", requireAdmin, upload.single("image"), async (req, res) => {
  try {
    const id = parseInt(req.params.id, 10);
    const row = db.prepare("SELECT * FROM missing_ingredients WHERE id = ?").get(id);
    if (!row) return res.status(404).json({ error: "Not found" });

    const name = String(req.body?.name || row.raw_name).trim();
    const category = String(req.body?.category || row.suggested_category || "auxiliary").trim();
    const iconName = String(req.body?.icon_name || `ing_remote_${crypto.randomBytes(3).toString("hex")}`).trim();

    let imageUrl = "";
    if (req.file) {
      const saved = await saveIngredientImage(req.file.buffer, req.file.originalname, iconName, getBaseUrl(req));
      imageUrl = saved.url;
    }

    db.transaction(() => {
      db.prepare(`
        INSERT INTO ingredients (name, english_name, category, icon_name, image_url, is_builtin)
        VALUES (?, ?, ?, ?, ?, 0)
        ON CONFLICT(name) DO UPDATE SET
          category = excluded.category,
          icon_name = CASE WHEN excluded.icon_name != '' THEN excluded.icon_name ELSE ingredients.icon_name END,
          image_url = CASE WHEN excluded.image_url != '' THEN excluded.image_url ELSE ingredients.image_url END,
          updated_at = datetime('now')
      `).run(name, name, category, iconName, imageUrl);

      if (row.raw_name !== name) {
        db.prepare(
          "INSERT OR REPLACE INTO ingredient_aliases (alias, target_name, is_builtin) VALUES (?, ?, 0)"
        ).run(row.raw_name, name);
      }

      db.prepare("UPDATE missing_ingredients SET status = 'resolved_new', resolved_to = ? WHERE id = ?").run(name, id);
    })();

    const version = bumpIngredientsVersion();
    res.json({ ok: true, imageUrl: resolveImageUrl(req, imageUrl), ingredientsVersion: version });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.post("/admin/api/missing-ingredients/:id/ignore", requireAdmin, (req, res) => {
  const id = parseInt(req.params.id, 10);
  db.prepare("UPDATE missing_ingredients SET status = 'ignored' WHERE id = ?").run(id);
  res.json({ ok: true });
});

// ============================================================
// 7. Cloud <-> NAS Sync Endpoints
// ============================================================
app.get("/admin/api/sync/status", requireAdmin, (_req, res) => {
  res.json(getSyncStatus());
});

app.post("/admin/api/sync/now", requireAdmin, async (_req, res) => {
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

app.listen(PORT, "0.0.0.0", () => {
  console.log(`🍳 Cooky Admin & Config Server running at http://localhost:${PORT}`);
  console.log(`   Storage driver: ${getStorageMode()} | DB: ${dbPath}`);
  startSyncWorker();
  startRetentionJob();
});

