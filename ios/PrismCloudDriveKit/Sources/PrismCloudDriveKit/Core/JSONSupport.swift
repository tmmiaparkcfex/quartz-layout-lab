import Foundation

/// Lenient JSON readers for vendor envelopes whose field types vary with
/// server version (number vs string booleans, nested `data` wrappers).
public enum JSONAny {
    public static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func object(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    public static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    public static func string(_ object: [String: Any], _ key: String) -> String? {
        if let text = object[key] as? String { return text }
        if let number = object[key] as? NSNumber { return number.stringValue }
        return nil
    }

    public static func int(_ object: [String: Any], _ key: String) -> Int? {
        if let number = object[key] as? NSNumber { return number.intValue }
        if let text = object[key] as? String { return Int(text) }
        return nil
    }

    public static func int64(_ object: [String: Any], _ key: String) -> Int64? {
        if let number = object[key] as? NSNumber { return number.int64Value }
        if let text = object[key] as? String { return Int64(text) }
        return nil
    }

    public static func bool(_ object: [String: Any], _ key: String) -> Bool? {
        if let value = object[key] as? Bool { return value }
        if let number = object[key] as? NSNumber { return number.boolValue }
        if let text = object[key] as? String {
            return ["true", "1", "yes"].contains(text.lowercased()) ? true :
                (["false", "0", "no"].contains(text.lowercased()) ? false : nil)
        }
        return nil
    }

    public static func dict(_ object: [String: Any], _ key: String) -> [String: Any]? {
        object[key] as? [String: Any]
    }

    public static func array(_ object: [String: Any], _ key: String) -> [Any]? {
        object[key] as? [Any]
    }

    /// Reads `data` first when it is a dictionary, otherwise the top level.
    public static func payload(_ object: [String: Any]) -> [String: Any] {
        if let data = object["data"] as? [String: Any] { return data }
        return object
    }

    public static func date(_ object: [String: Any], _ key: String) -> Date? {
        if let number = object[key] as? NSNumber {
            let raw = number.doubleValue
            return Date(timeIntervalSince1970: raw > 10_000_000_000 ? raw / 1000 : raw)
        }
        if let text = object[key] as? String { return HTTPBuild.iso8601(text) }
        return nil
    }
}
