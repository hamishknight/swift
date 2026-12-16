//===--- FlagSpec+SwiftOptions.swift --------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2024 - 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@preconcurrency public import SwiftOptions

public extension Command.Flag {
  static func swiftc(_ opt: SwiftOptions.Option) -> Self {
    let dashes = opt.spelling.prefix(while: { $0 == "-" }).count
    guard let dash = Command.Flag.Dash(numDashes: dashes) else {
      fatalError("Dash count not handled")
    }
    let name = String(opt.spelling.dropFirst(dashes))
    return .init(dash: dash, name: .init(rawValue: name))
  }
}

extension SwiftOptions.Option {
  fileprivate static let optionsWithJoinedEquals: Set<String> = {
    // Make a note of all flags that are equal joined.
    var result = Set<String>()
    for opt in SwiftOptions.Option.allOptions {
      switch opt.kind {
      case .separate, .input, .flag, .remaining, .multiArg:
        continue
      case .joined, .joinedOrSeparate, .commaJoined:
        if opt.spelling.hasSuffix("=") {
          result.insert(String(opt.spelling.dropLast()))
        }
      }
    }
    return result
  }()

  fileprivate var spacingSpec: Command.FlagSpec.OptionSpacingSpec {
    var spacing = Command.OptionSpacingSpec()
    switch kind {
    case .input, .remaining:
      fatalError("Not handled")
    case .flag:
      break
    case .joined, .commaJoined:
      spacing.insert(.unspaced)
    case .separate, .multiArg:
      spacing.insert(.spaced)
    case .joinedOrSeparate:
      spacing.insert([.unspaced, .spaced])
    }
    if Self.optionsWithJoinedEquals.contains(spelling) {
      spacing.insert(.equals)
    }
    return spacing
  }
}

public extension Command.FlagSpec {
  /// Creates a spec for `options`, which must not include input or `--`
  /// options.
  init(_ options: [SwiftOptions.Option]) {
    self.init(options.map { .init(.swiftc($0), option: $0.spacingSpec) })
  }
}
