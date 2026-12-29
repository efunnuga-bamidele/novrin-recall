import Foundation

/// What a file is, by the end of its name.
public enum Kind: String, CaseIterable, Codable, Sendable {
    case pdf, document, text, table, slides, web, picture

    static let endings: [String: Kind] = {
        var out: [String: Kind] = [:]
        for (k, e) in [(Kind.pdf, "pdf"), (.document, "rtf doc docx docm"), (.text, "txt text log csv tsv md markdown"), (.table, "xlsx xlsm"), (.slides, "pptx pptm"), (.web, "html htm xhtml webarchive"), (.picture, "png jpg jpeg heic heif tiff tif gif bmp webp")] {
            for x in e.split(separator: " ") { out[String(x)] = k }
        }
        return out
    }()
    public init?(name: String) {
        guard let k = Self.endings[(name as NSString).pathExtension.lowercased()] else { return nil }
        self = k
    }
    public var title: String { switch self { case .pdf: "PDF"; case .document: "Documents"; case .text: "Texts"; case .table: "Tables"; case .slides: "Slides"; case .web: "Web pages"; case .picture: "Pictures" } }
    /// Bytes. Plain texts are read whole, so they are kept smaller.
    var most: Int { self == .text || self == .web ? 30 << 20 : 200 << 20 }
}

public enum Limits {
    public static let pages = 3_000, picturePages = 150, letters = 2_000_000, unpacked = 400_000_000, parts = 5_000, pixels = 200_000_000, side = 4_000
    static let depth = 60, entries = 1_000_000
}

/// Paths by their bytes. For Swift a slash and an accent after it are one letter, and then `a/´b` neither lies in `a` nor falls into two parts.
enum Paths {
    static func isBeneath(_ p: String, _ top: String) -> Bool {
        if top.isEmpty || top == "/" { return true }
        return p.utf8.starts(with: top.utf8) && (p.utf8.count == top.utf8.count || p.utf8.dropFirst(top.utf8.count).first == 47)
    }
    static func rest(_ p: String, beneath top: String) -> String { String(decoding: p.utf8.dropFirst(top.utf8.count + 1), as: UTF8.self) }
    static func parts(_ p: String) -> [String] { p.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) } }
    static func isHidden(_ name: String) -> Bool { name.utf8.first == 46 }
}

/// What is never read, wherever it lies.
public enum Rules {
    /// Any part of the name after a dot.
    private static let secretEndings: Set<String> = Set("env pem key p12 pfx p8 pk8 der crt cer csr kdb kdbx keychain jks keystore ppk asc gpg pgp ovpn agilekeychain opvault 1pif 1pux psafe3 wallet aes tfvars netrc htpasswd mobileprovision".split(separator: " ").map(String.init))
    /// Anywhere in the name, written together or apart.
    private static let secretPieces = ["password", "passwort", "passwoert", "passworter", "kennwort", "kennworter", "passwd", "passphrase", "passcode", "credential", "zugangsdaten", "logindaten", "logindata", "contrasena", "motdepasse", "paroladordine", "motsdepasse", "wachtwoord", "losenord", "adgangskode", "salasana", "passord", "privatekey", "seedphrase", "recoveryphrase", "recoverycode", "recoverykey", "backupcode", "mnemonic", "wallet", "masterkey", "apikey", "accesskey", "accesstoken", "secretkey", "clientsecret", "idrsa", "ided25519", "idecdsa", "iddsa", "keystore", "wiederherstellungsschlussel", "wiederherstellungscode", "パスワード", "暗証番号", "密码", "密碼", "비밀번호", "пароль", "пароли"]
    /// At the beginning of a word: `ten passengers` is no password safe.
    private static let secretBeginnings = ["bitwarden", "lastpass", "keepass", "dashlane", "nordpass", "protonpass", "enpass", "pincode"]
    /// Only as a word of its own: a secretary is no secret.
    private static let secretWords: Set<String> = ["secret", "secrets", "pwd", "pwds", "pw", "pins", "otp", "totp", "2fa", "mfa", "token", "tokens", "senha", "senhas", "claves", "haslo", "hasla", "sifre", "sifreler", "geheim", "tans", "tanliste", "puk"]

    public static func looksSecret(_ name: String) -> Bool {
        // `myPasswords` and `my_passwords` are the same
        var spaced = "", last: Character?
        for c in name { if c.isUppercase, last?.isLowercase == true { spaced += " " }; spaced.append(c); last = c }
        let folded = Words.fold(spaced)
        if folded.split(separator: ".").dropFirst(name.hasPrefix(".") ? 0 : 1).contains(where: { secretEndings.contains($0.trimmingCharacters(in: .whitespaces)) }) { return true }
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init), joined = words.joined()
        // `PIN.txt`, but not `Pin board.txt`
        if ["pin", "pins"].contains(Words.fold((spaced as NSString).deletingPathExtension).trimmingCharacters(in: .whitespaces)) { return true }
        if Words.fold(name).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { w in secretBeginnings.contains { w.hasPrefix($0) } }) { return true }
        return words.contains(where: secretWords.contains) || secretPieces.contains(where: joined.contains)
    }
    /// A text with a private key in it is not kept, whatever its name.
    static func holdsKey(_ text: String) -> Bool {
        text.contains("PRIVATE KEY-----") || text.contains("PRIVATE KEY BLOCK-----") || text.contains("PuTTY-User-Key-File-")
    }

    private static let packages: Set<String> = Set("app bundle framework plugin prefpane saver qlgenerator mdimporter component vst vst3 dtbase2 scriv kext xpc appex photoslibrary photolibrary aplibrary migratedphotolibrary musiclibrary tvlibrary imovielibrary fcpbundle theater logicx band rtfd pages numbers key xcodeproj xcworkspace playground xcassets mbox imapmbox noindex sparsebundle backupbundle dsym lproj nib scptd workflow download vmwarevm utm pvm".split(separator: " ").map(String.init))
    private static let machineFolders: Set<String> = ["node_modules", "bower_components", "__pycache__", "deriveddata"]
    /// A folder that holds one of these belongs to a browser or a mail program, or is a `Library`.
    private static let markers: Set<String> = ["login data", "cookies.sqlite", "places.sqlite", "key4.db", "key3.db", "logins.json", "envelope index", "prefs.js", "history.db", "cookies.binarycookies", "cachedir.tag", "local state", "profiles.ini"]

    static func isPackage(_ name: String) -> Bool { packages.contains((name as NSString).pathExtension.lowercased()) }
    static func isMachineFolder(_ name: String) -> Bool { machineFolders.contains(name.lowercased()) }
    /// Whether a folder, or one above it, is a browser's or a mail program's. Only looks whether certain names are there; the folders above are not listed.
    static func isInsideProgramFolder(_ real: String, home: String) -> Bool {
        let parts = Paths.parts(real)
        // The home folder and a disk as a whole are places, not somebody's data
        let first = Paths.isBeneath(real, home) ? Paths.parts(home).count : parts.first == "Volumes" ? 2 : 1
        guard parts.count > first else { return false }
        return (first + 1...parts.count).contains { n in
            let p = "/" + parts.prefix(n).joined(separator: "/")
            var s = stat()
            if lstat(p, &s) == 0, s.st_flags & UInt32(UF_HIDDEN) != 0 { return true }
            if markers.contains(where: { lstat(p + "/" + $0, &s) == 0 }) { return true }
            return (try? URL(fileURLWithPath: p, isDirectory: true).resourceValues(forKeys: [.isPackageKey]).isPackage) == true
        }
    }
    static func isProgramFolder(_ name: String, holding names: [String]) -> Bool {
        let l = Set(names.map { $0.lowercased() })
        if !l.isDisjoint(with: markers) { return true }
        if name.lowercased() == "library", l.contains("preferences") || l.contains("application support") || l.contains("caches") { return true }
        return l.contains { $0.hasSuffix(".mbox") || $0.hasSuffix(".emlx") }
    }

    /// Whether a folder may be picked. `real` is its path without links.
    static func refusal(_ real: String, home: String) -> String? {
        let l = real.lowercased(), h = home.lowercased()
        if ["/", "/users", "/volumes", "/private", "/private/var", "/private/var/folders"].contains(l) { return "This folder holds everything on the Mac. Please pick a smaller one, such as Documents." }
        for p in ["/library/mobile documents", "/library/cloudstorage"] where Paths.isBeneath(l, h + p) { return "This folder belongs to iCloud Drive or another cloud service. This version of Novrin Recall does not read those." }
        for p in ["/system", "/library", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev", "/applications", "/cores", h + "/library"] where Paths.isBeneath(l, p) { return "This folder belongs to macOS or to programs. Novrin Recall does not read it." }
        let parts = Paths.parts(real)
        if parts.contains(where: Paths.isHidden) { return "This folder is hidden, or inside a hidden one. Novrin Recall does not read those." }
        // The folders above a home folder are not the user's choice
        let own = Paths.isBeneath(l, h) ? Array(parts.dropFirst(Paths.parts(home).count)) : parts
        if own.contains(where: looksSecret) { return "The name of this folder looks as if it holds passwords or keys. Novrin Recall does not read those." }
        if own.contains(where: { isPackage($0) || isMachineFolder($0) }) { return "This is not a usual folder but part of a program or a library. Novrin Recall does not read those." }
        return nil
    }
}
