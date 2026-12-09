//===--- FuzzHeaderTests.swift - Tests of FuzzHeader ----------------------===//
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

@Suite struct FuzzHeaderTests {
  @Test func decodesHeaderWithoutBaseArgs() throws {
    let header = try #require(FuzzHeader(from: #"{"extraArgs":["-O"],"splits":[]}"#))
    #expect(header.baseArgs == nil)
    #expect(header.extraArgs == ["-O"])
  }

  @Test func decodesBaseArgs() throws {
    let header = try #require(FuzzHeader(from: #"{"baseArgs":["-language-mode","5"],"extraArgs":["-O"]}"#))
    #expect(header.baseArgs == ["-language-mode", "5"])
    #expect(header.extraArgs == ["-O"])
  }

  @Test func encodesBaseArgsOnlyWhenSet() throws {
    var header = FuzzHeader()
    header.extraArgs = ["-O"]
    let withoutBase = String(decoding: try defaultJSONEncoder.encode(header), as: UTF8.self)
    #expect(withoutBase == #"{"extraArgs":["-O"],"primaryFileJobs":false,"sourceKitRequests":[],"splits":[]}"#)

    header.baseArgs = ["-language-mode", "5"]
    let withBase = String(decoding: try defaultJSONEncoder.encode(header), as: UTF8.self)
    #expect(
      withBase == """
        {"baseArgs":["-language-mode","5"],"extraArgs":["-O"],"primaryFileJobs":false,"sourceKitRequests":[],\
        "splits":[]}
        """
    )
    let decoded = try #require(FuzzHeader(from: withBase))
    #expect(decoded.baseArgs == ["-language-mode", "5"])
  }
}
