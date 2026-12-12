//===--- CompilerArgsTests.swift - Tests of CompilerArgs ------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(ExperimentalLanguageFeatures) import SwiftParser
import SwiftSyntax
import SwiftSyntaxFuzzing
import Testing

@testable import swiftFuzzing

@Suite struct CompilerArgsTests {
  /// Parses with every parser feature off, and fails to parse with DoExpressions.
  private static let typedThrowsDo = """
    struct E: Error {}
    func f() throws(E) {}
    do throws(E) {
      try f()
    } catch {
    }

    """

  /// Only parses with ThenStatements.
  private static let thenStatement = """
    let c = true
    let x = if c { then 1 } else { 0 }

    """

  /// Only parses with DoExpressions.
  private static let doExpression = """
    let x = do { 1 }

    """

  /// Parses with no parser features.
  private static let plainCode = """
    func f(_ x: Int) -> Int {
      return x + 1
    }

    """

  /// Has parse errors with any parser features.
  private static let brokenCode = """
    let x = = 1

    """

  /// A feature that gates syntax, and code that only parses with it.
  struct FeatureUse: Sendable, CustomTestStringConvertible {
    var feature: String
    var source: String

    var testDescription: String { feature }
  }

  private static let featureUses = [
    FeatureUse(feature: "ThenStatements", source: thenStatement),
    FeatureUse(feature: "DoExpressions", source: doExpression),
  ]

  // MARK: - Parsing and serialization

  @Test func roundTripsThroughArguments() {
    let args = CompilerArgs(parsing: [
      "-module-name", "main", "-swift-version", "6", "-O", "-enable-experimental-feature", "Lifetimes",
      "-emit-module-path", "/dev/null", "-enable-upcoming-feature", "ExistentialAny:migrate", "-sanitize=address",
      "-foo",
    ])
    #expect(
      args.arguments == [
        "-language-mode", "6", "-O", "-sanitize=address", "-emit-module-path", "/dev/null",
        "-enable-experimental-feature", "Lifetimes", "-enable-upcoming-feature", "ExistentialAny:migrate",
        "-module-name", "main", "-foo",
      ]
    )
    #expect(CompilerArgs(parsing: args.arguments) == args)
    #expect(CompilerArgs(parsing: args.arguments).arguments == args.arguments)
  }

  @Test func canonicalizesSwiftVersionToLanguageMode() {
    let args = CompilerArgs(parsing: ["-swift-version", "6"])
    #expect(args.settings[.languageMode] == ["-language-mode", "6"])
    #expect(args.arguments == ["-language-mode", "6"])
  }

  @Test func canonicalizesObjCHeaderPathToClangHeaderPath() {
    let args = CompilerArgs(parsing: ["-emit-objc-header-path", "/dev/null"])
    #expect(args.arguments == ["-emit-clang-header-path", "/dev/null"])
  }

  @Test func keepsUnknownArgumentsInOrder() {
    let args = CompilerArgs(parsing: ["-foo", "-O", "-bar", "baz", "-language-mode", "5", "-qux"])
    #expect(args.unknown == ["-foo", "-bar", "baz", "-qux"])
    #expect(args.arguments == ["-language-mode", "5", "-O", "-foo", "-bar", "baz", "-qux"])
  }

  @Test func serializesInFixedOrder() {
    let first = CompilerArgs(parsing: ["-O", "-enable-library-evolution", "-language-mode", "6", "-g"])
    let second = CompilerArgs(parsing: ["-g", "-language-mode", "6", "-enable-library-evolution", "-O"])
    #expect(first.arguments == second.arguments)
    #expect(first.arguments == ["-language-mode", "6", "-O", "-g", "-enable-library-evolution"])
  }

  @Test func laterSettingReplacesEarlierOne() {
    #expect(CompilerArgs(parsing: ["-O", "-Onone"]).arguments == ["-Onone"])
    #expect(
      CompilerArgs(parsing: ["-swift-version", "5", "-language-mode", "6"]).arguments == ["-language-mode", "6"]
    )
  }

  @Test func keepsFeaturesInOrderWithoutDuplicates() {
    let args = CompilerArgs(parsing: [
      "-enable-experimental-feature", "B", "-enable-upcoming-feature", "A", "-enable-experimental-feature", "B",
      "-enable-experimental-feature", "A",
    ])
    #expect(args.features == [.experimental("B"), .upcoming("A")])
  }

  @Test func parsesMigratingUpcomingFeature() {
    let args = CompilerArgs(parsing: ["-enable-upcoming-feature", "ExistentialAny:migrate"])
    #expect(args.features == [.upcoming("ExistentialAny", migrates: true)])
    #expect(args.arguments == ["-enable-upcoming-feature", "ExistentialAny:migrate"])
  }

  @Test func writesEachSettingAndFeatureAsOneUnit() {
    let args = CompilerArgs(parsing: [
      "-foo", "-enable-experimental-feature", "Lifetimes", "-emit-module-path", "/dev/null", "-O", "-swift-version",
      "6",
    ])
    #expect(
      args.units == [
        "-language-mode 6", "-O", "-emit-module-path /dev/null", "-enable-experimental-feature Lifetimes",
      ]
    )
  }

  // MARK: - Value-taking flags

  @Test func parsesValueFlagsAsPairs() {
    let args = CompilerArgs(parsing: [
      "-emit-module-path", "/dev/null", "-package-name", "Pkg", "-default-isolation", "MainActor",
      "-typo-correction-limit", "10", "-emit-clang-header-min-access", "internal",
    ])
    #expect(args.settings[.emitModulePath] == ["-emit-module-path", "/dev/null"])
    #expect(args.settings[.packageName] == ["-package-name", "Pkg"])
    #expect(args.settings[.defaultIsolation] == ["-default-isolation", "MainActor"])
    #expect(args.settings[.typoCorrection] == ["-typo-correction-limit", "10"])
    #expect(args.settings[.clangHeaderMinAccess] == ["-emit-clang-header-min-access", "internal"])
    #expect(args.unknown.isEmpty)
  }

  @Test func dropsValueFlagWithoutValueAtEnd() {
    #expect(CompilerArgs(parsing: ["-O", "-emit-module-path"]).arguments == ["-O"])
    #expect(CompilerArgs(parsing: ["-O", "-swift-version"]).arguments == ["-O"])
    #expect(CompilerArgs(parsing: ["-O", "-enable-experimental-feature"]).arguments == ["-O"])
  }

  @Test func dropsValueFlagFollowedByFlag() {
    let setting = CompilerArgs(parsing: ["-emit-module-path", "-O"])
    #expect(setting.settings[.emitModulePath] == nil)
    #expect(setting.arguments == ["-O"])

    #expect(CompilerArgs(parsing: ["-package-name", "-foo"]).arguments == ["-foo"])

    let feature = CompilerArgs(parsing: ["-enable-experimental-feature", "-enable-library-evolution"])
    #expect(feature.features.isEmpty)
    #expect(feature.arguments == ["-enable-library-evolution"])
  }

  // MARK: - Dropped arguments

  @Test func dropsXllvmWithItsValue() {
    #expect(CompilerArgs(parsing: ["-Xllvm", "-sil-disable-pass=foo", "-O"]).arguments == ["-O"])
    #expect(CompilerArgs(parsing: ["-O", "-Xllvm"]).arguments == ["-O"])
  }

  @Test func dropsBuiltinModule() {
    let args = CompilerArgs(parsing: [
      "-enable-builtin-module", "-enable-experimental-feature", "BuiltinModule", "-O",
    ])
    #expect(args.arguments == ["-O"])
  }

  @Test func dropsEmbedded() {
    let args = CompilerArgs(parsing: [
      "-enable-experimental-feature", "Embedded", "-enable-experimental-feature", "Lifetimes",
    ])
    #expect(args.arguments == ["-enable-experimental-feature", "Lifetimes"])
  }

  // MARK: - Parser configuration

  @Test func swiftVersionFollowsLanguageMode() {
    #expect(CompilerArgs().swiftVersion == .v5)
    #expect(CompilerArgs(parsing: ["-language-mode", "4"]).swiftVersion == .v4)
    #expect(CompilerArgs(parsing: ["-language-mode", "4.2"]).swiftVersion == .v4)
    #expect(CompilerArgs(parsing: ["-swift-version", "4.2"]).swiftVersion == .v4)
    #expect(CompilerArgs(parsing: ["-language-mode", "5"]).swiftVersion == .v5)
    #expect(CompilerArgs(parsing: ["-language-mode", "6"]).swiftVersion == .v6)
    #expect(CompilerArgs(parsing: ["-language-mode", "future"]).swiftVersion == .v6)
  }

  @Test func languageFeaturesAlwaysIncludeCompilerDefaults() {
    let defaults: Parser.LanguageFeatures = [.nonescapableTypes, .borrowAndMutateAccessors]
    #expect(CompilerArgs().languageFeatures == defaults)
    #expect(CompilerArgs(parsing: ["-enable-experimental-feature", "Lifetimes"]).languageFeatures == defaults)
  }

  @Test func languageFeaturesMapCompilerFeatureNames() {
    let args = CompilerArgs(parsing: [
      "-enable-experimental-feature", "KeyPathWithMethodMembers", "-enable-experimental-feature", "DoExpressions",
      "-enable-experimental-feature", "ThenStatements",
    ])
    #expect(
      args.languageFeatures == [
        .keypathWithMethodMembers, .doExpressions, .thenStatements, .nonescapableTypes, .borrowAndMutateAccessors,
      ]
    )
  }

  @Test func onlyParserFeaturesGateSyntax() {
    #expect(CompilerArgs.gatesSyntax(.experimental("KeyPathWithMethodMembers")))
    #expect(CompilerArgs.gatesSyntax(.experimental("DoExpressions")))
    #expect(!CompilerArgs.gatesSyntax(.experimental("Lifetimes")))
  }

  @Test func parsesWithLanguageModeAndFeatures() {
    #expect(CompilerArgs().parse(Self.thenStatement).hasError)
    #expect(
      !CompilerArgs(parsing: ["-enable-experimental-feature", "ThenStatements"]).parse(Self.thenStatement).hasError
    )
  }

  @Test func onlyMainBufferIsMainFile() {
    let args = CompilerArgs(parsing: ["-language-mode", "6", "-enable-experimental-feature", "DoExpressions"])
    let main = args.mutatorConfiguration(forBuffer: 0)
    #expect(main.fileMode == .main)
    #expect(main.swiftVersion == .v6)
    #expect(main.languageFeatures == args.languageFeatures)
    #expect(args.mutatorConfiguration(forBuffer: 1).fileMode == .library)

    let library = CompilerArgs(parsing: ["-parse-as-library"])
    #expect(library.mutatorConfiguration(forBuffer: 0).fileMode == .library)
  }

  // MARK: - Drawn parser features

  @Test func dropsDrawnFeatureThatBreaksBuffer() throws {
    let buffer = CompilerArgs().parse(Self.typedThrowsDo)
    try #require(!buffer.hasError)
    try #require(
      CompilerArgs(parsing: ["-enable-experimental-feature", "DoExpressions"]).parse(Self.typedThrowsDo).hasError
    )

    let drawn = CompilerArgs(parsing: [
      "-O", "-enable-experimental-feature", "DoExpressions", "-enable-experimental-feature", "ThenStatements",
      "-enable-experimental-feature", "Lifetimes",
    ])
    let result = drawn.droppingParserFeatures(
      notIn: CompilerArgs(),
      thatBreak: [CompilerArgs().parse(Self.plainCode), buffer]
    )
    #expect(
      result
        == CompilerArgs(parsing: [
          "-O", "-enable-experimental-feature", "ThenStatements", "-enable-experimental-feature", "Lifetimes",
        ])
    )
  }

  @Test func keepsBreakingFeatureThatBaseHas() {
    let base = CompilerArgs(parsing: ["-enable-experimental-feature", "DoExpressions"])
    let drawn = CompilerArgs(parsing: [
      "-enable-experimental-feature", "DoExpressions", "-enable-experimental-feature", "ThenStatements",
    ])
    let buffer = CompilerArgs().parse(Self.typedThrowsDo)
    #expect(drawn.droppingParserFeatures(notIn: base, thatBreak: [buffer]) == drawn)
  }

  @Test func keepsDrawnFeatureForBufferWithErrorsEitherWay() throws {
    let buffer = CompilerArgs().parse(Self.brokenCode)
    try #require(buffer.hasError)
    let drawn = CompilerArgs(parsing: ["-enable-experimental-feature", "DoExpressions"])
    #expect(drawn.droppingParserFeatures(notIn: CompilerArgs(), thatBreak: [buffer]) == drawn)
  }

  @Test(arguments: CompilerArgsTests.featureUses)
  func keepsDrawnFeatureThatBufferNeeds(_ use: FeatureUse) throws {
    let base = CompilerArgs(parsing: ["-language-mode", "6"])
    let drawn = CompilerArgs(parsing: [
      "-language-mode", "6", "-O", "-enable-experimental-feature", use.feature, "-enable-experimental-feature",
      "Lifetimes",
    ])
    let buffer = drawn.parse(use.source)
    try #require(!buffer.hasError)
    try #require(base.parse(use.source).hasError)

    let result = base.keepingParserFeatures(of: drawn, neededBy: buffer)
    #expect(result == CompilerArgs(parsing: ["-language-mode", "6", "-enable-experimental-feature", use.feature]))
  }

  @Test func keepsNothingForBufferWithoutFeatureSyntax() throws {
    let base = CompilerArgs(parsing: ["-language-mode", "6"])
    let drawn = CompilerArgs(parsing: ["-language-mode", "6", "-enable-experimental-feature", "ThenStatements"])
    let buffer = drawn.parse(Self.plainCode)
    try #require(!buffer.hasError)
    #expect(base.keepingParserFeatures(of: drawn, neededBy: buffer) == base)
  }

  /// A buffer that has errors without the drawn features does not show that it needs them if it has errors with
  /// them too.
  @Test func keepsNothingForBufferWithErrorsEitherWay() throws {
    let base = CompilerArgs(parsing: ["-language-mode", "6"])
    let drawn = CompilerArgs(parsing: ["-language-mode", "6", "-enable-experimental-feature", "ThenStatements"])
    let buffer = drawn.parse(Self.brokenCode)
    try #require(buffer.hasError)
    #expect(base.keepingParserFeatures(of: drawn, neededBy: buffer) == base)
  }
  // MARK: - Job kinds

  @Test func jobKindFollowsActionAndBodySkipping() {
    #expect(CompilerArgs(parsing: ["-O"]).jobKind == .compile)
    #expect(CompilerArgs(parsing: ["-experimental-skip-all-function-bodies"]).jobKind == .compile)
    #expect(CompilerArgs(parsing: ["-emit-module"]).jobKind == .emitModule)
    // With a mode flag, -emit-module only adds a module output.
    #expect(CompilerArgs(parsing: ["-emit-ir", "-emit-module"]).jobKind == .compile)
    #expect(
      CompilerArgs(parsing: ["-emit-module", "-experimental-skip-non-inlinable-function-bodies-without-types"]).jobKind
        == .emitModule
    )
    #expect(
      CompilerArgs(parsing: ["-emit-module", "-experimental-skip-non-inlinable-function-bodies"]).jobKind == .installAPI
    )
    // The frontend skips the most that any of the flags asks for.
    #expect(
      CompilerArgs(parsing: [
        "-emit-module", "-experimental-skip-all-function-bodies",
        "-experimental-skip-non-inlinable-function-bodies-without-types",
      ]).jobKind == .indexPreparation
    )
  }

  @Test func lastModeFlagWins() {
    let args = CompilerArgs(parsing: ["-emit-silgen", "-typecheck"])
    #expect(args.settings[.mode] == ["-typecheck"])
    #expect(args.unknown.isEmpty)
  }

  @Test func jobsWithoutActionEmitIR() {
    #expect(CompilerArgs(parsing: ["-O"]).jobArguments == ["-O", "-emit-ir"])
    #expect(CompilerArgs(parsing: ["-emit-silgen"]).jobArguments == ["-emit-silgen"])
    #expect(CompilerArgs(parsing: ["-emit-module"]).jobArguments == ["-emit-module"])
  }

  @Test func keepsEverySkipFlag() {
    let arguments = [
      "-experimental-skip-all-function-bodies", "-experimental-skip-non-inlinable-function-bodies",
      "-experimental-skip-non-inlinable-function-bodies-without-types",
    ]
    #expect(Set(CompilerArgs(parsing: arguments).arguments) == Set(arguments))
  }

  @Test func onlyMultiFileCompileJobsUsePrimaryFiles() {
    #expect(!CompilerArgs().usesPrimaryFileJobs(bufferCount: 1))
    #expect(CompilerArgs().usesPrimaryFileJobs(bufferCount: 2))
    #expect(!CompilerArgs(parsing: ["-emit-module"]).usesPrimaryFileJobs(bufferCount: 2))
  }

  // MARK: - SourceKit requests

  @Test func sourceKitRequestsDropJobKindAndOutputs() {
    let args = CompilerArgs(parsing: [
      "-language-mode", "6", "-emit-module", "-experimental-skip-all-function-bodies", "-experimental-lazy-typecheck",
      "-experimental-skip-non-exportable-decls", "-experimental-allow-module-with-compiler-errors",
      "-empty-abi-descriptor", "-emit-module-source-info-path", "/dev/null", "-emit-abi-descriptor-path", "/dev/null",
      "-emit-clang-header-path", "/dev/null", "-enable-library-evolution", "-module-name", "main",
    ])
    #expect(
      args.sourceKitRequestArguments == [
        "-language-mode", "6", "-typecheck", "-enable-library-evolution", "-empty-abi-descriptor",
        "-experimental-allow-module-with-compiler-errors", "-module-name", "main",
      ]
    )
  }

  @Test func sourceKitRequestsAlwaysTypecheckAndAllowErrors() {
    let args = CompilerArgs(parsing: ["-O", "-emit-ir"])
    #expect(args.sourceKitRequestArguments == ["-O", "-typecheck", "-experimental-allow-module-with-compiler-errors"])
  }
}

// MARK: - Test helpers

extension CompilerArgs {
  /// Whether these arguments set each setting of `base` to the same tokens, enable each feature of `base`, and have
  /// the same unknown arguments.
  func includes(_ base: CompilerArgs) -> Bool {
    base.settings.allSatisfy { settings[$0.key] == $0.value } && base.features.allSatisfy(features.contains)
      && unknown == base.unknown
  }
}
