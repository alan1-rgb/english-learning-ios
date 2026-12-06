import CoreTransferable
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 相册和相机最后都变成有界 JPEG：修正方向、缩到 2048 像素，并去掉原照片的定位等元数据。
/// 本地只在本次登录的内存保留这份数据，上传失败不会要求用户重新去相册选择。
struct ChatImagePayload {
    let data: Data

    static func make(fileURL: URL) throws -> ChatImagePayload {
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2_048,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            throw APIError.invalidRequest("无法读取这张图片，请选择其他图片。")
        }
        return try make(image: UIImage(cgImage: thumbnail))
    }

    static func make(image: UIImage) throws -> ChatImagePayload {
        guard image.size.width > 0, image.size.height > 0 else {
            throw APIError.invalidRequest("图片尺寸无效。")
        }
        let scale = min(1, 2_048 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // 绘制到新画布会应用 UIImage 的方向；透明区域铺白底，避免转换 JPEG 后变成黑底。
        let normalized = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        for quality in [0.85, 0.65, 0.45] {
            if let data = normalized.jpegData(compressionQuality: quality),
               !data.isEmpty, data.count <= ChatImageMultipart.maximumBytes {
                return ChatImagePayload(data: data)
            }
        }
        throw APIError.invalidRequest("图片压缩后仍过大，请选择其他图片。")
    }
}

/// PhotosPicker 给出的文件只保证在 importing 回调期间有效，所以在这里完成降采样。
/// 不读取完整原图 Data、不保留系统临时 URL，也不申请整个相册的读取权限。
struct ChatPickedImage: Transferable {
    let payload: ChatImagePayload

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            ChatPickedImage(payload: try ChatImagePayload.make(fileURL: received.file))
        }
    }
}
