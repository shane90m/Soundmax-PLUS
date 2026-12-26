import Foundation
import CryptoKit

// Runs only on the analysis queue. Stereo BS.1770 K weighting.
private struct Weight {
    let a,b,c,d,e:Double
    var x=0.0,y=0.0
    init(_ rate:Double,_ shelf:Bool) {
        let k=tan(.pi*(shelf ? 1681.974450955533 : 38.13547087602444)/rate)
        let q=shelf ? 0.7071752369554196 : 0.5003270373238773
        let h=pow(10.0,3.999843853973347/20), m=pow(h,0.4996667741545416)
        let n=1+k/q+k*k
        a=shelf ? (h+m*k/q+k*k)/n : 1
        b=shelf ? 2*(k*k-h)/n : -2
        c=shelf ? (h-m*k/q+k*k)/n : 1
        d=2*(k*k-1)/n; e=(1-k/q+k*k)/n
    }
    mutating func sample(_ v:Double)->Double {
        let o=v*a+x
        x=v*b-d*o+y; y=v*c-e*o
        return o
    }
}

private struct ChannelMeter {
    // Three fractional phases plus the original samples. Windowed sinc estimate.
    static let taps:[[Double]]=(1...3).map { phase in
        let weights=(0..<16).map { i -> Double in
            let z=Double(i)-7-Double(phase)/4
            return sin(.pi*z)/(.pi*z)*(0.5+0.5*cos(.pi*z/8))
        }
        let sum=weights.reduce(0,+)
        return weights.map{$0/sum}
    }
    var shelf,high:Weight
    var history=[Double](repeating:0,count:16), index=0
    var peak=0.0
    init(_ rate:Double){shelf=Weight(rate,true); high=Weight(rate,false)}
    mutating func measure(_ x:Double)->Double {
        history[index]=x; index=(index+1)&15
        peak=max(peak,abs(x))
        for phase in Self.taps {
            var y=0.0
            for j in 0..<16 { y+=phase[j]*history[(index+j)&15] }
            peak=max(peak,abs(y))
        }
        let v=high.sample(shelf.sample(x))
        return v*v
    }
}

struct RecordingMeter {
    private var left,right:ChannelMeter
    private let hop:Int, rate:Double
    private var n=0, energy=0.0, chunks=[Double](), blocks=[Double]()
    private var ll=0.0, rr=0.0, lr=0.0
    private var seconds=0.0, band=[Double](repeating:0,count:64)
    private var sections=[[Double]]()
    init(_ rate:Double){
        self.rate=rate; hop=Int((rate/10).rounded())
        left=ChannelMeter(rate); right=ChannelMeter(rate)
    }
    mutating func feed(_ l:[Float],_ r:[Float]){
        for i in l.indices {
            let a=Double(l[i]), b=Double(r[i])
            ll+=a*a; rr+=b*b; lr+=a*b
            energy+=left.measure(a)+right.measure(b)
            n+=1
            if n==hop {
                chunks.append(energy/Double(hop)); n=0; energy=0
                if chunks.count==4 {
                    let p=chunks.reduce(0,+)/4
                    if p>1.1724653e-7 && blocks.count<72000 {blocks.append(p)}
                    chunks.removeFirst()
                }
            }
        }
    }
    mutating func spectrum(_ bins:[Float], map:[Int]){
        for k in 1..<bins.count where map[k]>=0 { band[map[k]]+=Double(bins[k]) }
    }
    mutating func endFrame(_ size:Int){
        seconds+=Double(size)/rate
        if seconds>=8 {
            let total=band.reduce(0,+)
            if total>0 && sections.count<900 {sections.append(band.map{$0/total})}
            band=Array(repeating:0,count:64); seconds=0
        }
    }
    func snapshot()->RecordingProfile? {
        guard !sections.isEmpty,!blocks.isEmpty else {return nil}
        let threshold=blocks.reduce(0,+)/Double(blocks.count)*0.1
        let gated=blocks.filter{$0>=threshold}.sorted()
        guard let last=gated.last,last>0 else {return nil}
        let loud = -0.691+10*log10(gated.reduce(0,+)/Double(gated.count))
        let peak=20*log10(max(1e-10,max(left.peak,right.peak)))
        let spread=10*log10(gated[gated.count*95/100]/gated[gated.count/10])
        return RecordingProfile(sections:sections,lufs:loud,peak:peak,spread:spread,
           correlation:lr/sqrt(max(1e-30,ll*rr)))
    }
}

struct RecordingProfile:Codable {
    var sections:[[Double]], lufs,peak,spread,correlation:Double
    var plays=1
    var valid:Bool {
        (1...900).contains(sections.count) && sections.allSatisfy{$0.count==64 && $0.allSatisfy{$0.isFinite && $0>=0 && $0<=1.001}} &&
        [lufs,peak,spread,correlation].allSatisfy{$0.isFinite} && plays>0
    }
    var average:[Double] {
        var a=Array(repeating:0.0,count:64)
        for row in sections { for i in row.indices {a[i]+=row[i]/Double(sections.count)} }
        return a
    }
    func distance(_ other:Self)->Double {
        let spectral=zip(average,other.average).reduce(0.0){$0+abs($1.0-$1.1)}
        return spectral+min(1,abs((peak-lufs)-(other.peak-other.lufs))/14)+abs(correlation-other.correlation)*0.35
    }
    var confidence:Double {min(1,Double(sections.count)/10 + (plays>1 ? 0.15:0))}
    var transient:Bool {peak-lufs>17 || spread>10}
    // Local prominence, relative only to adjacent regions of this recording.
    // Require persistence across distinct time windows, never boost missing content.
    var cuts:[Float] {
        var b=[Float](repeating:0,count:10)
        guard confidence>=0.6, correlation > -0.25 else {return b}
        for i in 2...8 {
            let center=Int((Double(i)+log2(32/20.0))*6.4)
            var votes=0
            for row in sections {
                func sum(_ c:Int)->Double {row[(c-2)...(c+2)].reduce(0,+)}
                let p=sum(center), lo=sum(center-6), hi=sum(center+6)
                if p>0.065 && p>3.2*max(lo,hi) && lo+hi>0.012 {votes+=1}
            }
            if Double(votes)/Double(sections.count)>=0.8 {
                b[i] = transient || confidence<0.9 ? -0.5 : -1
            }
        }
        return b
    }
    var levelCut:Float { Float(min(4,max(0,lufs+14))) }
    var peakCut:Float {Float(min(3,max(0,peak+1+(transient ? 0.4:0))))}
}

// One private file per source identity. Only numerical summaries are stored.
final class RecordingStore {
    let database:ProfileDB
    private let folder:URL
    private let io=DispatchQueue(label:"SoundMax.profiles",qos:.utility)
    private(set) var writable=true
    private var id="", variants=[RecordingProfile]()
    init(folder:URL?=nil) {
        self.folder=folder ?? ProfileDB.root
        database=ProfileDB(self.folder)
    }
    private func file(_ key:String)->URL {
        let name=SHA256.hash(data:Data(key.utf8)).map{String(format:"%02x",$0)}.joined()
        return folder.appendingPathComponent(name+".json")
    }
    func open(_ key:String) {
        id=key; variants=[]; writable=true
        let path=file(key)
        writable=database.ready
        guard writable else {return}
        io.sync {
            do {variants=try database.read(path.deletingPathExtension().lastPathComponent) ?? []}
            catch {writable=false}
        }
    }
    func match(_ key:String,_ live:RecordingProfile)->RecordingProfile? {
        guard key==id,live.sections.count>=2 else {return nil}
        let candidates=variants.map{($0,$0.distance(live))}.sorted{$0.1<$1.1}
        guard let first=candidates.first,first.1<0.48,
              candidates.count==1 || candidates[1].1-first.1>0.08 else {return nil}
        return first.0
    }
    func save(_ key:String,_ live:RecordingProfile) {
        guard key==id,writable,live.valid,live.sections.count>=6 else {return}
        if let prior=match(key,live),let i=variants.firstIndex(where:{$0.distance(prior)<0.000001}) {
            guard Double(live.sections.count)>=0.8*Double(prior.sections.count) else {return}
            var merged=live
            merged.plays=min(prior.plays,9999)+1
            merged.peak=max(prior.peak,live.peak)
            if live.sections.count<prior.sections.count {merged.sections=prior.sections}
            if live.sections.count<=prior.sections.count+1 {
                merged.lufs=prior.lufs+(live.lufs-prior.lufs)/Double(min(4,merged.plays))
            }
            variants[i]=merged
        } else {
            guard variants.count<4,variants.allSatisfy({$0.distance(live)>0.65}) else {return}
            variants.append(live)
        }
        let path=file(key), rows=variants
        io.sync {
            do {try database.write(path.deletingPathExtension().lastPathComponent,rows)}
            catch {writable=false}
        }
    }
}
import SQLite3

struct TonePreference:Codable {
    var depth:Float=4.6
    var body:Float=2.8
    var warmth:Float=0.65
    static var personal:Self {
        #if PERSONAL_BUILD
        return Self()
        #else
        return Self(depth:2.5,body:1.5,warmth:0.35)
        #endif
    }
    func apply(_ profile:RecordingProfile)->[Float] {
        var result=profile.cuts
        guard profile.correlation > -0.25 else {return result}
        let a=profile.average
        let bass=a[7...14].reduce(0,+), mid=a[15...20].reduce(0,+)
        let confidence=Float(min(1,Double(profile.sections.count)/4))
        let scale=confidence * (profile.transient ? 0.78 : 1)
        func room(_ amount:Double,_ limit:Double)->Float {
            Float(min(1,max(0,(limit-amount)/(limit*0.65))))
        }
        // Avoid reinforcing absent or already dominant bass.
        if bass>0.012 && result[1]>=0 {result[1]=depth*room(bass,0.70)*scale}
        if mid>0.009 && result[2]>=0 {result[2]=body*room(mid,0.34)*scale}
        if mid>0.009 && result[3]>=0 {result[3]=warmth*room(a[21...26].reduce(0,+),0.22)*scale}
        return result
    }
}

private struct Packed:Codable {
    let bins:Data
    let l,p,s,c:Double
    let n:Int
    init(_ r:RecordingProfile){
        bins=Data(r.sections.flatMap{$0.map{UInt8(clamping:Int((sqrt($0)*255).rounded()))}})
        l=r.lufs;p=r.peak;s=r.spread;c=r.correlation;n=r.plays
    }
    func unpack() throws -> RecordingProfile {
        guard bins.count%64==0,bins.count<=57600 else {throw StorageError.invalid}
        var rows=[[Double]]()
        for i in stride(from:0,to:bins.count,by:64) {
            rows.append(bins[i..<i+64].map{let v=Double($0)/255;return v*v})
        }
        let r=RecordingProfile(sections:rows,lufs:l,peak:p,spread:s,correlation:c,plays:n)
        guard r.valid else {throw StorageError.invalid}
        return r
    }
}
enum StorageError:Error {case invalid}
final class ProfileDB {
    #if PUBLIC_RELEASE
    static let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("SoundMax Beta/recordings-v16")
    #else
    static let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("SoundMax/recordings-v16")
    #endif
    let root:URL
    private var db:OpaquePointer?
    private(set) var message="Storage unavailable"
    private(set) var ready=false
    var path:URL {root.appendingPathComponent("profiles-163.sqlite")}
    init(_ root:URL){
        self.root=root
        do {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            guard sqlite3_open(path.path,&db)==SQLITE_OK else {throw StorageError.invalid}
            sqlite3_busy_timeout(db,500)
            try exec("CREATE TABLE IF NOT EXISTS profiles(id TEXT PRIMARY KEY, data BLOB NOT NULL) WITHOUT ROWID")
            try exec("CREATE TABLE IF NOT EXISTS migrations(version INTEGER PRIMARY KEY)")
            if try count("migrations")==0 {
                let files=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).filter{$0.pathExtension=="json"}
                let backup=root.appendingPathComponent("originals-"+UUID().uuidString)
                if !files.isEmpty {try FileManager.default.createDirectory(at:backup,withIntermediateDirectories:true)}
                try exec("BEGIN IMMEDIATE")
                for url in files {
                    let id=url.deletingPathExtension().lastPathComponent
                    guard id.count==64,id.allSatisfy({$0.isHexDigit}) else {continue}
                    let bytes=try Data(contentsOf:url)
                    let copy=backup.appendingPathComponent(url.lastPathComponent)
                    try bytes.write(to:copy,options:.withoutOverwriting)
                    guard try Data(contentsOf:copy)==bytes else {throw StorageError.invalid}
                    if try read(id)==nil {
                        let r=try JSONDecoder().decode([RecordingProfile].self,from:bytes)
                        try write(id,r)
                        guard let check=try read(id),check.count==r.count,
                              zip(check,r).allSatisfy({$0.distance($1)<0.08 && $0.plays==$1.plays && $0.sections.count==$1.sections.count}) else {throw StorageError.invalid}
                    }
                }
                try exec("INSERT INTO migrations VALUES(1); COMMIT")
            }
            ready=true; message="Local profiles ready"
        } catch {if db != nil {try? exec("ROLLBACK")};message="Storage read-only. Original files retained."}
    }
    deinit {sqlite3_close(db)}
    private func exec(_ sql:String)throws {
        guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else {throw StorageError.invalid}
    }
    private func count(_ table:String)throws->Int {
        var stmt:OpaquePointer?;defer{sqlite3_finalize(stmt)}
        guard sqlite3_prepare_v2(db,"SELECT count(*) FROM "+table,-1,&stmt,nil)==SQLITE_OK,sqlite3_step(stmt)==SQLITE_ROW else {throw StorageError.invalid}
        return Int(sqlite3_column_int64(stmt,0))
    }
    var total:String {
        var bytes=0
        if let files=FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.fileSizeKey]) {
            for case let file as URL in files {bytes+=(try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0}
        }
        return ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file)+" including originals and backups"
    }
    var summary:String {
        guard ready,let n=try? count("profiles") else {return message}
        let bytes=(try? path.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
        return "\(n) profiles · "+ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file)+" active database"
    }
    func backup() {
        guard ready else {return}
        do {
            let dest=root.appendingPathComponent("backup-"+UUID().uuidString+".sqlite")
            try exec("VACUUM INTO '"+dest.path.replacingOccurrences(of:"'",with:"''")+"'")
            message="Backup saved in recordings-v16"
        }catch{message="Backup failed"}
    }
    func read(_ id:String)throws->[RecordingProfile]? {
        var stmt:OpaquePointer?;defer{sqlite3_finalize(stmt)}
        guard id.count==64,id.allSatisfy({$0.isHexDigit}),sqlite3_prepare_v2(db,"SELECT data FROM profiles WHERE id='\(id)'",-1,&stmt,nil)==SQLITE_OK else {throw StorageError.invalid}
        let code=sqlite3_step(stmt)
        if code==SQLITE_DONE {return nil}
        guard code==SQLITE_ROW,let raw=sqlite3_column_blob(stmt,0) else {throw StorageError.invalid}
        let bytes=Data(bytes:raw,count:Int(sqlite3_column_bytes(stmt,0)))
        let packed=try PropertyListDecoder().decode([Packed].self,from:bytes)
        guard packed.count<=4 else {throw StorageError.invalid}
        return try packed.map{try $0.unpack()}
    }
    func write(_ id:String,_ rows:[RecordingProfile])throws {
        guard id.count==64,id.allSatisfy({$0.isHexDigit}),rows.count<=4,rows.allSatisfy({$0.valid}) else {throw StorageError.invalid}
        let bytes=try PropertyListEncoder().encode(rows.map(Packed.init))
        var stmt:OpaquePointer?;defer{sqlite3_finalize(stmt)}
        guard sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO profiles VALUES('\(id)',?)",-1,&stmt,nil)==SQLITE_OK else {throw StorageError.invalid}
        try bytes.withUnsafeBytes { raw in
            guard sqlite3_bind_blob(stmt,1,raw.baseAddress,Int32(raw.count),unsafeBitCast(-1,to:sqlite3_destructor_type.self))==SQLITE_OK,sqlite3_step(stmt)==SQLITE_DONE else {throw StorageError.invalid}
        }
    }
}
