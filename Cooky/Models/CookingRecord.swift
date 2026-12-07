import Foundation
import UIKit

public struct CookingRecord: Identifiable, Hashable, Codable {
    public let id: String
    public let date: Date
    public let dishId: String
    public let note: String?
    /// true = 未来饮食计划（月历以文字胶囊展示），false = 已完成打卡（月历以圆图展示）
    public var isPlanned: Bool
    /// 长按日期拍照/选图保存的本地文件名（存于 Documents 目录）
    public let photoFileName: String?
    /// 照片卡片标题（默认「下厨随手拍」）
    public let customTitle: String?
    
    public var isPhotoCard: Bool {
        if let f = photoFileName, !f.isEmpty { return true }
        return false
    }
    
    public init(
        id: String = UUID().uuidString,
        date: Date,
        dishId: String,
        note: String? = nil,
        isPlanned: Bool = false,
        photoFileName: String? = nil,
        customTitle: String? = nil
    ) {
        self.id = id
        self.date = date
        self.dishId = dishId
        self.note = note
        self.isPlanned = isPlanned
        self.photoFileName = photoFileName
        self.customTitle = customTitle
    }
    
    enum CodingKeys: String, CodingKey {
        case id, date, dishId, note, isPlanned, photoFileName, customTitle
    }
    
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        date = try c.decode(Date.self, forKey: .date)
        dishId = try c.decode(String.self, forKey: .dishId)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        isPlanned = try c.decodeIfPresent(Bool.self, forKey: .isPlanned) ?? false
        photoFileName = try c.decodeIfPresent(String.self, forKey: .photoFileName)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
    }
}

extension CookingRecord {
    private static let storageKey = "com.flamingowt.cooky_cooking_records_v1"
    
    public static func loadSaved(dishes: [Dish]) -> [CookingRecord] {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([CookingRecord].self, from: data) {
            let cleaned = decoded.filter { !$0.isPlanned }
            if cleaned.count != decoded.count {
                save(cleaned)
            }
            return cleaned
        }
        return sampleRecords(dishes: dishes)
    }
    
    public static let didSaveNotification = Notification.Name("CookyLocalCookingRecordsDidChange")

    public static func save(_ records: [CookingRecord], triggerCloudSync: Bool = true) {
        if let encoded = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
            if triggerCloudSync {
                NotificationCenter.default.post(name: didSaveNotification, object: nil)
            }
        }
    }
    
    /// 将拍照或相册选取的美食图压缩保存到 Documents，供日历照片卡片持久化展示
    public static func savePhoto(_ image: UIImage) -> String? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let maxSide: CGFloat = 1200
        let size = image.size
        let scale = min(1.0, maxSide / max(size.width, size.height))
        let targetSize = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let data = resized.jpegData(compressionQuality: 0.85) else { return nil }
        let fileName = "calendar_photo_\(UUID().uuidString.prefix(10)).jpg"
        let url = docs.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }
    
    // Fresh user starts with an empty calendar (no legacy sample records)
    public static func sampleRecords(dishes: [Dish]) -> [CookingRecord] {
        return []
    }
}
