import CoreFoundation
import Foundation

public enum GH7AIResponseParser {
    public static func parse(_ response: String, allowedValues: [GH7AIParameter: [UInt32]]) throws -> GH7AIDiagnosisResult {
        var json = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```"), json.hasSuffix("```"), let lineEnd = json.firstIndex(of: "\n") {
            json = String(json[json.index(after: lineEnd)...].dropLast(3))
        }
        guard json.utf8.count <= 128_000,
              let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let entries = object["items"] as? [Any] else { throw GH7AIError.invalidResponse }
        var items: [GH7AIDiagnosisItem] = []
        for raw in entries {
            guard let entry = raw as? [String: Any], let index = integer(entry["index"]),
                  (1...3).contains(index), !items.contains(where: { $0.index == Int(index) }),
                  let severity = (entry["severity"] as? String).flatMap(GH7AISeverity.init),
                  let title = text(entry["title"], max: 16), let advice = text(entry["advice"], max: 210) else { continue }
            items.append(.init(index: Int(index), severity: severity, title: title, advice: advice,
                               region: box(entry["region"]), cameraAction: action(entry["cameraAction"], allowed: allowedValues)))
            if items.count == 3 { break }
        }
        if !entries.isEmpty, items.isEmpty { throw GH7AIError.invalidResponse }
        return .init(items: items.sorted { $0.index < $1.index })
    }

    private static func text(_ value: Any?, max limit: Int) -> String? {
        guard let value = value as? String else { return nil }
        let normalized = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return normalized.isEmpty ? nil : String(normalized.prefix(limit))
    }

    private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    private static func integer(_ value: Any?) -> UInt32? {
        guard let value = number(value), value >= 0, value <= Double(UInt32.max),
              value.rounded(.towardZero) == value else { return nil }
        return UInt32(value)
    }

    private static func box(_ value: Any?) -> GH7AINormalizedBox? {
        guard let dict = value as? [String: Any], let x = number(dict["x"]), let y = number(dict["y"]),
              let width = number(dict["width"]), let height = number(dict["height"]) else { return nil }
        return .init(x: x, y: y, width: width, height: height)
    }

    private static func action(_ value: Any?, allowed: [GH7AIParameter: [UInt32]]) -> GH7AICameraAdjustment? {
        guard let dict = value as? [String: Any], Set(dict.keys) == ["parameter", "value"],
              let parameter = (dict["parameter"] as? String).flatMap(GH7AIParameter.init),
              let value = integer(dict["value"]), allowed[parameter]?.contains(value) == true,
              parameter != .peaking || value <= 1 else { return nil }
        return .init(parameter: parameter, value: value)
    }
}
