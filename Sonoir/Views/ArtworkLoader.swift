import AppKit
import Combine

/// Fetches Spotify cover thumbnails off the main thread and keeps them cached.
/// Nothing here touches the audio path.
final class ArtworkLoader: ObservableObject {
    @Published var image: NSImage?

    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 100
        return cache
    }()
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 30 << 20)
        config.requestCachePolicy = .returnCacheDataElseLoad   // a cover's address never changes content
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    private var wanted: URL?
    private var task: URLSessionDataTask?

    private var failed = Set<URL>()
    func load(_ url: URL?, alternate: URL?, report: @escaping (String) -> Void) {
        if wanted != url { failed.removeAll() }
        wanted = url
        task?.cancel()
        image = nil
        guard let url else { return }
        let choices = [url,alternate].compactMap { $0 }.filter { $0.scheme == "https" && !failed.contains($0) }
        func attempt(_ index: Int) {
            guard index < choices.count else { report("Image unavailable"); return }
            let address = choices[index]
            if let cached = Self.cache.object(forKey:address as NSURL) {
                image = cached
                report("Loaded")
                return
            }
            report("Downloading")
            task = Self.session.dataTask(with:address) { data,response,error in
                guard (error as? URLError)?.code != .cancelled else { return }
                DispatchQueue.main.async {
                    guard self.wanted == url else { return }
                    self.task = nil
                    guard let data, data.count <= 8_000_000, (response as? HTTPURLResponse)?.statusCode == 200,
                          let loaded = NSImage(data:data), loaded.isValid else {
                        self.failed.insert(address)
                        attempt(index+1)
                        return
                    }
                    Self.cache.setObject(loaded,forKey:address as NSURL)
                    self.image = loaded
                    report("Loaded")
                }
            }
            task?.resume()
        }
        attempt(0)
    }
}
