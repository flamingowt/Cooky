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

  -- 18. 推送通知效果与转化归因表（权限同意率 / 排程 / 打开率 CTR / 2小时内下厨转化率）
  CREATE TABLE IF NOT EXISTS analytics_push_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    app_id TEXT NOT NULL DEFAULT 'cooky',
    device_id TEXT NOT NULL DEFAULT '',
    event_type TEXT NOT NULL,
    push_type TEXT NOT NULL DEFAULT '',
    trigger_source TEXT NOT NULL DEFAULT '',
    granted INTEGER NOT NULL DEFAULT 0,
    dish_id TEXT NOT NULL DEFAULT '',
    dish_name TEXT NOT NULL DEFAULT '',
    scheduled_hour INTEGER NOT NULL DEFAULT -1,
    delay_minutes INTEGER NOT NULL DEFAULT 0,
    conversion_action TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_push_events_app_type ON analytics_push_events(app_id, event_type, created_at DESC);

  -- 19. 大模型账号与 API Key 管理表（ECS 代理主备调度、额度与连通性监控）
  CREATE TABLE IF NOT EXISTS llm_accounts (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    provider TEXT NOT NULL DEFAULT 'volcengine',
    endpoint TEXT NOT NULL,
    model_name TEXT NOT NULL,
    api_key TEXT NOT NULL DEFAULT '',
    is_active INTEGER NOT NULL DEFAULT 0,
    is_enabled INTEGER NOT NULL DEFAULT 1,
    priority INTEGER NOT NULL DEFAULT 100,
    daily_limit INTEGER NOT NULL DEFAULT 0,
    today_date TEXT NOT NULL DEFAULT '',
    today_requests INTEGER NOT NULL DEFAULT 0,
    today_free_requests INTEGER NOT NULL DEFAULT 0,
    today_paid_requests INTEGER NOT NULL DEFAULT 0,
    total_requests INTEGER NOT NULL DEFAULT 0,
    total_free_requests INTEGER NOT NULL DEFAULT 0,
    total_paid_requests INTEGER NOT NULL DEFAULT 0,
    total_errors INTEGER NOT NULL DEFAULT 0,
    last_status TEXT NOT NULL DEFAULT '',
    last_error TEXT NOT NULL DEFAULT '',
    last_used_at TEXT,
    notes TEXT NOT NULL DEFAULT '',
    created_by TEXT NOT NULL DEFAULT 'system',
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_llm_accounts_active ON llm_accounts(is_active DESC, is_enabled DESC, priority ASC);
  CREATE INDEX IF NOT EXISTS idx_push_events_device ON analytics_push_events(device_id, created_at DESC);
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

// Safe migrations for CloudKit Public DB ingredient sync tracking
const ingCkCols = db.prepare("PRAGMA table_info(ingredients)").all().map((c) => c.name);
if (ingCkCols.length > 0 && !ingCkCols.includes("cloudkit_synced_version")) {
  db.exec("ALTER TABLE ingredients ADD COLUMN cloudkit_synced_version INTEGER NOT NULL DEFAULT 0");
}
if (ingCkCols.length > 0 && !ingCkCols.includes("cloudkit_record_name")) {
  db.exec("ALTER TABLE ingredients ADD COLUMN cloudkit_record_name TEXT NOT NULL DEFAULT ''");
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

  -- 15. 用户数据轻量备份表（仅存文件夹名 + 入库食谱 ID + 食谱链接，不存图片，用于 iCloud 满/丢失时云端恢复）
  CREATE TABLE IF NOT EXISTS user_backup_users (
    user_key TEXT PRIMARY KEY,
    apple_user_id TEXT NOT NULL DEFAULT '',
    device_id TEXT NOT NULL DEFAULT '',
    nickname TEXT NOT NULL DEFAULT '',
    folder_count INTEGER NOT NULL DEFAULT 0,
    recipe_count INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_user_backup_users_apple ON user_backup_users(apple_user_id);
  CREATE INDEX IF NOT EXISTS idx_user_backup_users_device ON user_backup_users(device_id);
  CREATE INDEX IF NOT EXISTS idx_user_backup_users_updated ON user_backup_users(updated_at DESC);

  CREATE TABLE IF NOT EXISTS user_recipe_backups (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_key TEXT NOT NULL,
    folder_id TEXT NOT NULL DEFAULT '',
    folder_name TEXT NOT NULL DEFAULT '',
    folder_icon TEXT NOT NULL DEFAULT '🍽️',
    dish_id TEXT NOT NULL,
    task_id TEXT NOT NULL DEFAULT '',
    recipe_url TEXT NOT NULL DEFAULT '',
    dish_name TEXT NOT NULL DEFAULT '',
    updated_at TEXT NOT NULL DEFAULT (datetime('now')),
    UNIQUE(user_key, dish_id)
  );
  CREATE INDEX IF NOT EXISTS idx_user_recipe_backups_user ON user_recipe_backups(user_key);
  CREATE INDEX IF NOT EXISTS idx_user_recipe_backups_task ON user_recipe_backups(task_id);
  CREATE INDEX IF NOT EXISTS idx_user_recipe_backups_dish ON user_recipe_backups(dish_id);

  -- 16. 大模型 Token 消耗与成本明细表（用于单次解析成本、单次入库成本与毛利率核算）
  CREATE TABLE IF NOT EXISTS llm_token_usage (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    app_id TEXT NOT NULL DEFAULT 'cooky',
    device_id TEXT NOT NULL DEFAULT '',
    account_id INTEGER NOT NULL DEFAULT 0,
    model_name TEXT NOT NULL DEFAULT '',
    feature TEXT NOT NULL DEFAULT 'recipe_parse',
    billing_type TEXT NOT NULL DEFAULT 'free',
    prompt_tokens INTEGER NOT NULL DEFAULT 0,
    completion_tokens INTEGER NOT NULL DEFAULT 0,
    total_tokens INTEGER NOT NULL DEFAULT 0,
    estimated_cost_cny REAL NOT NULL DEFAULT 0,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    success INTEGER NOT NULL DEFAULT 1,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS idx_llm_token_usage_created ON llm_token_usage(created_at DESC);
  CREATE INDEX IF NOT EXISTS idx_llm_token_usage_model ON llm_token_usage(model_name);
`);
const missCols = db.prepare("PRAGMA table_info(missing_ingredients)").all().map((c) => c.name);
if (!missCols.includes("unique_device_count")) {
  db.exec("ALTER TABLE missing_ingredients ADD COLUMN unique_device_count INTEGER NOT NULL DEFAULT 1");
}

// 11a. llm_accounts 免费 / 付费请求统计字段升级
const llmAccountCols = db.prepare("PRAGMA table_info(llm_accounts)").all().map((c) => c.name);
if (!llmAccountCols.includes("today_free_requests")) {
  db.exec("ALTER TABLE llm_accounts ADD COLUMN today_free_requests INTEGER NOT NULL DEFAULT 0");
}
if (!llmAccountCols.includes("today_paid_requests")) {
  db.exec("ALTER TABLE llm_accounts ADD COLUMN today_paid_requests INTEGER NOT NULL DEFAULT 0");
}
if (!llmAccountCols.includes("total_free_requests")) {
  db.exec("ALTER TABLE llm_accounts ADD COLUMN total_free_requests INTEGER NOT NULL DEFAULT 0");
}
if (!llmAccountCols.includes("total_paid_requests")) {
  db.exec("ALTER TABLE llm_accounts ADD COLUMN total_paid_requests INTEGER NOT NULL DEFAULT 0");
}

// 11b. llm_parse_logs 字段升级：input_type / input / link_source / content_id / task_id
const llmLogCols = db.prepare("PRAGMA table_info(llm_parse_logs)").all().map((c) => c.name);
if (!llmLogCols.includes("task_id")) {
  db.exec("ALTER TABLE llm_parse_logs ADD COLUMN task_id TEXT NOT NULL DEFAULT ''");
}
if (!llmLogCols.includes("input_type")) {
  db.exec("ALTER TABLE llm_parse_logs ADD COLUMN input_type TEXT NOT NULL DEFAULT ''");
}
if (!llmLogCols.includes("input")) {
  db.exec("ALTER TABLE llm_parse_logs ADD COLUMN input TEXT NOT NULL DEFAULT ''");
}
if (!llmLogCols.includes("link_source")) {
  db.exec("ALTER TABLE llm_parse_logs ADD COLUMN link_source TEXT NOT NULL DEFAULT ''");
}
if (!llmLogCols.includes("content_id")) {
  db.exec("ALTER TABLE llm_parse_logs ADD COLUMN content_id TEXT NOT NULL DEFAULT ''");
}
const DEFAULT_STAGE1_PROMPT_TEMPLATE = `你是美食图文【前置守门 + 版面分析】引擎。输入的是一张已按顺序拼合的预览总图，里面用深色边框和黄色角标依次标出了原图 #01 ~ #{{IMAGE_COUNT}}。请严格按以下两步完成判断并输出纯 JSON。{{CONTEXT_SNIPPET}}

# 第一步：【前置守门】输入内容属性判断（最高优先级）
- 先综合审视全部图片与参考文案，判断整体内容是否属于「食品 / 饮品 / 烘焙菜谱或其制作流程」：
  - 若整体属于**非食品类**（如纯风景、宠物、美妆穿搭、数码产品、纯自拍、表情包、非饮食教程）或**完全不包含食品/烹饪制作内容**，立即输出：
    {"is_food_recipe": false, "non_food_reason": "<20字以内简短中文原因>", "has_step_collage": false, "has_irrelevant_images": false, "recommended_cover_index": null, "images": []}
    流程将直接终止，不再进入后续解析！
  - 若属于食品/饮品/烘焙类菜谱或制作流程，设 "is_food_recipe": true, "non_food_reason": null，继续执行第二步。

# 第二步：逐格版面角色与切分信号判断
## 分类角色 (role，5选1):
- "cover": 成品装盘展示图/封面图（**封面图绝对不切割**）
- "ingredients": 食材/配料清单图（展示生食材、调料汇总或纯文字配方卡）
- "step": 单张制作步骤图、多种食品合集展示/合集教学图、或不对称/混排图文卡（如左大成品+右小步骤、左2右3、上大下小等，保持原图完整不切割）
- "step_collage": **仅限单道菜品、且内部为规则等分网格**的多图拼接步骤图（根据该格实际情况自行判断行列数：如 1×2、2×1、1×3、3×1、2×2、2×3、3×2、3×3、1×4、4×1 等，切勿固定假设为 6 宫格；要求每格大小基本一致、接缝笔直）
- "irrelevant": 无关图（博主自拍、人物生活照、点赞关注收藏引导图、广告、二维码、纯聊天/评论截图、与做菜完全无关的照片）

## 切割判断铁律（按优先级依次校验）:
1. 必须按 #01 ~ #{{IMAGE_COUNT}} 顺序为每一张原图输出一条记录（index 从 1 到 {{IMAGE_COUNT}}）。注意：外层预览总图的拼合边框不是原图拼图，只判断每张原图 #XX 内部是否需要切分！
2. **多种食品合集教学不切割**：若单张原图内展示或教学的是**多种不同菜品/饮品合集**（例如「9款夏日冰咖啡合集」「6道减脂餐合集」），设 is_multi_dish_collection: true 且 **split_signal: false**（不切割）。
3. **封面图不切割**：凡是判定为 role == "cover" 的封面图（即使封面本身是成品拼图），**一律设 split_signal: false**（不切割）。
4. **不对称/混排拼图不切割**：凡是左右/上下不对称拼图（如左2右3、左1右2、成品大图拼步骤小图、杂志风混排、无清晰齐整网格线），**一律设 split_signal: false**（不切割）。
5. **仅在同时满足以下全部条件时才设 split_signal: true**：
   - is_multi_dish_collection == false（属于同一道菜的制作流程）
   - role == "step_collage"（非封面图）
   - is_collage == true 且属于规则等分网格（每格大小一致、可精确按 rows × cols 切分）
   - 此时必须如实输出 grid: {"rows": 行数, "cols": 列数} 与按阅读顺序（从左到右、从上到下）排列的 panels 归一化坐标（相对于该原图左上角 0.0 ~ 1.0）。
6. keep: role == "irrelevant" 设为 false，其余一律设为 true。
7. 顶层信号：has_step_collage（任意一张 split_signal == true）、has_irrelevant_images（任意一张 keep == false）、recommended_cover_index（最适合做封面的 1-based 编号，无则 null）。

# Output JSON Format:
{
  "is_food_recipe": true,
  "non_food_reason": null,
  "has_step_collage": true,
  "has_irrelevant_images": false,
  "recommended_cover_index": 1,
  "images": [
    {
      "index": 1,
      "role": "cover",
      "keep": true,
      "is_collage": false,
      "is_multi_dish_collection": false,
      "split_signal": false,
      "grid": null,
      "panels": [],
      "reason": "成品装盘封面，不切割"
    },
    {
      "index": 2,
      "role": "step_collage",
      "keep": true,
      "is_collage": true,
      "is_multi_dish_collection": false,
      "split_signal": true,
      "grid": { "rows": 2, "cols": 2 },
      "panels": [
        { "order": 1, "x": 0.0, "y": 0.0, "w": 0.5, "h": 0.5, "is_step": true },
        { "order": 2, "x": 0.5, "y": 0.0, "w": 0.5, "h": 0.5, "is_step": true }
      ],
      "reason": "单道菜4宫格规则步骤拼图"
    }
  ]
}`;
const appConfigCols = db.prepare("PRAGMA table_info(app_configs)").all().map((c) => c.name);
if (!appConfigCols.includes("stage1_prompt_template")) {
  db.exec("ALTER TABLE app_configs ADD COLUMN stage1_prompt_template TEXT NOT NULL DEFAULT ''");
}
db.prepare("UPDATE app_configs SET stage1_prompt_template = ? WHERE TRIM(COALESCE(stage1_prompt_template, '')) = ''").run(DEFAULT_STAGE1_PROMPT_TEMPLATE);
db.exec(`
  CREATE INDEX IF NOT EXISTS idx_llm_logs_task_id ON llm_parse_logs(task_id);
  CREATE INDEX IF NOT EXISTS idx_llm_logs_input_type ON llm_parse_logs(input_type);
  CREATE INDEX IF NOT EXISTS idx_llm_logs_link_source ON llm_parse_logs(link_source);
  CREATE INDEX IF NOT EXISTS idx_llm_logs_status ON llm_parse_logs(status);
`);

// 回填历史 llm_parse_logs 行（兼容旧 kind/url_key/status）
(function backfillLlmParseLogs() {
  try {
    const rows = db
      .prepare(`
        SELECT id, kind, url_key, status, input_type, link_source, content_id, input
        FROM llm_parse_logs
        WHERE input_type = '' OR status IN ('completed', 'nonFood') OR (url_key != '' AND link_source = '')
      `)
      .all();
    if (!rows.length) return;
    const upd = db.prepare(`
      UPDATE llm_parse_logs
      SET input_type = ?, link_source = ?, content_id = ?, input = ?, status = ?
      WHERE id = ?
    `);
    const mapSource = (raw) => {
      const s = String(raw || "").toLowerCase().trim();
      if (s === "xhs" || s === "xiaohongshu") return "xhs";
      if (s === "dy" || s === "douyin") return "dy";
      if (s === "bili" || s === "bilibili") return "bili";
      if (s === "xcf" || s === "xiachufang") return "xcf";
      if (s === "web") return "web";
      return s;
    };
    const tx = db.transaction(() => {
      for (const r of rows) {
        const k = String(r.kind || "").toLowerCase();
        let inputType = r.input_type;
        if (!inputType) {
          if (k === "camera") inputType = "camera";
          else if (k === "image" || k === "images" || k === "photo") inputType = "image";
          else if (k === "video") inputType = "video";
          else inputType = "link";
        }
        let linkSource = r.link_source;
        let contentId = r.content_id;
        if (r.url_key && r.url_key.includes(":")) {
          const idx = r.url_key.indexOf(":");
          if (!linkSource) linkSource = mapSource(r.url_key.slice(0, idx));
          if (!contentId) contentId = r.url_key.slice(idx + 1);
        }
        let nextInput = r.input || "";
        if (!nextInput && inputType === "link" && r.url_key) {
          const cached = db.prepare("SELECT source_url FROM recipe_url_cache WHERE url_key = ?").get(r.url_key);
          if (cached?.source_url) nextInput = cached.source_url;
        }
        let nextStatus = r.status;
        if (nextStatus === "nonFood") nextStatus = "non_recipe";
        else if (nextStatus === "completed") nextStatus = "uncommitted";
        upd.run(inputType, linkSource, contentId, nextInput, nextStatus, r.id);
      }
    });
    tx();
  } catch (err) {
    console.warn("[db] backfillLlmParseLogs skipped:", err.message);
  }
})();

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

function seedDefaultLlmAccountIfEmpty() {
  try {
    const count = db.prepare("SELECT COUNT(*) AS c FROM llm_accounts").get().c;
    if (count > 0) return;
    const activeCfg = db.prepare("SELECT * FROM app_configs WHERE is_active = 1 ORDER BY id DESC LIMIT 1").get();
    const envKey = String(process.env.ARK_API_KEY || activeCfg?.llm_api_key || "").trim();
    if (!envKey) return;
    const endpoint = String(
      process.env.ARK_API_ENDPOINT ||
        activeCfg?.llm_endpoint ||
        "https://ark.cn-beijing.volces.com/api/v3/chat/completions"
    ).trim();
    const modelName = String(
      activeCfg?.llm_model_name || "doubao-seed-2-0-lite-260215"
    ).trim();
    db.prepare(`
      INSERT INTO llm_accounts (
        name, provider, endpoint, model_name, api_key,
        is_active, is_enabled, priority, daily_limit, notes, created_by
      ) VALUES (?, ?, ?, ?, ?, 1, 1, 10, 0, ?, 'system')
    `).run(
      "火山方舟主账号（默认）",
      endpoint.includes("volces.com") ? "volcengine" : "custom",
      endpoint,
      modelName,
      envKey,
      "由服务端环境变量 ARK_API_KEY 自动初始化导入，可在此直接更换 Key 或新增备用账号"
    );
  } catch (err) {
    console.warn("[db] seedDefaultLlmAccountIfEmpty skipped:", err.message);
  }
}

seedDefaultLlmAccountIfEmpty();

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

