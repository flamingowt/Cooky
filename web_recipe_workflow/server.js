const http = require('http');
const fs = require('fs');
const path = require('path');
const url = require('url');
const { execSync } = require('child_process');

const PORT = 3888;
const BASE_DIR = __dirname;
const STORAGE_DIR = path.join(BASE_DIR, 'storage');
const SCRIPTS_DIR = path.join(BASE_DIR, 'scripts');
const PUBLIC_DIR = path.join(BASE_DIR, 'public');

const DOUBAO_ENDPOINT = 'https://ark.cn-beijing.volces.com/api/v3/chat/completions';
const DOUBAO_MODEL = 'doubao-seed-2-1-lite-260915';
const PROMPT_VERSION = '2026.11.v7';

function loadArkApiKey() {
    if (process.env.ARK_API_KEY && process.env.ARK_API_KEY.trim()) {
        return process.env.ARK_API_KEY.trim();
    }
    const xcconfigPath = path.resolve(BASE_DIR, '../Cooky/Secrets.xcconfig');
    if (fs.existsSync(xcconfigPath)) {
        const content = fs.readFileSync(xcconfigPath, 'utf-8');
        const match = content.match(/^\s*ARK_API_KEY\s*=\s*(.+?)\s*$/m);
        if (match && match[1]) {
            return match[1].trim();
        }
    }
    return '';
}

function extractJSONObject(raw) {
    let text = String(raw || '').trim();
    if (text.startsWith('```json')) text = text.slice(7);
    else if (text.startsWith('```')) text = text.slice(3);
    if (text.endsWith('```')) text = text.slice(0, -3);
    text = text.trim();
    const start = text.indexOf('{');
    const end = text.lastIndexOf('}');
    if (start !== -1 && end !== -1 && end > start) {
        return text.slice(start, end + 1);
    }
    return text;
}

function prepareImageDataUri(imagePath, tmpDir) {
    const tmpOut = path.join(tmpDir, `vlm_${path.basename(imagePath, path.extname(imagePath))}.jpg`);
    try {
        execSync(`sips -s format jpeg -s formatOptions 80 -Z 1280 "${imagePath}" --out "${tmpOut}" >/dev/null 2>&1`, {
            timeout: 15000
        });
        const buf = fs.readFileSync(tmpOut);
        return `data:image/jpeg;base64,${buf.toString('base64')}`;
    } catch (_) {
        const buf = fs.readFileSync(imagePath);
        return `data:image/jpeg;base64,${buf.toString('base64')}`;
    }
}

[STORAGE_DIR, SCRIPTS_DIR, PUBLIC_DIR].forEach(dir => {
    if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
});

function parseJsonBody(req) {
    return new Promise((resolve, reject) => {
        let body = '';
        req.on('data', chunk => { body += chunk; });
        req.on('end', () => {
            try {
                resolve(body ? JSON.parse(body) : {});
            } catch (err) {
                reject(err);
            }
        });
        req.on('error', reject);
    });
}

function generatePromptForMedia({ title = '烹饪菜谱', timelineText = '', sheetNames = [], duration = 0, isImages = false, noteDesc = '' }) {
    const postSection = noteDesc && noteDesc.trim()
        ? `\n\n# 原帖标题与正文文案\n${noteDesc.trim().slice(0, 2000)}`
        : '';

    const mediaMetaSection = isImages
        ? `\n\n# 素材说明\n- 素材类型: 图文菜谱笔记（${sheetNames.length} 张时序拼图，每张图片标有 #01 图、#02 图...）`
        : `\n\n# 素材说明\n- 素材类型: 烹饪短视频（总时长约 ${Number(duration || 0).toFixed(1)} 秒，采样大图 ${sheetNames.length} 张: ${sheetNames.join(', ')}，每格标有秒数时间戳）`;

    const ocrSection = `\n\n# 实时素材 OCR 时间轴日志:\n${(timelineText || '(无 OCR 文本)').slice(0, 3500)}`;

    const appPromptV7 = `# Role
你是一位精通中西方烹饪与烘焙工艺的美食主编兼视觉导演，同时具备出版级印前质检能力。请综合分析输入的「原帖标题与正文文案（小红书/抖音/B站等）」、「素材时序网格图」与「OCR 字幕时间轴日志」，提取并规整出一份符合手机 App 极致排版的标准菜谱 JSON。

# Core Rules & Task Guidelines
## 0. 【前置守门】输入内容属性判断
- 首先必须结合画面与原帖正文判断输入内容是否为「食物 / 烹饪 / 菜谱相关」：
  - 若判定为「非食物类」（如风景、穿搭、数码、宠物搞笑、纯日常记录、人物自拍等与饮食或烹饪无关的内容）：
    - 严格仅输出纯 JSON：{"category": "非食物", "reason": "简短说明原因，15~25字，例如：内容为宠物日常照片，未包含食物或菜谱信息"}，流程立即终止。
  - 若判定为「食物类」，继续执行下方任务。

## 1. 多源信息融合（原帖文字 + 画面/OCR 深度互补）
- 当输入包含「# 原帖标题与正文文案」时，**必须优先逐字分析正文是否包含配料清单、具体用量（克/勺/个）、调料配比、腌制/炖煮时长、火候温度及制作步骤**：
  - **配料融合**：将「原帖正文提及的配料」与「画面/OCR 出现的配料」取**并集去重**；正文中明确写出的克重或勺数必须保留真实用量并标记 "is_estimated": false，严禁漏掉正文里写明但画面一闪而过的调料或配菜。
  - **步骤融合**：若原帖正文已完整写出制作过程，必须以正文的真实工序为骨架，同时结合画面/网格图补充细节并匹配最贴近的关键帧 frame_spec（若某文字步骤在画面中未出现，可留空 ""，严禁丢弃正文里的关键步骤！）。
  - **场景判定**：只要「原帖正文」或「画面/OCR」任意一方包含了真实制作过程，均属于 **场景 A**（"is_ai_generated": false）；**仅当画面和原帖正文里均完全没有做法步骤**（例如只发了成品图 + 一句“太好吃了”）时，才进入 **场景 B**（"is_ai_generated": true）。

## 2. 真实工序自然切分（按实际过程划分，不超过 15 步）
- 输入图片按 #01 图、#02 图... 编号排列（视频关键帧按时间轴 0.6、8.5 标注）。
- 步骤数量根据实际烹饪过程自然划分：原则是能说清楚做的过程、不遗漏关键步骤，但最多不超过 15 步（简单快手菜可 3~5 步，复杂菜肴 6~15 步，严禁超过 15 步）。
- 场景 A（输入画面或原帖文字中已包含制作过程）：
  - 严格将 "is_ai_generated" 设为 false；
  - 严格依据原帖文字步骤、画面实际动作与 OCR 字幕时序切分工序，每步选取动作最清晰的关键帧 frame_spec；图片模式格式为 \`step01:img_02@0.10,0.20,0.80,0.65\`（或仅 \`step01:img_02\`），视频模式格式为 \`step01:8.5@0.10,0.20,0.80,0.65\`；若某步无明确对应画面，frame_spec 传空字符串 ""，严禁强行编造无关时间点。
- 场景 B（输入画面和文字中均不包含制作步骤，例如仅有一张成品菜/食材照片或只有菜名）：
  - 严格将 "is_ai_generated" 设为 true；
  - 识别画面中的菜品或食材后，结合自身烹饪专业知识补充完整、具体、可落地的文字制作步骤（不超过 15 步）；
  - 步骤无需配图，每步的 frame_spec 直接置空传空字符串 ""；
  - 所有食材用量标记为估算："is_estimated": true；
  - 封面图 cover_frame 选用成品优质图片，图片模式 spec 格式为 \`cover_main:img_01@x,y,w,h\` 或 \`cover_main:img_01\`。
- 每步必须包含：number("01", "02"...), stage("prep" 或 "cook"), title(≤12字), duration_badge, text, frame_spec。
- 🔪🔥【备菜与制作两阶段划分铁律】：
  - 必须将所有步骤明确划分为两个连续阶段，先输出全部 "stage": "prep"（备菜准备：食材清洗、去皮改刀、腌制抓匀、泡发、焯水、调配料汁等下锅前准备），再输出全部 "stage": "cook"（下锅制作：热锅爆香、翻炒煎炸、炖煮焖烤、调味收汁、装盘出锅等烹饪动作）；
  - 步骤 number 仍保持全局顺延（如备菜 01、02，制作 03、04...）；
  - 步骤 text 中凡是涉及耗时动作（如腌制 15 分钟、小火炖 20 分钟、焯水 2 分钟），请尽量写明具体分钟/秒数，方便 App 一键启动计时器。
- 🚫【去掉原片要点】：步骤中不要输出任何 tip 提示。

## 3. 原片未提及信息常识估算法则
- 难度：Easy / Medium / Chef
- 时间：纯快炒 10m/15m，腌制加炒 20m/25m，大菜慢炖 35m+
- 热量卡路里：清爽 350~450，荤素面食 550~680，重油 750~900
- 用量标识：真实提取（来自画面、OCR 或原帖正文）用 "is_estimated": false，估算用 "is_estimated": true 并标注类似 "/ 200g (估)"。

## 4. 严厉禁令与食材标准命名
- 🚫【禁止脑补食材】：原帖文字与画面均未出现、未使用的食材严禁捏造添加！
- 🚫【不要抽取 Rating】：禁止输出 rating 相关字段。
- 🏷️【标准食材名】：食材 name 必须使用简洁通用的中文标准名（如“牛肉”“五花肉”“鸡蛋”“西红柿”“大蒜”“生抽”），去掉“精选”“农家”“新鲜”“去皮”“切丁”等修饰词（修饰词可写在步骤 text 中）；同一食材不要在 main / auxiliary / seasonings 中重复出现。

## 5. 食材数量与调料配比量化铁律
- 📐 食材数量 (metrics.ingredient_count)：严格等于「主料品类数 + 辅料品类数」（绝不包含调料）！
- 📏 调料配比严格量化对齐 (ratio 0.10 ~ 1.00)：
  - 不要输出任何颜色字段，系统统一赋予固定颜色；
  - 同一单位勺数长度必须一致：适量/少许=0.20，1勺=0.45，2勺=0.80，3勺及以上=1.00；
  - 配料与调料（seasonings）请按烹饪步骤中「首次下锅/使用的先后顺序」从上到下排列，方便用户边做边顺手拿取。

## 6. 主厨复盘 (Chef's Notes)
优先提炼原帖正文中的避坑/火候秘诀，补充整理为 2~3 条实用建议。

# Output JSON Format (仅输出纯 JSON)
{
  "is_ai_generated": false,
  "name": "菜谱中文名",
  "englishName": "English Name",
  "subtitle": "一句话卖点副标题",
  "description": "菜品风味故事与口感详述 (约80-120字)",
  "cover_frame": { "spec": "${isImages ? 'cover_main:img_01' : 'cover_main:0.6'}", "description": "装盘成品镜头" },
  "metrics": {
    "difficulty": "Medium",
    "time": "20m",
    "ingredient_count": 6,
    "calories": "630"
  },
  "ingredients": {
    "main": [ { "name": "<主料标准中文名>", "english": "<English Name>", "amount": "<用量>", "is_estimated": false } ],
    "auxiliary": [ { "name": "<辅料标准中文名>", "english": "<English Name>", "amount": "<用量>", "is_estimated": false } ],
    "seasonings": [ { "name": "<调料标准中文名>", "english": "<English Name>", "amount": "<用量>", "ratio": 0.45 } ]
  },
  "steps": [
    {
      "number": "01",
      "stage": "prep",
      "title": "<本步精炼标题，不超过12字>",
      "duration_badge": "▸ <动作或耗时简述>",
      "text": "<结合原帖正文、画面与OCR提取的本步具体做法>",
      "frame_spec": "${isImages ? 'step01:img_02@0.10,0.20,0.80,0.65' : 'step01:8.5@0.10,0.20,0.80,0.65'}"
    }
  ],
  "chefs_notes": [ "<针对本道菜火候、调味或处理的关键实用建议>" ]
}`;

    return appPromptV7 + mediaMetaSection + postSection + ocrSection;
}

function getDemoRecipeData() {
    return {
        "name": "西北番茄牛肉炒面片",
        "englishName": "Northwestern Stir-Fried Dough Drop Noodles with Beef",
        "subtitle": "劲道爽滑 · 茄汁浓郁挂汁",
        "description": "精选筋道面片现揪现煮，牛里脊薄切上浆锁水，大火爆出红油辣香，配以鲜番茄熬出的浓厚原汁，面片吸饱汤汁，酸辣咸香过瘾。",
        "cover_frame": {
            "spec": "cover_main:0.6",
            "description": "成品盛盘特写镜头"
        },
        "metrics": {
            "difficulty": "Medium",
            "time": "20m",
            "ingredient_count": 6,
            "calories": "630"
        },
        "ingredients": {
            "main": [
                { "name": "面片坯", "english": "Dough Drops", "amount": "250g", "is_estimated": true },
                { "name": "牛里脊", "english": "Beef Tenderloin", "amount": "200g", "is_estimated": true }
            ],
            "auxiliary": [
                { "name": "西红柿", "english": "Tomato", "amount": "2个", "is_estimated": false },
                { "name": "洋葱", "english": "Onion", "amount": "半个", "is_estimated": false },
                { "name": "青椒", "english": "Green Pepper", "amount": "1个", "is_estimated": false },
                { "name": "葱姜蒜", "english": "Aromatics", "amount": "适量", "is_estimated": false }
            ],
            "seasonings": [
                { "name": "生抽", "english": "Light soy sauce", "amount": "2勺", "ratio": 0.80 },
                { "name": "老抽", "english": "Dark soy sauce", "amount": "1勺", "ratio": 0.45 },
                { "name": "辣椒面", "english": "Chili flakes", "amount": "1勺", "ratio": 0.45 },
                { "name": "白胡椒、十三香", "english": "White pepper, spices", "amount": "适量", "ratio": 0.20 }
            ]
        },
        "steps": [
            {
                "number": "01",
                "title": "牛肉切片抓拌上浆",
                "duration_badge": "▸ 腌制 15 分钟 (00:04 - 00:10)",
                "text": "牛里脊逆纹切薄片，加入生抽、老抽、白胡椒抓匀，淋食用油锁水腌制。",
                "frame_spec": "step01:8.5@0.10,0.20,0.80,0.65"
            },
            {
                "number": "02",
                "title": "沸水揪面片过凉",
                "duration_badge": "▸ 水开揪面 (00:14 - 00:17)",
                "text": "锅中水沸腾后揪入面片，大火煮熟后捞出过凉水沥干备用。",
                "frame_spec": "step02:15.5@0.10,0.20,0.80,0.65"
            },
            {
                "number": "03",
                "title": "滑炒牛肉变色盛出",
                "duration_badge": "▸ 热油滑炒 (00:18 - 00:22)",
                "text": "起锅烧油，油热放入腌好的牛肉，快速大火翻炒至变色立即控油盛出。",
                "frame_spec": "step03:20.5@0.10,0.20,0.80,0.65"
            },
            {
                "number": "04",
                "title": "爆香料头炒红油",
                "duration_badge": "▸ 爆出香味 (00:22 - 00:27)",
                "text": "锅留底油放入葱姜蒜末爆香，加入一大勺上色辣椒面翻炒出诱人红油。",
                "frame_spec": "step04:25.5@0.10,0.20,0.80,0.65"
            },
            {
                "number": "05",
                "title": "煸炒番茄熬出浓汤",
                "duration_badge": "▸ 熬出茄汁 (00:28 - 00:31)",
                "text": "倒入去皮西红柿丁大火翻炒，利用酸性与红油结合，翻炒出浓郁沙沙汤汁。",
                "frame_spec": "step05:29.5@0.10,0.20,0.80,0.65"
            },
            {
                "number": "06",
                "title": "下入配菜与综合调料",
                "duration_badge": "▸ 复合调味 (00:32 - 00:36)",
                "text": "放入其余配菜翻炒，加入生抽、老抽、花椒粉、十三香、盐与鸡精翻炒均匀。",
                "frame_spec": "step06:34.5@0.10,0.20,0.80,0.65"
            },
            {
                "number": "07",
                "title": "淋入面汤下煮熟面片",
                "duration_badge": "▸ 煮汤融合 (00:37 - 00:40)",
                "text": "锅中淋入少许煮面原汤，倒入沥干的面片与牛肉，大火快速翻炒裹匀汤汁。",
                "frame_spec": "step07:38.5@0.10,0.20,0.80,0.65"
            },
            {
                "number": "08",
                "title": "收汁出锅成品装盘",
                "duration_badge": "▸ 翻炒出锅 (00:41 - 00:44)",
                "text": "大火翻匀收汁，面片吸饱红亮鲜浓汤汁，盛入盘中即可趁热享用。",
                "frame_spec": "step08:43.0@0.05,0.15,0.90,0.70"
            }
        ],
        "chefs_notes": [
            "面片切忌煮过头，大火煮至八分熟断生捞出过冷水，炒制时才筋道耐嚼不易坨烂。",
            "西红柿去皮切小丁，先加少许盐大火煸出浓郁沙汁，再下面片吸收原汁最入味。",
            "牛肉滑炒时间不要超过30秒，变色即起锅，最后一步合炒让余温加热，保持极嫩口感。"
        ]
    };
}

const server = http.createServer(async (req, res) => {
    const parsedUrl = url.parse(req.url, true);
    const pathname = parsedUrl.pathname;

    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type');

    if (req.method === 'OPTIONS') {
        res.writeHead(204);
        return res.end();
    }

    try {
        if (pathname === '/api/process' && req.method === 'POST') {
            const body = await parseJsonBody(req);
            let { videoSource, inputType } = body;
            
            const sessionId = 'session_' + Date.now();
            const sessionDir = path.join(STORAGE_DIR, sessionId);
            fs.mkdirSync(sessionDir, { recursive: true });

            let isImagesMode = false;
            let noteDesc = '';
            let resolvedVideoPath = '';
            let imageFiles = [];

            if (inputType === 'sample' || !videoSource) {
                const defaultSample = '/Users/dufangchi/Desktop/炒面片.mov';
                if (!fs.existsSync(defaultSample)) {
                    return res.writeHead(400, { 'Content-Type': 'application/json' })
                        .end(JSON.stringify({ error: '系统未找到测试视频：' + defaultSample }));
                }
                resolvedVideoPath = defaultSample;
            } else if (inputType === 'url') {
                console.log(`Resolving media from URL input: ${videoSource}`);
                const resolverScript = path.join(SCRIPTS_DIR, 'media_resolver.py');
                let resolveResult;
                try {
                    const rawOutput = execSync(`python3 "${resolverScript}" "${videoSource.replace(/"/g, '\\"')}" "${sessionDir}"`, {
                        encoding: 'utf-8',
                        timeout: 25000
                    });
                    resolveResult = JSON.parse(rawOutput.trim());
                } catch (resErr) {
                    return res.writeHead(400, { 'Content-Type': 'application/json' })
                        .end(JSON.stringify({ error: '解析失败: ' + resErr.message }));
                }

                if (resolveResult.error) {
                    return res.writeHead(400, { 'Content-Type': 'application/json' })
                        .end(JSON.stringify({ error: resolveResult.error }));
                }

                if (resolveResult.type === 'images') {
                    isImagesMode = true;
                    imageFiles = resolveResult.image_paths || [];
                    noteDesc = resolveResult.desc || '';
                } else if (resolveResult.type === 'video') {
                    resolvedVideoPath = resolveResult.video_path;
                    noteDesc = resolveResult.desc || '';
                }
            } else if (inputType === 'upload' && body.videoBase64) {
                const isImg = body.fileType && body.fileType.startsWith('image/');
                if (isImg) {
                    isImagesMode = true;
                    const destImg = path.join(sessionDir, 'img_01.jpg');
                    fs.writeFileSync(destImg, Buffer.from(body.videoBase64, 'base64'));
                    imageFiles = [destImg];
                } else {
                    const destVideo = path.join(sessionDir, 'uploaded_video.mp4');
                    fs.writeFileSync(destVideo, Buffer.from(body.videoBase64, 'base64'));
                    resolvedVideoPath = destVideo;
                }
            }

            let meta = {};
            let timelineText = '';

            if (isImagesMode && imageFiles.length > 0) {
                const stitchScript = path.join(SCRIPTS_DIR, 'stitch_images.swift');
                const quotedImgs = imageFiles.map(p => `"${p}"`).join(' ');
                execSync(`swift "${stitchScript}" "${sessionDir}" ${quotedImgs}`, { encoding: 'utf-8', timeout: 30000 });

                const metaFile = path.join(sessionDir, 'meta.json');
                meta = fs.existsSync(metaFile) ? JSON.parse(fs.readFileSync(metaFile, 'utf-8')) : {};
                const timelineFile = path.join(sessionDir, 'timeline.txt');
                timelineText = fs.existsSync(timelineFile) ? fs.readFileSync(timelineFile, 'utf-8') : '';
            } else {
                if (!resolvedVideoPath || !fs.existsSync(resolvedVideoPath)) {
                    return res.writeHead(400, { 'Content-Type': 'application/json' })
                        .end(JSON.stringify({ error: '视频文件不存在或下载不完整' }));
                }

                const fstat = fs.statSync(resolvedVideoPath);
                if (fstat.size < 50000) {
                    return res.writeHead(400, { 'Content-Type': 'application/json' })
                        .end(JSON.stringify({ error: '下载到的视频文件异常（小于50KB），可能链接被平台拦截。请直接上传本地视频或使用内置示例测试！' }));
                }

                fs.writeFileSync(path.join(sessionDir, 'video_path.txt'), resolvedVideoPath);
                const sampleScript = path.join(SCRIPTS_DIR, 'sample_and_sheet.swift');
                execSync(`swift "${sampleScript}" "${resolvedVideoPath}" "${sessionDir}" 3`, {
                    encoding: 'utf-8',
                    timeout: 45000
                });

                const metaFile = path.join(sessionDir, 'meta.json');
                meta = fs.existsSync(metaFile) ? JSON.parse(fs.readFileSync(metaFile, 'utf-8')) : {};
                const timelineFile = path.join(sessionDir, 'timeline.txt');
                timelineText = fs.existsSync(timelineFile) ? fs.readFileSync(timelineFile, 'utf-8') : '';
            }

            const sheetUrls = (meta.sheets || []).map(sheet => `/storage/${sessionId}/${sheet}`);
            const prompt = generatePromptForMedia({
                title: isImagesMode ? '图文菜谱笔记' : path.basename(resolvedVideoPath),
                timelineText,
                sheetNames: meta.sheets || [],
                duration: meta.duration || 0,
                isImages: isImagesMode,
                noteDesc
            });

            return res.writeHead(200, { 'Content-Type': 'application/json' })
                .end(JSON.stringify({
                    sessionId,
                    isImages: isImagesMode,
                    duration: meta.duration || 0,
                    totalFrames: meta.totalFrames || meta.totalImages || 0,
                    sheets: sheetUrls,
                    prompt,
                    demoRecipe: getDemoRecipeData()
                }));
        }

        if (pathname === '/api/call-doubao' && req.method === 'POST') {
            const body = await parseJsonBody(req);
            const { sessionId, prompt } = body;
            if (!sessionId || !prompt) {
                return res.writeHead(400, { 'Content-Type': 'application/json' })
                    .end(JSON.stringify({ error: '缺少 sessionId 或 prompt' }));
            }

            const apiKey = loadArkApiKey();
            if (!apiKey) {
                return res.writeHead(500, { 'Content-Type': 'application/json' })
                    .end(JSON.stringify({ error: '未读取到 ARK_API_KEY（请检查 Cooky/Secrets.xcconfig 或环境变量）' }));
            }

            const sessionDir = path.join(STORAGE_DIR, sessionId);
            const metaFile = path.join(sessionDir, 'meta.json');
            const meta = fs.existsSync(metaFile) ? JSON.parse(fs.readFileSync(metaFile, 'utf-8')) : {};
            const sheets = Array.isArray(meta.sheets) ? meta.sheets : [];

            const contentItems = [{ type: 'text', text: prompt }];
            for (const sheetName of sheets) {
                const sheetPath = path.join(sessionDir, sheetName);
                if (fs.existsSync(sheetPath)) {
                    const dataUri = prepareImageDataUri(sheetPath, sessionDir);
                    contentItems.push({
                        type: 'image_url',
                        image_url: { url: dataUri }
                    });
                }
            }

            const startTime = Date.now();
            const arkResp = await fetch(DOUBAO_ENDPOINT, {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json',
                    'Authorization': `Bearer ${apiKey}`
                },
                body: JSON.stringify({
                    model: DOUBAO_MODEL,
                    messages: [{ role: 'user', content: contentItems }],
                    temperature: 0.2,
                    thinking: { type: 'disabled' },
                    response_format: { type: 'json_object' }
                })
            });

            const elapsedMs = Date.now() - startTime;
            const respText = await arkResp.text();
            if (!arkResp.ok) {
                return res.writeHead(arkResp.status, { 'Content-Type': 'application/json' })
                    .end(JSON.stringify({
                        error: `豆包接口返回错误 (${arkResp.status}): ${respText.slice(0, 400)}`,
                        elapsedMs
                    }));
            }

            const arkJson = JSON.parse(respText);
            const rawContent = arkJson?.choices?.[0]?.message?.content || '';
            const cleanJsonStr = extractJSONObject(rawContent);
            let parsedJson = null;
            try {
                parsedJson = JSON.parse(cleanJsonStr);
            } catch (_) {
                parsedJson = null;
            }

            return res.writeHead(200, { 'Content-Type': 'application/json' })
                .end(JSON.stringify({
                    success: true,
                    model: DOUBAO_MODEL,
                    promptVersion: PROMPT_VERSION,
                    elapsedMs,
                    usage: arkJson.usage || null,
                    rawContent: cleanJsonStr || rawContent,
                    parsedJson
                }));
        }

        if (pathname === '/api/extract-and-render' && req.method === 'POST') {
            const body = await parseJsonBody(req);
            const { sessionId, recipeJson } = body;
            
            if (!sessionId || !recipeJson) {
                return res.writeHead(400, { 'Content-Type': 'application/json' })
                    .end(JSON.stringify({ error: 'Missing sessionId or recipeJson' }));
            }

            const sessionDir = path.join(STORAGE_DIR, sessionId);
            const cropsDir = path.join(sessionDir, 'crops');
            fs.mkdirSync(cropsDir, { recursive: true });

            const metaFile = path.join(sessionDir, 'meta.json');
            const meta = fs.existsSync(metaFile) ? JSON.parse(fs.readFileSync(metaFile, 'utf-8')) : {};
            const isImagesMode = meta.type === 'images';

            if (!isImagesMode) {
                const videoPathFile = path.join(sessionDir, 'video_path.txt');
                const targetVideoPath = fs.existsSync(videoPathFile) 
                    ? fs.readFileSync(videoPathFile, 'utf-8').trim()
                    : '/Users/dufangchi/Desktop/炒面片.mov';

                const specs = [];
                if (recipeJson.cover_frame && recipeJson.cover_frame.spec) {
                    specs.push(recipeJson.cover_frame.spec);
                }
                if (Array.isArray(recipeJson.steps)) {
                    recipeJson.steps.forEach((st, idx) => {
                        if (st.frame_spec && st.frame_spec.trim() !== '') {
                            specs.push(st.frame_spec.trim());
                        }
                    });
                }

                if (specs.length > 0) {
                    const extractScript = path.join(SCRIPTS_DIR, 'extract_keyframes.swift');
                    const quotedSpecs = specs.map(s => `"${s}"`).join(' ');
                    try {
                        execSync(`swift "${extractScript}" "${targetVideoPath}" "${cropsDir}" ${quotedSpecs}`, {
                            encoding: 'utf-8',
                            timeout: 30000
                        });
                    } catch (err) {
                        console.error('Extract error:', err.message);
                    }
                }

                const coverSpec = recipeJson.cover_frame ? recipeJson.cover_frame.spec : 'cover_main:0.6';
                const coverName = coverSpec ? coverSpec.split(':')[0] : 'cover_main';
                recipeJson.cover_image_url = `/storage/${sessionId}/crops/${coverName}.jpg`;

                if (Array.isArray(recipeJson.steps)) {
                    recipeJson.steps.forEach((st, idx) => {
                        if (st.frame_spec && st.frame_spec.trim() !== '') {
                            const stepName = st.frame_spec.trim().split(':')[0];
                            st.image_url = `/storage/${sessionId}/crops/${stepName}.jpg`;
                        } else {
                            st.image_url = null; // 纯食物无制作过程，步骤不配图
                        }
                    });
                }
            } else {
                const coverSpec = recipeJson.cover_frame?.spec || 'cover_main:img_01';
                const coverMatch = coverSpec.match(/img_(\d+)/);
                const coverIdx = coverMatch ? Math.min(Number(coverMatch[1]), meta.totalImages || 1) : 1;
                recipeJson.cover_image_url = `/storage/${sessionId}/img_${String(coverIdx).padStart(2, '0')}.jpg`;
                if (Array.isArray(recipeJson.steps)) {
                    recipeJson.steps.forEach((st) => {
                        const spec = (st.frame_spec || '').trim();
                        if (!spec) {
                            st.image_url = null;
                            return;
                        }
                        const m = spec.match(/img_(\d+)/);
                        const imgIdx = m ? Math.min(Number(m[1]), meta.totalImages || 1) : 1;
                        st.image_url = `/storage/${sessionId}/img_${String(imgIdx).padStart(2, '0')}.jpg`;
                    });
                }
            }

            return res.writeHead(200, { 'Content-Type': 'application/json' })
                .end(JSON.stringify({
                    success: true,
                    recipe: recipeJson
                }));
        }

        if (pathname.startsWith('/storage/')) {
            const relPath = pathname.replace('/storage/', '');
            const filePath = path.join(STORAGE_DIR, relPath);
            if (fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
                const ext = path.extname(filePath).toLowerCase();
                const mimeTypes = {
                    '.jpg': 'image/jpeg',
                    '.jpeg': 'image/jpeg',
                    '.png': 'image/png',
                    '.mp4': 'video/mp4',
                    '.mov': 'video/quicktime',
                    '.txt': 'text/plain; charset=utf-8',
                    '.json': 'application/json'
                };
                res.writeHead(200, { 'Content-Type': mimeTypes[ext] || 'application/octet-stream' });
                return fs.createReadStream(filePath).pipe(res);
            } else {
                res.writeHead(404);
                return res.end('File not found');
            }
        }

        let filePath = path.join(PUBLIC_DIR, pathname === '/' ? 'index.html' : pathname);
        if (fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
            const ext = path.extname(filePath).toLowerCase();
            const mimeTypes = {
                '.html': 'text/html; charset=utf-8',
                '.css': 'text/css; charset=utf-8',
                '.js': 'application/javascript; charset=utf-8'
            };
            res.writeHead(200, { 'Content-Type': mimeTypes[ext] || 'text/plain' });
            return fs.createReadStream(filePath).pipe(res);
        }

        res.writeHead(404);
        res.end('Not found');
    } catch (e) {
        console.error('Server error:', e);
        res.writeHead(500, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: e.message }));
    }
});

server.listen(PORT, () => {
    const hasKey = Boolean(loadArkApiKey());
    console.log(`🍳 MealColl 菜谱工作流测试台已启动 (Port ${PORT} · Prompt ${PROMPT_VERSION} · Model ${DOUBAO_MODEL} · API Key: ${hasKey ? 'OK' : 'MISSING'})`);
});
