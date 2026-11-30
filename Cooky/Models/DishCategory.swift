import Foundation

public struct DishCategory: Identifiable, Hashable, Codable {
    public let id: String
    public let name: String
    public let englishName: String
    public let subtitle: String
    public let updatedTimeAgo: String
    public let iconName: String
    public let dishes: [Dish]
    
    public var count: Int {
        dishes.count
    }
    
    public init(
        id: String,
        name: String,
        englishName: String,
        subtitle: String,
        updatedTimeAgo: String,
        iconName: String,
        dishes: [Dish]
    ) {
        self.id = id
        self.name = name
        self.englishName = englishName
        self.subtitle = subtitle
        self.updatedTimeAgo = updatedTimeAgo
        self.iconName = iconName
        self.dishes = dishes
    }
}

extension DishCategory {
    public static let sampleCategories: [DishCategory] = [
        // MARK: - 1. 米饭精选 (4 道)
        DishCategory(
            id: "rice",
            name: "米饭精选",
            englishName: "Classic Rice Bowls",
            subtitle: "粒粒香浓 · 碳水带来的纯粹治愈",
            updatedTimeAgo: "刚刚",
            iconName: "takeoutbag.and.cup.and.straw.fill",
            dishes: [
                Dish(
                    id: "preset_01",
                    name: "番茄肥牛滑蛋饭",
                    englishName: "Tomato Beef & Soft Egg Rice",
                    categoryId: "rice",
                    imageName: "preset_01_cover",
                    subtitle: "酸甜浓汁裹满肥牛与嫩滑金黄蛋云",
                    description: "熟透沙瓤番茄炒出浓稠红亮汤汁，与10秒快焯的嫩滑肥牛卷和蓬松滑蛋合锅焖煮收汁，浇在热气腾腾的米饭上，每一口都鲜甜满足。",
                    tag: "人气必做",
                    rating: 4.9,
                    cookingTime: "15 分钟",
                    calories: "620 kcal",
                    ingredients: ["肥牛卷", "西红柿", "鸡蛋", "米饭", "大蒜", "小葱"],
                    flavor: "酸甜浓郁 · 滑嫩",
                    customMainIngredients: [
                        DishIngredientItem(name: "肥牛卷", english: "Beef Slices", amount: "200g", imageName: ""),
                        DishIngredientItem(name: "西红柿", english: "Tomato", amount: "2个", imageName: ""),
                        DishIngredientItem(name: "鸡蛋", english: "Egg", amount: "2个", imageName: ""),
                        DishIngredientItem(name: "米饭", english: "Rice", amount: "1碗", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "大蒜", english: "Garlic", amount: "3瓣", imageName: ""),
                        DishIngredientItem(name: "小葱", english: "Scallion", amount: "2根", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "番茄酱", english: "Ketchup", amount: "2勺", ratio: 0.80, colorHex: 0xC84B31),
                        DishSeasoningItem(name: "生抽", english: "Light Soy", amount: "1.5勺", ratio: 0.62, colorHex: 0x5C3A28),
                        DishSeasoningItem(name: "蚝油", english: "Oyster Sauce", amount: "1勺", ratio: 0.45, colorHex: 0x4A3B32),
                        DishSeasoningItem(name: "白糖", english: "Sugar", amount: "半勺", ratio: 0.25, colorHex: 0xD99B26),
                        DishSeasoningItem(name: "盐", english: "Salt", amount: "少许", ratio: 0.20, colorHex: 0x544E49)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "西红柿顶部划十字开水烫 30 秒去皮切小丁；鸡蛋加少许盐打散；大蒜切末、小葱切葱花备用。", imageName: "preset_01_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "锅中烧水至微沸，下入肥牛卷焯烫 10 秒刚变色立刻用漏勺捞出沥干，避免焯老。", imageName: "preset_01_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "热锅少油先将打散的鸡蛋滑炒至七分熟嫩蛋块盛出；留底油炒香大蒜末，下西红柿丁加少许盐按压翻炒 2 分钟出浓红沙汁，调入番茄酱、生抽、蚝油与白糖拌匀。", imageName: "preset_01_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "倒入肥牛卷与滑嫩鸡蛋小火焖煮 1 分钟裹满浓汁，撒上小葱花直接淋在热米饭上即可。", imageName: "preset_01_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "肥牛卷水微沸下锅焯 10 秒变色即捞出，肉质才会保持极嫩不柴。",
                        "炒番茄时先放一点点盐，可以加速番茄脱水出沙，汤汁更浓稠挂饭。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_02",
                    name: "照烧鸡腿饭",
                    englishName: "Teriyaki Chicken Rice",
                    categoryId: "rice",
                    imageName: "preset_02_cover",
                    subtitle: "焦脆鸡皮裹满琥珀照烧浓汁",
                    description: "去骨琵琶腿鸡皮朝下慢煎至金黄焦脆逼出鸡油，倒入蜂蜜照烧汁中小火焖煮收亮，切片铺在热米饭上，配翠绿西兰花与溏心蛋，还原日式定食风味。",
                    tag: "主厨招牌",
                    rating: 4.9,
                    cookingTime: "20 分钟",
                    calories: "640 kcal",
                    ingredients: ["鸡腿", "米饭", "西兰花", "鸡蛋", "生姜", "白芝麻"],
                    flavor: "咸甜焦香 · 多汁",
                    customMainIngredients: [
                        DishIngredientItem(name: "鸡腿", english: "Chicken Thigh", amount: "2只", imageName: ""),
                        DishIngredientItem(name: "米饭", english: "Rice", amount: "1碗", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "西兰花", english: "Broccoli", amount: "80g", imageName: ""),
                        DishIngredientItem(name: "鸡蛋", english: "Egg", amount: "1个", imageName: ""),
                        DishIngredientItem(name: "生姜", english: "Ginger", amount: "3片", imageName: ""),
                        DishIngredientItem(name: "白芝麻", english: "Sesame", amount: "少许", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "生抽", english: "Light Soy", amount: "2勺", ratio: 0.80, colorHex: 0x5C3A28),
                        DishSeasoningItem(name: "料酒", english: "Cooking Wine", amount: "2勺", ratio: 0.80, colorHex: 0xD99B26),
                        DishSeasoningItem(name: "蜂蜜", english: "Honey", amount: "1.5勺", ratio: 0.62, colorHex: 0xE0A314),
                        DishSeasoningItem(name: "老抽", english: "Dark Soy", amount: "半勺", ratio: 0.25, colorHex: 0x3D2B1F)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "鸡腿去骨在肉厚处划两刀，加生姜片与半勺料酒抓匀腌 10 分钟；碗中调匀生抽、老抽、剩余料酒与蜂蜜制成照烧汁；西兰花切小朵焯熟，鸡蛋沸水煮 6 分半钟过冰水剥壳对半切开。", imageName: "preset_02_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "不粘锅刷薄油，捡去生姜片将鸡腿鸡皮朝下小火慢煎 4 分钟逼出鸡油至表皮金黄焦脆，翻面再煎 2 分钟。", imageName: "preset_02_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "倒入照烧汁与半碗清水，盖盖中小火焖煮 6 分钟，开盖转大火收汁至琥珀色浓稠挂亮。", imageName: "preset_02_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "鸡腿切厚条整齐盖在米饭上，摆上焯水西兰花与半颗溏心鸡蛋，淋剩余酱汁撒白芝麻即可。", imageName: "preset_02_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "鸡皮朝下冷锅小火慢煎，无需多放油即可煎出酥脆焦皮并把多余油脂逼出来。",
                        "最后收汁时用勺子不断把浓汁浇在鸡皮表面，色泽会像焦糖琥珀一样发亮。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_03",
                    name: "广式腊味煲仔饭",
                    englishName: "Cantonese Claypot Rice",
                    categoryId: "rice",
                    imageName: "preset_03_cover",
                    subtitle: "焦香金黄的灵魂锅巴与醇厚腊味",
                    description: "丝苗米浸泡后入砂锅文火焖煮，铺上广式腊肠与腊肉让油脂渗入每一粒米芯，沿锅边淋油焖出酥脆金黄锅巴，开盖浇上秘制甜豉油香气四溢。",
                    tag: "经典必吃",
                    rating: 4.9,
                    cookingTime: "28 分钟",
                    calories: "680 kcal",
                    ingredients: ["丝苗米", "广式腊肠", "腊肉", "菜心", "生姜", "小葱"],
                    flavor: "咸甜焦香 · 油润",
                    customMainIngredients: [
                        DishIngredientItem(name: "丝苗米", english: "Jasmine Rice", amount: "180g", imageName: ""),
                        DishIngredientItem(name: "广式腊肠", english: "Cantonese Sausage", amount: "2根", imageName: ""),
                        DishIngredientItem(name: "腊肉", english: "Cured Pork", amount: "80g", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "菜心", english: "Choy Sum", amount: "4棵", imageName: ""),
                        DishIngredientItem(name: "生姜", english: "Ginger", amount: "少许", imageName: ""),
                        DishIngredientItem(name: "小葱", english: "Scallion", amount: "2根", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "生抽", english: "Light Soy", amount: "2勺", ratio: 0.80, colorHex: 0x5C3A28),
                        DishSeasoningItem(name: "蚝油", english: "Oyster Sauce", amount: "1勺", ratio: 0.45, colorHex: 0x4A3B32),
                        DishSeasoningItem(name: "白糖", english: "Sugar", amount: "1勺", ratio: 0.45, colorHex: 0xD99B26),
                        DishSeasoningItem(name: "香油", english: "Sesame Oil", amount: "半勺", ratio: 0.25, colorHex: 0x8C6239)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "丝苗米淘洗浸泡 20 分钟沥干；广式腊肠、腊肉斜切薄片，生姜切细丝、小葱切葱花；生抽、蚝油、白糖、香油加 2 勺温水调匀成煲仔豉油汁。", imageName: "preset_03_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "砂锅内壁刷一层薄油，放入泡好的丝苗米与 1.2 倍清水大火煮沸后转小火焖 8 分钟至表面水分收干起蜂窝孔。", imageName: "preset_03_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "铺上广式腊肠、腊肉与生姜丝，沿砂锅内壁淋一圈食用油，盖盖小火焖 8 分钟并转动锅底焖出焦香锅巴。", imageName: "preset_03_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "关火焖 3 分钟，摆入烫熟的菜心，趁热沿边浇入煲仔豉油汁并撒上小葱花拌匀即可。", imageName: "preset_03_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "丝苗米提前浸泡 20 分钟能显著缩短焖煮时间，且煮出的米饭粒粒分明不夹生。",
                        "沿锅边淋一圈油再把砂锅斜着轮流受热各 30 秒，就能轻松烤出一整张金黄酥脆的锅巴。"
                    ],
                    customDifficulty: "Medium"
                ),
                Dish(
                    id: "preset_04",
                    name: "日式咖喱蛋包饭",
                    englishName: "Japanese Curry Omurice",
                    categoryId: "rice",
                    imageName: "preset_04_cover",
                    subtitle: "滑嫩流心蛋裙与浓香醇厚日式咖喱",
                    description: "鸡腿丁与洋葱、土豆、胡萝卜慢炖至软糯，溶入浓郁日式咖喱块熬出丝绒般浓稠酱汁，搭配奶香流心嫩蛋皮盖在热米饭上，温柔治愈感拉满。",
                    tag: "治愈系",
                    rating: 4.8,
                    cookingTime: "25 分钟",
                    calories: "610 kcal",
                    ingredients: ["鸡腿", "鸡蛋", "米饭", "土豆", "胡萝卜", "洋葱", "欧芹"],
                    flavor: "甘甜微辛 · 顺滑",
                    customMainIngredients: [
                        DishIngredientItem(name: "鸡腿", english: "Chicken Thigh", amount: "180g", imageName: ""),
                        DishIngredientItem(name: "鸡蛋", english: "Egg", amount: "3个", imageName: ""),
                        DishIngredientItem(name: "米饭", english: "Rice", amount: "1碗", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "土豆", english: "Potato", amount: "1个", imageName: ""),
                        DishIngredientItem(name: "胡萝卜", english: "Carrot", amount: "半根", imageName: ""),
                        DishIngredientItem(name: "洋葱", english: "Onion", amount: "半个", imageName: ""),
                        DishIngredientItem(name: "欧芹", english: "Parsley", amount: "少许", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "咖喱块", english: "Curry Roux", amount: "2块", ratio: 0.85, colorHex: 0xB87324),
                        DishSeasoningItem(name: "牛奶", english: "Milk", amount: "2勺", ratio: 0.60, colorHex: 0x8C7B6B),
                        DishSeasoningItem(name: "黄油", english: "Butter", amount: "10g", ratio: 0.45, colorHex: 0xE0A314),
                        DishSeasoningItem(name: "黑胡椒", english: "Black Pepper", amount: "少许", ratio: 0.20, colorHex: 0x544E49)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "土豆、胡萝卜、洋葱切大小均匀的小丁；鸡腿去骨切小块加少许黑胡椒抓匀；鸡蛋加 2 勺牛奶打匀备用。", imageName: "preset_04_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "锅中融化黄油炒软洋葱与鸡腿肉，下土豆、胡萝卜翻炒后加没过食材的清水炖煮 12 分钟至软糯，关火溶入咖喱块再小火搅煮 3 分钟至浓稠。", imageName: "preset_04_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "小号不粘锅中火刷油倒入鸡蛋液，待底部凝结用筷子从外向内轻推旋转，滑炒出表面带流心的嫩滑蛋皮盖在米饭上。", imageName: "preset_04_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "沿盘边缓缓浇入热腾腾的浓稠日式咖喱酱，顶部点缀少许欧芹碎即可享用。", imageName: "preset_04_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "放咖喱块时一定要先关火待完全溶化再开小火搅拌，否则锅底容易粘锅糊底。",
                        "蛋液里加 2 勺纯牛奶，炒出来的蛋皮更加松软嫩滑且带有淡淡奶香。"
                    ],
                    customDifficulty: "Medium"
                )
            ]
        ),
        
        // MARK: - 2. 特色面食 (4 道)
        DishCategory(
            id: "noodles",
            name: "特色面食",
            englishName: "Artisanal Noodles",
            subtitle: "麦香劲道 · 浓缩汤底与手工面韵",
            updatedTimeAgo: "刚刚",
            iconName: "flame.fill",
            dishes: [
                Dish(
                    id: "preset_05",
                    name: "老上海葱油拌面",
                    englishName: "Shanghai Scallion Oil Noodles",
                    categoryId: "noodles",
                    imageName: "preset_05_cover",
                    subtitle: "焦香酥脆葱油与浓油赤酱的灵魂碰撞",
                    description: "大量青翠小葱彻底沥干水分，冷油小火慢熬出焦褐酥香的灵魂葱油，冲入生抽老抽白糖料汁咕嘟激香，拌入劲道细碱面，香气扑鼻让人停不下筷。",
                    tag: "经典快手",
                    rating: 4.9,
                    cookingTime: "15 分钟",
                    calories: "540 kcal",
                    ingredients: ["面条", "小葱", "食用油", "生抽", "老抽", "白糖"],
                    flavor: "葱香酥脆 · 咸甜",
                    customMainIngredients: [
                        DishIngredientItem(name: "面条", english: "Wheat Noodles", amount: "150g", imageName: ""),
                        DishIngredientItem(name: "小葱", english: "Scallion", amount: "100g", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "食用油", english: "Cooking Oil", amount: "80ml", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "生抽", english: "Light Soy", amount: "3勺", ratio: 1.00, colorHex: 0x5C3A28),
                        DishSeasoningItem(name: "老抽", english: "Dark Soy", amount: "1.5勺", ratio: 0.62, colorHex: 0x3D2B1F),
                        DishSeasoningItem(name: "白糖", english: "Sugar", amount: "1.5勺", ratio: 0.62, colorHex: 0xD99B26)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "小葱洗净用厨房纸彻底吸干水分，切 5 厘米长段；碗中提前调好生抽、老抽与白糖搅匀备用。", imageName: "preset_05_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "冷锅倒入 80ml 食用油下入小葱段，全程保持最小火慢熬约 8 分钟，边熬边轻翻至小葱脱水变成深焦褐色酥香。", imageName: "preset_05_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "转极小火沿锅边倒入调好的酱汁，咕嘟冒泡 20 秒激出浓郁焦糖酱香后立刻关火。", imageName: "preset_05_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "另起锅宽水将面条煮至八分熟断生捞出沥干，淋上 2 大勺葱油酱汁并放上酥脆葱段拌匀即可。", imageName: "preset_05_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "小葱必须彻底擦干水分再下锅，否则不仅会溅油，还很难熬出干爽酥脆的葱香。",
                        "一次可以多熬一点葱油装入干净玻璃罐冷藏保存，平时煮面 3 分钟就能开吃。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_06",
                    name: "西红柿鸡蛋面",
                    englishName: "Chinese Tomato Egg Noodle Soup",
                    categoryId: "noodles",
                    imageName: "preset_06_cover",
                    subtitle: "浓醇鲜红茄汁汤底配蓬松蛋云",
                    description: "每个中国家庭最温暖的治愈汤面。熟透番茄煸炒出浓厚橘红沙汁，冲入开水熬出酸甜鲜汤，滑入挂面与蓬松金黄炒蛋，连汤带面一碗见底。",
                    tag: "家常治愈",
                    rating: 4.8,
                    cookingTime: "12 分钟",
                    calories: "490 kcal",
                    ingredients: ["面条", "西红柿", "鸡蛋", "大蒜", "小葱"],
                    flavor: "酸甜鲜美 · 暖胃",
                    customMainIngredients: [
                        DishIngredientItem(name: "面条", english: "Noodles", amount: "120g", imageName: ""),
                        DishIngredientItem(name: "西红柿", english: "Tomato", amount: "2个", imageName: ""),
                        DishIngredientItem(name: "鸡蛋", english: "Egg", amount: "2个", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "大蒜", english: "Garlic", amount: "2瓣", imageName: ""),
                        DishIngredientItem(name: "小葱", english: "Scallion", amount: "2根", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "生抽", english: "Light Soy", amount: "1勺", ratio: 0.45, colorHex: 0x5C3A28),
                        DishSeasoningItem(name: "盐", english: "Salt", amount: "半勺", ratio: 0.25, colorHex: 0x544E49),
                        DishSeasoningItem(name: "白糖", english: "Sugar", amount: "少许", ratio: 0.20, colorHex: 0xD99B26),
                        DishSeasoningItem(name: "香油", english: "Sesame Oil", amount: "少许", ratio: 0.20, colorHex: 0x8C6239)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "西红柿去皮一半切丁一半切块；鸡蛋加少许盐打散；大蒜切末、小葱分葱白葱绿切好备用。", imageName: "preset_06_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "热锅宽油倒入鸡蛋液，待迅速鼓泡后轻推划散成大片蓬松金黄炒蛋，盛出备用。", imageName: "preset_06_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "锅留底油爆香大蒜末与葱白，下入西红柿加少许盐与白糖中火翻炒 2 分钟出浓红沙汁，冲入一大碗开水煮沸。", imageName: "preset_06_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "下入面条煮 3 分钟至断生，倒回炒蛋加生抽、盐调味，滴几滴香油撒上小葱花出锅。", imageName: "preset_06_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "番茄一半切丁负责炒融出浓汤，一半切块保留果肉口感，汤底层次翻倍。",
                        "炒出浓汁后一定要冲入滚烫开水，番茄汤色才会奶橘红亮、鲜味瞬间激发。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_07",
                    name: "正宗川味担担面",
                    englishName: "Sichuan Dan Dan Noodles",
                    categoryId: "noodles",
                    imageName: "preset_07_cover",
                    subtitle: "麻辣鲜香红油芝麻酱与酥香芽菜肉臊",
                    description: "芝麻酱与红油辣椒、花椒粉在碗底冲开醇厚红汤，码上小火煸得干香酥松的宜宾芽菜猪肉臊，撒上脆花生碎与鲜葱花，一口麻辣鲜香直冲天灵盖。",
                    tag: "川味必吃",
                    rating: 4.9,
                    cookingTime: "18 分钟",
                    calories: "630 kcal",
                    ingredients: ["面条", "猪肉末", "宜宾芽菜", "花生碎", "大蒜", "小葱"],
                    flavor: "麻辣咸香 · 醇厚",
                    customMainIngredients: [
                        DishIngredientItem(name: "面条", english: "Thin Noodles", amount: "150g", imageName: ""),
                        DishIngredientItem(name: "猪肉末", english: "Minced Pork", amount: "120g", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "宜宾芽菜", english: "Preserved Ya Cai", amount: "30g", imageName: ""),
                        DishIngredientItem(name: "花生碎", english: "Crushed Peanuts", amount: "20g", imageName: ""),
                        DishIngredientItem(name: "大蒜", english: "Garlic", amount: "3瓣", imageName: ""),
                        DishIngredientItem(name: "小葱", english: "Scallion", amount: "2根", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "辣椒油", english: "Chili Oil", amount: "2勺", ratio: 0.80, colorHex: 0xC83E2B),
                        DishSeasoningItem(name: "生抽", english: "Light Soy", amount: "2勺", ratio: 0.80, colorHex: 0x5C3A28),
                        DishSeasoningItem(name: "芝麻酱", english: "Sesame Paste", amount: "1勺", ratio: 0.45, colorHex: 0xA87C4F),
                        DishSeasoningItem(name: "陈醋", english: "Aged Vinegar", amount: "1勺", ratio: 0.45, colorHex: 0x3D2B1F),
                        DishSeasoningItem(name: "甜面酱", english: "Sweet Bean Paste", amount: "1勺", ratio: 0.45, colorHex: 0x6E4229),
                        DishSeasoningItem(name: "花椒粉", english: "Sichuan Pepper", amount: "少许", ratio: 0.20, colorHex: 0x7A4B2A)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "大蒜拍碎剁末、小葱切花、熟花生压成花生碎；面碗中提前调好底料：芝麻酱、生抽、陈醋、辣椒油、花椒粉与大蒜末。", imageName: "preset_07_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "热锅少油下入猪肉末中小火煸炒至出油发干，加入宜宾芽菜与甜面酱翻炒至酥香干松盛出。", imageName: "preset_07_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "宽水大火将面条煮 2 分钟至刚断生带嚼劲，先舀 2 勺滚烫原面汤把碗底酱料彻底冲散搅匀。", imageName: "preset_07_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "挑入热面条，依次码上酥香宜宾芽菜肉臊、花生碎与小葱花，拌匀立刻开吃。", imageName: "preset_07_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "炒肉臊要有耐心把水汽完全煸干再加宜宾芽菜和甜面酱，吃起来才像地道面馆一样酥香不腥。",
                        "热面汤不要加太多，刚好没过面条三分之一即可，裹满红油麻酱最香浓。"
                    ],
                    customDifficulty: "Medium"
                ),
                Dish(
                    id: "preset_08",
                    name: "经典番茄肉酱意面",
                    englishName: "Classic Spaghetti Bolognese",
                    categoryId: "noodles",
                    imageName: "preset_08_cover",
                    subtitle: "慢炖意式牛肉红酱裹满弹牙意面",
                    description: "橄榄油炒出洋葱蒜香，牛肉末大火煸香后与鲜番茄丁、番茄膏小火慢炖 15 分钟熬出浓郁宝石红肉酱，意面入锅裹匀酱汁，刨上帕玛森芝士与罗勒叶。",
                    tag: "西式招牌",
                    rating: 4.9,
                    cookingTime: "25 分钟",
                    calories: "610 kcal",
                    ingredients: ["意面", "牛肉末", "西红柿", "洋葱", "大蒜", "罗勒", "帕玛森芝士"],
                    flavor: "酸香醇厚 · 弹牙",
                    customMainIngredients: [
                        DishIngredientItem(name: "意面", english: "Spaghetti", amount: "150g", imageName: ""),
                        DishIngredientItem(name: "牛肉末", english: "Minced Beef", amount: "180g", imageName: ""),
                        DishIngredientItem(name: "西红柿", english: "Tomato", amount: "2个", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "洋葱", english: "Onion", amount: "半个", imageName: ""),
                        DishIngredientItem(name: "大蒜", english: "Garlic", amount: "3瓣", imageName: ""),
                        DishIngredientItem(name: "罗勒", english: "Basil", amount: "几片", imageName: ""),
                        DishIngredientItem(name: "帕玛森芝士", english: "Parmesan", amount: "适量", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "番茄膏", english: "Tomato Paste", amount: "2勺", ratio: 0.80, colorHex: 0xC83E2B),
                        DishSeasoningItem(name: "橄榄油", english: "Olive Oil", amount: "2勺", ratio: 0.80, colorHex: 0x7A8B3C),
                        DishSeasoningItem(name: "黑胡椒", english: "Black Pepper", amount: "1勺", ratio: 0.45, colorHex: 0x4A443F),
                        DishSeasoningItem(name: "海盐", english: "Sea Salt", amount: "半勺", ratio: 0.25, colorHex: 0x6E6A66)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "洋葱、大蒜、去皮西红柿分别切细丁；牛肉末加少许黑胡椒拌匀备用。", imageName: "preset_08_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "平底锅倒橄榄油中火炒软洋葱与大蒜末，下牛肉末中大火快速炒散至焦香变色。", imageName: "preset_08_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "加入西红柿丁、番茄膏与半碗清水，加海盐和黑胡椒小火慢炖 15 分钟至肉酱浓稠红亮。", imageName: "preset_08_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "意面加盐沸水按包装少煮 1 分钟捞出，直接倒入肉酱锅中淋少许煮面水翻拌裹匀，装盘刨帕玛森芝士放罗勒叶。", imageName: "preset_08_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "煮意面的水里放一小勺盐，并且少煮 1 分钟放进酱锅里收汁，面条才能吸进肉酱且保持 Al Dente 弹牙口感。",
                        "加 2 勺浓番茄膏是意式红酱色泽红亮、风味醇厚不水垮的关键。"
                    ],
                    customDifficulty: "Easy"
                )
            ]
        ),
        
        // MARK: - 3. 经典炒菜 (4 道)
        DishCategory(
            id: "dishes",
            name: "经典炒菜",
            englishName: "Signature Stir-Fries",
            subtitle: "猛火快炒 · 锅气升腾的下饭佳肴",
            updatedTimeAgo: "刚刚",
            iconName: "frying.pan.fill",
            dishes: [
                Dish(
                    id: "preset_09",
                    name: "嫩滑番茄炒蛋",
                    englishName: "Chinese Tomato Scrambled Eggs",
                    categoryId: "dishes",
                    imageName: "preset_09_cover",
                    subtitle: "云朵般蓬松嫩蛋裹满自然酸甜茄汁",
                    description: "国民第一家常下饭菜。鸡蛋加一勺温水打散热油快推成大块嫩滑蛋云，搭配炒至半化沙的红亮番茄块快速合炒三下，鲜甜多汁百吃不腻。",
                    tag: "国民第一菜",
                    rating: 4.9,
                    cookingTime: "10 分钟",
                    calories: "360 kcal",
                    ingredients: ["西红柿", "鸡蛋", "小葱"],
                    flavor: "酸甜滑嫩 · 清鲜",
                    customMainIngredients: [
                        DishIngredientItem(name: "西红柿", english: "Tomato", amount: "2个", imageName: ""),
                        DishIngredientItem(name: "鸡蛋", english: "Egg", amount: "3个", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "小葱", english: "Scallion", amount: "2根", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "食用油", english: "Cooking Oil", amount: "2勺", ratio: 0.80, colorHex: 0xD99B26),
                        DishSeasoningItem(name: "白糖", english: "Sugar", amount: "半勺", ratio: 0.30, colorHex: 0xC89B3C),
                        DishSeasoningItem(name: "盐", english: "Salt", amount: "少许", ratio: 0.20, colorHex: 0x544E49)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "熟透西红柿切滚刀块；鸡蛋打入碗中加 1 勺温水与少许盐充分打匀至起细泡，小葱切葱花。", imageName: "preset_09_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "热锅倒入 2 勺食用油烧至微冒烟倒入鸡蛋液，待边缘迅速鼓泡用锅铲轻推成大片嫩滑金黄蛋块，立刻盛出。", imageName: "preset_09_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "锅留底油下西红柿块，加少许盐与半勺白糖中火翻炒 1.5 分钟至边缘半化沙渗出红亮番茄汁。", imageName: "preset_09_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "倒回嫩蛋大火快速翻拌 3 下让蛋块裹满茄汁，撒小葱花立刻出锅装盘。", imageName: "preset_09_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "蛋液里加 1 勺温水且油温够高再下锅，炒出的鸡蛋会像云朵一样蓬松多汁。",
                        "合锅后切忌久炒，快速翻拌几下立刻出锅，鸡蛋才不会变老出水。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_10",
                    name: "湖南辣椒炒肉",
                    englishName: "Hunan Chili Pork Stir-Fry",
                    categoryId: "dishes",
                    imageName: "preset_10_cover",
                    subtitle: "虎皮螺丝椒与焦香猪油的极致下饭锅气",
                    description: "湘菜馆必点下饭王者。螺丝椒干锅小火按压出迷人虎皮，肥肉煸出醇香猪油爆香蒜瓣与阳江豆豉，下腌制瘦肉与虎皮椒猛火合炒 15 秒，镬气扑鼻。",
                    tag: "下饭王者",
                    rating: 4.9,
                    cookingTime: "15 分钟",
                    calories: "560 kcal",
                    ingredients: ["五花肉", "螺丝椒", "大蒜", "豆豉"],
                    flavor: "鲜辣焦香 · 镬气足",
                    customMainIngredients: [
                        DishIngredientItem(name: "五花肉", english: "Pork Belly", amount: "250g", imageName: ""),
                        DishIngredientItem(name: "螺丝椒", english: "Green Screw Chili", amount: "200g", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "大蒜", english: "Garlic", amount: "5瓣", imageName: ""),
                        DishIngredientItem(name: "豆豉", english: "Fermented Black Beans", amount: "1勺", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "生抽", english: "Light Soy", amount: "2勺", ratio: 0.80, colorHex: 0x5C3A28),
                        DishSeasoningItem(name: "蚝油", english: "Oyster Sauce", amount: "1勺", ratio: 0.45, colorHex: 0x4A3B32),
                        DishSeasoningItem(name: "老抽", english: "Dark Soy", amount: "半勺", ratio: 0.25, colorHex: 0x3D2B1F),
                        DishSeasoningItem(name: "盐", english: "Salt", amount: "少许", ratio: 0.20, colorHex: 0x544E49)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "五花肉肥瘦分开切薄片，瘦肉加半勺生抽与少许老抽抓匀；螺丝椒斜切滚刀段，大蒜拍碎、豆豉冲洗沥干备用。", imageName: "preset_10_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "干锅不放油小火下入螺丝椒撒少许盐，用锅铲不断按压煸炒 2 分钟至表皮起焦香虎皮盛出。", imageName: "preset_10_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "热锅下五花肉肥肉片中小火煸出焦香猪油，下拍碎的大蒜与豆豉爆香，转大火倒入瘦肉滑炒 20 秒至变色。", imageName: "preset_10_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "倒入虎皮螺丝椒，沿高温锅边烹入剩余生抽与蚝油，大火猛炒 15 秒激出浓郁锅气即可出锅。", imageName: "preset_10_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "先干锅加少许盐按压煸出虎皮，能去掉螺丝椒的生青味，让辣椒软韧入味又不水塌。",
                        "最后一定要沿高温锅边烹入生抽，酱油遇热锅瞬间激发出地道湘菜馆的焦香锅气。"
                    ],
                    customDifficulty: "Medium"
                ),
                Dish(
                    id: "preset_11",
                    name: "秘制可乐鸡翅",
                    englishName: "Cola Braised Chicken Wings",
                    categoryId: "dishes",
                    imageName: "preset_11_cover",
                    subtitle: "焦糖琥珀挂汁 · 零失败全家最爱",
                    description: "鸡中翅两面煎至金黄微焦锁住肉汁，倒入一罐冰可乐与酱油慢炖 15 分钟，最后大火收出红亮焦糖浓汁紧紧包裹每一只鸡翅，甜咸适口一抿脱骨。",
                    tag: "零失败必做",
                    rating: 4.9,
                    cookingTime: "22 分钟",
                    calories: "580 kcal",
                    ingredients: ["鸡翅", "生姜", "小葱", "白芝麻", "可乐"],
                    flavor: "甜咸焦香 · 软嫩",
                    customMainIngredients: [
                        DishIngredientItem(name: "鸡翅", english: "Chicken Wings", amount: "10个", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "生姜", english: "Ginger", amount: "4片", imageName: ""),
                        DishIngredientItem(name: "小葱", english: "Scallion", amount: "2根", imageName: ""),
                        DishIngredientItem(name: "白芝麻", english: "White Sesame", amount: "少许", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "可乐", english: "Cola", amount: "1罐(330ml)", ratio: 1.00, colorHex: 0x4A2511),
                        DishSeasoningItem(name: "生抽", english: "Light Soy", amount: "2勺", ratio: 0.80, colorHex: 0x5C3A28),
                        DishSeasoningItem(name: "料酒", english: "Cooking Wine", amount: "1勺", ratio: 0.45, colorHex: 0xD99B26),
                        DishSeasoningItem(name: "老抽", english: "Dark Soy", amount: "半勺", ratio: 0.25, colorHex: 0x3D2B1F)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "鸡翅背面斜划两刀方便入味，冷水下锅加 2 片生姜与 1 勺料酒焯水 3 分钟，捞出温水洗净擦干；小葱切丝备用。", imageName: "preset_11_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "平底锅刷少许油，鸡翅正面朝下中小火慢煎约 4 分钟，煎至两面表皮金黄微焦。", imageName: "preset_11_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "倒入 1 罐可乐刚好没过鸡翅，加入生抽、老抽与剩余生姜片，大火烧开转中小火盖盖炖煮 15 分钟。", imageName: "preset_11_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "开盖转大火不停翻动收汁约 3 分钟，待酱汁浓稠红亮紧紧包裹鸡翅，撒白芝麻与小葱丝装盘。", imageName: "preset_11_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "焯水后一定要把鸡翅表面擦干再下锅煎，既不会噼啪溅油，表皮也能煎得金黄诱人。",
                        "最后收汁阶段含糖量高容易糊锅，务必站在锅边不停翻动，起密集大泡即刻关火。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_12",
                    name: "蒜蓉清炒西兰花",
                    englishName: "Garlic Stir-Fried Broccoli",
                    categoryId: "dishes",
                    imageName: "preset_12_cover",
                    subtitle: "翠绿爽脆 · 金银双蒜浓香清爽解腻",
                    description: "一餐之中必不可少的清爽绿叶菜。西兰花加盐和油快焯 60 秒锁住翡翠碧绿，配合先炒熟蒜与后下生蒜的双重蒜香，大火 30 秒清脆出锅。",
                    tag: "清爽低脂",
                    rating: 4.8,
                    cookingTime: "10 分钟",
                    calories: "240 kcal",
                    ingredients: ["西兰花", "大蒜", "小米辣"],
                    flavor: "蒜香清脆 · 鲜甜",
                    customMainIngredients: [
                        DishIngredientItem(name: "西兰花", english: "Broccoli", amount: "1颗(350g)", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "大蒜", english: "Garlic", amount: "6瓣", imageName: ""),
                        DishIngredientItem(name: "小米辣", english: "Chili", amount: "半根", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "蚝油", english: "Oyster Sauce", amount: "1勺", ratio: 0.45, colorHex: 0x4A3B32),
                        DishSeasoningItem(name: "食用油", english: "Cooking Oil", amount: "1勺", ratio: 0.45, colorHex: 0xD99B26),
                        DishSeasoningItem(name: "盐", english: "Salt", amount: "少许", ratio: 0.20, colorHex: 0x544E49)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "西兰花切大小均匀的小朵，淡盐水浸泡 10 分钟洗净沥干；大蒜剁细蒜蓉分成两份，小米辣切细圈备用。", imageName: "preset_12_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "锅中烧开水加几滴食用油与少许盐，下入西兰花焯烫 60 秒至颜色翠绿立刻捞出沥干水分。", imageName: "preset_12_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "热锅倒入 1 勺食用油，小火炒香一半大蒜蓉至微微金黄飘出浓郁蒜香。", imageName: "preset_12_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "倒入西兰花、剩下一半生大蒜蓉、小米辣圈与 1 勺蚝油，大火快速翻炒 30 秒均匀挂汁即可清脆出锅。", imageName: "preset_12_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "焯水时加几滴油和一点盐，能让西兰花像翡翠一样翠绿不发黄，焯烫不要超过 1 分钟。",
                        "蒜蓉分两次下锅（一半炒香、一半出锅前下），既有熟蒜醇香又有生蒜清爽层次。"
                    ],
                    customDifficulty: "Easy"
                )
            ]
        ),
        
        // MARK: - 4. 特色饮品 (4 道)
        DishCategory(
            id: "drinks",
            name: "特色饮品",
            englishName: "Crafted Beverages",
            subtitle: "鲜果茶咖 · 唤醒味蕾的微醺与清爽",
            updatedTimeAgo: "刚刚",
            iconName: "cup.and.saucer.fill",
            dishes: [
                Dish(
                    id: "preset_13",
                    name: "手打香水柠檬茶",
                    englishName: "Hand-Muddled Perfume Lemon Tea",
                    categoryId: "drinks",
                    imageName: "preset_13_cover",
                    subtitle: "爆锤青皮香水柠檬释放凛冽柑橘茶香",
                    description: "广式茶饮店招牌爆款在家轻松复刻。青皮香水柠檬加冰块用力暴打释放清香精油，搭配现泡冰镇鸭屎香乌龙茶底用力摇匀打出绵密茶沫，一口冰爽解腻。",
                    tag: "冰爽爆款",
                    rating: 4.9,
                    cookingTime: "8 分钟",
                    calories: "120 kcal",
                    ingredients: ["香水柠檬", "乌龙茶", "冰块", "糖浆"],
                    flavor: "清香冰爽 · 回甘",
                    customMainIngredients: [
                        DishIngredientItem(name: "香水柠檬", english: "Perfume Lemon", amount: "1个", imageName: ""),
                        DishIngredientItem(name: "乌龙茶", english: "Oolong Tea", amount: "200ml", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "冰块", english: "Ice Cubes", amount: "200g", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "糖浆", english: "Simple Syrup", amount: "25ml", ratio: 0.70, colorHex: 0xE0A314),
                        DishSeasoningItem(name: "盐", english: "Salt (for scrub)", amount: "少许", ratio: 0.20, colorHex: 0x544E49)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "鸭屎香乌龙茶用 85℃ 热水冲泡 5 分钟过滤放凉；青皮香水柠檬用少许盐搓洗表皮，切厚片去籽。", imageName: "preset_13_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "雪克杯中放入香水柠檬片与 6 块大冰块，用捣冰棒用力锤打 15 次，充分释放柠檬皮清香精油。", imageName: "preset_13_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "倒入凉透的乌龙茶汤、25ml 糖浆与剩余冰块，盖紧杯盖用力摇晃 15 秒打出细腻冰沫。", imageName: "preset_13_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "连同锤打过的香水柠檬片与满杯冰块一同倒入高脚玻璃杯中，趁冰凉立刻享用。", imageName: "preset_13_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "香水柠檬一定要去籽再锤打，避免敲碎柠檬籽产生苦涩味。",
                        "茶汤泡好后加冰急速降温（冰镇锁香），比自然放凉的茶香更清冽不发涩。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_14",
                    name: "冰橙美式",
                    englishName: "Iced Orange Americano",
                    categoryId: "drinks",
                    imageName: "preset_14_cover",
                    subtitle: "鲜榨甜橙与醇厚浓缩的阳光渐变分层",
                    description: "清晨与午后的绝佳提神特调。100% 现榨甜橙汁铺底，轻缓注入刚萃取的意式浓缩咖啡，形成如日落般清澈的分层渐变，酸甜果香中和咖啡微苦。",
                    tag: "咖啡特调",
                    rating: 4.9,
                    cookingTime: "5 分钟",
                    calories: "95 kcal",
                    ingredients: ["甜橙", "意式浓缩", "冰块", "迷迭香"],
                    flavor: "果香微苦 · 清爽",
                    customMainIngredients: [
                        DishIngredientItem(name: "甜橙", english: "Valencia Orange", amount: "2个", imageName: ""),
                        DishIngredientItem(name: "意式浓缩", english: "Espresso", amount: "35ml", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "冰块", english: "Ice Cubes", amount: "150g", imageName: ""),
                        DishIngredientItem(name: "迷迭香", english: "Rosemary", amount: "1小枝", imageName: "")
                    ],
                    customSeasonings: [],
                    customSteps: [
                        DishStepItem(number: "01", text: "新鲜甜橙洗净切下 1 片完整圆片留作装饰，其余对半切开榨出 120ml 纯鲜甜橙汁。", imageName: "preset_14_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "透明直身玻璃杯装入八分满大块冰块，让冰块高出液面作为分层缓冲。", imageName: "preset_14_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "沿杯壁缓缓倒入冰镇甜橙汁至约三分之二满，留出顶部意式浓缩空间。", imageName: "preset_14_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "将 35ml 意式浓缩（或冷萃液）轻缓倒在顶部冰块上形成清晰分层，插入甜橙片与迷迭香即可。", imageName: "preset_14_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "冰块一定要放够八分满，且浓缩液对准最上方的冰块慢慢淋下，就能轻松做出咖啡馆级完美分层。",
                        "没有意式咖啡机也可以直接用 1 颗冷萃咖啡液替代，风味同样清爽干净。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_15",
                    name: "港式杨枝甘露",
                    englishName: "Hong Kong Mango Pomelo Sago",
                    categoryId: "drinks",
                    imageName: "preset_15_cover",
                    subtitle: "丝绒芒果椰奶配Q弹西米与爆汁红西柚",
                    description: "经典港式糖水天花板。晶莹Q弹的透明西米铺底，浇入熟芒果与椰浆淡奶打成的丝滑奶昔，顶部豪爽堆满甜芒果丁与爆汁红心西柚粒，清甜不腻。",
                    tag: "港式糖水",
                    rating: 4.9,
                    cookingTime: "25 分钟",
                    calories: "310 kcal",
                    ingredients: ["芒果", "西柚", "西米", "椰浆", "牛奶"],
                    flavor: "香甜顺滑 · 清新",
                    customMainIngredients: [
                        DishIngredientItem(name: "芒果", english: "Ripe Mango", amount: "2个", imageName: ""),
                        DishIngredientItem(name: "西柚", english: "Red Pomelo", amount: "半个", imageName: ""),
                        DishIngredientItem(name: "西米", english: "Sago Pearls", amount: "40g", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "椰浆", english: "Coconut Milk", amount: "100ml", imageName: ""),
                        DishIngredientItem(name: "牛奶", english: "Milk / Evaporated", amount: "80ml", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "炼乳", english: "Condensed Milk", amount: "1勺", ratio: 0.45, colorHex: 0xD9B382)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "锅中宽水煮沸下入西米中火煮 15 分钟，关火盖盖焖 10 分钟至完全透明无白芯，捞出过冰水沥干。", imageName: "preset_15_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "熟芒果一半切整齐方丁备用；红心西柚剥去白筋手剥出粒粒晶莹果肉。", imageName: "preset_15_step_2", stage: "prep"),
                        DishStepItem(number: "03", text: "另一半芒果肉加椰浆、牛奶与 1 勺炼乳放入破壁机打成浓稠顺滑的芒果椰奶昔，冷藏冰镇。", imageName: "preset_15_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "甜品碗底铺入冰镇透明西米，倒入芒果椰奶昔，顶部堆满芒果丁、红西柚粒再淋一圈纯椰浆即可。", imageName: "preset_15_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "煮西米务必水开下锅且不能提前泡水（泡水会化成粉），煮后过冰水才会粒粒Q弹不粘连。",
                        "剥西柚时把透明薄膜和白色苦筋剥干净，入口只有清甜爆汁的柑橘香气。"
                    ],
                    customDifficulty: "Easy"
                ),
                Dish(
                    id: "preset_16",
                    name: "桂花红糖姜枣茶",
                    englishName: "Osmanthus Brown Sugar Ginger Jujube Tea",
                    categoryId: "drinks",
                    imageName: "preset_16_cover",
                    subtitle: "暖身驱寒 · 古法红糖枣香与清雅桂花",
                    description: "秋冬与降温天最贴心的暖心热饮。去核红枣条与极薄老姜片慢熬 15 分钟煮出清甜枣香与温润姜辣，溶入古法老红糖，关火焖入枸杞与干桂花，满室生香。",
                    tag: "暖胃热饮",
                    rating: 4.8,
                    cookingTime: "20 分钟",
                    calories: "150 kcal",
                    ingredients: ["红枣", "生姜", "红糖", "枸杞", "桂花"],
                    flavor: "温润甘甜 · 桂花香",
                    customMainIngredients: [
                        DishIngredientItem(name: "红枣", english: "Red Jujube", amount: "6颗", imageName: ""),
                        DishIngredientItem(name: "生姜", english: "Fresh Ginger", amount: "15g", imageName: "")
                    ],
                    customAuxiliaryIngredients: [
                        DishIngredientItem(name: "枸杞", english: "Goji Berry", amount: "1小把", imageName: ""),
                        DishIngredientItem(name: "桂花", english: "Dried Osmanthus", amount: "少许", imageName: "")
                    ],
                    customSeasonings: [
                        DishSeasoningItem(name: "红糖", english: "Brown Sugar", amount: "2块(25g)", ratio: 0.75, colorHex: 0x6E3B1E)
                    ],
                    customSteps: [
                        DishStepItem(number: "01", text: "红枣洗净去核切细条方便出味；生姜带皮洗净切极薄片，枸杞清水冲净沥干备用。", imageName: "preset_16_step_1", stage: "prep"),
                        DishStepItem(number: "02", text: "小奶锅或养生壶加入 500ml 清水，放入红枣条与生姜片大火烧开后转小火慢熬 15 分钟。", imageName: "preset_16_step_2", stage: "cook"),
                        DishStepItem(number: "03", text: "放入古法老红糖搅拌至完全融化，继续小火煮 3 分钟让枣香与姜辣充分融合。", imageName: "preset_16_step_3", stage: "cook"),
                        DishStepItem(number: "04", text: "关火后撒入枸杞与干桂花盖盖焖 1 分钟激出清雅花香，倒入玻璃杯趁热饮用。", imageName: "preset_16_step_4", stage: "cook")
                    ],
                    customChefNotes: [
                        "红枣去核切条更容易熬出天然枣甜，而且不易上火。",
                        "干桂花和枸杞一定要关火后再放，避免高温久煮导致花香挥发、枸杞发酸。"
                    ],
                    customDifficulty: "Easy"
                )
            ]
        )
    ]
}
