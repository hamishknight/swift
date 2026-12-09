//===--- TemporaryDirectory.swift - A directory that tests clean up -------===//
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

/// A new empty directory, removed with everything in it when the value goes out of scope.
struct TemporaryDirectory: ~Copyable {
  // A String rather than a FilePath, because the code under test takes String paths: the compiler's Linux host
  // build has no System module.
  let path: String

  init() throws {
    path = NSTemporaryDirectory() + "swift-fuzzing-tests-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(atPath: path)
  }

  /// The names of the files in the directory.
  func files() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: path).sorted()
  }
}
