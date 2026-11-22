import Foundation
import UIKit

/// 开发调试用的识别全流程记录（仅在 DEBUG 下由 UI 展示，Release 构建自动隐藏）
public struct RecipeDebugTrace: Codable, Identifiable {
    public var id: String { taskId }
    public let taskId: String
    public var sourceTag: String
    public var modelName: String
    public var promptVersion: String
    public var timelineText: String
    public var fullPrompt: String
    public var rawResponse: String
    public var errorMessage: String?
    public var durationMs: Int
    public var stitchedImageFileName: String?
    public var createdAt: Date
}

public final class RecipeDebugTraceStore: ObservableObject {
    public static let shared = RecipeDebugTraceStore()

    @Published public private(set) var traces: [String: RecipeDebugTrace] = [:]
    private let queue = DispatchQueue(label: "com.flamingowt.cooky.debugtrace", qos: .utility)

    private lazy var dirURL: URL? = {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("cooky_debug_traces", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {
        loadAllFromDisk()
    }

    public func setSourceTag(_ taskId: String, sourceTag: String) {
        #if DEBUG
        DispatchQueue.main.async {
            if var existing = self.traces[taskId] {
                existing.sourceTag = sourceTag
                self.traces[taskId] = existing
                self.saveTraceToDisk(existing)
            } else {
                let placeholder = RecipeDebugTrace(
                    taskId: taskId,
                    sourceTag: sourceTag,
                    modelName: "",
                    promptVersion: "",
                    timelineText: "",
                    fullPrompt: "",
                    rawResponse: "",
                    errorMessage: nil,
                    durationMs: 0,
                    stitchedImageFileName: nil,
                    createdAt: Date()
                )
                self.traces[taskId] = placeholder
            }
        }
        #endif
    }

    public func saveTrace(
        taskId: String,
        modelName: String,
        promptVersion: String,
        timelineText: String,
        fullPrompt: String,
        rawResponse: String,
        errorMessage: String?,
        durationMs: Int,
        stitchedImageData: Data?
    ) {
        #if DEBUG
        var imageFileName: String? = nil
        if let data = stitchedImageData, let dir = dirURL {
            let fileName = "\(taskId)_stitched.jpg"
            let imgURL = dir.appendingPathComponent(fileName)
            try? data.write(to: imgURL, options: .atomic)
            imageFileName = fileName
        }

        DispatchQueue.main.async {
            let sourceTag = self.traces[taskId]?.sourceTag ?? ""
            let trace = RecipeDebugTrace(
                taskId: taskId,
                sourceTag: sourceTag,
                modelName: modelName,
                promptVersion: promptVersion,
                timelineText: timelineText,
                fullPrompt: fullPrompt,
                rawResponse: rawResponse,
                errorMessage: errorMessage,
                durationMs: durationMs,
                stitchedImageFileName: imageFileName ?? self.traces[taskId]?.stitchedImageFileName,
                createdAt: Date()
            )
            self.traces[taskId] = trace
            self.saveTraceToDisk(trace)
        }
        #endif
    }

    public func stitchedImage(for trace: RecipeDebugTrace) -> UIImage? {
        guard let name = trace.stitchedImageFileName,
              let url = dirURL?.appendingPathComponent(name) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    public var sortedTraces: [RecipeDebugTrace] {
        traces.values.sorted { $0.createdAt > $1.createdAt }
    }

    private func saveTraceToDisk(_ trace: RecipeDebugTrace) {
        guard let dir = dirURL else { return }
        let fileURL = dir.appendingPathComponent("\(trace.taskId).json")
        queue.async {
            if let data = try? JSONEncoder().encode(trace) {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    private func loadAllFromDisk() {
        #if DEBUG
        guard let dir = dirURL,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        var loaded: [String: RecipeDebugTrace] = [:]
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let trace = try? JSONDecoder().decode(RecipeDebugTrace.self, from: data) {
                loaded[trace.taskId] = trace
            }
        }
        self.traces = loaded
        #endif
    }
}

