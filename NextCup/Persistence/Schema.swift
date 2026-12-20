import Foundation
import SwiftData

enum NextCupSchemaV1: VersionedSchema {
  static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

  static var models: [any PersistentModel.Type] {
    [
      Brew.self, BrewBean.self, Bean.self, Roaster.self, BrewMethod.self, Recipe.self,
      RecipeStep.self, Grinder.self, Suggestion.self, AIRequest.self, TaxonomyAlias.self,
      WaterProfile.self,
    ]
  }
}

/// Keep inferred lightweight migration for additive optional fields. Multiple shipped
/// builds share the v1 identifier but differ in model checksums. A staged migration
/// would reject older journals whose precise schema is absent from the plan.
enum NextCupMigrationPlan: SchemaMigrationPlan {
  static var schemas: [any VersionedSchema.Type] { [NextCupSchemaV1.self] }
  static var stages: [MigrationStage] { [] }
}

enum NextCupContainer {
  /// The on-disk container, or an in-memory one for tests and previews.
  static func make(inMemory: Bool = false) throws -> ModelContainer {
    let schema = Schema(versionedSchema: NextCupSchemaV1.self)
    return try make(ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory))
  }

  /// A container on a store file of the caller's choosing, for tests that need a real file.
  static func make(url: URL) throws -> ModelContainer {
    let schema = Schema(versionedSchema: NextCupSchemaV1.self)
    return try make(ModelConfiguration(schema: schema, url: url))
  }

  private static func make(_ configuration: ModelConfiguration) throws -> ModelContainer {
    let schema = Schema(versionedSchema: NextCupSchemaV1.self)
    return try ModelContainer(
      for: schema, migrationPlan: NextCupMigrationPlan.self, configurations: [configuration])
  }
}
