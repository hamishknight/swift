//===--- FuzzerInputTests.swift - Tests of FuzzerInput --------------------===//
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

import Testing

@testable import swiftFuzzing

@Suite struct FuzzerInputTests {
  private static let code = """
    struct Point {
      var x: Int
      var y: Int
    }
    func sum(_ p: Point) -> Int {
      return p.x + p.y
    }
    print(sum(Point(x: 1, y: 2)))

    """

  /// An input that no mutation produced, so its header has no `baseArgs`.
  private static let seedText = """
    // {"extraArgs":["-swift-version","5","-enable-experimental-feature","BuiltinModule","-enable-builtin-module",\
    "-Xllvm","-sil-disable-pass=foo","-module-name","main"]}
    \(code)
    """

  /// An input that a mutation produced, with drawn arguments on top of its base.
  private static let mutantText = """
    // {"baseArgs":["-language-mode","5","-module-name","main"],"extraArgs":["-language-mode","5","-O",\
    "-enable-experimental-feature","Lifetimes","-module-name","main"]}
    \(code)
    """

  private static let seedMutants = FuzzerInput(from: seedText).mutantTexts(count: 100)

  // MARK: - Arguments

  @Test func seedUsesItsParsedArgsAsBase() {
    let input = FuzzerInput(from: Self.seedText)
    #expect(input.header.baseArgs == nil)
    #expect(input.args == CompilerArgs(parsing: input.header.extraArgs))
    #expect(input.baseArgs == input.args)
  }

  @Test func seedRunsWithoutDroppedArgs() {
    let input = FuzzerInput(from: Self.seedText)
    #expect(input.args.arguments == ["-language-mode", "5", "-module-name", "main"])
    #expect(input.extraArgs.pointers.map { String(cString: $0) } == input.args.jobArguments)
    #expect(input.sourceKitRequestArgs.pointers.map { String(cString: $0) } == input.args.sourceKitRequestArguments)
  }

  @Test func mutantUsesItsHeaderBaseArgs() {
    let input = FuzzerInput(from: Self.mutantText)
    #expect(input.baseArgs == CompilerArgs(parsing: ["-language-mode", "5", "-module-name", "main"]))
    #expect(input.args.settings[.optimization] == ["-O"])
  }

  // MARK: - Mutation

  @Test func mutantsKeepBaseAndDrawTheRest() {
    let input = FuzzerInput(from: Self.seedText)
    for text in Self.seedMutants {
      let mutant = FuzzerInput(from: text)
      #expect(mutant.header.baseArgs != nil)
      #expect(mutant.baseArgsWithoutKeptFeatures(of: input) == input.baseArgs)
      #expect(mutant.args.includes(mutant.baseArgs))
      #expect(mutant.args.settings[.silVerifyAll] == ["-sil-verify-all"])
      #expect(mutant.header.extraArgs == mutant.args.arguments)
    }
    #expect(Self.seedMutants.contains { FuzzerInput(from: $0).header.baseArgs == input.baseArgs.arguments })
  }

  @Test func mutantsNeverRunDroppedArgs() {
    for text in Self.seedMutants {
      let mutant = FuzzerInput(from: text)
      let tokens = mutant.header.extraArgs + (mutant.header.baseArgs ?? [])
      #expect(!tokens.contains("BuiltinModule"))
      #expect(!tokens.contains("-enable-builtin-module"))
      #expect(!tokens.contains("-Xllvm"))
    }
  }

  @Test func mutantsOfMutantCopyItsBaseButNotItsDrawnArgs() {
    let parent = FuzzerInput(from: Self.mutantText)
    let mutants = parent.mutants(count: 50)
    #expect(mutants.allSatisfy { $0.baseArgsWithoutKeptFeatures(of: parent) == parent.baseArgs })
    #expect(mutants.allSatisfy { $0.args.includes(parent.baseArgs) })
    #expect(mutants.contains { $0.args.settings[.optimization] == nil })
    #expect(mutants.contains { !$0.args.hasFeature("Lifetimes") })
  }

  @Test func onlyMultiFileCompileJobsUsePrimaryFiles() throws {
    // Two buffers: "struct A {}\n" is 12 bytes.
    let parent = FuzzerInput(from: #"// {"splits":[12]}"# + "\nstruct A {}\nstruct B {}\n")
    try #require(parent.trees.count == 2)
    let mutants = parent.mutants(count: 200)
    for mutant in mutants {
      let usesPrimaryFiles = mutant.trees.count > 1 && mutant.args.jobKind == .compile
      #expect(mutant.header.primaryFileJobs == usesPrimaryFiles)
    }
    #expect(mutants.contains { $0.trees.count > 1 && $0.header.primaryFileJobs })
    #expect(mutants.contains { $0.trees.count > 1 && $0.args.jobKind != .compile })
  }

  @Test func crossoverKeepsRecipientBase() {
    let recipient = FuzzerInput(from: Self.seedText)
    let donor = FuzzerInput(from: Self.mutantText)
    for seed in 0..<50 as Range<UInt32> {
      let child = FuzzerInput(from: recipient.crossedOver(with: donor, seed: seed, maxLength: 4096))
      #expect(child.baseArgsWithoutKeptFeatures(of: recipient) == recipient.baseArgs)
      #expect(child.args.includes(child.baseArgs))
      #expect(child.args.settings[.silVerifyAll] == ["-sil-verify-all"])
    }
  }

  @Test func sameSeedGivesSameMutant() {
    let donor = FuzzerInput(from: Self.mutantText)
    for seed in [0, 1, 42, 1000] as [UInt32] {
      #expect(Self.seedMutant(seed) == Self.seedMutant(seed))
      #expect(
        FuzzerInput(from: Self.seedText).crossedOver(with: donor, seed: seed, maxLength: 4096)
          == FuzzerInput(from: Self.seedText).crossedOver(with: donor, seed: seed, maxLength: 4096)
      )
    }
    #expect(Set(Self.seedMutants).count > 1)
  }

  private static func seedMutant(_ seed: UInt32) -> String {
    FuzzerInput(from: Self.seedText).mutated(seed: seed, maxLength: 4096)
  }
}

// MARK: - Test helpers

extension FuzzerInput {
  /// The mutant of this input for each seed in `0..<count`.
  fileprivate func mutantTexts(count: Int) -> [String] {
    (0..<count).map { mutated(seed: UInt32($0), maxLength: 4096) }
  }

  /// The parsed mutant of this input for each seed in `0..<count`.
  fileprivate func mutants(count: Int) -> [FuzzerInput] {
    mutantTexts(count: count).map { FuzzerInput(from: $0) }
  }

  /// `baseArgs` without the features that gate syntax and that `parent`'s base lacks. A mutation adds such a feature
  /// to the base when the mutated code needs it.
  fileprivate func baseArgsWithoutKeptFeatures(of parent: FuzzerInput) -> CompilerArgs {
    var result = baseArgs
    result.features.removeAll { CompilerArgs.gatesSyntax($0) && !parent.baseArgs.hasFeature($0.name) }
    return result
  }
}
