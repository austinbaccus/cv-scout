import Foundation

/// How PostgreSQL writes values in the files of Export everything, which are made with its COPY command. See shared/data-file.md.
enum PostgresText {
    struct Damaged: Error { let reason: String }

    // MARK: Rows

    /// One line of a table. A missing value is nil.
    static func fields(_ line: some Collection<UInt8>) throws -> [String?] {
        try line.split(separator: UInt8(ascii: "\t"), omittingEmptySubsequences: false).map { try field($0) }
    }

    private static func field(_ bytes: some Collection<UInt8>) throws -> String? {
        if bytes.elementsEqual(#"\N"#.utf8) { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var rest = bytes.makeIterator()
        while let byte = rest.next() {
            guard byte == UInt8(ascii: "\\") else {
                out.append(byte)
                continue
            }
            guard let escaped = rest.next() else { throw Damaged(reason: "a value ends in the middle") }
            switch escaped {
            case UInt8(ascii: "n"): out.append(10)
            case UInt8(ascii: "t"): out.append(9)
            case UInt8(ascii: "r"): out.append(13)
            case UInt8(ascii: "b"): out.append(8)
            case UInt8(ascii: "f"): out.append(12)
            case UInt8(ascii: "v"): out.append(11)
            default: out.append(escaped)
            }
        }
        guard let text = String(validating: out, as: UTF8.self) else { throw Damaged(reason: "a value isn't text") }
        return text
    }

    static func line(_ fields: [String?]) -> String {
        fields.map { field in
            guard let field else { return #"\N"# }
            var out = ""
            for scalar in field.unicodeScalars {
                switch scalar {
                case "\\": out += #"\\"#
                case "\n": out += #"\n"#
                case "\t": out += #"\t"#
                case "\r": out += #"\r"#
                default: out.unicodeScalars.append(scalar)
                }
            }
            return out
        }.joined(separator: "\t") + "\n"
    }

    // MARK: Times

    /// Such as "2026-12-25 04:52:00.123456+00", or with a T and an offset like +05:30, or Z.
    static func time(_ text: String) -> Date? {
        let pattern = /(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d):(\d\d)(?:\.(\d{1,6}))?(?:Z|([+\-])(\d\d)(?::?(\d\d))?(?::?(\d\d))?)/
        guard let match = text.wholeMatch(of: pattern) else { return nil }
        let (_, year, month, day, hour, minute, second, fraction, sign, offsetHours, offsetMinutes, offsetSeconds) = match.output
        guard let month = Int(month), (1...12).contains(month), let day = Int(day), (1...31).contains(day) else { return nil }
        let days = days(year: Int(year)!, month: month, day: day)
        var seconds = days * 86_400 + Int(hour)! * 3600 + Int(minute)! * 60 + Int(second)!
        let offset = (offsetHours.flatMap { Int($0) } ?? 0) * 3600 + ((offsetMinutes ?? nil).flatMap { Int($0) } ?? 0) * 60
            + ((offsetSeconds ?? nil).flatMap { Int($0) } ?? 0)
        seconds -= sign == "-" ? -offset : offset
        let micros = fraction.map { Int64($0.padding(toLength: 6, withPad: "0", startingAt: 0))! } ?? 0
        return Date(micros: Int64(seconds) * 1_000_000 + micros)
    }

    static func text(_ date: Date) -> String {
        let micros = date.micros
        let seconds = Int((Double(micros) / 1_000_000).rounded(.down))
        let rest = Int(micros - Int64(seconds) * 1_000_000)
        let days = Int((Double(seconds) / 86_400).rounded(.down))
        let time = seconds - days * 86_400
        let (year, month, day) = civil(days)
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let years = String(repeating: "0", count: max(0, 4 - String(year).count)) + String(year)
        let fraction = rest == 0 ? "" : ".\(String(1_000_000 + rest).dropFirst())"
        return "\(years)-\(two(month))-\(two(day)) \(two(time / 3600)):\(two(time / 60 % 60)):\(two(time % 60))\(fraction)+00"
    }

    /// Days since 1970, and back. See https://howardhinnant.github.io/date_algorithms.html
    private static func days(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = y / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    private static func civil(_ days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let mp = (5 * dayOfYear + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * mp + 2) / 5 + 1)
    }

    // MARK: Lists

    /// Such as `{remote,"New York, NY"}`.
    static func list(_ text: String) throws -> [String] {
        guard text.hasPrefix("{"), text.hasSuffix("}"), text.count >= 2 else { throw Damaged(reason: "a list is written wrongly") }
        var items: [String] = []
        var item = ""
        var isQuoted = false
        var isEscaped = false
        var hasItem = false
        for character in text.dropFirst().dropLast() {
            if isEscaped {
                item.append(character)
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
                hasItem = true
            } else if character == "\"" {
                isQuoted.toggle()
                hasItem = true
            } else if character == ",", !isQuoted {
                items.append(item)
                item = ""
            } else {
                item.append(character)
                hasItem = true
            }
        }
        if isQuoted || isEscaped { throw Damaged(reason: "a list is written wrongly") }
        return hasItem ? items + [item] : items
    }

    static func text(_ list: [String]) -> String {
        "{" + list.map { "\"" + $0.replacing("\\", with: #"\\"#).replacing("\"", with: #"\""#) + "\"" }.joined(separator: ",") + "}"
    }
}
