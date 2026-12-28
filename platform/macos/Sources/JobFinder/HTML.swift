import CVScoutCore
import Foundation

/// Turns the HTML of a posting into plain text, with a line for each paragraph and a dot for each list item.
enum HTML {
    private static let blocks: Set<Substring> = [
        "p", "div", "br", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "section",
    ]
    private static let space = Pattern(#"\s+"#)
    private static let emptyDots = Pattern(#"•\s*\n+\s*"#)
    private static let gapsBeforeDots = Pattern(#"\n{2,}(?=• )"#)
    private static let gaps = Pattern(#"\n{3,}"#)

    static func text(_ markup: String) -> String {
        var out = ""
        var hidden = 0
        var rest = Array(markup.utf8)[...]

        func addText(_ bytes: ArraySlice<UInt8>) {
            guard hidden == 0, !bytes.isEmpty else { return }
            out += space.replaced(in: unescaped(String(decoding: bytes, as: UTF8.self)), with: " ")
        }

        while let start = nextTag(in: rest) {
            addText(rest[..<start])
            rest = rest[start...]
            if rest.starts(with: "<!--".utf8) {
                rest = end(of: "-->", in: rest.dropFirst(4))
                continue
            }
            let isEnd = rest[rest.index(after: start)] == UInt8(ascii: "/")
            let isMark = [UInt8(ascii: "!"), UInt8(ascii: "?")].contains(rest[rest.index(after: start)])
            let name = Substring(
                String(decoding: rest.dropFirst(isEnd ? 2 : 1).prefix { isLetter($0) || (0x30...0x39).contains($0) }, as: UTF8.self).lowercased())
            let next = afterTag(rest)
            let isBoth = !isEnd && rest[..<next.startIndex].suffix(2).elementsEqual("/>".utf8)
            rest = next
            if isMark { continue }
            if name == "script" || name == "style" {
                hidden = max(0, hidden + (isEnd ? -1 : 1))
                // Their content isn't HTML, so only their own end tag counts.
                if !isEnd { rest = rest[(find("</\(name)", in: rest) ?? rest.endIndex)...] }
            } else if blocks.contains(name) {
                // The portable version sees "<br/>" as a start and an end, and the same posting should give the same text.
                out += (name == "li" && !isEnd ? "\n• " : "\n") + (isBoth ? "\n" : "")
            }
        }
        addText(rest)

        let lines = out.replacing("\u{a0}", with: " ").split(separator: "\n", omittingEmptySubsequences: false).map { String($0).trimmed }
        let text = emptyDots.replaced(in: lines.joined(separator: "\n"), with: "• ")
        return gaps.replaced(in: gapsBeforeDots.replaced(in: text, with: "\n"), with: "\n\n").trimmed
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (0x41...0x5a).contains(byte & 0xdf) }

    /// A "<" that isn't followed by a tag's name is just text.
    private static func nextTag(in bytes: ArraySlice<UInt8>) -> Int? {
        bytes.indices.first { place in
            guard bytes[place] == UInt8(ascii: "<"), place + 1 < bytes.endIndex else { return false }
            let next = bytes[place + 1]
            if next == UInt8(ascii: "/") { return place + 2 < bytes.endIndex && isLetter(bytes[place + 2]) }
            return isLetter(next) || next == UInt8(ascii: "!") || next == UInt8(ascii: "?")
        }
    }

    /// What follows a tag. A ">" inside a quoted attribute isn't its end.
    private static func afterTag(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var quote: UInt8?
        var before: UInt8 = 0
        for place in bytes.indices {
            let byte = bytes[place]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: ">") {
                return bytes[(place + 1)...]
            } else if (byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'")) && before == UInt8(ascii: "=") {
                quote = byte
            }
            if byte != UInt8(ascii: " ") { before = byte }
        }
        return bytes[bytes.endIndex...]
    }

    private static func find(_ text: String, in bytes: ArraySlice<UInt8>) -> Int? {
        let wanted = Array(text.utf8)
        return bytes.indices.first { place in
            bytes[place...].prefix(wanted.count).elementsEqual(wanted) { ($0 == $1) || (isLetter($0) && $0 | 0x20 == $1) }
        }
    }

    private static func end(of text: String, in bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        bytes[(find(text, in: bytes).map { $0 + text.utf8.count } ?? bytes.endIndex)...]
    }

    // MARK: - Characters written as names or numbers

    private static let entity = Pattern(#"&(?:#x([0-9a-f]{1,6});?|#([0-9]{1,7});?|([a-z][a-z0-9]*)(;?))"#)

    /// "&amp;" becomes "&".
    static func unescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = text.startIndex
        for match in entity.matches(in: text) {
            let whole = match[0]!
            out += text[rest..<whole.startIndex]
            rest = whole.endIndex
            if let name = match[3] {
                // Old names also work without a semicolon. Newer ones don't, so "&total" stays as it is.
                let code = names[name].flatMap { match[4] == ";" || $0 < 256 ? $0 : nil }
                out += code.flatMap(Unicode.Scalar.init).map(String.init) ?? String(whole)
            } else {
                out += character((match[1].flatMap { UInt32($0, radix: 16) } ?? match[2].flatMap { UInt32($0) }) ?? 0xfffd)
            }
        }
        return out + text[rest...]
    }

    private static let windows = Array("€\u{81}‚ƒ„…†‡ˆ‰Š‹Œ\u{8d}Ž\u{8f}\u{90}‘’“”•–—˜™š›œ\u{9d}žŸ")

    private static func character(_ code: UInt32) -> String {
        // Browsers read these as Windows characters, because that's what people mean by them.
        if (0x80...0x9f).contains(code) { return String(windows[Int(code) - 0x80]) }
        return Unicode.Scalar(code == 0 ? 0xfffd : code).map(String.init) ?? "\u{fffd}"
    }

    /// The names of HTML 4, with the character of each.
    private static let names: [Substring: UInt32] = {
        let words = """
            quot 34 amp 38 lt 60 gt 62 nbsp 160 iexcl 161 cent 162 pound 163 curren 164 yen 165 brvbar 166 sect 167 uml 168 copy 169 \
            ordf 170 laquo 171 not 172 shy 173 reg 174 macr 175 deg 176 plusmn 177 sup2 178 sup3 179 acute 180 micro 181 para 182 \
            middot 183 cedil 184 sup1 185 ordm 186 raquo 187 frac14 188 frac12 189 frac34 190 iquest 191 Agrave 192 Aacute 193 Acirc 194 \
            Atilde 195 Auml 196 Aring 197 AElig 198 Ccedil 199 Egrave 200 Eacute 201 Ecirc 202 Euml 203 Igrave 204 Iacute 205 Icirc 206 \
            Iuml 207 ETH 208 Ntilde 209 Ograve 210 Oacute 211 Ocirc 212 Otilde 213 Ouml 214 times 215 Oslash 216 Ugrave 217 Uacute 218 \
            Ucirc 219 Uuml 220 Yacute 221 THORN 222 szlig 223 agrave 224 aacute 225 acirc 226 atilde 227 auml 228 aring 229 aelig 230 \
            ccedil 231 egrave 232 eacute 233 ecirc 234 euml 235 igrave 236 iacute 237 icirc 238 iuml 239 eth 240 ntilde 241 ograve 242 \
            oacute 243 ocirc 244 otilde 245 ouml 246 divide 247 oslash 248 ugrave 249 uacute 250 ucirc 251 uuml 252 yacute 253 thorn 254 \
            yuml 255 OElig 338 oelig 339 Scaron 352 scaron 353 Yuml 376 fnof 402 circ 710 tilde 732 Alpha 913 Beta 914 Gamma 915 \
            Delta 916 Epsilon 917 Zeta 918 Eta 919 Theta 920 Iota 921 Kappa 922 Lambda 923 Mu 924 Nu 925 Xi 926 Omicron 927 Pi 928 \
            Rho 929 Sigma 931 Tau 932 Upsilon 933 Phi 934 Chi 935 Psi 936 Omega 937 alpha 945 beta 946 gamma 947 delta 948 epsilon 949 \
            zeta 950 eta 951 theta 952 iota 953 kappa 954 lambda 955 mu 956 nu 957 xi 958 omicron 959 pi 960 rho 961 sigmaf 962 \
            sigma 963 tau 964 upsilon 965 phi 966 chi 967 psi 968 omega 969 thetasym 977 upsih 978 piv 982 ensp 8194 emsp 8195 \
            thinsp 8201 zwnj 8204 zwj 8205 lrm 8206 rlm 8207 ndash 8211 mdash 8212 lsquo 8216 rsquo 8217 sbquo 8218 ldquo 8220 \
            rdquo 8221 bdquo 8222 dagger 8224 Dagger 8225 bull 8226 hellip 8230 permil 8240 prime 8242 Prime 8243 lsaquo 8249 \
            rsaquo 8250 oline 8254 frasl 8260 euro 8364 image 8465 weierp 8472 real 8476 trade 8482 alefsym 8501 larr 8592 uarr 8593 \
            rarr 8594 darr 8595 harr 8596 crarr 8629 lArr 8656 uArr 8657 rArr 8658 dArr 8659 hArr 8660 forall 8704 part 8706 exist 8707 \
            empty 8709 nabla 8711 isin 8712 notin 8713 ni 8715 prod 8719 sum 8721 minus 8722 lowast 8727 radic 8730 prop 8733 infin 8734 \
            ang 8736 and 8743 or 8744 cap 8745 cup 8746 int 8747 there4 8756 sim 8764 cong 8773 asymp 8776 ne 8800 equiv 8801 le 8804 \
            ge 8805 sub 8834 sup 8835 nsub 8836 sube 8838 supe 8839 oplus 8853 otimes 8855 perp 8869 sdot 8901 lceil 8968 rceil 8969 \
            lfloor 8970 rfloor 8971 lang 9001 rang 9002 loz 9674 spades 9824 clubs 9827 hearts 9829 diams 9830 apos 39
            """.split(separator: " ")
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: words.count, by: 2).map { (words[$0], UInt32(words[$0 + 1])!) })
    }()
}
