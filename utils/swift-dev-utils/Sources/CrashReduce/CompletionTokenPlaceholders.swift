//===--- CompletionTokenPlaceholders.swift --------------------------------===//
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

/// Swift source with each `#^NAME^#` completion token replaced by an editor
/// placeholder, since swift-syntax doesn't understand completion tokens.
struct CompletionTokenPlaceholders {
  /// The source with completion tokens replaced.
  var text: String

  /// Maps each completion token name to the placeholder that replaces it.
  private var placeholders: [String: String]

  init(_ code: Code) {
    let text = code.text

    // First look for any existing placeholders.
    var knownPlaceholders: Set<String> = []
    text.scanningUTF8 { scanner in
      while scanner.hasInput {
        if scanner.tryEat(utf8: "<#") {
          let wordStart = scanner.cursor
          scanner.skip(while: \.isWordChar)
          let wordEnd = scanner.cursor
          if scanner.tryEat(utf8: "#>") {
            knownPlaceholders.insert(scanner.decodeUTF8(wordStart ..< wordEnd))
          }
          continue
        }
        _ = scanner.eat()
      }
    }

    var placeholders: [String: String] = [:]
    self.text = text.scanningUTF8 { scanner in
      let bytes = scanner.consumeWhole { consumer in
        var tmp = consumer
        guard tmp.trySkip(utf8: "#^") else { return }
        let range = tmp.skip(while: \.isWordChar)
        guard tmp.trySkip(utf8: "^#") else { return }
        consumer = tmp

        let str = range.map { consumer.decodeUTF8($0) } ?? ""
        let placeholder = placeholders[str] ?? {
          // Each token needs its own placeholder for `restoring` to tell them
          // apart.
          let base = "CRASH_REDUCE_CC_TOK_\(str)"
          var (replacement, i) = (base, 0)
          while knownPlaceholders.contains(replacement) {
            replacement = "\(base)\(i)"
            i += 1
          }
          knownPlaceholders.insert(replacement)
          let placeholder = "<#\(replacement)#>"
          placeholders[str] = placeholder
          return placeholder
        }()
        consumer.append(utf8: placeholder)
      }
      return bytes.isUnchanged ? text : String(utf8: bytes)
    }
    self.placeholders = placeholders
  }
}

extension CompletionTokenPlaceholders {
  /// Turns the placeholders in `text` back into completion tokens.
  func restoring(_ text: String) -> Code {
    var text = text
    for (ccTok, placeholder) in placeholders {
      text = text.replacing(placeholder, with: "#^\(ccTok)^#")
    }
    return Code(text)
  }
}
