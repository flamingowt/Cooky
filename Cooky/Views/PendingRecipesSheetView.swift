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
    @State private var previewCoverPayload: CoverImagePreviewPayload? = nil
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        dismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
            .fullScreenCover(item: $previewCoverPayload) { payload in
                FullscreenCoverImageViewer(uiImage: payload.image) {
                    previewCoverPayload = nil
                }
            }
            .fullScreenCover(item: $activeGalleryItem) { galleryItem in
                let allIngs = galleryItem.mainIngredients.map(\.name)
                    + galleryItem.auxiliaryIngredients.map(\.name)
                    + galleryItem.seasonings.map(\.name)
                let sharedSteps: [CookingModeStepEntry] = galleryItem.steps.map { st in
                    CookingModeStepEntry(
                        number: st.number,
                        text: st.text,
                        isPrepStage: st.stage == "prep",
                        imageName: nil,
                        imageData: st.stepImageData
                    )
                }
                CookingModeOverlayView(
                    dishName: galleryItem.title,
                    steps: sharedSteps,
                    ingredientNames: allIngs,
                    initialStepIndex: activeGalleryStepIndex,
                    safeTop: 0,
                    safeBottom: 16,
                    usesSystemSafeArea: true,
                    onClose: {
                        activeGalleryItem = nil
                    }
                )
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
                    } else if item.status == .failed {
                        noImageGrayPlaceholder
                            .frame(width: 80, height: 80)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color(uiColor: .separator).opacity(0.3), lineWidth: 0.5)
                            )
                    } else {
                        coverImageView(for: item)
                            .frame(width: 80, height: 80)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(Rectangle())
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color(uiColor: .separator).opacity(0.3), lineWidth: 0.5)
                            )
                            .transaction { $0.animation = nil }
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
                                Image(systemName: isExpanded ? "chevron.up.circle.fill" : "chevron.down.circle")
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundColor(isExpanded ? .primary : Color(uiColor: .tertiaryLabel))
                                    .frame(width: 40, height: 40)
                            }
                        }
                        
                        if !item.englishTitle.isEmpty && item.englishTitle != "Parsing Recipe..." {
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
                        } else if item.status == .queued {
                            HStack(spacing: 8) {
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
                                
                                Spacer(minLength: 4)
                                
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    workflowManager.cancelPendingItem(id: item.id)
                                }) {
                                    HStack(spacing: 3) {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                        Text("取消")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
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
                            
                            Text("解析失败，本次不扣次数，请重新解析")
                                .font(.system(size: 12.5))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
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
                .contentShape(Rectangle())
                .zIndex(10)
                .onTapGesture {
                    if item.isPendingOrActive {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        workflowManager.showParsingOverlay = true
                        dismiss()
                    } else {
                        toggleCardExpansion(for: item.id)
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
                                Text("解析失败")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundColor(.primary)
                                Text("本次不扣次数，请点击「重新识别」重新解析。")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(.secondary)
                                    .lineSpacing(3)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(red: 0.99, green: 0.94, blue: 0.92))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        
                        if let originalURL = item.extractedSourceURL {
                            HStack {
                                Spacer()
                                OriginalRecipeLinkButton(url: originalURL)
                            }
                            .padding(.top, 2)
                        }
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
                        
                        if let originalURL = item.extractedSourceURL {
                            HStack {
                                Spacer()
                                OriginalRecipeLinkButton(url: originalURL)
                            }
                            .padding(.top, 2)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                        // 顶部大图（点击直接全屏打开封面原图）
                        Button(action: {
                            if let data = item.coverImageData, let img = UIImage(data: data) {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                previewCoverPayload = CoverImagePreviewPayload(image: img)
                            }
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
                            .clipped()
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .zIndex(1)
                        
                        if let originalURL = item.extractedSourceURL {
                            HStack(alignment: .center, spacing: 8) {
                                HStack(spacing: 5) {
                                    Image(systemName: "link")
                                        .font(.system(size: 11, weight: .medium))
                                    Text("来自 \(OriginalRecipeLinkButton.platformInfo(for: originalURL).name)")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .foregroundColor(.secondary)
                                
                                Spacer(minLength: 8)
                                
                                OriginalRecipeLinkButton(url: originalURL)
                            }
                        }
                        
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
                        VStack(alignment: .leading, spacing: 22) {
                            Text("Ingredients")
                                .font(.system(size: 22, weight: .heavy, design: .serif))
                                .foregroundColor(.primary)
                            
                            if !item.mainIngredients.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    RecipeSectionStyle.ingredientGroupHeader(
                                        title: "主料",
                                        count: item.mainIngredients.count,
                                        accentColor: RecipeSectionStyle.mainColor
                                    )
                                    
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
                                VStack(alignment: .leading, spacing: 12) {
                                    Divider().opacity(0.45)
                                    RecipeSectionStyle.ingredientGroupHeader(
                                        title: "辅料",
                                        count: item.auxiliaryIngredients.count,
                                        accentColor: RecipeSectionStyle.auxiliaryColor
                                    )
                                    .padding(.top, 2)
                                    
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
                                let orderedSeasonings = RecipeSectionStyle.sortedByStepOrder(
                                    item.seasonings,
                                    name: { $0.name },
                                    stepTexts: item.steps.map(\.text)
                                )
                                VStack(alignment: .leading, spacing: 12) {
                                    Divider().opacity(0.45)
                                    RecipeSectionStyle.ingredientGroupHeader(
                                        title: "调料",
                                        count: orderedSeasonings.count,
                                        accentColor: RecipeSectionStyle.seasoningColor
                                    )
                                    .padding(.top, 2)
                                    
                                    VStack(spacing: 10) {
                                        ForEach(Array(orderedSeasonings.enumerated()), id: \.element.id) { idx, s in
                                            seasoningBar(seasoning: s, index: idx)
                                        }
                                    }
                                }
                            }
                        }
                        
                        // 3. Steps（分为备菜准备 + 下锅制作，与入库后一致）
                        if !item.steps.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                Text("Steps")
                                    .font(.system(size: 22, weight: .heavy, design: .serif))
                                    .foregroundColor(.primary)
                                
                                let indexed = Array(item.steps.enumerated())
                                let prepSteps = indexed.filter { $0.element.isPrepStage }
                                let cookSteps = indexed.filter { !$0.element.isPrepStage }
                                
                                VStack(alignment: .leading, spacing: 16) {
                                    if !prepSteps.isEmpty {
                                        VStack(alignment: .leading, spacing: 10) {
                                            RecipeSectionStyle.stepStageHeader(isPrep: true, count: prepSteps.count)
                                            VStack(spacing: 12) {
                                                ForEach(prepSteps, id: \.element.id) { idx, step in
                                                    stepRow(step: step, stepIndex: idx, item: item)
                                                }
                                            }
                                        }
                                    }
                                    if !cookSteps.isEmpty {
                                        VStack(alignment: .leading, spacing: 10) {
                                            if !prepSteps.isEmpty { Divider().opacity(0.45) }
                                            RecipeSectionStyle.stepStageHeader(isPrep: false, count: cookSteps.count)
                                            VStack(spacing: 12) {
                                                ForEach(cookSteps, id: \.element.id) { idx, step in
                                                    stepRow(step: step, stepIndex: idx, item: item)
                                                }
                                            }
                                        }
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
                        
                        // 6. 底部轻触收回按钮
                        Button(action: {
                            toggleCardExpansion(for: item.id)
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 12, weight: .bold))
                                Text("轻触收回详情")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .transition(.identity)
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
                    .contentShape(Rectangle())
                    .onTapGesture {
                        toggleCardExpansion(for: item.id)
                    }
                }
            }
            
            if !item.isPendingOrActive {
                Divider()
                
                // 底部操作栏（删除 + 重新识别 + 黑底白字入库）
                HStack(spacing: 10) {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        LLMRecipeClient.shared.updateAuditLogStatus(taskId: item.id, status: "deleted")
                        queueManager.remove(byId: item.id)
                    }) {
                        Text("删除")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.red.opacity(0.85))
                    }
                    
                    Spacer()
                    
                    let isRetrying = workflowManager.retryingItemIds.contains(item.id)
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        LLMRecipeClient.shared.updateAuditLogStatus(taskId: item.id, status: "reprocessed")
                        AnalyticsManager.shared.track(eventName: "pending_reprocess_click", properties: [
                            "item_id": item.id,
                            "prev_status": item.status.rawValue,
                            "source_tag": item.sourceTag
                        ])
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
                    
                    if !item.isNotFood && item.status != .failed {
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
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.black)
                            .clipShape(Capsule())
                            .shadow(color: Color.black.opacity(0.18), radius: 4, y: 2)
                        }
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
        .transition(.asymmetric(insertion: .opacity, removal: .scale(scale: 0.90).combined(with: .opacity)))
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
    
    // MARK: - Cover Image Helper (内存缓存解码结果，彻底消除展开/收起时重复解码导致的图片闪烁)
    private static let coverImageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 60
        return c
    }()
    
    private var noImageGrayPlaceholder: some View {
        ZStack {
            Color(uiColor: .systemGray5)
            Image(systemName: "photo")
                .font(.system(size: 24, weight: .regular))
                .foregroundColor(Color(uiColor: .systemGray3))
        }
    }

    @ViewBuilder
    private func coverImageView(for item: PendingRecipeItem, fitMode: Bool = false) -> some View {
        let resolvedImage: UIImage? = {
            guard let data = item.coverImageData else { return nil }
            let key = "\(item.id)_\(data.count)" as NSString
            if let cached = Self.coverImageCache.object(forKey: key) {
                return cached
            }
            if let uiImg = UIImage(data: data) {
                Self.coverImageCache.setObject(uiImg, forKey: key)
                return uiImg
            }
            return nil
        }()
        if let uiImg = resolvedImage {
            if fitMode {
                Image(uiImage: uiImg)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(uiImage: uiImg)
                    .resizable()
                    .scaledToFill()
            }
        } else {
            noImageGrayPlaceholder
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
        VStack(alignment: .center, spacing: 6) {
            IngredientThumbnailView(
                name: name,
                imageName: imageName,
                cornerRadius: 14,
                isSquareFill: true
            )
            VStack(alignment: .center, spacing: 2) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if !amount.isEmpty {
                    Text(amount)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private static let seasoningPalette: [UInt] = [0x5C3A28, 0xE0A314, 0x5E8C31, 0x544E49]

    @ViewBuilder
    private func seasoningBar(seasoning: PendingRecipeItem.RecipeSeasoningItem, index: Int) -> some View {
        let hex = Self.seasoningPalette[index % Self.seasoningPalette.count]
        let barColor = Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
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
                        .fill(barColor)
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
                
                let allIngredientNames = item.mainIngredients.map(\.name)
                    + item.auxiliaryIngredients.map(\.name)
                    + item.seasonings.map(\.name)
                Text(RecipeSectionStyle.highlightedStepText(
                    step.text,
                    ingredientNames: allIngredientNames,
                    baseFont: .system(size: 13.5, weight: .regular),
                    highlightFont: .system(size: 14, weight: .heavy),
                    baseColor: Color.primary.opacity(0.72),
                    highlightColor: Color(red: 0.06, green: 0.06, blue: 0.08)
                ))
                    .lineSpacing(3.5)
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
}

// MARK: - 分类入库选择模态弹窗
private struct CategorySelectionModal: View {
    let recipeItem: PendingRecipeItem
    let onCommit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var dataManager = RecipeDataManager.shared
    @State private var showAddCategorySheet: Bool = false
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("请选择要归类的菜谱分类")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .padding(.top, 10)
                
                List {
                    Section {
                        ForEach(dataManager.categories) { cat in
                            Button(action: {
                                onCommit(cat.id)
                                dismiss()
                            }) {
                                HStack(spacing: 14) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color(red: 0.95, green: 0.65, blue: 0.35).opacity(0.14))
                                            .frame(width: 36, height: 36)
                                        CategoryIconView(iconName: cat.iconName, size: 19)
                                    }
                                    
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cat.name)
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundColor(.primary)
                                        Text("\(cat.count) 道菜品")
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
                    
                    Section {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            showAddCategorySheet = true
                        }) {
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                                        .frame(width: 36, height: 36)
                                    Image(systemName: "plus")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(.primary)
                                }
                                
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("新建分类")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(.primary)
                                    Text("创建新文件夹并直接存入该菜谱")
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button("新建") {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showAddCategorySheet = true
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
            .sheet(isPresented: $showAddCategorySheet) {
                AddCategorySheet(
                    dataManager: dataManager,
                    onCreated: { newCategory in
                        onCommit(newCategory.id)
                        dismiss()
                    },
                    onDismiss: {
                        showAddCategorySheet = false
                    }
                )
            }
        }
        .presentationDetents([.medium, .large])
    }
}
