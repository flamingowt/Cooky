const fs = require("fs");
const path = require("path");
const { db, getSetting, setSetting } = require("./db");
const { UPLOAD_DIR } = require("./storage");

let isSyncing = false;
let lastSyncError = "";

function getSyncConfig() {
  return {
    syncSourceUrl: (process.env.SYNC_SOURCE_URL || "").trim().replace(/\/+$/, ""),
    syncSecret: (process.env.SYNC_SECRET || process.env.ADMIN_PASSWORD || "cooky123").trim(),
    syncIntervalSec: Math.max(30, parseInt(process.env.SYNC_INTERVAL_SEC || "300", 10) || 300),
  };
}

async function downloadImageIfNeeded(imageUrl) {
  if (!imageUrl || !imageUrl.includes("/uploads/ingredients/")) return;
  const filename = path.basename(imageUrl.split("?")[0]);
  if (!filename) return;
  const dest = path.join(UPLOAD_DIR, filename);
  if (fs.existsSync(dest)) return;

  try {
    const res = await fetch(imageUrl);
    if (!res.ok) return;
    const buf = Buffer.from(await res.arrayBuffer());
    if (buf.length > 0) {
      fs.writeFileSync(dest, buf);
    }
  } catch (_) {}
}

async function pullOnce() {
  const { syncSourceUrl, syncSecret } = getSyncConfig();
  if (!syncSourceUrl) {
    return { skipped: true, reason: "SYNC_SOURCE_URL not set" };
  }
  if (isSyncing) {
    return { skipped: true, reason: "Sync already in progress" };
  }

  isSyncing = true;
  lastSyncError = "";
  let pulledEvents = 0;

  try {
    const headers = { "x-sync-secret": syncSecret };

    // 1. Incremental analytics_events pull
    let afterId = parseInt(getSetting("sync_last_event_id", "0"), 10) || 0;
    const insertEvent = db.prepare(`
      INSERT OR IGNORE INTO analytics_events (
        remote_event_id, event_name, device_id, user_id, app_version, os_version,
        prompt_version, session_id, properties_json, client_ts, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `);

    while (true) {
      const res = await fetch(`${syncSourceUrl}/admin/api/sync/events?afterId=${afterId}&limit=1000`, { headers });
      if (!res.ok) throw new Error(`Sync events HTTP ${res.status}`);
      const data = await res.json();
      const rows = Array.isArray(data.events) ? data.events : [];
      if (rows.length === 0) break;

      const tx = db.transaction((list) => {
        for (const r of list) {
          insertEvent.run(
            r.id,
            r.event_name,
            r.device_id || "",
            r.user_id || "",
            r.app_version || "",
            r.os_version || "",
            r.prompt_version || "",
            r.session_id || "",
            r.properties_json || "{}",
            r.client_ts || "",
            r.created_at || new Date().toISOString()
          );
          if (r.id > afterId) afterId = r.id;
        }
      });
      tx(rows);
      pulledEvents += rows.length;
      setSetting("sync_last_event_id", String(afterId));

      if (rows.length < 1000) break;
    }

    // 2. Mirror configs, ingredients, aliases & missing_ingredients snapshot
    const bundleRes = await fetch(`${syncSourceUrl}/admin/api/sync/bundle`, { headers });
    if (!bundleRes.ok) throw new Error(`Sync bundle HTTP ${bundleRes.status}`);
    const bundle = await bundleRes.json();

    const syncTx = db.transaction(() => {
      if (Array.isArray(bundle.configs) && bundle.configs.length > 0) {
        db.prepare("DELETE FROM app_configs").run();
        const insCfg = db.prepare(`
          INSERT INTO app_configs (
            id, version, llm_endpoint, llm_model_name, llm_api_key,
            prompt_template, link_parsing_rules,
            enable_pure_food_inference, max_sampling_frames,
            is_active, note, created_at, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        `);
        for (const c of bundle.configs) {
          insCfg.run(
            c.id, c.version, c.llm_endpoint, c.llm_model_name, c.llm_api_key || "",
            c.prompt_template, c.link_parsing_rules || "{}",
            c.enable_pure_food_inference ? 1 : 0, c.max_sampling_frames || 36,
            c.is_active ? 1 : 0, c.note || "", c.created_at, c.updated_at
          );
        }
      }

      if (Array.isArray(bundle.ingredients)) {
        const insIng = db.prepare(`
          INSERT INTO ingredients (name, english_name, category, icon_name, image_url, is_builtin, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(name) DO UPDATE SET
            english_name = excluded.english_name,
            category = excluded.category,
            icon_name = excluded.icon_name,
            image_url = excluded.image_url,
            is_builtin = excluded.is_builtin,
            updated_at = excluded.updated_at
        `);
        for (const i of bundle.ingredients) {
          insIng.run(
            i.name, i.english_name || i.name, i.category || "auxiliary",
            i.icon_name || "", i.image_url || "", i.is_builtin ? 1 : 0,
            i.created_at, i.updated_at
          );
        }
      }

      if (Array.isArray(bundle.aliases)) {
        const insAl = db.prepare(`
          INSERT INTO ingredient_aliases (alias, target_name, is_builtin, created_at)
          VALUES (?, ?, ?, ?)
          ON CONFLICT(alias) DO UPDATE SET
            target_name = excluded.target_name,
            is_builtin = excluded.is_builtin
        `);
        for (const a of bundle.aliases) {
          insAl.run(a.alias, a.target_name, a.is_builtin ? 1 : 0, a.created_at);
        }
      }

      if (Array.isArray(bundle.missingIngredients)) {
        const insMiss = db.prepare(`
          INSERT INTO missing_ingredients (raw_name, sample_dish_title, suggested_category, report_count, status, resolved_to, last_reported_at, created_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(raw_name) DO UPDATE SET
            report_count = MAX(missing_ingredients.report_count, excluded.report_count),
            status = excluded.status,
            resolved_to = excluded.resolved_to,
            last_reported_at = excluded.last_reported_at
        `);
        for (const m of bundle.missingIngredients) {
          insMiss.run(
            m.raw_name, m.sample_dish_title || "", m.suggested_category || "auxiliary",
            m.report_count || 1, m.status || "pending", m.resolved_to || "",
            m.last_reported_at, m.created_at
          );
        }
      }

      if (bundle.ingredientsVersion) {
        setSetting("ingredients_version", String(bundle.ingredientsVersion));
      }
    });
    syncTx();

    // Download new uploaded images locally to NAS
    for (const i of bundle.ingredients || []) {
      if (i.resolved_image_url) {
        await downloadImageIfNeeded(i.resolved_image_url);
      }
    }

    setSetting("sync_last_at", new Date().toISOString());
    return { ok: true, pulledEvents, lastSyncedEventId: afterId };
  } catch (err) {
    lastSyncError = err.message || String(err);
    return { ok: false, error: lastSyncError };
  } finally {
    isSyncing = false;
  }
}

function startSyncWorker() {
  const { syncSourceUrl, syncIntervalSec } = getSyncConfig();
  if (!syncSourceUrl) return;
  console.log(`🏠 [NAS Sync] Enabled -> pulling from ${syncSourceUrl} every ${syncIntervalSec}s`);
  setTimeout(() => pullOnce(), 3000);
  setInterval(() => pullOnce(), syncIntervalSec * 1000);
}

function getSyncStatus() {
  const { syncSourceUrl, syncIntervalSec } = getSyncConfig();
  return {
    mode: syncSourceUrl ? "nas_archive" : "cloud_primary",
    syncSourceUrl,
    syncIntervalSec,
    isSyncing,
    lastSyncAt: getSetting("sync_last_at", ""),
    lastSyncedEventId: parseInt(getSetting("sync_last_event_id", "0"), 10) || 0,
    lastSyncError,
    retentionDays: parseInt(process.env.CLOUD_RETENTION_DAYS || "0", 10) || 0,
  };
}

module.exports = {
  pullOnce,
  startSyncWorker,
  getSyncStatus,
};

