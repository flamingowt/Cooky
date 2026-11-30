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

    // 3. Pull recipe cache, LLM parse logs & archive media to NAS disk
    let archivedMediaCount = 0;
    try {
      const archRes = await fetch(`${syncSourceUrl}/admin/api/sync/archive-tasks?limit=30`, { headers });
      if (archRes.ok) {
        const archData = await archRes.json();
        const nasRoot = path.join(path.dirname(UPLOAD_DIR), "nas_archive");
        if (!fs.existsSync(nasRoot)) fs.mkdirSync(nasRoot, { recursive: true });

        // Mirror recipe_url_cache
        if (Array.isArray(archData.caches) && archData.caches.length > 0) {
          const upsertCache = db.prepare(`
            INSERT INTO recipe_url_cache (
              url_key, platform, source_url, dish_name, prompt_version,
              recipe_json, context_text, hit_count, is_manual_edited,
              media_archived, nas_archive_path, last_hit_at, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(url_key) DO UPDATE SET
              source_url = excluded.source_url,
              dish_name = excluded.dish_name,
              prompt_version = excluded.prompt_version,
              recipe_json = excluded.recipe_json,
              context_text = excluded.context_text,
              hit_count = excluded.hit_count,
              is_manual_edited = excluded.is_manual_edited,
              last_hit_at = excluded.last_hit_at,
              updated_at = excluded.updated_at
          `);
          db.transaction((rows) => {
            for (const c of rows) {
              upsertCache.run(
                c.url_key, c.platform || "", c.source_url || "", c.dish_name || "",
                c.prompt_version || "", c.recipe_json || "{}", c.context_text || "",
                c.hit_count || 0, c.is_manual_edited ? 1 : 0, c.media_archived ? 1 : 0,
                c.nas_archive_path || "", c.last_hit_at || null, c.created_at, c.updated_at
              );
            }
          })(archData.caches);
        }

        // Pull incremental llm_parse_logs
        let lastLogId = parseInt(getSetting("sync_last_llm_log_id", "0"), 10) || 0;
        if (Array.isArray(archData.logs) && archData.logs.length > 0) {
          const insLog = db.prepare(`
            INSERT INTO llm_parse_logs (
              app_id, device_id, url_key, kind, prompt_version, model_name,
              cache_hit, input_context_text, input_ocr_text, output_json,
              status, error_message, duration_ms, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          `);
          db.transaction((rows) => {
            for (const l of rows) {
              if (l.id <= lastLogId) continue;
              insLog.run(
                l.app_id || "cooky", l.device_id || "", l.url_key || "", l.kind || "",
                l.prompt_version || "", l.model_name || "", l.cache_hit ? 1 : 0,
                l.input_context_text || "", l.input_ocr_text || "", l.output_json || "",
                l.status || "completed", l.error_message || "", l.duration_ms || 0, l.created_at
              );
              if (l.id > lastLogId) lastLogId = l.id;
            }
          })(archData.logs);
          setSetting("sync_last_llm_log_id", String(lastLogId));
        }

        // Download pending media archive tasks to NAS local disk and ACK ECS for cleanup
        for (const task of archData.tasks || []) {
          const safeKey = String(task.url_key || `task_${task.id}`).replace(/[^a-zA-Z0-9_-]/g, "_").slice(0, 80);
          const targetDir = path.join(nasRoot, safeKey);
          if (!fs.existsSync(targetDir)) fs.mkdirSync(targetDir, { recursive: true });

          let savedAny = false;
          // 1) Download temp compressed images uploaded by mobile app to ECS
          if (task.temp_bundle_path) {
            const files = String(task.temp_bundle_path).split(",").map((s) => s.trim()).filter(Boolean);
            for (const fname of files) {
              try {
                const r = await fetch(`${syncSourceUrl}/admin/api/sync/temp-media/${encodeURIComponent(path.basename(fname))}`, { headers });
                if (r.ok) {
                  const buf = Buffer.from(await r.arrayBuffer());
                  if (buf.length > 0) {
                    fs.writeFileSync(path.join(targetDir, path.basename(fname)), buf);
                    savedAny = true;
                  }
                }
              } catch (_) {}
            }
          }
          // 2) Also try downloading fresh original media URLs using NAS broadband
          let mediaUrls = [];
          try { mediaUrls = JSON.parse(task.media_urls_json || "[]"); } catch (_) {}
          for (let idx = 0; idx < Math.min(mediaUrls.length, 12); idx++) {
            const u = mediaUrls[idx];
            if (!u || !/^https?:\/\//i.test(u)) continue;
            try {
              const r = await fetch(u, { headers: { "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X)" } });
              if (r.ok) {
                const buf = Buffer.from(await r.arrayBuffer());
                const ct = (r.headers.get("content-type") || "").toLowerCase();
                const ext = ct.includes("video") ? "mp4" : ct.includes("png") ? "png" : ct.includes("webp") ? "webp" : "jpg";
                if (buf.length > 1000) {
                  fs.writeFileSync(path.join(targetDir, `orig_${String(idx + 1).padStart(2, "0")}.${ext}`), buf);
                  savedAny = true;
                }
              }
            } catch (_) {}
          }

          if (savedAny) {
            archivedMediaCount++;
            const relPath = `/uploads/nas_archive/${safeKey}`;
            db.prepare("UPDATE recipe_url_cache SET media_archived = 1, nas_archive_path = ? WHERE url_key = ?").run(relPath, task.url_key);
            await fetch(`${syncSourceUrl}/admin/api/sync/archive-ack`, {
              method: "POST",
              headers: { ...headers, "Content-Type": "application/json" },
              body: JSON.stringify({ taskId: task.id, urlKey: task.url_key, nasArchivePath: relPath }),
            }).catch(() => {});
          }
        }
      }
    } catch (_) {}

    setSetting("sync_last_at", new Date().toISOString());
    return { ok: true, pulledEvents, archivedMediaCount, lastSyncedEventId: afterId };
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

