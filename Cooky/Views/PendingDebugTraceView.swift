import SwiftUI

#if DEBUG
/// 待入库识别全流程调试面板（仅 DEBUG 可见，Release 正式包自动隐藏）
public struct PendingDebugTraceView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var traceStore = RecipeDebugTraceStore.shared

    @State private var selectedTaskId: String?
    @State private var copiedHint: String? = nil
    @State private var showFullscreenImage: Bool = false

    public init(initialTaskId: String? = nil) {
        _selectedTaskId = State(initialValue: initialTaskId)
    }

    private var activeTrace: RecipeDebugTrace? {
        if let id = selectedTaskId, let exact = traceStore.traces[id] {
            return exact
        }
        return traceStore.sortedTraces.first
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if traceStore.sortedTraces.isEmpty {
                        emptyState
                    } else {
                        if traceStore.sortedTraces.count > 1 {
                            taskPicker
                        }
                        if let trace = activeTrace {
                            metaCard(trace)
                            stitchedImageSection(trace)
                            textSection(
                                title: "发送给模型的完整 Prompt",
                                content: trace.fullPrompt,
                                copyLabel: "Prompt"
                            )
                            textSection(
                                title: "模型原始返回结果",
                                content: trace.rawResponse.isEmpty ? (trace.errorMessage ?? "（无返回内容）") : trace.rawResponse,
                                copyLabel: "返回结果"
                            )
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("识别流程 Debug")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .overlay(alignment: .bottom) {
                if let copiedHint {
                    Text("已复制 \(copiedHint)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.82))
                        .clipShape(Capsule())
                        .padding(.bottom, 16)
                        .transition(.opacity)
                }
            }
            .fullScreenCover(isPresented: $showFullscreenImage) {
                if let trace = activeTrace, let img = traceStore.stitchedImage(for: trace) {
                    ZStack(alignment: .topTrailing) {
                        Color.black.ignoresSafeArea()
                        ScrollView([.horizontal, .vertical]) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: UIScreen.main.bounds.width * 2.2)
                        }
                        Button(action: { showFullscreenImage = false }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 28))
                                .foregroundColor(.white.opacity(0.9))
                                .padding(20)
                        }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "ladybug")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("暂无调试记录")
                .font(.system(size: 16, weight: .semibold))
            Text("发起一次视频、照片或链接解析后，这里会记录拼接图、完整 Prompt 与模型原始输出。")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private var taskPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(traceStore.sortedTraces) { trace in
                    let isSelected = (activeTrace?.taskId == trace.taskId)
                    Button(action: { selectedTaskId = trace.taskId }) {
                        Text("\(trace.sourceTag.isEmpty ? "任务" : trace.sourceTag) · \(trace.taskId.prefix(6))")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(isSelected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(isSelected ? Color.black : Color(uiColor: .secondarySystemGroupedBackground))
                            .clipShape(Capsule())
                    }
                }
            }
        }
    }

    private func metaCard(_ trace: RecipeDebugTrace) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("基础信息")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                if let err = trace.errorMessage, !err.isEmpty {
                    Text("异常")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.red)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.12))
                        .clipShape(Capsule())
                } else {
                    Text("完成")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.12))
                        .clipShape(Capsule())
                }
            }
            infoRow("任务 ID", trace.taskId)
            infoRow("来源", trace.sourceTag.isEmpty ? "-" : trace.sourceTag)
            infoRow("模型", trace.modelName.isEmpty ? "-" : trace.modelName)
            infoRow("Prompt 版本", trace.promptVersion.isEmpty ? "-" : trace.promptVersion)
            infoRow("耗时", "\(trace.durationMs) ms")
            if let err = trace.errorMessage, !err.isEmpty {
                Text("错误信息：\(err)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.red)
                    .padding(.top, 4)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
        }
    }

    private func stitchedImageSection(_ trace: RecipeDebugTrace) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("1. 提交给模型的拼接图")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                if traceStore.stitchedImage(for: trace) != nil {
                    Text("点击放大")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            if let img = traceStore.stitchedImage(for: trace) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onTapGesture {
                        showFullscreenImage = true
                    }
            } else {
                Text("本次为纯文本解析（无拼接图片）")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func textSection(title: String, content: String, copyLabel: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Button(action: {
                    UIPasteboard.general.string = content
                    withAnimation { copiedHint = copyLabel }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation { copiedHint = nil }
                    }
                }) {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            ScrollView {
                Text(content.isEmpty ? "（空）" : content)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 260)
            .padding(10)
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
#endif

