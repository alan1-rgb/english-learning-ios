import Foundation

/// 本地身份包含课文、版本及句子索引，防止同一个索引在切课或改版后复用旧讲解。
/// 请求字段由服务按后端契约编码；这些定位字段不等于全部都需要发送给后端。
struct LessonExplanationTarget: Equatable {
    let lessonId: String
    let contentVersion: Int
    let sentenceIndex: Int
    let text: String

    init(lesson: LessonDetail, index: Int) {
        lessonId = lesson.id
        contentVersion = lesson.version
        sentenceIndex = index
        text = lesson.sentences.indices.contains(index) ? lesson.sentences[index].text : ""
    }
}
