const path = require("path");
const fs = require("fs");
const crypto = require("crypto");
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

  CREATE TABLE IF NOT EXISTS missing_ingredient_devices (
    raw_name TEXT NOT NULL,
    device_id TEXT NOT NULL,
    first_seen_at TEXT NOT NULL DEFAULT (datetime('now')),
    PRIMARY KEY (raw_name, device_id)
  );

  CREATE TABLE IF NOT EXISTS ingredient_snapshots (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    version INTEGER NOT NULL,
    note TEXT NOT NULL DEFAULT '',
    snapshot_json TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  CREATE TABLE IF NOT EXISTS ingredient_deletions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    version INTEGER NOT NULL,
    kind TEXT NOT NULL,
    key_name TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  -- 1. 设备用户画像与生命周期表（Aha Moment / 用户分层 / 首日入库）
  CREATE TABLE IF NOT EXISTS analytics_devices (
    device_id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL DEFAULT '',
    first_seen_at TEXT NOT NULL DEFAULT (datetime('now')),
    last_seen_at TEXT NOT NULL DEFAULT (datetime('now')),
    first_app_version TEXT NOT NULL DEFAULT '',
    latest_app_version TEXT NOT NULL DEFAULT '',
    latest_os_version TEXT NOT NULL DEFAULT '',
    latest_prompt_version TEXT NOT NULL DEFAULT '',
    is_vip INTEGER NOT NULL DEFAULT 0,
    dish_count INTEGER NOT NULL DEFAULT 0,
    category_count INTEGER NOT NULL DEFAULT 0,
    first_import_at TEXT,
    first_commit_at TEXT,
    time_to_first_commit_sec INTEGER,
    total_opens INTEGER NOT NULL DEFAULT 0,
    total_parses INTEGER NOT NULL DEFAULT 0,
    total_commits INTEGER NOT NULL DEFAULT 0,
    total_checkins INTEGER NOT NULL DEFAULT 0
  );

  -- 2. 会话表（单次使用时长 / 入口归因 / 冷热启动）
  CREATE TABLE IF NOT EXISTS analytics_sessions (
    session_id TEXT PRIMARY KEY,
    device_id TEXT NOT NULL DEFAULT '',
    entry_source TEXT NOT NULL DEFAULT 'icon',
    launch_type TEXT NOT NULL DEFAULT 'cold',
    app_version TEXT NOT NULL DEFAULT '',
    prompt_version TEXT NOT NULL DEFAULT '',
    started_at TEXT NOT NULL DEFAULT (datetime('now')),
    ended_at TEXT,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    pages_viewed INTEGER NOT NULL DEFAULT 0,
    events_count INTEGER NOT NULL DEFAULT 0
  );
  CREATE INDEX IF NOT EXISTS idx_sessions_device ON analytics_sessions(device_id);

  -- 3. 页面曝光与停留时长表（含 <300ms 误触清洗标记）
  CREATE TABLE IF NOT EXISTS analytics_page_views (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    device_id TEXT NOT NULL DEFAULT '',
    session_id TEXT NOT NULL DEFAULT '',
    page_name TEXT NOT NULL,
    referrer TEXT NOT NULL DEFAULT '',
    target_id TEXT NOT NULL DEFAULT '',
    max_mode TEXT NOT NULL DEFAULT '',
    duration_ms INTEGER NOT NULL DEFAULT 0,
    is_bounce INTEGER NOT NULL DEFAULT 0,
    scroll_to_bottom INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_page_views_name ON analytics_page_views(page_name);
  CREATE INDEX IF NOT EXISTS idx_page_views_created ON analytics_page_views(created_at);

  -- 4. AI 解析任务质量与分段耗时表（Prompt 版本对比 / 平台域名 / 重新识别负反馈）
  CREATE TABLE IF NOT EXISTS analytics_parse_jobs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    device_id TEXT NOT NULL DEFAULT '',
    session_id TEXT NOT NULL DEFAULT '',
    prompt_version TEXT NOT NULL DEFAULT '',
    kind TEXT NOT NULL DEFAULT '',
    source_tag TEXT NOT NULL DEFAULT '',
    link_domain TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT '',
    duration_ms INTEGER NOT NULL DEFAULT 0,
    video_sample_ms INTEGER NOT NULL DEFAULT 0,
    llm_request_ms INTEGER NOT NULL DEFAULT 0,
    is_reprocess INTEGER NOT NULL DEFAULT 0,
    error_message TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_parse_jobs_prompt ON analytics_parse_jobs(prompt_version);
  CREATE INDEX IF NOT EXISTS idx_parse_jobs_domain ON analytics_parse_jobs(link_domain);
  CREATE INDEX IF NOT EXISTS idx_parse_jobs_created ON analytics_parse_jobs(created_at);

  -- 5. VIP 商业化漏斗明细表（入口归因 / 套餐偏好 / 支付结果）
  CREATE TABLE IF NOT EXISTS analytics_vip_funnel (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    device_id TEXT NOT NULL DEFAULT '',
    session_id TEXT NOT NULL DEFAULT '',
    action TEXT NOT NULL,
    entry_source TEXT NOT NULL DEFAULT '',
    plan_id TEXT NOT NULL DEFAULT '',
    plan_title TEXT NOT NULL DEFAULT '',
    price TEXT NOT NULL DEFAULT '',
    is_vip INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_vip_funnel_action ON analytics_vip_funnel(action);
  CREATE INDEX IF NOT EXISTS idx_vip_funnel_created ON analytics_vip_funnel(created_at);

  -- 6. 每日核心指标汇总快照表
  CREATE TABLE IF NOT EXISTS analytics_daily_metrics (
    day TEXT PRIMARY KEY,
    dau INTEGER NOT NULL DEFAULT 0,
    new_devices INTEGER NOT NULL DEFAULT 0,
    app_opens INTEGER NOT NULL DEFAULT 0,
    parses_total INTEGER NOT NULL DEFAULT 0,
    parses_success INTEGER NOT NULL DEFAULT 0,
    commits INTEGER NOT NULL DEFAULT 0,
    checkins INTEGER NOT NULL DEFAULT 0,
    vip_exposures INTEGER NOT NULL DEFAULT 0,
    vip_clicks INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  -- 7. 飞岛科技应用注册表（支持多 App 中台管理）
  CREATE TABLE IF NOT EXISTS apps (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    app_id TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    platform TEXT NOT NULL DEFAULT 'iOS',
    bundle_id TEXT NOT NULL DEFAULT '',
    icon_emoji TEXT NOT NULL DEFAULT '📱',
    color TEXT NOT NULL DEFAULT '#4f46e5',
    description TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'active',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  -- 8. 中台管理员用户与 RBAC 权限表
  CREATE TABLE IF NOT EXISTS admin_users (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL DEFAULT '',
    password_hash TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'analyst',
    allowed_apps TEXT NOT NULL DEFAULT '*',
    status TEXT NOT NULL DEFAULT 'active',
    last_login_at TEXT,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );

  -- 9. 持久化登录会话表（服务重启不掉线）
  CREATE TABLE IF NOT EXISTS admin_sessions (
    token TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL,
    expires_at TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_admin_sessions_user ON admin_sessions(user_id);

  -- 10. URL 归一化菜谱缓存表（同一链接 0 重复大模型调用 + 人工纠偏锁定）
  CREATE TABLE IF NOT EXISTS recipe_url_cache (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    url_key TEXT NOT NULL UNIQUE,
    platform TEXT NOT NULL DEFAULT '',
    source_url TEXT NOT NULL DEFAULT '',
    dish_name TEXT NOT NULL DEFAULT '',
    prompt_version TEXT NOT NULL DEFAULT '',
    recipe_json TEXT NOT NULL,
    context_text TEXT NOT NULL DEFAULT '',
    hit_count INTEGER NOT NULL DEFAULT 0,
    is_manual_edited INTEGER NOT NULL DEFAULT 0,
    media_archived INTEGER NOT NULL DEFAULT 0,
    nas_archive_path TEXT NOT NULL DEFAULT '',
    last_hit_at TEXT,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_recipe_cache_platform ON recipe_url_cache(platform);
  CREATE INDEX IF NOT EXISTS idx_recipe_cache_hits ON recipe_url_cache(hit_count DESC);

  -- 11. 大模型请求输入与输出审计日志表
  CREATE TABLE IF NOT EXISTS llm_parse_logs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    app_id TEXT NOT NULL DEFAULT 'cooky',
    device_id TEXT NOT NULL DEFAULT '',
    url_key TEXT NOT NULL DEFAULT '',
    kind TEXT NOT NULL DEFAULT '',
    prompt_version TEXT NOT NULL DEFAULT '',
    model_name TEXT NOT NULL DEFAULT '',
    cache_hit INTEGER NOT NULL DEFAULT 0,
    input_context_text TEXT NOT NULL DEFAULT '',
    input_ocr_text TEXT NOT NULL DEFAULT '',
    output_json TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'completed',
    error_message TEXT NOT NULL DEFAULT '',
    duration_ms INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_llm_logs_created ON llm_parse_logs(created_at DESC);
  CREATE INDEX IF NOT EXISTS idx_llm_logs_url_key ON llm_parse_logs(url_key);

  -- 12. ECS 临时中转 -> 绿联 NAS 媒体归档队列
  CREATE TABLE IF NOT EXISTS media_archive_tasks (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    url_key TEXT NOT NULL,
    source_url TEXT NOT NULL DEFAULT '',
    media_urls_json TEXT NOT NULL DEFAULT '[]',
    temp_bundle_path TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending',
    nas_archive_path TEXT NOT NULL DEFAULT '',
    retry_count INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_media_archive_status ON media_archive_tasks(status);

  -- 13. 全链路错误与崩溃聚合表（Crash / Hang / LinkFetch / LLM / 5xx）
  CREATE TABLE IF NOT EXISTS monitor_error_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    app_id TEXT NOT NULL DEFAULT 'cooky',
    category TEXT NOT NULL,
    level TEXT NOT NULL DEFAULT 'error',
    fingerprint TEXT NOT NULL,
    platform TEXT NOT NULL DEFAULT '',
    error_code TEXT NOT NULL DEFAULT '',
    message TEXT NOT NULL DEFAULT '',
    stack_or_detail TEXT NOT NULL DEFAULT '',
    device_id TEXT NOT NULL DEFAULT '',
    app_version TEXT NOT NULL DEFAULT '',
    os_version TEXT NOT NULL DEFAULT '',
    prompt_version TEXT NOT NULL DEFAULT '',
    duration_ms INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_mon_err_created ON monitor_error_events(created_at DESC);
  CREATE INDEX IF NOT EXISTS idx_mon_err_fp ON monitor_error_events(fingerprint);
  CREATE INDEX IF NOT EXISTS idx_mon_err_cat ON monitor_error_events(category);

  -- 14. 接口与核心链路耗时采样表（计算 P50 / P95 / P99）
  CREATE TABLE IF NOT EXISTS monitor_perf_samples (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    app_id TEXT NOT NULL DEFAULT 'cooky',
    source TEXT NOT NULL,
    target TEXT NOT NULL,
    status_code INTEGER NOT NULL DEFAULT 200,
    success INTEGER NOT NULL DEFAULT 1,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    meta_json TEXT NOT NULL DEFAULT '{}',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_mon_perf_created ON monitor_perf_samples(created_at DESC);
  CREATE INDEX IF NOT EXISTS idx_mon_perf_source ON monitor_perf_samples(source, target);

  -- 15. ECS 宿主机资源时序快照表（每 5 分钟采样）
  CREATE TABLE IF NOT EXISTS monitor_host_metrics (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    cpu_load_1m REAL NOT NULL DEFAULT 0,
    mem_used_pct REAL NOT NULL DEFAULT 0,
    rss_mb REAL NOT NULL DEFAULT 0,
    disk_used_pct REAL NOT NULL DEFAULT 0,
    disk_free_gb REAL NOT NULL DEFAULT 0,
    db_size_mb REAL NOT NULL DEFAULT 0,
    pending_archive_count INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_mon_host_created ON monitor_host_metrics(created_at DESC);

  -- 16. 告警触发历史表
  CREATE TABLE IF NOT EXISTS monitor_alerts (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    app_id TEXT NOT NULL DEFAULT 'all',
    rule_key TEXT NOT NULL,
    level TEXT NOT NULL DEFAULT 'P1',
    title TEXT NOT NULL,
    detail TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'firing',
    notified_at TEXT,
    resolved_at TEXT,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_mon_alerts_status ON monitor_alerts(status, created_at DESC);

  -- 17. 用户意见反馈表（App 设置页提交 -> 中台处理跟进）
  CREATE TABLE IF NOT EXISTS user_feedbacks (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    app_id TEXT NOT NULL DEFAULT 'cooky',
    device_id TEXT NOT NULL DEFAULT '',
    user_nickname TEXT NOT NULL DEFAULT '',
    category TEXT NOT NULL DEFAULT 'suggestion',
    content TEXT NOT NULL,
    contact TEXT NOT NULL DEFAULT '',
    app_version TEXT NOT NULL DEFAULT '',
    os_version TEXT NOT NULL DEFAULT '',
    device_model TEXT NOT NULL DEFAULT '',
    images_json TEXT NOT NULL DEFAULT '[]',
    status TEXT NOT NULL DEFAULT 'open',
    admin_note TEXT NOT NULL DEFAULT '',
    handled_by TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_user_feedbacks_status ON user_feedbacks(status, created_at DESC);
  CREATE INDEX IF NOT EXISTS idx_user_feedbacks_app ON user_feedbacks(app_id, created_at DESC);
`);

function hashPassword(password) {
  const salt = crypto.randomBytes(16).toString("hex");
  const hash = crypto.scryptSync(String(password), salt, 64).toString("hex");
  return `${salt}:${hash}`;
}

function verifyPassword(password, stored) {
  const parts = String(stored || "").split(":");
  if (parts.length !== 2) return false;
  const [salt, keyHex] = parts;
  const derived = crypto.scryptSync(String(password), salt, 64);
  const keyBuf = Buffer.from(keyHex, "hex");
  if (derived.length !== keyBuf.length) return false;
  return crypto.timingSafeEqual(derived, keyBuf);
}

// Safe migrations for admin_users
const adminUserCols = db.prepare("PRAGMA table_info(admin_users)").all().map((c) => c.name);
if (!adminUserCols.includes("last_login_ip")) {
  db.exec("ALTER TABLE admin_users ADD COLUMN last_login_ip TEXT NOT NULL DEFAULT ''");
}
if (!adminUserCols.includes("last_login_location")) {
  db.exec("ALTER TABLE admin_users ADD COLUMN last_login_location TEXT NOT NULL DEFAULT ''");
}
if (!adminUserCols.includes("email")) {
  db.exec("ALTER TABLE admin_users ADD COLUMN email TEXT NOT NULL DEFAULT ''");
}
if (!adminUserCols.includes("phone")) {
  db.exec("ALTER TABLE admin_users ADD COLUMN phone TEXT NOT NULL DEFAULT ''");
}

// Safe migrations for user_feedbacks
const feedbackCols = db.prepare("PRAGMA table_info(user_feedbacks)").all().map((c) => c.name);
if (feedbackCols.length > 0 && !feedbackCols.includes("images_json")) {
  db.exec("ALTER TABLE user_feedbacks ADD COLUMN images_json TEXT NOT NULL DEFAULT '[]'");
}

// Seed default super_admin if admin_users is empty
const adminCount = db.prepare("SELECT COUNT(*) AS c FROM admin_users").get().c;
if (adminCount === 0) {
  const defaultPwd = process.env.ADMIN_PASSWORD || "cooky123";
  db.prepare(`
    INSERT INTO admin_users (username, display_name, password_hash, role, allowed_apps, status)
    VALUES ('admin', '超级管理员', ?, 'super_admin', '*', 'active')
  `).run(hashPassword(defaultPwd));
}

// Safe migrations for existing DBs
for (const tbl of [
  "analytics_events",
  "analytics_devices",
  "analytics_sessions",
  "analytics_page_views",
  "analytics_parse_jobs",
  "analytics_vip_funnel",
  "app_configs",
]) {
  const tCols = db.prepare(`PRAGMA table_info(${tbl})`).all().map((c) => c.name);
  if (!tCols.includes("app_id")) {
    db.exec(`ALTER TABLE ${tbl} ADD COLUMN app_id TEXT NOT NULL DEFAULT 'cooky'`);
  }
}
db.exec("CREATE INDEX IF NOT EXISTS idx_analytics_events_app ON analytics_events(app_id)");

db.prepare(`
  INSERT OR IGNORE INTO apps (app_id, name, platform, bundle_id, icon_emoji, color, description)
  VALUES ('cooky', 'Cooky AI 菜谱', 'iOS', 'com.flamingowt.cooky', '🍳', '#e05a2b', 'AI 视频/图文菜谱解析与个人私厨管理')
`).run();

// Safe migrations for existing DBs
const cols = db.prepare("PRAGMA table_info(analytics_events)").all().map((c) => c.name);
if (!cols.includes("remote_event_id")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN remote_event_id INTEGER");
  db.exec("CREATE UNIQUE INDEX IF NOT EXISTS idx_analytics_remote_event_id ON analytics_events(remote_event_id)");
}
if (!cols.includes("event_id")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN event_id TEXT");
  db.exec("CREATE UNIQUE INDEX IF NOT EXISTS idx_analytics_event_id ON analytics_events(event_id) WHERE event_id IS NOT NULL AND event_id != ''");
}
if (!cols.includes("is_vip")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN is_vip INTEGER NOT NULL DEFAULT 0");
}
if (!cols.includes("network_type")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN network_type TEXT NOT NULL DEFAULT ''");
}
if (!cols.includes("dish_count")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN dish_count INTEGER NOT NULL DEFAULT 0");
}
if (!cols.includes("category_count")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN category_count INTEGER NOT NULL DEFAULT 0");
}
if (!cols.includes("client_ip_prefix")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN client_ip_prefix TEXT NOT NULL DEFAULT ''");
}
if (!cols.includes("geo_country")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN geo_country TEXT NOT NULL DEFAULT ''");
}
if (!cols.includes("geo_region")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN geo_region TEXT NOT NULL DEFAULT ''");
}
if (!cols.includes("geo_city")) {
  db.exec("ALTER TABLE analytics_events ADD COLUMN geo_city TEXT NOT NULL DEFAULT ''");
}
const devCols = db.prepare("PRAGMA table_info(analytics_devices)").all().map((c) => c.name);
if (!devCols.includes("last_geo_country")) {
  db.exec("ALTER TABLE analytics_devices ADD COLUMN last_geo_country TEXT NOT NULL DEFAULT ''");
}
if (!devCols.includes("last_geo_region")) {
  db.exec("ALTER TABLE analytics_devices ADD COLUMN last_geo_region TEXT NOT NULL DEFAULT ''");
}
if (!devCols.includes("last_geo_city")) {
  db.exec("ALTER TABLE analytics_devices ADD COLUMN last_geo_city TEXT NOT NULL DEFAULT ''");
}
db.exec(`
  CREATE TABLE IF NOT EXISTS ip_geo_cache (
    ip TEXT PRIMARY KEY,
    country TEXT NOT NULL DEFAULT '',
    region TEXT NOT NULL DEFAULT '',
    city TEXT NOT NULL DEFAULT '',
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
`);
const ingCols = db.prepare("PRAGMA table_info(ingredients)").all().map((c) => c.name);
if (!ingCols.includes("updated_version")) {
  db.exec("ALTER TABLE ingredients ADD COLUMN updated_version INTEGER NOT NULL DEFAULT 1");
}
if (!ingCols.includes("publish_status")) {
  db.exec("ALTER TABLE ingredients ADD COLUMN publish_status TEXT NOT NULL DEFAULT 'published'");
}
if (!ingCols.includes("draft_payload_json")) {
  db.exec("ALTER TABLE ingredients ADD COLUMN draft_payload_json TEXT NOT NULL DEFAULT ''");
}
const aliasCols = db.prepare("PRAGMA table_info(ingredient_aliases)").all().map((c) => c.name);
if (!aliasCols.includes("updated_version")) {
  db.exec("ALTER TABLE ingredient_aliases ADD COLUMN updated_version INTEGER NOT NULL DEFAULT 1");
}
if (!aliasCols.includes("publish_status")) {
  db.exec("ALTER TABLE ingredient_aliases ADD COLUMN publish_status TEXT NOT NULL DEFAULT 'published'");
}
db.exec(`
  CREATE TABLE IF NOT EXISTS admin_audit_logs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    admin_user_id INTEGER NOT NULL DEFAULT 0,
    admin_username TEXT NOT NULL DEFAULT '',
    admin_role TEXT NOT NULL DEFAULT '',
    action TEXT NOT NULL,
    target_type TEXT NOT NULL DEFAULT '',
    target_name TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL DEFAULT '',
    before_json TEXT NOT NULL DEFAULT '',
    after_json TEXT NOT NULL DEFAULT '',
    ip TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_audit_created_at ON admin_audit_logs(created_at);
`);
const missCols = db.prepare("PRAGMA table_info(missing_ingredients)").all().map((c) => c.name);
if (!missCols.includes("unique_device_count")) {
  db.exec("ALTER TABLE missing_ingredients ADD COLUMN unique_device_count INTEGER NOT NULL DEFAULT 1");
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

function bumpIngredientsVersion(note = "") {
  const cur = parseInt(getSetting("ingredients_version", "1"), 10) || 1;
  const next = cur + 1;
  setSetting("ingredients_version", String(next));
  saveIngredientSnapshot(next, note);
  return next;
}

function saveIngredientSnapshot(version, note = "") {
  const customIngredients = db
    .prepare("SELECT name, english_name, category, icon_name, image_url, is_builtin, updated_version FROM ingredients WHERE is_builtin = 0 OR image_url != ''")
    .all();
  const customAliases = db
    .prepare("SELECT alias, target_name, is_builtin, updated_version FROM ingredient_aliases WHERE is_builtin = 0")
    .all();
  const snapshot = JSON.stringify({ ingredients: customIngredients, aliases: customAliases });
  db.prepare("INSERT INTO ingredient_snapshots (version, note, snapshot_json) VALUES (?, ?, ?)").run(
    version,
    note || `v${version}`,
    snapshot
  );
}

function restoreIngredientSnapshot(targetVersion) {
  const snap = db
    .prepare("SELECT * FROM ingredient_snapshots WHERE version = ? ORDER BY id DESC LIMIT 1")
    .get(targetVersion);
  if (!snap) return null;
  const parsed = JSON.parse(snap.snapshot_json || "{}");

  const cur = parseInt(getSetting("ingredients_version", "1"), 10) || 1;
  const newVersion = cur + 1;

  const tx = db.transaction(() => {
    db.prepare("DELETE FROM ingredients WHERE is_builtin = 0").run();
    db.prepare("UPDATE ingredients SET image_url = '' WHERE is_builtin = 1").run();
    db.prepare("DELETE FROM ingredient_aliases WHERE is_builtin = 0").run();

    const insIng = db.prepare(`
      INSERT INTO ingredients (name, english_name, category, icon_name, image_url, is_builtin, updated_version)
      VALUES (?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(name) DO UPDATE SET
        english_name = excluded.english_name,
        category = excluded.category,
        icon_name = excluded.icon_name,
        image_url = excluded.image_url,
        updated_version = excluded.updated_version,
        updated_at = datetime('now')
    `);
    for (const i of parsed.ingredients || []) {
      insIng.run(i.name, i.english_name || i.name, i.category || "auxiliary", i.icon_name || "", i.image_url || "", i.is_builtin ? 1 : 0, newVersion);
    }

    const insAlias = db.prepare(`
      INSERT OR REPLACE INTO ingredient_aliases (alias, target_name, is_builtin, updated_version)
      VALUES (?, ?, 0, ?)
    `);
    for (const a of parsed.aliases || []) {
      insAlias.run(a.alias, a.target_name, newVersion);
    }

    setSetting("ingredients_version", String(newVersion));
    setSetting("ingredients_last_rollback_version", String(newVersion));
    saveIngredientSnapshot(newVersion, `回滚至 v${targetVersion}`);
  });
  tx();
  return newVersion;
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
  saveIngredientSnapshot,
  restoreIngredientSnapshot,
  hashPassword,
  verifyPassword,
};

