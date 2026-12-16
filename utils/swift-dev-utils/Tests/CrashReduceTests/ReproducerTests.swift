//===--- ReproducerTests.swift --------------------------------------------===//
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

import Foundation
import Testing

@testable import CrashReduce

@Suite
struct ReproducerTests {
  private static func testCase(header: String) throws -> String {
    let reproducer = try #require(try Reproducer.decoding(Data("// \(header)\nstruct S {}\n".utf8)))
    return String(decoding: try reproducer.serialize(), as: UTF8.self)
  }

  @Test
  func movesTemporaryPathsToLitTemporaryDirectory() throws {
    let testCase = try Self.testCase(
      header: #"""
        {"extraArgs":["-emit-reference-dependencies-path","/tmp/swift-fuzzer/primary.swiftdeps"],\#
        "kind":"emit-ir","signature":"foo"}
        """#
    )
    #expect(testCase.contains("// RUN: %empty-directory(%t)\n"))
    #expect(testCase.contains("-emit-reference-dependencies-path %t/swift-fuzzer/primary.swiftdeps %s"))
    // The header keeps the path, which crash-reduce moves to a directory of its own when it reproduces the crash.
    #expect(testCase.contains(#""/tmp/swift-fuzzer/primary.swiftdeps""#))
  }

  @Test
  func movesTemporaryPathsToADirectoryPerCompile() async throws {
    try await withTemporaryDirectory { dir in
      let log = dir.appending("paths.log")
      let toolchain = try Toolchain.standIn(running: """
        prev=
        for arg in "$@"; do
          [ "$prev" = -emit-reference-dependencies-path ] && echo "$arg" >> \(log.rawPath)
          prev=$arg
        done
        """, in: dir)
      let options = Reproducer.Options.emitIR.withExtraArgs(
        Reproducer.Options.parseFrontendArgs([
          "-emit-reference-dependencies-path", "/tmp/swift-fuzzer/primary.swiftdeps",
        ])
      )
      let input = try dir.writingInput()
      for _ in 0 ..< 2 {
        #expect(try await toolchain.checkSingleCrash(of: [input], options: options) == nil)
      }

      let paths = String(decoding: try log.read(), as: UTF8.self)
        .split(separator: "\n").map { AbsolutePath(String($0)) }
      try #require(paths.count == 2)
      #expect(paths[0] != paths[1])
      for path in paths {
        #expect(path.rawPath.hasSuffix("/swift-fuzzer/primary.swiftdeps"))
        #expect(path.rawPath != "/tmp/swift-fuzzer/primary.swiftdeps")
        // The directory goes away with the compile.
        let compileDir = try #require(path.parentDir?.parentDir)
        #expect(!compileDir.exists)
      }
    }
  }

  @Test
  func customInvocationKeepsTheExtraArgs() throws {
    let testCase = try Self.testCase(
      header: #"""
        {"extraArgs":["-experimental-skip-all-function-bodies","-emit-reference-dependencies-path","/tmp/x.swiftdeps"],\#
        "frontendArgs":["-emit-module","-o","/dev/null"],"kind":"custom","signature":"foo"}
        """#
    )
    #expect(testCase.contains("// RUN: %empty-directory(%t)\n"))
    #expect(testCase.contains("""
      %target-swift-frontend -emit-module -o /dev/null \
      -experimental-skip-all-function-bodies -emit-reference-dependencies-path %t/x.swiftdeps %s
      """))
  }

  @Test
  func movesTemporaryPathsInCustomInvocation() throws {
    let testCase = try Self.testCase(
      header: #"""
        {"frontendArgs":["-emit-ir","-o","/tmp"],"kind":"custom","signature":"foo"}
        """#
    )
    #expect(testCase.contains("// RUN: %empty-directory(%t)\n"))
    #expect(testCase.contains("%target-swift-frontend -emit-ir -o %t %s"))
  }

  @Test
  func keepsOtherPaths() throws {
    let testCase = try Self.testCase(
      header: #"""
        {"extraArgs":["-emit-module-path","/dev/null","-module-name","tmp"],"kind":"emit-ir","signature":"foo"}
        """#
    )
    #expect(!testCase.contains("%empty-directory"))
    #expect(testCase.contains("-emit-module-path /dev/null -module-name tmp %s"))
  }
}
