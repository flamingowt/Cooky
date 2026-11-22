import SwiftUI

/// 待入库菜单列表视图（点击卡片就地向下拉长展现全部，再次点击平滑收回）
public struct PendingRecipesSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var queueManager = PendingRecipeQueueManager.shared
    @ObservedObject private var dataManager = RecipeDataManager.shared
    @ObservedObject private var workflowManager = RecipeAIWorkflowManager.shared
    
    // 当前展开的菜谱 ID（为 nil 时全部收起）
    @State private var expandedItemId: String? = nil
    @State private var selectedItemForImport: PendingRecipeItem? = nil
    @State private var activeGalleryItem: PendingRecipeItem? = nil
    @State private var activeGalleryStepIndex: Int = 0
    #if DEBUG
    @State private var showDebugSheet: Bool = false
    @State private var debugTargetTaskId: String? = nil
    #endif
    
    public init() {}
    
    public var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
                
                if queueManager.pendingItems.isEmpty {
                    emptyQueueView
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 16) {
                            ForEach(queueManager.pendingItems) { item in
                                let isExpanded = (expandedItemId == item.id)
                                
                                pendingAccordionCard(for: item, isExpanded: isExpanded)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 16)
                    }
                }
            }
            .navigationTitle("待入库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if DEBUG
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: {
                        debugTargetTaskId = expandedItemId
                        showDebugSheet = true
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "ladybug.fill")
                            Text("Debug")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.orange)
                    }
                }
                #endif
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        dismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
            .sheet(item: $activeGalleryItem) { galleryItem in
                pendingStepGalleryOverlay(for: galleryItem)
            }
            .sheet(item: $selectedItemForImport) { item in
                CategorySelectionModal(recipeItem: item) { targetCatId in
                    queueManager.commitToCategory(item: item, categoryId: targetCatId)
                    selectedItemForImport = nil
                    if queueManager.pendingItems.isEmpty {
                        dismiss()
                    }
                }
            }
            #if DEBUG
            .sheet(isPresented: $showDebugSheet) {
                PendingDebugTraceView(initialTaskId: debugTargetTaskId)
            }
            #endif
        }
    }
    
    // MARK: - Empty State
    private var emptyQueueView: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .frame(width: 76, height: 76)
                Image(systemName: "tray")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundColor(.secondary)
            }
            
            Text("队列空空如也")
                .font(.system(size: 17, weight: .bold))
            Text("点击首页加号导入短视频、图文或链接，生成的菜谱会暂存在这里等待分类入库。")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
        }
    }
    
    // MARK: - Accordion Recipe Card (可向下拉长展开/收回的卡片)
    private func pendingAccordionCard(for item: PendingRecipeItem, isExpanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // MARK: 可点区域（点击展开，展开后点击任意位置立即收回）
            VStack(alignment: .leading, spacing: 14) {
                // MARK: 1. 结构完全稳定的 Header（折叠与展开共用一套几何骨架，杜绝文字飞移与布局跳动）
                HStack(alignment: .top, spacing: 12) {
                    // 固定尺寸左侧微缩图（正在解析时显示矢量动效，排队中显示等待图标，其余显示封面图）
                    if item.status == .processing {
                        ZStack {
                            Color(uiColor: .secondarySystemGroupedBackground)
                            RecipeParsingGraphicStage(isCompact: true)
                                .scaleEffect(0.52)
                        }
                        .frame(width: 80, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color(uiColor: .separator).opacity(0.3), lineWidth: 0.5)
                        )
                    } else if item.status == .queued {
                        ZStack {
                            Color(uiColor: .secondarySystemGroupedBackground)
                            VStack(spacing: 4) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 22, weight: .medium))
                                    .foregroundColor(.secondary)
                                Text("排队中")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .frame(width: 80, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color(uiColor: .separator).opacity(0.3), lineWidth: 0.5)
                        )
                    } else {
                        coverImageView(for: item)
                            .frame(width: 80, height: 80)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color(uiColor: .separator).opacity(0.3), lineWidth: 0.5)
                            )
                    }
                    
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top) {
                            Text(item.title)
                                .font(.system(size: 17, weight: .bold, design: .serif))
                                .foregroundColor(.primary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            
                            Spacer(minLength: 6)
                            
                            if item.isPendingOrActive {
                                Image(systemName: "arrow.up.right.circle.fill")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundColor(.accentColor)
                                    .frame(width: 32, height: 32)
                            } else {
                                // 专用的展开/收回状态指示图标
                                Image(systemName: isExpanded ? "chevron.up.circle.fill" : "chevron.down.circle")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundColor(isExpanded ? .primary : Color(uiColor: .tertiaryLabel))
                                    .frame(width: 32, height: 32)
                            }
                        }
                        
                        if !item.englishTitle.isEmpty {
                            Text(item.englishTitle)
                                .font(.system(size: 11.5, weight: .medium, design: .serif))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        
                        // 核心参数指标药丸（或解析中/排队中/非食物/失败状态标签）
                        if item.status == .processing {
                            HStack(spacing: 5) {
                                ProgressView()
                                    .scaleEffect(0.65)
                                Text("正在解析中...")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.12))
                            .clipShape(Capsule())
                            .padding(.top, 2)
                            
                            Text(workflowManager.statusMessage.isEmpty ? "轻触返回首页查看解析动效" : workflowManager.statusMessage)
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                                .padding(.top, 2)
                        } else if item.status == .queued {
                            HStack(spacing: 5) {
                                Image(systemName: "hourglass")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("排队等待中...")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .clipShape(Capsule())
                            .padding(.top, 2)
                            
                            Text("前序任务完成后自动开始，轻触查看解析动效")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                                .padding(.top, 2)
                        } else if item.status == .failed {
                            HStack(spacing: 5) {
                                Image(systemName: "xmark.octagon.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("解析失败")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(Color(red: 0.85, green: 0.25, blue: 0.20))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(red: 0.98, green: 0.90, blue: 0.88))
                            .clipShape(Capsule())
                            .padding(.top, 2)
                            
                            Text(item.errorReason ?? "解析失败，请点击「重新识别」重试")
                                .font(.system(size: 12.5))
                                .foregroundColor(.secondary)
                                .lineLimit(isExpanded ? 4 : 2)
                                .padding(.top, 2)
                        } else if item.isNotFood {
                            HStack(spacing: 5) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("非食物内容")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(Color(red: 0.85, green: 0.30, blue: 0.15))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(red: 0.98, green: 0.90, blue: 0.88))
                            .clipShape(Capsule())
                            .padding(.top, 2)
                            
                            Text(item.errorReason ?? "该内容非食物或菜谱相关，无法生成菜谱")
                                .font(.system(size: 12.5))
                                .foregroundColor(.secondary)
                                .lineLimit(isExpanded ? 4 : 2)
                                .padding(.top, 2)
                        } else {
                            HStack(spacing: 5) {
                                metricBadge(label: item.difficulty)
                                metricBadge(label: item.cookingTime)
                                metricBadge(label: "\(item.ingredientCount) 种食材")
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                
                // MARK: 2. 展开内容 vs 折叠预览
                if item.isPendingOrActive {
                    EmptyView()
                } else if isExpanded {
                    if item.status == .failed {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "xmark.octagon.fill")
                                .font(.system(size: 15))
                                .foregroundColor(Color(red: 0.85, green: 0.25, blue: 0.20))
                                .padding(.top, 1)
                            
                            VStack(alignment: .leading, spacing: 4) {
                                Text("解析未完成")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundColor(.primary)
                                Text(item.errorReason ?? "网络或模型解析异常，请点击「重新识别」重试，或删除该条记录。")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(.secondary)
                                    .lineSpacing(3)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(red: 0.99, green: 0.94, blue: 0.92))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else if item.isNotFood {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 15))
                                .foregroundColor(Color(red: 0.85, green: 0.30, blue: 0.15))
                                .padding(.top, 1)
                            
                            VStack(alignment: .leading, spacing: 4) {
                                Text("无法识别为菜谱")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundColor(.primary)
                                Text(item.errorReason ?? "该内容非食物或菜谱相关，请确认链接/图片后点击「重新识别」或删除。")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(.secondary)
                                    .lineSpacing(3)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(red: 0.99, green: 0.94, blue: 0.92))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                        // 顶部大图（点击照片或右下角加号直接打开图片流）
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            activeGalleryStepIndex = -1
                            activeGalleryItem = item
                        }) {
                            ZStack(alignment: .bottomTrailing) {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 220)
                                    .overlay {
                                        coverImageView(for: item)
                                    }
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                
                                HStack(spacing: 6) {
                                    Text("\(item.calories) kcal")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(.ultraThinMaterial)
                                        .clipShape(Capsule())
                                    
                                    Image(systemName: "plus.magnifyingglass")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(6)
                                        .background(Circle().fill(Color.black.opacity(0.55)))
                                }
                                .padding(10)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 220)
                        }
                        .buttonStyle(.plain)
                        
                        // 1. 4-Column Metrics Row（与入库后 DishDetailModalView 一致）
                        HStack(spacing: 0) {
                            pendingMetricColumn(label: "难度", value: item.difficulty)
                            pendingMetricColumn(label: "时间", value: item.cookingTime)
                            pendingMetricColumn(label: "食材数量", value: "\(item.mainIngredients.count + item.auxiliaryIngredients.count)")
                            pendingMetricColumn(label: "热量卡路里", value: item.calories)
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 6)
                        
                        // 2. Ingredients（4列方图网格 + 调料配比横条，与入库后一致）
                        VStack(alignment: .leading, spacing: 18) {
                            Text("Ingredients")
                                .font(.system(size: 22, weight: .heavy, design: .serif))
                                .foregroundColor(.primary)
                            
                            if !item.mainIngredients.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("主料")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.primary)
                                    
                                    LazyVGrid(
                                        columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4),
                                        alignment: .leading,
                                        spacing: 14
                                    ) {
                                        ForEach(item.mainIngredients) { ing in
                                            let mapped = IngredientIconMapper.shared.lookup(name: ing.name, category: .main)
                                            let icon = (mapped.iconName.flatMap { DishImageLoader.uiImage(for: $0) != nil ? $0 : nil }) ?? ""
                                            pendingIngredientGridTile(name: mapped.name, imageName: icon, amount: ing.amount)
                                        }
                                    }
                                }
                            }
                            
                            if !item.auxiliaryIngredients.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("辅料")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.primary)
                                    
                                    LazyVGrid(
                                        columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4),
                                        alignment: .leading,
                                        spacing: 14
                                    ) {
                                        ForEach(item.auxiliaryIngredients) { ing in
                                            let mapped = IngredientIconMapper.shared.lookup(name: ing.name, category: .auxiliary)
                                            let icon = (mapped.iconName.flatMap { DishImageLoader.uiImage(for: $0) != nil ? $0 : nil }) ?? ""
                                            pendingIngredientGridTile(name: mapped.name, imageName: icon, amount: ing.amount)
                                        }
                                    }
                                }
                            }
                            
                            if !item.seasonings.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("调料")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.primary)
                                    
                                    VStack(spacing: 10) {
                                        ForEach(item.seasonings) { s in
                                            seasoningBar(seasoning: s)
                                        }
                                    }
                                }
                            }
                        }
                        
                        // 3. Steps（与入库后一致：左侧 92×66 缩略图点击看大图 + 右侧步骤序号与正文）
                        if !item.steps.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                Text("Steps")
                                    .font(.system(size: 22, weight: .heavy, design: .serif))
                                    .foregroundColor(.primary)
                                
                                VStack(spacing: 14) {
                                    ForEach(Array(item.steps.enumerated()), id: \.element.id) { idx, step in
                                        stepRow(step: step, stepIndex: idx, item: item)
                                    }
                                }
                            }
                        }
                        
                        // 4. Tips（与入库后一致）
                        if !item.chefNotes.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Tips")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundColor(.primary)
                                
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(item.chefNotes, id: \.self) { note in
                                        HStack(alignment: .top, spacing: 8) {
                                            Image(systemName: "lightbulb.fill")
                                                .font(.system(size: 12))
                                                .foregroundColor(.orange)
                                                .padding(.top, 3)
                                            Text(note)
                                                .font(.system(size: 13.5, weight: .medium))
                                                .foregroundColor(.primary.opacity(0.85))
                                                .lineSpacing(3)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                                )
                            }
                        }
                        
                        // 6. 底部轻触收回提示
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 12, weight: .bold))
                            Text("轻触卡片任意处收回")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .transition(.opacity)
                    }
                } else if !item.isNotFood && item.status != .failed {
                    // 折叠状态下的横滑食材小预览
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(item.mainIngredients) { ing in
                                let mapped = IngredientIconMapper.shared.lookup(name: ing.name, category: .main)
                                ingredientChip(name: mapped.name, amount: ing.amount, isEstimated: ing.isEstimated)
                            }
                            ForEach(item.auxiliaryIngredients) { ing in
                                let mapped = IngredientIconMapper.shared.lookup(name: ing.name, category: .auxiliary)
                                ingredientChip(name: mapped.name, amount: ing.amount, isEstimated: ing.isEstimated)
                            }
                        }
                    }
                    .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if item.isPendingOrActive {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    workflowManager.showParsingOverlay = true
                    dismiss()
                } else {
                    // 折叠时点击展开，展开后点击卡片任意地方平滑收回
                    toggleCardExpansion(for: item.id)
                }
            }
            
            Divider()
            
            // 底部操作栏（删除 + 重新识别 + 黑底白字入库）
            HStack(spacing: 10) {
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    queueManager.remove(byId: item.id)
                }) {
                    Text("删除")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.red.opacity(0.85))
                }
                #if DEBUG
                Button(action: {
                    debugTargetTaskId = item.id
                    showDebugSheet = true
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: "ladybug.fill")
                        Text("Debug")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.orange.opacity(0.12))
                    .clipShape(Capsule())
                }
                #endif
                
                Spacer()
                
                if item.isPendingOrActive {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        workflowManager.showParsingOverlay = true
                        dismiss()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                            Text("查看解析动效")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.accentColor.opacity(0.12))
                        .clipShape(Capsule())
                    }
                } else {
                    let isRetrying = workflowManager.retryingItemIds.contains(item.id)
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task {
                            await workflowManager.reprocessPendingItem(item)
                        }
                    }) {
                        HStack(spacing: 5) {
                            if isRetrying {
                                ProgressView()
                                    .scaleEffect(0.75)
                                Text("识别中...")
                            } else {
                                Image(systemName: "arrow.clockwise")
                                Text("重新识别")
                            }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .clipShape(Capsule())
                    }
                    .disabled(isRetrying)
                }
                
                if !item.isPendingOrActive && !item.isNotFood && item.status != .failed {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        selectedItemForImport = item
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "folder.badge.plus")
                            Text("入库")
                        }
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Color.black)
                        .clipShape(Capsule())
                        .shadow(color: Color.black.opacity(0.18), radius: 4, y: 2)
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                .shadow(color: Color.black.opacity(0.04), radius: 8, y: 3)
        )
        .clipped()
    }
    
    // MARK: - Toggle Animation Helper
    private func toggleCardExpansion(for id: String) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            if expandedItemId == id {
                expandedItemId = nil
            } else {
                expandedItemId = id
            }
        }
    }
    
    // MARK: - Cover Image Helper
    @ViewBuilder
    private func coverImageView(for item: PendingRecipeItem, fitMode: Bool = false) -> some View {
        let baseImg: Image = {
            if let data = item.coverImageData, let uiImg = UIImage(data: data) {
                return Image(uiImage: uiImg)
            } else if item.title.contains("三文鱼") {
                return Image("ing_salmon")
            } else if item.title.contains("面") {
                return Image("noodles_beef")
            } else {
                return Image("dish_kungpao")
            }
        }()
        if fitMode {
            baseImg
                .resizable()
                .scaledToFit()
        } else {
            baseImg
                .resizable()
                .scaledToFill()
        }
    }
    
    // MARK: - Subcomponents
    private func metricBadge(label: String) -> some View {
        Text(label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color(uiColor: .tertiarySystemGroupedBackground))
            .clipShape(Capsule())
    }
    
    private func ingredientChip(name: String, amount: String, isEstimated: Bool) -> some View {
        HStack(spacing: 4) {
            Text(name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.primary)
            
            Text(amount)
                .font(.system(size: 10, weight: .regular))
                .foregroundColor(.secondary)
            
            if isEstimated {
                Text("估")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 3)
                    .background(Color(uiColor: .systemGray5))
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(uiColor: .systemBackground))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5))
    }
    
    @ViewBuilder
    private func pendingMetricColumn(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .foregroundColor(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func pendingIngredientGridTile(name: String, imageName: String, amount: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            IngredientThumbnailView(
                name: name,
                imageName: imageName,
                cornerRadius: 14,
                isSquareFill: true
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !amount.isEmpty {
                    Text(amount)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func seasoningBar(seasoning: PendingRecipeItem.RecipeSeasoningItem) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(seasoning.name)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(seasoning.english)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 70, alignment: .leading)
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                    
                    Capsule()
                        .fill(Color(red: 0.27, green: 0.20, blue: 0.16))
                        .frame(width: max(48, geo.size.width * CGFloat(min(1.0, max(0.15, seasoning.ratio)))))
                    
                    Text(seasoning.amount)
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundColor(.white)
                        .padding(.leading, 12)
                }
            }
            .frame(height: 28)
        }
    }
    
    @ViewBuilder
    private func stepRow(step: PendingRecipeItem.RecipeStepItem, stepIndex: Int, item: PendingRecipeItem) -> some View {
        HStack(alignment: .center, spacing: 14) {
            if let data = step.stepImageData, let stepImg = UIImage(data: data) {
                Button(action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    activeGalleryStepIndex = stepIndex
                    activeGalleryItem = item
                }) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(uiImage: stepImg)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 92, height: 66)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.black.opacity(0.06), lineWidth: 0.8)
                            )
                            .shadow(color: Color.black.opacity(0.06), radius: 4, y: 2)
                        
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(4)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .padding(4)
                    }
                }
                .buttonStyle(.plain)
            }
            
            HStack(alignment: .top, spacing: 8) {
                Text(step.number)
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .foregroundColor(.primary)
                    .frame(width: 24, alignment: .leading)
                
                Text(step.text)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(.primary.opacity(0.88))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.65))
        )
    }
    
    @ViewBuilder
    private func pendingStepGalleryOverlay(for item: PendingRecipeItem) -> some View {
        let stepsWithImages = Array(item.steps.enumerated()).filter { $0.element.stepImageData != nil }
        ZStack(alignment: .top) {
            Color.black.opacity(0.92)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        activeGalleryItem = nil
                    }
                }
            
            VStack(spacing: 0) {
                HStack {
                    HStack(spacing: 8) {
                        Image(systemName: "photo.stack.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                        Text("步骤图片与做法")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                    }
                    Spacer()
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                            activeGalleryItem = nil
                        }
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(Color.white.opacity(0.20)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)
                
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 24) {
                            // 封面大图
                            VStack(alignment: .leading, spacing: 10) {
                                Text("成品参考")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.65))
                                coverImageView(for: item, fitMode: true)
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .id(-1)
                            
                            // 步骤图序列
                            ForEach(stepsWithImages, id: \.offset) { idx, st in
                                if let data = st.stepImageData, let img = UIImage(data: data) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack {
                                            Text("STEP \(st.number) · \(st.title)")
                                                .font(.system(size: 13, weight: .bold))
                                                .foregroundColor(.white)
                                            Spacer()
                                            Text("\(idx + 1) / \(item.steps.count)")
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundColor(.white.opacity(0.5))
                                        }
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(maxWidth: .infinity)
                                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        Text(st.text)
                                            .font(.system(size: 13.5))
                                            .foregroundColor(.white.opacity(0.88))
                                            .lineSpacing(4)
                                    }
                                    .id(idx)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 40)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            activeGalleryItem = nil
                        }
                    }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation {
                                proxy.scrollTo(activeGalleryStepIndex, anchor: .top)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 分类入库选择模态弹窗
private struct CategorySelectionModal: View {
    let recipeItem: PendingRecipeItem
    let onCommit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var dataManager = RecipeDataManager.shared
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("请选择要归类的菜谱分类")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .padding(.top, 10)
                
                List {
                    ForEach(dataManager.categories) { cat in
                        Button(action: {
                            onCommit(cat.id)
                            dismiss()
                        }) {
                            HStack(spacing: 14) {
                                Image(systemName: cat.iconName)
                                    .font(.system(size: 18))
                                    .foregroundColor(.accentColor)
                                    .frame(width: 32)
                                
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cat.name)
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(.primary)
                                    Text("\(cat.count) 道菜品 · \(cat.subtitle)")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                }
                                
                                Spacer()
                                
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Color(uiColor: .tertiaryLabel))
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("存入分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
