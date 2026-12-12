import Foundation
import NextCupKit

/// Maps stored beans onto the flavor taxonomy. The taxonomy maps every raw value; one the
/// bundle and the user's aliases do not know is left out here.
enum ExploreModel {
  /// The bundled taxonomy, loaded once. `nil` when the bundle is unreadable.
  static let taxonomy: Taxonomy? = try? Taxonomy(bundle: .main)

  static func aliases(_ stored: [TaxonomyAlias]) -> [Taxonomy.Alias] {
    stored.compactMap { alias in
      Taxonomy.Dimension(rawValue: alias.dimension.rawValue).map {
        Taxonomy.Alias(dimension: $0, rawValue: alias.rawValue, bucketKey: alias.bucketKey)
      }
    }
  }

  /// Origin, process, roast and flavor buckets of one bean.
  static func buckets(
    of bean: Bean, taxonomy: Taxonomy, aliases: [Taxonomy.Alias]
  ) -> [BucketRef] {
    let raws: [(Taxonomy.Dimension, [String])] = [
      (.origin, [bean.originCountry].compactMap { $0 }),
      (.process, [bean.process].compactMap { $0 }),
      (.roast, [bean.roastLevel?.rawValue].compactMap { $0 }),
      (.flavor, bean.bagFlavorNotes),
    ]
    return raws.flatMap { dimension, values in
      taxonomy.buckets(for: values, in: dimension, aliases: aliases).map {
        BucketRef($0, in: dimension)
      }
    }
  }
}
