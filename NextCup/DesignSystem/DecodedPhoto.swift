import UIKit

/// Photos decoded once and kept while memory allows. Forms redraw on every keystroke, and
/// `UIImage(data:)` in a view body decoded the same JPEG again each time.
@MainActor
enum DecodedPhoto {
  private static let cache: NSCache<NSData, UIImage> = {
    let cache = NSCache<NSData, UIImage>()
    cache.countLimit = 12
    return cache
  }()

  /// The image for `data`, or nil when it is not a photo. Same pixels as `UIImage(data:)`.
  static func image(_ data: Data) -> UIImage? {
    let key = data as NSData
    if let kept = cache.object(forKey: key) { return kept }
    guard let image = UIImage(data: data) else { return nil }
    cache.setObject(image, forKey: key)
    return image
  }
}
