import SwiftUI
import Photos

/// 菜谱分享卡片工坊：支持「小红书 3:4 杂志组图（3张）」与「朋友圈一图流长图」
public struct RecipeShareCardSheet: View {
    public let dish: Dish

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var dataManager = RecipeDataManager.shared

    private enum ShareCardMode: String, CaseIterable {
        case xiaohongshu = "3:4 组图"
        case moments = "朋友圈长图"
    }

    @State private var mode: ShareCardMode = .xiaohongshu
    @State private var xhsPageIndex: Int = 0
    @State private var showSignature: Bool = true
    @State private var isExporting: Bool = false
    @State private var shareImagesToPresent: [UIImage] = []
    @State private var showSystemShareSheet: Bool = false
    @State private var alertTitle: String = ""
    @State private var alertMessage: String = ""
    @State private var showAlert: Bool = false

    public init(dish: Dish) {
        self.dish = dish
    }

    private var nickname: String {
        let name = dataManager.userNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "船长" : name
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // 顶部模式切换
                Picker("卡片模式", selection: $mode) {
                    ForEach(ShareCardMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .onChange(of: mode) { _, _ in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }

                // 中间实时预览区
                if mode == .xiaohongshu {
                    VStack(spacing: 10) {
                        TabView(selection: $xhsPageIndex) {
                            previewCardFrame {
                                xhsCoverCard
                            }
                            .tag(0)

                            previewCardFrame {
                                xhsIngredientsCard
                            }
                            .tag(1)

                            previewCardFrame {
                                xhsStepsCard
                            }
                            .tag(2)
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))

                        // 3 页切换指示器
                        HStack(spacing: 10) {
                            pagePill(index: 0, title: "1 封面")
                            pagePill(index: 1, title: "2 备料图鉴")
                            pagePill(index: 2, title: "3 制作步骤")
                        }
                        .padding(.bottom, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        momentsLongCard
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .shadow(color: Color.black.opacity(0.09), radius: 16, y: 8)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 16)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // 底部控制栏（防限流开关 + 保存/分享）
                bottomControlBar
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("分享菜谱卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(.secondary)
                }
            }
        }
        .sheet(isPresented: $showSystemShareSheet) {
            ActivityViewController(activityItems: shareImagesToPresent)
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    // MARK: - Preview Frame & Page Indicator

    @ViewBuilder
    private func previewCardFrame<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let built = content()
        GeometryReader { geo in
            let availW = geo.size.width - 36
            let availH = geo.size.height - 16
            let scale = min(availW / 360.0, availH / 480.0, 1.0)

            built
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: Color.black.opacity(0.10), radius: 16, y: 8)
                .scaleEffect(scale)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
        }
    }

    private func pagePill(index: Int, title: String) -> some View {
        let active = (xhsPageIndex == index)
        return Button(action: {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                xhsPageIndex = index
            }
        }) {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .foregroundColor(active ? .white : .secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(active ? Color.black : Color(uiColor: .secondarySystemGroupedBackground)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Control Bar

    private var bottomControlBar: some View {
        VStack(spacing: 12) {
            HStack {
                Text("显示「\(nickname).de私厨」署名")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                Toggle("", isOn: $showSignature)
                    .labelsHidden()
                    .tint(.black)
                    .scaleEffect(0.88, anchor: .trailing)
            }
            .padding(.horizontal, 4)

            HStack(spacing: 12) {
                Button(action: saveToPhotoLibrary) {
                    HStack(spacing: 6) {
                        if isExporting {
                            ProgressView().tint(.primary).scaleEffect(0.8)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        Text(mode == .xiaohongshu ? "存3张图 + 复制文案" : "保存长图到相册")
                            .font(.system(size: 14.5, weight: .semibold))
                    }
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                            )
                    )
                }
                .disabled(isExporting)
                .buttonStyle(.plain)

                Button(action: shareViaSystemSheet) {
                    HStack(spacing: 6) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("直接分享")
                            .font(.system(size: 14.5, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .frame(width: 124, height: 48)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black))
                }
                .disabled(isExporting)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(
            Color(uiColor: .systemBackground)
                .shadow(color: Color.black.opacity(0.06), radius: 12, y: -4)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    // MARK: - 小红书 3:4 卡片 1：杂志封面卡 (360 x 480)

    private var xhsCoverCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部杂志抬头
            HStack(alignment: .center) {
                if showSignature {
                    HStack(spacing: 5) {
                        Text("\(nickname).de")
                            .font(.system(size: 13, weight: .medium, design: .serif))
                            .foregroundColor(Color(red: 0.30, green: 0.27, blue: 0.24))
                        Text("私厨")
                            .font(.system(size: 15, weight: .bold, design: .serif))
                            .foregroundColor(Color(red: 0.12, green: 0.11, blue: 0.10))
                        Text("家味")
                            .font(.system(size: 8.5, weight: .bold, design: .serif))
                            .foregroundColor(Color(red: 0.74, green: 0.22, blue: 0.18))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(Color(red: 0.74, green: 0.22, blue: 0.18), lineWidth: 0.8)
                            )
                    }
                } else {
                    Text("COOKY PRIVATE KITCHEN")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.4)
                        .foregroundColor(Color(red: 0.48, green: 0.44, blue: 0.40))
                }

                Spacer()

                Text("RECIPE 01/03")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(red: 0.56, green: 0.52, blue: 0.47))
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            // 大幅成品主图
            ZStack(alignment: .bottomLeading) {
                cardHeroImage(height: 244, cornerRadius: 16)

                // 右上角轻标签
                HStack(spacing: 6) {
                    tagChip(icon: "clock", text: dish.shortTime)
                    if !dish.calories.isEmpty {
                        tagChip(icon: "flame", text: dish.calories)
                    }
                    tagChip(icon: "star.fill", text: dish.difficulty)
                }
                .padding(12)
            }
            .padding(.horizontal, 18)

            // 菜名与简介
            VStack(alignment: .leading, spacing: 6) {
                Text(dish.name)
                    .font(.system(size: 24, weight: .bold, design: .serif))
                    .foregroundColor(Color(red: 0.11, green: 0.10, blue: 0.09))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text(dish.subtitle.isEmpty ? dish.description : dish.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(red: 0.44, green: 0.40, blue: 0.36))
                    .lineLimit(2)
                    .lineSpacing(3)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            Spacer(minLength: 8)

            cardEditorialFooter
        }
        .frame(width: 360, height: 480)
        .background(Color(red: 0.980, green: 0.973, blue: 0.957))
    }

    // MARK: - 小红书 3:4 卡片 2：食材图鉴卡 (360 x 480)

    private var xhsIngredientsCard: some View {
        let combinedIngredients: [(name: String, amount: String, imageName: String)] =
            (dish.mainIngredientItems.map { ($0.name, $0.amount, $0.imageName) }
             + dish.auxiliaryIngredientItems.map { ($0.name, $0.amount, $0.imageName) })
        let displayedIngredients = Array(combinedIngredients.prefix(9))
        let seasonings = dish.seasoningItems

        return VStack(alignment: .leading, spacing: 0) {
            // 顶部抬头
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("备料图鉴")
                        .font(.system(size: 18, weight: .bold, design: .serif))
                        .foregroundColor(Color(red: 0.12, green: 0.11, blue: 0.10))
                    Text("\(dish.name) · 共 \(combinedIngredients.count) 种食材")
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 0.50, green: 0.46, blue: 0.42))
                }
                Spacer()
                Text("RECIPE 02/03")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(red: 0.56, green: 0.52, blue: 0.47))
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            // 3 列纯白影棚食材图鉴网格
            let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Array(displayedIngredients.enumerated()), id: \.offset) { _, item in
                    VStack(spacing: 4) {
                        ingredientThumbImage(item.imageName, size: 42)
                        Text(item.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(red: 0.14, green: 0.13, blue: 0.12))
                            .lineLimit(1)
                        Text(cleanAmount(item.amount))
                            .font(.system(size: 9.5))
                            .foregroundColor(Color(red: 0.52, green: 0.48, blue: 0.44))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color(red: 0.91, green: 0.89, blue: 0.85), lineWidth: 0.8)
                            )
                    )
                }
            }
            .padding(.horizontal, 18)

            // 调料清单
            if !seasonings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("调料")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(Color(red: 0.60, green: 0.40, blue: 0.18))

                    let textLine = seasonings.prefix(8).map { s in
                        let amt = cleanAmount(s.amount)
                        return amt.isEmpty ? s.name : "\(s.name) \(amt)"
                    }.joined(separator: "  ·  ")

                    Text(textLine)
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 0.34, green: 0.31, blue: 0.28))
                        .lineLimit(3)
                        .lineSpacing(4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.85))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color(red: 0.91, green: 0.89, blue: 0.85), lineWidth: 0.8)
                        )
                )
                .padding(.horizontal, 18)
                .padding(.top, 10)
            }

            Spacer(minLength: 6)

            cardEditorialFooter
        }
        .frame(width: 360, height: 480)
        .background(Color(red: 0.980, green: 0.973, blue: 0.957))
    }

    // MARK: - 小红书 3:4 卡片 3：烹饪步骤卡 (360 x 480)

    private var xhsStepsCard: some View {
        let steps = Array(dish.stepList.prefix(5))
        let tip = dish.chefNotes.first

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("制作步骤")
                        .font(.system(size: 18, weight: .bold, design: .serif))
                        .foregroundColor(Color(red: 0.12, green: 0.11, blue: 0.10))
                    Text("\(dish.name) · \(dish.shortTime)")
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 0.50, green: 0.46, blue: 0.42))
                }
                Spacer()
                Text("RECIPE 03/03")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(red: 0.56, green: 0.52, blue: 0.47))
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                    HStack(alignment: .center, spacing: 10) {
                        if let stepImg = DishImageLoader.uiImage(for: step.imageName) {
                            Image(uiImage: stepImg)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text("STEP \(String(format: "%02d", idx + 1))")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundColor(Color(red: 0.62, green: 0.44, blue: 0.24))

                            Text(step.text)
                                .font(.system(size: 11.5))
                                .foregroundColor(Color(red: 0.18, green: 0.17, blue: 0.15))
                                .lineSpacing(2.5)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color(red: 0.91, green: 0.89, blue: 0.85), lineWidth: 0.8)
                            )
                    )
                }

                if let tip = tip, !tip.isEmpty, steps.count <= 4 {
                    HStack(alignment: .top, spacing: 6) {
                        Text("小贴士")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(red: 0.72, green: 0.40, blue: 0.14))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(red: 0.96, green: 0.90, blue: 0.82)))
                        Text(tip)
                            .font(.system(size: 10.5))
                            .foregroundColor(Color(red: 0.40, green: 0.36, blue: 0.32))
                            .lineLimit(2)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 18)

            Spacer(minLength: 6)

            cardEditorialFooter
        }
        .frame(width: 360, height: 480)
        .background(Color(red: 0.980, green: 0.973, blue: 0.957))
    }

    // MARK: - 朋友圈一图流长图 (宽 360pt，自适应高度)

    private var momentsLongCard: some View {
        let mainItems = dish.mainIngredientItems
        let auxItems = dish.auxiliaryIngredientItems
        let seasonings = dish.seasoningItems
        let steps = dish.stepList
        let cols = Array(repeating: GridItem(.flexible(), spacing: 7), count: 4)

        return VStack(alignment: .leading, spacing: 0) {
            // 顶部品牌头
            HStack {
                if showSignature {
                    HStack(spacing: 5) {
                        Text("\(nickname).de")
                            .font(.system(size: 13, weight: .medium, design: .serif))
                            .foregroundColor(Color(red: 0.30, green: 0.27, blue: 0.24))
                        Text("私厨")
                            .font(.system(size: 15, weight: .bold, design: .serif))
                            .foregroundColor(Color(red: 0.12, green: 0.11, blue: 0.10))
                        Text("家味")
                            .font(.system(size: 8.5, weight: .bold, design: .serif))
                            .foregroundColor(Color(red: 0.74, green: 0.22, blue: 0.18))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(Color(red: 0.74, green: 0.22, blue: 0.18), lineWidth: 0.8)
                            )
                    }
                } else {
                    Text("COOKY PRIVATE RECIPE")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.4)
                        .foregroundColor(Color(red: 0.48, green: 0.44, blue: 0.40))
                }
                Spacer()
                Text(todayDateString)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(red: 0.54, green: 0.50, blue: 0.45))
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            // 成品主图
            cardHeroImage(height: 210, cornerRadius: 16)
                .padding(.horizontal, 18)

            // 菜名 + 指标
            VStack(alignment: .leading, spacing: 6) {
                Text(dish.name)
                    .font(.system(size: 23, weight: .bold, design: .serif))
                    .foregroundColor(Color(red: 0.11, green: 0.10, blue: 0.09))

                if !dish.subtitle.isEmpty {
                    Text(dish.subtitle)
                        .font(.system(size: 12.5))
                        .foregroundColor(Color(red: 0.45, green: 0.41, blue: 0.37))
                }

                HStack(spacing: 8) {
                    metaPill(text: "耗时 \(dish.shortTime)")
                    if !dish.calories.isEmpty {
                        metaPill(text: dish.calories)
                    }
                    metaPill(text: dish.difficulty)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            // 主料（与原始菜单一致）
            if !mainItems.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    RecipeSectionStyle.ingredientGroupHeader(
                        title: "主料",
                        count: mainItems.count,
                        accentColor: RecipeSectionStyle.mainColor
                    )

                    LazyVGrid(columns: cols, spacing: 7) {
                        ForEach(Array(mainItems.enumerated()), id: \.offset) { _, item in
                            momentsIngredientTile(name: item.name, amount: item.amount, imageName: item.imageName)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
            }

            // 辅料（与原始菜单一致）
            if !auxItems.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    RecipeSectionStyle.ingredientGroupHeader(
                        title: "辅料",
                        count: auxItems.count,
                        accentColor: RecipeSectionStyle.auxiliaryColor
                    )

                    LazyVGrid(columns: cols, spacing: 7) {
                        ForEach(Array(auxItems.enumerated()), id: \.offset) { _, item in
                            momentsIngredientTile(name: item.name, amount: item.amount, imageName: item.imageName)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
            }

            // 调料（与原始菜单一致）
            if !seasonings.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    RecipeSectionStyle.ingredientGroupHeader(
                        title: "调料",
                        count: seasonings.count,
                        accentColor: RecipeSectionStyle.seasoningColor
                    )

                    let sLine = seasonings.map { s in
                        let amt = cleanAmount(s.amount)
                        return amt.isEmpty ? s.name : "\(s.name) \(amt)"
                    }.joined(separator: "  ·  ")

                    Text(sLine)
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(red: 0.34, green: 0.31, blue: 0.28))
                        .lineSpacing(4)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.white)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color(red: 0.91, green: 0.89, blue: 0.85), lineWidth: 0.8)
                                )
                        )
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
            }

            // 制作步骤
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(title: "制作步骤", subtitle: "\(steps.count) 步")

                    ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                        HStack(alignment: .top, spacing: 10) {
                            if let stepImg = DishImageLoader.uiImage(for: step.imageName) {
                                Image(uiImage: stepImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 60, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("STEP \(String(format: "%02d", idx + 1))")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.62, green: 0.44, blue: 0.24))

                                Text(step.text)
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(red: 0.20, green: 0.18, blue: 0.16))
                                    .lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.white)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color(red: 0.91, green: 0.89, blue: 0.85), lineWidth: 0.8)
                                )
                        )
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
            }

            // 底部转化落款
            cardEditorialFooter
                .padding(.top, 16)
        }
        .frame(width: 360)
        .background(Color(red: 0.980, green: 0.973, blue: 0.957))
    }

    // MARK: - Shared Visual Building Blocks

    private var cardEditorialFooter: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color(red: 0.88, green: 0.85, blue: 0.80))
                .frame(height: 0.7)
                .padding(.horizontal, 18)

            HStack(alignment: .center, spacing: 10) {
                // 使用 Cooky 正式 App Icon
                if let appIconImg = UIImage(named: "cooky_brand_icon") {
                    Image(uiImage: appIconImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.black.opacity(0.06), lineWidth: 0.5)
                        )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Cooky")
                        .font(.system(size: 13, weight: .bold, design: .serif))
                        .foregroundColor(Color(red: 0.14, green: 0.13, blue: 0.12))
                    Text("刷到的菜谱，3秒变私人菜单")
                        .font(.system(size: 9.5))
                        .foregroundColor(Color(red: 0.52, green: 0.48, blue: 0.44))
                }

                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
        }
    }

    @ViewBuilder
    private func cardHeroImage(height: CGFloat, cornerRadius: CGFloat) -> some View {
        if let uiImg = DishImageLoader.uiImage(for: dish.imageName) {
            Image(uiImage: uiImg)
                .resizable()
                .scaledToFill()
                .frame(width: 324, height: height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(red: 0.92, green: 0.90, blue: 0.86))
                .frame(width: 324, height: height)
                .overlay(
                    Image(systemName: "fork.knife")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                )
        }
    }

    @ViewBuilder
    private func ingredientThumbImage(_ imageName: String, size: CGFloat) -> some View {
        if let img = DishImageLoader.uiImage(for: imageName) {
            Image(uiImage: img)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "leaf.fill")
                .font(.system(size: size * 0.45))
                .foregroundColor(Color(red: 0.65, green: 0.60, blue: 0.55))
                .frame(width: size, height: size)
        }
    }

    private func momentsIngredientTile(name: String, amount: String, imageName: String) -> some View {
        VStack(spacing: 3) {
            ingredientThumbImage(imageName, size: 36)
            Text(name)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color(red: 0.15, green: 0.14, blue: 0.13))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(cleanAmount(amount))
                .font(.system(size: 9))
                .foregroundColor(Color(red: 0.54, green: 0.50, blue: 0.46))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .padding(.horizontal, 3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(red: 0.91, green: 0.89, blue: 0.85), lineWidth: 0.8)
                )
        )
    }

    private func tagChip(icon: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.62)))
    }

    private func metaPill(text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(Color(red: 0.36, green: 0.33, blue: 0.30))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(Color.white)
                    .overlay(Capsule().stroke(Color(red: 0.89, green: 0.86, blue: 0.82), lineWidth: 0.8))
            )
    }

    private func sectionHeader(title: String, subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 15, weight: .bold, design: .serif))
                .foregroundColor(Color(red: 0.13, green: 0.12, blue: 0.11))
            Spacer()
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundColor(Color(red: 0.55, green: 0.51, blue: 0.47))
        }
    }

    private func cleanAmount(_ raw: String) -> String {
        raw.replacingOccurrences(of: "/", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var todayDateString: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd"
        return f.string(from: Date())
    }

    // MARK: - Rendering & Export (3x Ultra-Sharp)

    @MainActor
    private func renderCurrentImages() -> [UIImage] {
        if mode == .xiaohongshu {
            let cards: [AnyView] = [
                AnyView(xhsCoverCard),
                AnyView(xhsIngredientsCard),
                AnyView(xhsStepsCard)
            ]
            return cards.compactMap { renderViewToImage($0, scale: 3.0) }
        } else {
            if let longImg = renderViewToImage(AnyView(momentsLongCard), scale: 3.0) {
                return [longImg]
            }
            return []
        }
    }

    @MainActor
    private func renderViewToImage(_ view: AnyView, scale: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return renderer.uiImage
    }

    private func buildXiaohongshuCaption() -> String {
        let ingredients = dish.mainIngredientItems.prefix(4).map(\.name).joined(separator: "、")
        return "今天做了【\(dish.name)】✨ 耗时 \(dish.shortTime)，\(ingredients.isEmpty ? "备料图鉴和详细步骤都在后面几张图里啦" : "主要用到\(ingredients)，详细备料图鉴和步骤都在后面几张图里啦")～\n\n#我的私厨菜谱 #今日晚餐 #家常菜 #一学就会 #Cooky私厨"
    }

    private func saveToPhotoLibrary() {
        guard !isExporting else { return }
        isExporting = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        let images = renderCurrentImages()
        guard !images.isEmpty else {
            isExporting = false
            alertTitle = "生成失败"
            alertMessage = "卡片渲染失败，请重试。"
            showAlert = true
            return
        }

        if mode == .xiaohongshu {
            UIPasteboard.general.string = buildXiaohongshuCaption()
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    isExporting = false
                    alertTitle = "需要相册写入权限"
                    alertMessage = "请在 iPhone「设置 → Cooky → 照片」中允许添加照片，或点击右侧「直接分享」。"
                    showAlert = true
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                for img in images {
                    PHAssetChangeRequest.creationRequestForAsset(from: img)
                }
            }) { success, error in
                DispatchQueue.main.async {
                    isExporting = false
                    if success {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        AnalyticsManager.shared.track(eventName: "dish_share_card_save", properties: [
                            "dish_id": dish.id,
                            "mode": mode == .xiaohongshu ? "xiaohongshu_3x4" : "moments_long",
                            "count": images.count
                        ])
                        alertTitle = "已保存到相册"
                        if mode == .xiaohongshu {
                            alertMessage = "已保存 3 张 3:4 高清卡片到相册，并自动复制了小红书发帖文案与话题标签，打开小红书直接选图粘贴即可！"
                        } else {
                            alertMessage = "已保存高清菜谱长图到相册，可直接发朋友圈或微信好友。"
                        }
                    } else {
                        alertTitle = "保存失败"
                        alertMessage = error?.localizedDescription ?? "请稍后重试。"
                    }
                    showAlert = true
                }
            }
        }
    }

    private func shareViaSystemSheet() {
        guard !isExporting else { return }
        isExporting = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let images = renderCurrentImages()
        isExporting = false
        guard !images.isEmpty else { return }

        AnalyticsManager.shared.track(eventName: "dish_share_card_system", properties: [
            "dish_id": dish.id,
            "mode": mode == .xiaohongshu ? "xiaohongshu_3x4" : "moments_long"
        ])
        shareImagesToPresent = images
        showSystemShareSheet = true
    }
}
