import AppKit
import CryptoKit

struct MusicTrack {
    let title, artist, album, genre: String
    var artwork: Data?
    var playlist: String?
    var id: String {
        let key = [artist,title,album].map { $0.lowercased().precomposedStringWithCanonicalMapping }.joined(separator:"\u{1f}")
        return "applemusic:" + SHA256.hash(data:Data(key.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    init?(_ info:[AnyHashable:Any]) {
        func field(_ key:String) -> String { (info[key] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
        title = field("Name"); artist = field("Artist"); album = field("Album"); genre = field("Genre")
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        artwork = info["Artwork"] as? Data
    }
}

// Read only. Use the running Music process, never launch the app. Codes from Music.sdef.
enum MusicReader {
    typealias D = NSAppleEventDescriptor
    static func code(_ s:String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
    static func object(_ kind:String, _ form:String, _ key:D, _ parent:D) -> D {
        let record = D.record()
        record.setDescriptor(D(typeCode:code(kind)),forKeyword:code("want"))
        record.setDescriptor(D(enumCode:code(form)),forKeyword:code("form"))
        record.setDescriptor(key,forKeyword:code("seld"))
        record.setDescriptor(parent,forKeyword:code("from"))
        return record.coerce(toDescriptorType:code("obj "))!
    }
    static func property(_ name:String, _ parent:D = D.null()) -> D {
        object("prop","prop",D(typeCode:code(name)),parent)
    }
    static func read(_ pid:pid_t, cover:Bool) throws -> MusicTrack? {
        func get(_ obj:D) throws -> D {
            let event = D(eventClass:code("core"),eventID:code("getd"),targetDescriptor:D(processIdentifier:pid),returnID:-1,transactionID:0)
            event.setParam(obj,forKeyword:code("----"))
            let reply = try event.sendEvent(options:.waitForReply,timeout:3)
            guard let result = reply.paramDescriptor(forKeyword:code("----")) else {
                throw NSError(domain:"Music",code:Int(reply.paramDescriptor(forKeyword:code("errn"))?.int32Value ?? -1))
            }
            return result
        }
        guard try get(property("pPlS")).enumCodeValue == code("kPSP") else { return nil }
        let t = property("pTrk")
        func text(_ key:String) -> String { (try? get(property(key,t)).stringValue) ?? "" }
        let title = text("pnam")
        guard var track = MusicTrack(["Name":title,"Artist":text("pArt"),"Album":text("pAlb"),"Genre":text("pGen")]) else {
            throw NSError(domain:"Music",code:-1728)
        }
        if let playlist = try? get(property("pnam",property("pPla"))).stringValue, !playlist.isEmpty {
            track.playlist = "Music · " + playlist
        }
        if cover {
            let art = object("cArt","indx",D(int32:1),t)
            if let data = try? get(property("pRaw",art)).data, data.count <= 12_000_000 { track.artwork = data }
        }
        guard text("pnam") == title else { throw NSError(domain:"Music",code:-1) }
        return track
    }
}
