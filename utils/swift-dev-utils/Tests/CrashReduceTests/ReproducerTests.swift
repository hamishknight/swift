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
    // The header keeps the path, which crash-reduce passes as written when it reproduces the crash.
    #expect(testCase.contains(#""/tmp/swift-fuzzer/primary.swiftdeps""#))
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
