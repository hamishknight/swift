//===--- FuzzingContextTests.swift - Tests of FuzzingContext --------------===//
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

import Foundation
import Testing

@testable import swiftFuzzing

@Suite struct FuzzingContextTests {
  @Test func reportIsNilBeforeFirstCompile() {
    #expect(FuzzingContext(maxLength: 4096).statisticsReport == nil)
  }

  @Test func reportCountsOutcomesAndArgumentUnits() {
    let context = FuzzingContext(maxLength: 4096)
    let optimized = FuzzerInput(
      from: """
        // {"extraArgs":["-swift-version","6","-O","-enable-experimental-feature","Lifetimes","-foo"]}
        let x = 1

        """
    )
    let unoptimized = FuzzerInput(
      from: """
        // {"extraArgs":["-language-mode","6"]}
        let x = 1

        """
    )
    context.recordCompile(of: optimized, outcome: .clean)
    context.recordCompile(of: unoptimized, outcome: .clean)
    context.recordCompile(of: unoptimized, outcome: .hadErrors)
    #expect(
      context.statisticsReport == """
        swift-fuzzer statistics for 3 inputs:
          no errors: 2 (66.7%)
          with errors: 1 (33.3%)
          rejected arguments: 0 (0.0%)
          setup failed: 0 (0.0%)
        argument rates:
          -language-mode 6: 3 (100.0%)
          -O: 1 (33.3%)
          -enable-experimental-feature Lifetimes: 1 (33.3%)

        """
    )
  }

  private static let input = FuzzerInput(
    from: """
      // {"extraArgs":["-language-mode","6"]}
      let x = 1

      """
  )

  @Test func rewritesStatisticsFileEveryInterval() throws {
    let directory = try TemporaryDirectory()
    let context = FuzzingContext(maxLength: 4096, statisticsDirectory: directory.path)
    for _ in 1..<FuzzingContext.statisticsWriteInterval {
      context.recordCompile(of: Self.input, outcome: .clean)
    }
    #expect(try directory.files().isEmpty)

    context.recordCompile(of: Self.input, outcome: .clean)
    let files = try directory.files()
    try #require(files.count == 1)
    let contents = try String(contentsOfFile: directory.path + "/" + files[0], encoding: .utf8)
    #expect(contents == context.statisticsReport)
  }

  @Test func writeStatisticsWritesCurrentReport() throws {
    let directory = try TemporaryDirectory()
    let context = FuzzingContext(maxLength: 4096, statisticsDirectory: directory.path)
    context.writeStatistics()
    #expect(try directory.files().isEmpty)

    context.recordCompile(of: Self.input, outcome: .hadErrors)
    context.writeStatistics()
    let files = try directory.files()
    try #require(files.count == 1)
    let contents = try String(contentsOfFile: directory.path + "/" + files[0], encoding: .utf8)
    #expect(contents == context.statisticsReport)
  }

  @Test func eachContextWritesItsOwnFile() throws {
    let directory = try TemporaryDirectory()
    let first = FuzzingContext(maxLength: 4096, statisticsDirectory: directory.path)
    // The file name includes the time in milliseconds, which is all that tells two contexts of one process apart.
    Thread.sleep(forTimeInterval: 0.002)
    let second = FuzzingContext(maxLength: 4096, statisticsDirectory: directory.path)
    for context in [first, second] {
      context.recordCompile(of: Self.input, outcome: .clean)
      context.writeStatistics()
    }
    #expect(try directory.files().count == 2)
  }

  @Test func createsMissingStatisticsDirectory() throws {
    let directory = try TemporaryDirectory()
    let nested = directory.path + "/stats/run1"
    let context = FuzzingContext(maxLength: 4096, statisticsDirectory: nested)
    context.recordCompile(of: Self.input, outcome: .clean)
    context.writeStatistics()
    #expect(try FileManager.default.contentsOfDirectory(atPath: nested).count == 1)
  }
}
