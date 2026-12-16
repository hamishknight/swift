//===--- ReduceModeTests.swift --------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@testable import CrashReduce
import Testing

@Suite
struct ReduceModeTests {
  typealias Kind = Reproducer.Options.Kind

  private static func input(
    in dir: AbsolutePath, kind: Kind, extraArgs: [String] = []
  ) throws -> PotentialCrasher {
    PotentialCrasher(
      try FuzzerInput(from: dir.writingInput()),
      options: Reproducer.Options(kind: kind)
    ).withExtraArgs(Reproducer.Options.parseFrontendArgs(extraArgs))
  }

  /// A stand-in compiler script that crashes with `swift::foo()` when the
  /// frontend runs one of `modes`, such as `-emit-sil`.
  private static func crashing(in modes: some Sequence<String>) -> String {
    let patterns = modes.map { #"*" -frontend \#($0) "*"# }
    return """
      \(ReduceArgsTests.crashFunction)
      case " $* " in \(patterns.joined(separator: "|"))) crash 'swift::foo()' ;; esac
      """
  }

  @Test(arguments: ModeTests.compilerModes)
  func movesToTheFirstStageThatCrashes(_ stage: Kind) async throws {
    try await withTemporaryDirectory { dir in
      let modes = ModeTests.compilerModes.drop { $0 != stage }
      let toolchain = try Toolchain.standIn(
        running: Self.crashing(in: modes.map { "-\($0.rawValue)" }), in: dir
      )
      let reproducers = try ReduceArgsTests.reproducers(using: toolchain, in: dir)
      let input = try Self.input(in: dir, kind: .emitObject)

      let reduced = try await reproducers.reduceArgs(
        of: input, matchingSignatures: nil
      )
      #expect((reduced?.input.options.kind ?? .emitObject) == stage)
    }
  }

  @Test(arguments: [
    (["-emit-module"], Kind.emitModule),
    (["-emit-module", "-emit-sil"], .emitSIL),
    (["-emit-module", "-emit-sil", "-emit-silgen"], .emitSILGen),
  ])
  func movesAnEmitModuleJobToTheSILPipeline(
    crashingModes: [String], expected: Kind
  ) async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(
        running: Self.crashing(in: crashingModes), in: dir
      )
      let reproducers = try ReduceArgsTests.reproducers(using: toolchain, in: dir)
      let input = try Self.input(in: dir, kind: .emitModule)

      let reduced = try await reproducers.reduceArgs(
        of: input, matchingSignatures: nil
      )
      #expect((reduced?.input.options.kind ?? .emitModule) == expected)
    }
  }

  @Test(arguments: [["-emit-module-path", "/dev/null"], ["-emit-module"]])
  func emitsAnAuxiliaryModuleAsTheMode(moduleOutput: [String]) async throws {
    try await withTemporaryDirectory { dir in
      // Crash only when serializing a module with -needed.
      let toolchain = try Toolchain.standIn(running: """
        \(ReduceArgsTests.crashFunction)
        case " $* " in *" -needed "*) ;; *) exit 0 ;; esac
        case " $* " in
          *" -emit-module "*|*" -emit-module-path "*) crash 'swift::foo()' ;;
        esac
        """, in: dir)
      let reproducers = try ReduceArgsTests.reproducers(using: toolchain, in: dir)
      let input = try Self.input(
        in: dir, kind: .emitIR, extraArgs: moduleOutput + ["-needed"]
      )

      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(reduced.input.options.kind == .emitModule)
      #expect(reduced.input.options.extraArgs == [.value("-needed")])
    }
  }

  @Test
  func dropsTheOutputsAnEarlierStageRejects() async throws {
    try await withTemporaryDirectory { dir in
      // Like the frontend, fail when -emit-silgen requests a module interface.
      let toolchain = try Toolchain.standIn(running: """
        case " $* " in
          *" -frontend -emit-silgen "*" -emit-module-interface-path "*) exit 1 ;;
        esac
        \(Self.crashing(in: ["-emit-module", "-emit-sil", "-emit-silgen"]))
        """, in: dir)
      let reproducers = try ReduceArgsTests.reproducers(using: toolchain, in: dir)
      let input = try Self.input(
        in: dir, kind: .emitModule,
        extraArgs: ["-emit-module-interface-path", "/dev/null"]
      )

      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(reduced.input.options.kind == .emitSILGen)
      #expect(reduced.input.options.extraArgs.isEmpty)
    }
  }

  @Test
  func keepsTheModeTheMatchingSignatureNeeds() async throws {
    try await withTemporaryDirectory { dir in
      // -emit-sil crashes too, but with another signature.
      let toolchain = try Toolchain.standIn(running: """
        \(ReduceArgsTests.crashFunction)
        case " $* " in
          *" -frontend -emit-module "*) crash 'swift::serialize()' ;;
          *" -frontend -emit-sil "*) crash 'swift::optimize()' ;;
        esac
        """, in: dir)
      let reproducers = try ReduceArgsTests.reproducers(using: toolchain, in: dir)
      let input = try Self.input(in: dir, kind: .emitModule)
      let original = try #require(try await reproducers.checkCrash(of: input))

      #expect(
        try await reproducers.reduceArgs(
          of: input, matchingSignatures: original.signatures
        ) == nil
      )

      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(reduced.input.options.kind == .emitSIL)
      #expect(reduced.primarySig != original.primarySig)
    }
  }
}
