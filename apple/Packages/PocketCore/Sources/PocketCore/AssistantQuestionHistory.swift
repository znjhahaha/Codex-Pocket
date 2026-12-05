import Foundation

public struct AssistantAnsweredQuestion: Identifiable, Sendable {
    public var id: String
    public var question: String
    public var answer: String
}
public enum AssistantQuestionHistory {
    public static func questions(_ item: JSON) -> [AssistantAnsweredQuestion] {
        let arguments = item["arguments"].object.isEmpty ? (try? JSON(text: item["arguments"].string)) ?? [:] : item["arguments"]
        let answers = item["contentItems"].array.compactMap { try? JSON(text: $0["text"].string) }.first { !$0["answers"].isNull }?["answers"] ?? item["answers"]
        return arguments["questions"].array.compactMap { question in
            let id = question["id"].string
            guard !id.isEmpty, !question["question"].string.isEmpty else { return nil }
            let answer = answers[id]["answers"].array.map(\.string).joined(separator: "、")
            return AssistantAnsweredQuestion(id: id, question: question["question"].string,
                answer: question["isSecret"].bool ? "敏感回答已隐藏" : answer.isEmpty ? "未提交回答" : answer)
        }
    }
    public static func cacheSafe(_ value: JSON) -> JSON {
        var value = value
        value["questionHistory"] = .array(value["questionHistory"].array.map { history in
            var history = history, item = history["item"]
            let questions = questions(item)
            guard questions.contains(where: { $0.answer == "敏感回答已隐藏" }) else { return history }
            let answers = questions.reduce(into: [String: JSON]()) { $0[$1.id] = .object(["answers": .array([.string($1.answer)])]) }
            let safe: JSON = ["answers": .object(answers)]
            item["contentItems"] = .array([["type": "inputText", "text": .string((try? safe.encoded()) ?? "")]])
            item["answers"] = .object(answers); item["text"] = .null; item["output"] = .null
            history["item"] = item; return history
        })
        return value
    }
}
