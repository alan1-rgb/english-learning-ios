import Foundation

/// 标签就是服务端词条 tags 中的原始 token；不能翻译、合并大小写或推断为职场分类。
/// 词数由服务端统计已导入的共享词条，不能用当前已加载页数或标签词数之和代替。
struct DictionaryTag: Decodable, Identifiable, Equatable {
    let tag: String
    let wordCount: Int64
    var id: String { tag }
}

struct DictionaryTagsResponse: Decodable {
    let items: [DictionaryTag]
    // 接口没有说明文案时显示本地口径；有文案时保留服务端原文。
    let message: String?
}

/// 与既有词书分页一致，游标保留字符串，避免 BIGINT 经浮点数转换后丢失精度。
/// nextAfterId 为 nil 才代表结束，不能因为这一页不足 50 条就提前停止。
struct DictionaryBrowsePage: Decodable {
    let items: [DictionaryWord]
    let nextAfterId: String?
}
