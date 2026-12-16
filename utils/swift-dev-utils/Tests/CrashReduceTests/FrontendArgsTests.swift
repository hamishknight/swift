//===--- FrontendArgsTests.swift ------------------------------------------===//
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
import Foundation
import Testing

@Suite
struct FrontendArgsTests {
  private static func reproducer(
    extraArgs: [String], languageMode: Int? = nil
  ) throws -> Reproducer {
    let args = String(decoding: try JSONEncoder().encode(extraArgs), as: UTF8.self)
    let mode = languageMode.map { #","languageMode":\#($0)"# } ?? ""
    let text = """
      // {"extraArgs":\(args)\(mode),"signature":"swift::foo()"}
      struct S {}
      """
    return try #require(try Reproducer.decoding(Data(text.utf8)))
  }

  @Test
  func keepsEachOptionWithItsValue() {
    let args = Reproducer.Options.parseFrontendArgs([
      "-emit-module-path", "-sil-verify-all",
      "-default-isolation", "MainActor",
      "-cxx-interoperability-mode=default",
      "-language-mode", "6",
      "-enable-experimental-feature", "Lifetimes",
      "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
      "-parse-as-library",
      "-not-a-real-flag",
    ])
    #expect(args.map(\.rawArgs) == [
      ["-emit-module-path", "-sil-verify-all"],
      ["-default-isolation", "MainActor"],
      ["-cxx-interoperability-mode=default"],
      ["-language-mode", "6"],
      ["-enable-experimental-feature", "Lifetimes"],
      ["-enable-upcoming-feature", "NonisolatedNonsendingByDefault"],
      ["-parse-as-library"],
      ["-not-a-real-flag"],
    ])
  }

  @Test
  func detectsCxxInteropAndFeatures() throws {
    let repro = try Self.reproducer(extraArgs: [
      "-cxx-interoperability-mode=default",
      "-enable-experimental-feature", "Lifetimes",
      "-enable-experimental-feature", "NewMoveChecker",
      "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
    ])
    #expect(repro.isForCxxInterop)
    #expect(repro.features == ["Lifetimes", "NewMoveChecker", "NonisolatedNonsendingByDefault"])
  }

  @Test
  func optionValueIsNotTreatedAsAFlag() throws {
    let repro = try Self.reproducer(extraArgs: [
      "-emit-module-path", "-cxx-interoperability-mode=default",
      "-default-isolation", "-enable-experimental-feature",
    ])
    #expect(!repro.isForCxxInterop)
    #expect(repro.features.isEmpty)
  }

  @Test
  func swiftIDETestArgs() throws {
    let repro = try Self.reproducer(
      extraArgs: ["-cxx-interoperability-mode=default", "-sil-verify-all"],
      languageMode: 5
    )
    #expect(repro.options.getSwiftIDETestExtraArgs() == [
      "-cxx-interoperability-mode", "default", "-swift-version", "5",
    ])
  }

  @Test
  func dropsOutputsTheActionDoesNotSupport() throws {
    try withTemporaryDirectory { dir in
      let path = dir.appending("input.swift")
      try path.write("""
        // {"extraArgs":["-emit-module-path","/dev/null","-emit-reference-dependencies-path","/dev/null","-emit-module","-sil-verify-all"]}
        struct S {}
        """)
      let input = try FuzzerInput(from: path)
      #expect(
        PotentialCrasher.typecheck(input).options.extraArgs.flatMap(\.rawArgs) == [
          ReduceArgsTests.disableValidSalvageDiagnosis,
          "-emit-reference-dependencies-path", "/dev/null", "-sil-verify-all",
        ]
      )
      #expect(
        PotentialCrasher(input, options: .complete).options.extraArgs
          .flatMap(\.rawArgs) == ["-sil-verify-all"]
      )
    }
  }
}
