//===--- CompilerArgsMenuTests.swift - Tests of the argument menu ---------===//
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

import SwiftSyntaxFuzzing
import Testing

@testable import swiftFuzzing

@Suite struct CompilerArgsMenuTests {
  private static let singleFileDraws = CompilerArgs().draws(count: 2000, bufferCount: 1)
  private static let multiFileDraws = CompilerArgs().draws(count: 2000, bufferCount: 2)
  private static let libraryFileDraws = CompilerArgs(parsing: ["-parse-as-library"]).draws(count: 2000, bufferCount: 1)

  // MARK: - Base arguments

  @Test func alwaysAddsSILVerifyAll() {
    #expect(Self.singleFileDraws.allSatisfy { $0.settings[.silVerifyAll] == ["-sil-verify-all"] })
    #expect(Self.multiFileDraws.allSatisfy { $0.settings[.silVerifyAll] == ["-sil-verify-all"] })

    var random = SyntaxMutator.SeededGenerator(seed: 0)
    let empty = CompilerArgs().drawing(from: .init(entries: []), context: .init(bufferCount: 1), using: &random)
    #expect(empty.arguments == ["-sil-verify-all"])
  }

  @Test func keepsEveryBaseArgument() {
    let base = CompilerArgs(parsing: [
      "-swift-version", "4.2", "-disable-sil-opaque-values", "-emit-module-path", "/dev/null",
      "-enable-experimental-feature", "DoExpressions", "-enable-upcoming-feature", "ExistentialAny", "-module-name",
      "main",
    ])
    let draws = base.draws(count: 500, bufferCount: 1)
    #expect(draws.first { !$0.includes(base) } == nil)
  }

  @Test func baseOptimizationWins() {
    let draws = CompilerArgs(parsing: ["-Onone"]).draws(count: 500, bufferCount: 1)
    #expect(draws.allSatisfy { $0.settings[.optimization] == ["-Onone"] })
    let otherLevels: Set = ["-O", "-Osize", "-Ounchecked"]
    #expect(draws.first { !otherLevels.isDisjoint(with: $0.arguments) } == nil)
  }

  @Test func baseLanguageModeWins() {
    let draws = CompilerArgs(parsing: ["-swift-version", "5"]).draws(count: 500, bufferCount: 1)
    #expect(draws.allSatisfy { $0.settings[.languageMode] == ["-language-mode", "5"] })
  }

  @Test func baseFeatureIsNotDrawnAgain() {
    let draws = CompilerArgs(parsing: ["-enable-experimental-feature", "Lifetimes"]).draws(count: 500, bufferCount: 1)
    #expect(draws.allSatisfy { $0.features.filter { $0.name == "Lifetimes" } == [.experimental("Lifetimes")] })
  }

  @Test func newMoveCheckerInBaseTurnsOnOpaqueValues() {
    let draws = CompilerArgs(parsing: ["-enable-experimental-feature", "NewMoveChecker"]).draws(
      count: 500,
      bufferCount: 1
    )
    #expect(draws.allSatisfy { $0.settings[.opaqueValues] == ["-enable-sil-opaque-values"] })
  }

  @Test func drawnNewMoveCheckerTurnsOnOpaqueValues() {
    let withChecker = Self.singleFileDraws.filter { $0.hasFeature("NewMoveChecker") }
    #expect(!withChecker.isEmpty)
    #expect(withChecker.allSatisfy { $0.settings[.opaqueValues] == ["-enable-sil-opaque-values"] })
  }

  @Test func baseOpaqueValuesWinOverNewMoveChecker() {
    let base = CompilerArgs(parsing: ["-enable-experimental-feature", "NewMoveChecker", "-disable-sil-opaque-values"])
    let draws = base.draws(count: 500, bufferCount: 1)
    #expect(draws.allSatisfy { $0.settings[.opaqueValues] == ["-disable-sil-opaque-values"] })
  }

  @Test func sameSeedGivesSameDraw() {
    let base = CompilerArgs(parsing: ["-module-name", "main"])
    #expect(base.draws(count: 50, bufferCount: 1) == base.draws(count: 50, bufferCount: 1))
    #expect(Set(base.draws(count: 50, bufferCount: 1)).count > 1)
  }

  // MARK: - Conditions

  @Test func multiFileInputsDrawNoWholeModuleOutputs() {
    let wholeModuleOnly: [CompilerArgs.Setting] = [
      .moduleInterface, .privateModuleInterface, .packageModuleInterface, .clangHeader, .clangHeaderMinAccess, .tbd,
      .apiDescriptor, .abiDescriptor, .defaultCMO, .crossModuleOptimization,
    ]
    #expect(Self.multiFileDraws.first { args in wholeModuleOnly.contains { args.settings[$0] != nil } } == nil)
    for setting in wholeModuleOnly {
      #expect(Self.singleFileDraws.contains { $0.settings[setting] != nil }, "\(setting) is never drawn")
    }
  }

  @Test func singleFileInputsDrawNoReferenceDependencies() {
    #expect(Self.singleFileDraws.first { $0.settings[.referenceDependencies] != nil } == nil)
    #expect(Self.multiFileDraws.contains { $0.settings[.referenceDependencies] != nil })
  }

  @Test(arguments: CompilerArgsMenuTests.rules)
  func drawsFollowRule(_ rule: Rule) {
    let draws = Self.singleFileDraws + Self.multiFileDraws + Self.libraryFileDraws
    let drawsWithSetting = draws.filter { $0.settings[rule.setting] != nil }
    #expect(!drawsWithSetting.isEmpty)
    #expect(drawsWithSetting.first { !rule.isMet($0) } == nil)
  }

  @Test func mainFilesDrawNoLazyTypecheck() {
    let mainFileDraws = Self.singleFileDraws + Self.multiFileDraws
    #expect(mainFileDraws.first { $0.settings[.lazyTypecheck] != nil } == nil)
  }

  @Test func libraryFilesDrawLazyTypecheckWithItsRate() {
    let draws = CompilerArgs(parsing: ["-parse-as-library"]).draws(count: 20000, bufferCount: 1)
    let share = Double(draws.count { $0.settings[.lazyTypecheck] != nil }) / Double(draws.count)
    // Library evolution (0.40) times the conditional draw (0.375).
    #expect(abs(share - 0.15) <= 0.02, "share \(share)")
  }

  @Test func upcomingFeaturesThatMode6EnablesAreNotDrawnInMode6() {
    // The upcoming features of `LanguageMode::v6` in Features.def.
    let mode6Features: Set = [
      "ConciseMagicFile", "ForwardTrailingClosures", "StrictConcurrency", "BareSlashRegexLiterals",
      "DeprecateApplicationMain", "ImportObjcForwardDeclarations", "DisableOutwardActorInference",
      "IsolatedDefaultValues", "GlobalConcurrency", "InferSendableFromCaptures", "ImplicitOpenExistentials",
      "RegionBasedIsolation", "DynamicActorIsolation", "NonfrozenEnumExhaustivity",
      "GlobalActorIsolatedTypesUsability",
    ]
    let violation = Self.singleFileDraws.first { args in
      args.swiftVersion == .v6 && args.features.contains { $0.kind == .upcoming && mode6Features.contains($0.name) }
    }
    #expect(violation == nil)
  }

  // MARK: - Rates

  @Test(arguments: CompilerArgsMenuTests.rates)
  func drawsMatchPlannedRate(_ rate: Rate) {
    let share = Double(Self.rateDraws.count { $0.units.contains(rate.unit) }) / Double(Self.rateDraws.count)
    #expect(abs(share - rate.share) <= 0.02, "share \(share)")
  }
}

// MARK: - Rules

extension CompilerArgsMenuTests {
  /// What must hold for a draw that sets `setting`.
  struct Rule: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var setting: CompilerArgs.Setting
    var isMet: @Sendable (CompilerArgs) -> Bool

    init(_ setting: CompilerArgs.Setting, _ description: String, isMet: @escaping @Sendable (CompilerArgs) -> Bool) {
      self.testDescription = description
      self.setting = setting
      self.isMet = isMet
    }
  }

  private static let rules = [
    Rule(.lazyTypecheck, "lazy type-checking needs library evolution and -parse-as-library") {
      $0.settings[.libraryEvolution] != nil && $0.parsesAsLibrary
    },
    Rule(.moduleInterface, "the interface needs library evolution and a language mode") {
      $0.settings[.libraryEvolution] != nil && $0.settings[.languageMode] != nil
    },
    Rule(.privateModuleInterface, "the private interface needs the interface") {
      $0.settings[.moduleInterface] != nil
    },
    Rule(.packageModuleInterface, "the package interface needs library evolution and a package name") {
      $0.settings[.libraryEvolution] != nil && $0.settings[.packageName] != nil
    },
    Rule(.strictConcurrency, "-strict-concurrency= needs a mode below 6") { $0.swiftVersion != .v6 },
    Rule(.clangHeaderMinAccess, "the clang header access level needs the clang header") {
      $0.settings[.clangHeader] != nil
    },
    Rule(.moduleSourceInfo, "source info needs the module path") { $0.settings[.emitModulePath] != nil },
    Rule(.moduleDoc, "module doc needs the module path") { $0.settings[.emitModulePath] != nil },
    Rule(.abiDescriptor, "the ABI descriptor needs the module path") { $0.settings[.emitModulePath] != nil },
    Rule(.defaultCMO, "default CMO needs no library evolution") { $0.settings[.libraryEvolution] == nil },
    Rule(.crossModuleOptimization, "CMO needs no library evolution") { $0.settings[.libraryEvolution] == nil },
    Rule(.layoutStringValueWitnesses, "layout strings need their feature") {
      $0.hasFeature("LayoutStringValueWitnesses")
    },
    Rule(.profileGenerate, "-profile-generate comes with coverage mapping") {
      $0.settings[.profileCoverageMapping] != nil
    },
    Rule(.tbd, "the TBD comes with an install name") { $0.settings[.tbdInstallName] != nil },
    Rule(.sanitizer, "address and thread sanitizers are exclusive") { args in
      let sanitizers = args.settings[.sanitizer]?.joined() ?? ""
      return !(sanitizers.contains("address") && sanitizers.contains("thread"))
    },
  ]
}

// MARK: - Rates

extension CompilerArgsMenuTests {
  /// The share of draws from an empty base, for a single-file input, that have `unit`.
  struct Rate: Sendable, CustomTestStringConvertible {
    var unit: String
    var share: Double

    var testDescription: String { unit }
  }

  private static let rateDraws = CompilerArgs().draws(count: 20000, bufferCount: 1)

  private static let rates = [
    Rate(unit: "-O", share: 0.50),
    Rate(unit: "-enable-sil-opaque-values", share: 0.70),
    Rate(unit: "-emit-module-interface-path /dev/null", share: 0.30),
    Rate(unit: "-emit-clang-header-path /dev/null", share: 0.39),
    Rate(unit: "-language-mode 6", share: 0.55),
    Rate(unit: "-strict-concurrency=complete", share: 0.10),
    Rate(unit: "-experimental-allow-module-with-compiler-errors", share: 0.80),
  ]
}

// MARK: - Test helpers

extension CompilerArgs {
  /// A draw from the standard menu for each seed in `0..<count`.
  fileprivate func draws(count: Int, bufferCount: Int) -> [CompilerArgs] {
    (0..<count).map { seed in
      var random = SyntaxMutator.SeededGenerator(seed: UInt64(seed))
      return drawing(context: .init(bufferCount: bufferCount), using: &random)
    }
  }
}
