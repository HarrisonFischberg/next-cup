import Foundation
import NextCupKit
import SwiftData
import Testing

@testable import NextCup

@MainActor
@Suite("Explore model")
struct ExploreModelTests {
  @MainActor
  private struct Harness {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    init() throws { container = try NextCupContainer.make(inMemory: true) }

    func bean(
      _ name: String, origin: String? = "Ethiopia", process: String? = "Washed",
      roast: RoastLevel? = .light, notes: [String] = ["lemon"], status: BeanStatus = .inUse
    ) -> Bean {
      let bean = Bean(name: name)
      bean.originCountry = origin
      bean.process = process
      bean.roastLevel = roast
      bean.bagFlavorNotes = notes
      bean.status = status
      context.insert(bean)
      return bean
    }
  }

  private func taxonomy() throws -> Taxonomy {
    try #require(ExploreModel.taxonomy)
  }

  @Test func beanBucketsComeFromTheBundledTaxonomy() throws {
    let harness = try Harness()
    let bean = harness.bean("Washed Ethiopia")
    let keys = ExploreModel.buckets(of: bean, taxonomy: try taxonomy(), aliases: []).map {
      "\($0.dimension.rawValue):\($0.key)"
    }
    #expect(keys == ["origin:east-africa", "process:washed", "roast:light", "flavor:citrus"])
  }

  @Test func aUserAliasMapsAnUnknownOrigin() throws {
    let harness = try Harness()
    let bean = harness.bean("Estate", origin: "Atlantis")
    let taxonomy = try taxonomy()
    let before = ExploreModel.buckets(of: bean, taxonomy: taxonomy, aliases: [])
    #expect(!before.contains { $0.dimension == .origin })

    let stored = TaxonomyAlias(dimension: .origin, rawValue: "Atlantis", bucketKey: "caribbean")
    let after = ExploreModel.buckets(
      of: bean, taxonomy: taxonomy, aliases: ExploreModel.aliases([stored]))
    #expect(after.contains { $0.dimension == .origin && $0.key == "caribbean" })
  }
}
