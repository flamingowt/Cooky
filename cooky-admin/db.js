const path = require("path");
const fs = require("fs");
const Database = require("better-sqlite3");

const DATA_DIR = path.join(__dirname, "data");
if (!fs.existsSync(DATA_DIR)) {
  fs.mkdirSync(DATA_DIR, { recursive: true });
}

const dbPath = path.join(DATA_DIR, "cooky.db");
const db = new Database(dbPath);
db.pragma("journal_mode = WAL");
db.pragma("foreign_keys = ON");

db.exec(`
  CREATE TABLE IF NOT EXISTS settings (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS app_configs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    version TEXT NOT NULL,
    llm_endpoint TEXT NOT NULL,
    llm_model_name TEXT NOT NULL,
    llm_api_key TEXT NOT NULL DEFAULT '',
    prompt_template TEXT NOT NULL,
    link_parsing_rules TEXT NOT NULL DEFAULT '{}',
    enable_pure_food_inference INTEGER NOT NULL DEFAULT 1,
    max_sampling_frames INTEGER NOT NULL DEFAULT 36,
    is_active INTEGER NOT NULL DEFAULT 0,
    note TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  CREATE TABLE IF NOT EXISTS ingredients (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    english_name TEXT NOT NULL DEFAULT '',
    category TEXT NOT NULL DEFAULT 'auxiliary',
    icon_name TEXT NOT NULL DEFAULT '',
    image_url TEXT NOT NULL DEFAULT '',
    is_builtin INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  CREATE TABLE IF NOT EXISTS ingredient_aliases (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    alias TEXT NOT NULL UNIQUE,
    target_name TEXT NOT NULL,
    is_builtin INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  CREATE TABLE IF NOT EXISTS missing_ingredients (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    raw_name TEXT NOT NULL UNIQUE,
    sample_dish_title TEXT NOT NULL DEFAULT '',
    suggested_category TEXT NOT NULL DEFAULT 'auxiliary',
    report_count INTEGER NOT NULL DEFAULT 1,
    status TEXT NOT NULL DEFAULT 'pending',
    resolved_to TEXT NOT NULL DEFAULT '',
    last_reported_at TEXT NOT NULL DEFAULT (datetime('now')),
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  CREATE TABLE IF NOT EXISTS analytics_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    event_name TEXT NOT NULL,
    device_id TEXT NOT NULL DEFAULT '',
    user_id TEXT NOT NULL DEFAULT '',
    app_version TEXT NOT NULL DEFAULT '',
    os_version TEXT NOT NULL DEFAULT '',
    prompt_version TEXT NOT NULL DEFAULT '',
    session_id TEXT NOT NULL DEFAULT '',
    properties_json TEXT NOT NULL DEFAULT '{}',
    client_ts TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  CREATE INDEX IF NOT EXISTS idx_analytics_event_name ON analytics_events(event_name);
  CREATE INDEX IF NOT EXISTS idx_analytics_created_at ON analytics_events(created_at);
  CREATE INDEX IF NOT EXISTS idx_analytics_device_id ON analytics_events(device_id);
`);

// Safe migration for NAS archive deduplication
const cols = db.prepare("PRAGMA table_info(analytics_events)").all().map((c) => c.name);
if (!cols.includes("remote_event_id")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN remote_event_id INTEGER");
  db.exec("CREATE UNIQUE INDEX IF NOT EXISTS idx_analytics_remote_event_id ON analytics_events(remote_event_id)");
}

function getSetting(key, fallback = "") {
  const row = db.prepare("SELECT value FROM settings WHERE key = ?").get(key);
  return row ? row.value : fallback;
}

function setSetting(key, value) {
  db.prepare(
    "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
  ).run(key, String(value));
}

function bumpIngredientsVersion() {
  const cur = parseInt(getSetting("ingredients_version", "1"), 10) || 1;
  const next = cur + 1;
  setSetting("ingredients_version", String(next));
  return next;
}

function seedIfEmpty() {
  const seedPath = path.join(__dirname, "seed_data.json");
  if (!fs.existsSync(seedPath)) return;
  const seed = JSON.parse(fs.readFileSync(seedPath, "utf-8"));

  const configCount = db.prepare("SELECT COUNT(*) AS c FROM app_configs").get().c;
  if (configCount === 0 && seed.default_config) {
    const dc = seed.default_config;
    db.prepare(`
      INSERT INTO app_configs (
        version, llm_endpoint, llm_model_name, llm_api_key,
        prompt_template, link_parsing_rules,
        enable_pure_food_inference, max_sampling_frames,
        is_active, note
      ) VALUES (?, ?, ?, '', ?, ?, ?, ?, 1, ?)
    `).run(
      dc.version,
      dc.llm_endpoint,
      dc.llm_model_name,
      dc.prompt_template,
      JSON.stringify(dc.link_parsing_rules || {}),
      dc.enable_pure_food_inference ? 1 : 0,
      dc.max_sampling_frames || 36,
      dc.note || "Initial seed"
    );
  }

  const ingCount = db.prepare("SELECT COUNT(*) AS c FROM ingredients").get().c;
  if (ingCount === 0 && Array.isArray(seed.ingredients)) {
    const insertIng = db.prepare(`
      INSERT OR IGNORE INTO ingredients (name, english_name, category, icon_name, image_url, is_builtin)
      VALUES (?, ?, ?, ?, '', 1)
    `);
    const insertAlias = db.prepare(`
      INSERT OR IGNORE INTO ingredient_aliases (alias, target_name, is_builtin)
      VALUES (?, ?, 1)
    `);
    const tx = db.transaction(() => {
      for (const item of seed.ingredients) {
        insertIng.run(item.name, item.english_name || item.name, item.category || "auxiliary", item.icon_name || "");
      }
      for (const al of seed.aliases || []) {
        insertAlias.run(al.alias, al.target_name);
      }
      if (!getSetting("ingredients_version")) {
        setSetting("ingredients_version", "1");
      }
    });
    tx();
  }
}

seedIfEmpty();

module.exports = {
  db,
  dbPath,
  getSetting,
  setSetting,
  bumpIngredientsVersion,
};

