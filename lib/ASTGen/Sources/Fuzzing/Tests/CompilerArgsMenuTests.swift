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

  @Test func primaryFileJobsDrawNoWholeModuleOutputs() {
    let wholeModuleOnly: [CompilerArgs.Setting] = [
      .emitModulePath, .moduleSourceInfo, .moduleDoc, .moduleInterface, .privateModuleInterface,
      .packageModuleInterface, .clangHeader, .clangHeaderMinAccess, .tbd, .apiDescriptor, .abiDescriptor, .defaultCMO,
      .crossModuleOptimization,
    ]
    let primaryFileDraws = Self.multiFileDraws.filter { $0.usesPrimaryFileJobs(bufferCount: 2) }
    let multiFileModuleDraws = Self.multiFileDraws.filter { !$0.usesPrimaryFileJobs(bufferCount: 2) }
    #expect(primaryFileDraws.first { args in wholeModuleOnly.contains { args.settings[$0] != nil } } == nil)
    for setting in wholeModuleOnly {
      #expect(Self.singleFileDraws.contains { $0.settings[setting] != nil }, "\(setting) is never drawn")
    }
    #expect(multiFileModuleDraws.contains { $0.settings[.moduleSourceInfo] != nil })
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

  @Test func mainFilesDrawLazyTypecheckOnlyInIndexPreparation() {
    let mainFileDraws = Self.singleFileDraws + Self.multiFileDraws
    let lazyDraws = mainFileDraws.filter { $0.settings[.lazyTypecheck] != nil }
    #expect(!lazyDraws.isEmpty)
    #expect(lazyDraws.allSatisfy { $0.jobKind == .indexPreparation })
  }

  @Test func onlyLibraryFilesDrawInstallAPI() {
    let mainFileDraws = Self.singleFileDraws + Self.multiFileDraws
    #expect(mainFileDraws.first { $0.jobKind == .installAPI } == nil)
    #expect(Self.libraryFileDraws.contains { $0.jobKind == .installAPI && $0.settings[.lazyTypecheck] != nil })
    #expect(Self.libraryFileDraws.contains { $0.jobKind == .installAPI && $0.settings[.lazyTypecheck] == nil })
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
    Rule(.lazyTypecheck, "lazy type-checking runs in index preparation, or in InstallAPI with library evolution") {
      $0.jobKind == .indexPreparation || ($0.jobKind == .installAPI && $0.settings[.libraryEvolution] != nil)
    },
    Rule(.allowErrors, "only index preparation allows errors") { $0.jobKind == .indexPreparation },
    Rule(.skipNonExportableDecls, "skipping non-exportable decls needs lazy type-checking, and testing off to index") {
      $0.settings[.lazyTypecheck] != nil && ($0.jobKind == .installAPI || $0.settings[.enableTesting] == nil)
    },
    Rule(.skipNonInlinableFunctionBodies, "InstallAPI needs library evolution and -parse-as-library") {
      $0.settings[.libraryEvolution] != nil && $0.parsesAsLibrary
    },
    Rule(.mode, "the menu draws -emit-ir for a compile job") { $0.settings[.mode] == ["-emit-ir"] },
    Rule(.emitModule, "an emit-module job has no mode, and writes source info and an ABI descriptor") {
      $0.settings[.mode] == nil && $0.settings[.moduleSourceInfo] != nil && $0.settings[.abiDescriptor] != nil
    },
    Rule(.emitModulePath, "a module path is drawn for a compile job, with source info, doc, and an ABI descriptor") {
      $0.jobKind == .compile && $0.settings[.moduleSourceInfo] != nil && $0.settings[.moduleDoc] != nil
        && $0.settings[.abiDescriptor] != nil
    },
    Rule(.moduleInterface, "the interface needs library evolution and a language mode, and has the private one") {
      $0.settings[.libraryEvolution] != nil && $0.settings[.languageMode] != nil
        && $0.settings[.privateModuleInterface] != nil
    },
    Rule(.privateModuleInterface, "the private interface needs the interface") {
      $0.settings[.moduleInterface] != nil
    },
    Rule(.packageName, "a package name with the interface comes with the package interface") {
      $0.settings[.moduleInterface] == nil || $0.settings[.packageModuleInterface] != nil
    },
    Rule(.packageModuleInterface, "the package interface needs the interface and a package name") {
      $0.settings[.moduleInterface] != nil && $0.settings[.packageName] != nil
    },
    Rule(.strictConcurrency, "-strict-concurrency= needs a mode below 6") { $0.swiftVersion != .v6 },
    Rule(.clangHeaderMinAccess, "the clang header access level needs the clang header") {
      $0.settings[.clangHeader] != nil
    },
    Rule(.clangHeader, "the clang header needs a module") { $0.writesModule },
    Rule(.moduleSourceInfo, "source info needs a module") { $0.writesModule },
    Rule(.moduleDoc, "the module doc needs a module, and InstallAPI writes none") {
      $0.writesModule && $0.jobKind != .installAPI
    },
    Rule(.abiDescriptor, "the ABI descriptor needs a module, and is empty without library evolution") {
      $0.writesModule && ($0.settings[.libraryEvolution] != nil || $0.settings[.emptyABIDescriptor] != nil)
    },
    Rule(.defaultCMO, "default CMO needs an optimized compile job without library evolution or aggressive CMO") {
      $0.jobKind == .compile && $0.isOptimized && $0.settings[.libraryEvolution] == nil
        && $0.settings[.crossModuleOptimization] == nil
    },
    Rule(.crossModuleOptimization, "CMO needs a compile job without library evolution or a TBD") {
      $0.jobKind == .compile && $0.settings[.libraryEvolution] == nil && $0.settings[.tbd] == nil
    },
    Rule(.layoutStringValueWitnesses, "layout strings come with instantiation and both features") {
      $0.settings[.layoutStringValueWitnessesInstantiation] != nil && $0.hasFeature("LayoutStringValueWitnesses")
        && $0.hasFeature("LayoutStringValueWitnessesInstantiation")
    },
    Rule(.profileGenerate, "-profile-generate comes with coverage mapping") {
      $0.settings[.profileCoverageMapping] != nil
    },
    Rule(.tbd, "the TBD comes with an install name, and index preparation writes none") {
      $0.settings[.tbdInstallName] != nil && $0.jobKind != .indexPreparation
    },
    Rule(.sanitizer, "address and thread sanitizers are exclusive") { args in
      let sanitizers = args.settings[.sanitizer]?.joined() ?? ""
      return !(sanitizers.contains("address") && sanitizers.contains("thread"))
    },
    Rule(.implicitDynamic, "implicit dynamic comes with the other preview flags, at -Onone, without a sanitizer") {
      $0.settings[.privateImports] != nil && $0.settings[.dynamicReplacementChaining] != nil
        && $0.settings[.previousImplementationCalls] != nil && !$0.isOptimized && $0.settings[.sanitizer] == nil
    },
    Rule(.conditionalRuntimeRecords, "conditional runtime records come with the hermetic seal flags") {
      $0.settings[.llvmVFE] != nil && $0.settings[.llvmWME] != nil && $0.settings[.internalizeAtLink] != nil
        && $0.settings[.libraryEvolution] == nil
    },
    Rule(.debugInfo, "debug info at -Onone comes with anonymous context mangled names") {
      $0.isOptimized || $0.settings[.anonymousContextMangledNames] != nil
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
    // Library evolution (0.40), a module (0.70 * 0.50 + 0.30), and the conditional draw (0.75).
    Rate(unit: "-emit-module-interface-path /dev/null", share: 0.195),
    Rate(unit: "-emit-clang-header-path /dev/null", share: 0.25),
    Rate(unit: "-language-mode 6", share: 0.55),
    Rate(unit: "-strict-concurrency=complete", share: 0.10),
    Rate(unit: "-emit-ir", share: 0.70),
    Rate(unit: "-emit-module", share: 0.30),
    Rate(unit: "-experimental-allow-module-with-compiler-errors", share: 0.20),
    Rate(unit: "-experimental-lazy-typecheck", share: 0.18),
    Rate(unit: "-enable-default-cmo", share: 0.05),
    Rate(unit: "-enable-implicit-dynamic", share: 0.05),
    Rate(unit: "-enable-llvm-vfe", share: 0.03),
    Rate(unit: "-enable-experimental-feature ParserASTGen", share: 0.25),
  ]
}

// MARK: - Test helpers

extension CompilerArgs {
  /// Whether the job writes a module, if the harness runs it as a whole-module job.
  fileprivate var writesModule: Bool {
    jobKind != .compile || settings[.emitModulePath] != nil
  }

  /// A draw from the standard menu for each seed in `0..<count`.
  fileprivate func draws(count: Int, bufferCount: Int) -> [CompilerArgs] {
    (0..<count).map { seed in
      var random = SyntaxMutator.SeededGenerator(seed: UInt64(seed))
      return drawing(context: .init(bufferCount: bufferCount), using: &random)
    }
  }
}
