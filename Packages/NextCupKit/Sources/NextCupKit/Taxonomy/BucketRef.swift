import Foundation

/// One taxonomy bucket together with the dimension it belongs to, so a bean and a
/// past brew can be compared bucket by bucket.
public struct BucketRef: Hashable, Sendable {
  public var dimension: Taxonomy.Dimension
  public var key: String
  public var name: String

  public init(dimension: Taxonomy.Dimension, key: String, name: String) {
    self.dimension = dimension
    self.key = key
    self.name = name
  }

  public init(_ bucket: Taxonomy.Bucket, in dimension: Taxonomy.Dimension) {
    self.init(dimension: dimension, key: bucket.key, name: bucket.name)
  }
}
