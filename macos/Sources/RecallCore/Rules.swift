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

/// What is never read, wherever it lies.
public enum Rules {
    /// Any part of the name after a dot.
    private static let secretEndings: Set<String> = Set("env pem key p12 pfx p8 pk8 der crt cer csr kdb kdbx keychain jks keystore ppk asc gpg pgp ovpn agilekeychain opvault 1pif 1pux psafe3 wallet aes tfvars netrc htpasswd mobileprovision".split(separator: " ").map(String.init))
    /// Anywhere in the name, written together or apart.
    private static let secretPieces = ["password", "passwort", "passwoert", "passworter", "kennwort", "kennworter", "passwd", "passphrase", "passcode", "credential", "zugangsdaten", "logindaten", "logindata", "contrasena", "motdepasse", "paroladordine", "motsdepasse", "wachtwoord", "losenord", "adgangskode", "salasana", "passord", "privatekey", "seedphrase", "recoveryphrase", "recoverycode", "recoverykey", "backupcode", "mnemonic", "wallet", "masterkey", "apikey", "accesskey", "accesstoken", "secretkey", "clientsecret", "idrsa", "ided25519", "idecdsa", "iddsa", "keystore", "wiederherstellungsschlussel", "wiederherstellungscode", "bitwarden", "lastpass", "keepass", "dashlane", "nordpass", "protonpass", "enpass", "pincode", "パスワード", "暗証番号", "密码", "密碼", "비밀번호", "пароль", "пароли"]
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
        for p in ["/system", "/library", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev", "/applications", "/cores", h + "/library"] where l == p || l.hasPrefix(p + "/") { return "This folder belongs to macOS or to programs. Novrin Recall does not read it." }
        let parts = real.split(separator: "/").map(String.init)
        if parts.contains(where: { $0.hasPrefix(".") }) { return "This folder is hidden, or inside a hidden one. Novrin Recall does not read those." }
        // The folders above a home folder are not the user's choice
        let own = l.hasPrefix(h + "/") ? Array(parts.dropFirst(home.split(separator: "/").count)) : parts
        if own.contains(where: looksSecret) { return "The name of this folder looks as if it holds passwords or keys. Novrin Recall does not read those." }
        if own.contains(where: { isPackage($0) || isMachineFolder($0) }) { return "This is not a usual folder but part of a program or a library. Novrin Recall does not read those." }
        return nil
    }
}
